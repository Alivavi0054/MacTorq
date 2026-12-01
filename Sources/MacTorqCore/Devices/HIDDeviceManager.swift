import CoreFoundation
import Foundation
import IOKit
import IOKit.hid

/// Summary of an attached USB/Bluetooth HID wheel or controller discovered on the system.
public struct DiscoveredWheel: Sendable, Equatable, Identifiable, Hashable {
    public var id: UInt64 { info.registryID }
    public var info: HIDDeviceInfo
    public var model: WheelModel
    public var hasDriver: Bool
    public var isPIDDevice: Bool

    public init(info: HIDDeviceInfo, model: WheelModel, hasDriver: Bool, isPIDDevice: Bool = false) {
        self.info = info
        self.model = model
        self.hasDriver = hasDriver
        self.isPIDDevice = isPIDDevice
    }
}

/// Input-only fallback driver for recognised wheels whose FFB output protocol is not yet supported (e.g. Logitech G920 / G923).
public final class InputOnlyWheelDriver: WheelDriver, @unchecked Sendable {
    public let model: WheelModel
    public let capabilities: WheelCapabilities
    public let transport: HIDTransport
    private let layout: HIDPIDDescriptorLayout
    private let pedalSettingsLock: Locked<PedalSettings>

    public var isLogitechDevice: Bool {
        model.vendorID == WheelCatalog.logitechVID
            || transport.info.vendorID == WheelCatalog.logitechVID
            || model.id.hasPrefix("logitech.")
    }

    public init(model: WheelModel, transport: HIDTransport) {
        self.model = model
        self.transport = transport
        self.layout = HIDReportDescriptorParser.analyze(elements: transport.elements)
        let isLogi = model.vendorID == WheelCatalog.logitechVID
            || transport.info.vendorID == WheelCatalog.logitechVID
            || model.id.hasPrefix("logitech.")
        self.pedalSettingsLock = Locked(isLogi ? .logitechG29G920 : PedalSettings())
        self.capabilities = WheelCapabilities(
            hasForceFeedback: false,
            forceAxes: 0,
            canSetRange: false,
            maxRotationDegrees: model.maxRotationDegrees,
            minRotationDegrees: model.minRotationDegrees,
            axisResolutionBits: model.reportedAxisBits,
            hasLEDs: false,
            hardwareEffects: [],
            maxUpdateRateHz: 250,
            maxOutputReportSize: transport.info.maxOutputReportSize
        )
    }

    public func initialize() throws {}
    public func setRotationRange(_ degrees: Double) throws {
        throw HIDTransportError.unsupported("Input-only mode does not support setting hardware rotation range")
    }
    public func setAutocenter(_ strength: Double) throws {}
    public func setTorque(_ normalized: Double) throws {}
    public func setLEDs(fraction: Double, flash: Bool) throws {}
    public func setPedalSettings(_ settings: PedalSettings) {
        pedalSettingsLock.set(settings)
    }

    public func decodeInput(reportID: UInt32, bytes: UnsafeRawBufferPointer) -> WheelInputSample? {
        guard !bytes.isEmpty else { return nil }
        let payload: UnsafeRawBufferPointer
        if reportID != 0 && bytes.first == UInt8(clamping: reportID) && bytes.count > 1 {
            payload = UnsafeRawBufferPointer(rebasing: bytes.dropFirst())
        } else {
            payload = bytes
        }
        let currentPedalSettings = pedalSettingsLock.value
        let isLogi = isLogitechDevice

        if let steerElem = layout.steeringElement,
           (steerElem.reportID == 0 || reportID == 0 || steerElem.reportID == reportID),
           let rawSteer = HIDReportDescriptorParser.extractValue(for: steerElem, payload: payload) {
            let steer = HIDReportDescriptorParser.normalize(rawSteer, element: steerElem, signed: true)
            let pedals = HIDReportDescriptorParser.extractPedals(
                layout: layout,
                payload: payload,
                settings: currentPedalSettings,
                isLogitechDevice: isLogi
            )
            var buttons: UInt64 = 0
            for (idx, bElem) in layout.buttonElements.prefix(64).enumerated() {
                if let v = HIDReportDescriptorParser.extractValue(for: bElem, payload: payload), v != 0 {
                    buttons |= (1 << UInt64(idx))
                }
            }
            return WheelInputSample(
                steering: steer,
                throttle: pedals.throttle,
                brake: pedals.brake,
                clutch: pedals.clutch,
                buttons: buttons
            )
        }

        // Raw fallback for Logitech G920 / G923 when descriptor elements lack bit offsets
        if isLogi && payload.count >= 7 {
            let buttons: UInt64
            let rawSteer: UInt16
            let pedals: (throttle: Double, brake: Double, clutch: Double)
            if payload.count >= 10 {
                buttons = UInt64(payload[0] >> 4)
                    | (UInt64(payload[1]) << 4)
                    | (UInt64(payload[2]) << 12)
                    | (UInt64(payload[3]) << 20)
                rawSteer = UInt16(payload[4]) | (UInt16(payload[5]) << 8)
                pedals = HIDReportDescriptorParser.resolveRawPedalBytes(
                    axisY: payload[6],
                    axisRz: payload[7],
                    axisClutch: payload.count >= 9 ? payload[8] : nil,
                    settings: currentPedalSettings,
                    isLogitechDevice: true
                )
            } else {
                buttons = UInt64(payload[0] >> 4) | (UInt64(payload[1]) << 4) | (UInt64(payload[2]) << 12)
                rawSteer = UInt16(payload[3]) | (UInt16(payload[4]) << 8)
                pedals = HIDReportDescriptorParser.resolveRawPedalBytes(
                    axisY: payload[5],
                    axisRz: payload[6],
                    axisClutch: payload.count >= 8 ? payload[7] : nil,
                    settings: currentPedalSettings,
                    isLogitechDevice: true
                )
            }
            let steer = clamp((Double(rawSteer) - 32767.5) / 32767.5, -1, 1)
            return WheelInputSample(
                steering: steer,
                throttle: pedals.throttle,
                brake: pedals.brake,
                clutch: pedals.clutch,
                buttons: buttons
            )
        }

        return nil
    }

    public func shutdown() {}
}

/// Discovers racing wheels over `IOHIDManager` and instantiates matching `WheelDriver`s.
///
/// A single `IOHIDManager` is created on first use and kept open for the lifetime of the
/// manager. This matters: `IOHIDDeviceRef`s are owned by the manager that produced them, so
/// scanning with a throwaway manager and closing it leaves behind handles that
/// `IOHIDDeviceOpen` rejects with `kIOReturnBadArgument` (0xE00002C2). The same error appears
/// when CrossOver's `winebus.sys` re-probes the USB device on game launch and macOS
/// re-enumerates it under a new registry ID — so every lookup re-reads the live device set and
/// can fall back to matching on vendor/product/location instead of the stale registry ID.
public final class HIDDeviceManager: @unchecked Sendable {
    private struct SendableHIDDevice: @unchecked Sendable {
        let device: IOHIDDevice
    }

    /// Long-lived manager that owns every `IOHIDDevice` handed out by this type.
    private let managerLock = Locked<SendableHIDManager?>(nil)
    private let devicesLock = Locked<[DiscoveredWheel]>([])
    private let rawDevicesLock = Locked<[UInt64: SendableHIDDevice]>([:])
    private let changeCallback = Locked<(@Sendable ([DiscoveredWheel]) -> Void)?>(nil)
    private let monitoringLock = Locked(false)

    private struct SendableHIDManager: @unchecked Sendable {
        let manager: IOHIDManager
    }

    public init() {}

    deinit {
        stopMonitoring()
        // Close the persistent manager only when the whole HIDDeviceManager goes away.
        if let box = managerLock.value {
            _ = IOHIDManagerClose(box.manager, IOOptionBits(kIOHIDOptionsTypeNone))
        }
    }

    public var discoveredDevices: [DiscoveredWheel] { devicesLock.value }

    public var isMonitoring: Bool { monitoringLock.value }

    /// Returns the shared `IOHIDManager`, creating and opening it on first use.
    /// Never closed by a scan — closing it would invalidate every device reference handed out.
    private func sharedManager() -> IOHIDManager {
        managerLock.withLock { box in
            if let existing = box {
                return existing.manager
            }
            let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
            IOHIDManagerSetDeviceMatchingMultiple(mgr, Self.matchingDictionaries as CFArray)
            let kr = IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
            if kr != kIOReturnSuccess {
                logWarning(.hid, "IOHIDManagerOpen returned \(String(format: "0x%08X", UInt32(bitPattern: kr)))")
            }
            box = SendableHIDManager(manager: mgr)
            return mgr
        }
    }

    /// Creates the appropriate `WheelDriver` for a `WheelModel` and `HIDTransport`.
    public static func makeDriver(model: WheelModel, transport: HIDTransport) -> WheelDriver {
        if model.id == WheelCatalog.simulated.id {
            return SimulatedWheelDriver(model: model, transport: transport)
        }
        switch model.protocolFamily {
        case .logitechClassic:
            return LogitechClassicDriver(model: model, transport: transport)
        case .hidPID:
            return HIDPIDDriver(model: model, transport: transport)
        case .logitechHIDPP, .thrustmaster, .fanatec, .none:
            return InputOnlyWheelDriver(model: model, transport: transport)
        }
    }

    /// Classifies a `HIDDeviceInfo` and its descriptor elements against `WheelCatalog`.
    public static func classify(info: HIDDeviceInfo, elements: [HIDElementInfo]) -> DiscoveredWheel? {
        let layout = HIDReportDescriptorParser.analyze(elements: elements)
        if let known = WheelCatalog.model(vendorID: info.vendorID, productID: info.productID) {
            return DiscoveredWheel(
                info: info,
                model: known,
                hasDriver: WheelCatalog.hasDriver(known.protocolFamily),
                isPIDDevice: layout.hasPIDForceFeedback || known.protocolFamily == .hidPID
            )
        }
        // Check Logitech compatibility mode PID (0xC294)
        if info.vendorID == WheelCatalog.logitechVID && info.productID == WheelCatalog.logitechCompatibilityPID {
            let g29 = WheelCatalog.model(id: "logitech.g29") ?? WheelCatalog.all[0]
            return DiscoveredWheel(info: info, model: g29, hasDriver: true, isPIDDevice: false)
        }
        // Check generic USB HID PID force-feedback device
        if layout.hasPIDForceFeedback {
            let generic = WheelModel.genericPID(vendorID: info.vendorID, productID: info.productID, name: info.product)
            return DiscoveredWheel(info: info, model: generic, hasDriver: true, isPIDDevice: true)
        }
        return nil
    }

    /// Performs a synchronous scan of attached HID controllers and returns recognised wheels.
    ///
    /// Uses the persistent manager, so the `IOHIDDevice` references recorded here stay valid
    /// for a later `openDriver(for:)`.
    @discardableResult
    public func scanConnectedDevices() -> [DiscoveredWheel] {
        let mgr = sharedManager()
        guard let cfSet = IOHIDManagerCopyDevices(mgr) as? Set<IOHIDDevice> else {
            rawDevicesLock.set([:])
            devicesLock.set([])
            return []
        }

        var discovered: [DiscoveredWheel] = []
        var rawMap: [UInt64: SendableHIDDevice] = [:]
        // The G29 publishes two IOHIDDevice services on one physical wheel: the Generic
        // Desktop joystick interface that carries axes/pedals/force feedback, and a
        // vendor-defined (usage page 0xFF00) interface that does not. Keyed by physical
        // device so only the usable interface survives.
        var bestByPhysicalDevice: [PhysicalDeviceKey: DiscoveredWheel] = [:]

        for dev in cfSet {
            let info = IOHIDTransport.extractDeviceInfo(dev)
            let elements = IOHIDTransport.extractElements(dev)
            guard let item = Self.classify(info: info, elements: elements) else { continue }
            let key = PhysicalDeviceKey(info)
            if let existing = bestByPhysicalDevice[key],
               Self.interfaceScore(existing.info) >= Self.interfaceScore(info) {
                continue
            }
            bestByPhysicalDevice[key] = item
            rawMap[info.registryID] = SendableHIDDevice(device: dev)
        }

        // Drop the raw references for interfaces that lost the de-duplication pass.
        let keptIDs = Set(bestByPhysicalDevice.values.map(\.info.registryID))
        rawMap = rawMap.filter { keptIDs.contains($0.key) }

        discovered = Array(bestByPhysicalDevice.values)
        discovered.sort { $0.model.displayName < $1.model.displayName }
        rawDevicesLock.set(rawMap)
        devicesLock.set(discovered)
        return discovered
    }

    /// Identifies one physical controller across its several HID interfaces.
    private struct PhysicalDeviceKey: Hashable {
        let vendorID: UInt16
        let productID: UInt16
        let locationID: UInt32

        init(_ info: HIDDeviceInfo) {
            vendorID = info.vendorID
            productID = info.productID
            locationID = info.locationID
        }
    }

    /// Ranks a device's HID interfaces; the Generic Desktop one is the usable wheel interface.
    private static func interfaceScore(_ info: HIDDeviceInfo) -> Int {
        var score = 0
        if info.primaryUsagePage == HIDUsage.pageGenericDesktop { score += 100 }
        if info.primaryUsagePage == HIDUsage.pageSimulation { score += 90 }
        switch info.primaryUsage {
        case HIDUsage.gdJoystick, HIDUsage.gdWheel, HIDUsage.gdMultiAxisController:
            score += 10
        case HIDUsage.gdGamePad:
            score += 5
        default:
            break
        }
        if info.maxOutputReportSize > 0 { score += 1 }
        return score
    }

    /// Re-resolves a previously discovered wheel against the live device set.
    ///
    /// Preference order is exact registry ID, then same vendor/product at the same USB
    /// location, then same vendor/product anywhere. The fallbacks are what survive a
    /// re-enumeration: when Wine resets the G29 on USB, macOS assigns a brand new registry
    /// ID and the old `IOHIDDevice` is dead, which is where `kIOReturnBadArgument` came from.
    private func resolveDevice(for wheel: DiscoveredWheel) -> (device: IOHIDDevice, info: HIDDeviceInfo)? {
        func lookup() -> (IOHIDDevice, HIDDeviceInfo)? {
            let raw = rawDevicesLock.value
            if let box = raw[wheel.id] {
                return (box.device, IOHIDTransport.extractDeviceInfo(box.device))
            }
            let current = devicesLock.value
            let sameLocation = current.first {
                $0.info.vendorID == wheel.info.vendorID
                    && $0.info.productID == wheel.info.productID
                    && $0.info.locationID == wheel.info.locationID
            }
            let match = sameLocation ?? current.first {
                $0.info.vendorID == wheel.info.vendorID && $0.info.productID == wheel.info.productID
            }
            if let match, let box = raw[match.info.registryID] {
                return (box.device, match.info)
            }
            return nil
        }

        if let found = lookup() { return found }
        // Nothing cached matched — the device set may have changed under us.
        _ = scanConnectedDevices()
        return lookup()
    }

    /// Opens a real `IOHIDTransport` and creates a `WheelDriver` for a discovered device.
    ///
    /// Always re-resolves against the live device set first, so selecting a wheel after a
    /// USB re-enumeration binds the new service rather than reopening a dead handle.
    public func openDriver(for wheel: DiscoveredWheel) throws -> WheelDriver {
        _ = scanConnectedDevices()
        guard let (device, info) = resolveDevice(for: wheel) else {
            throw HIDTransportError.notOpen
        }
        if info.registryID != wheel.info.registryID {
            logNotice(.hid, """
                \(wheel.model.displayName) re-enumerated \
                (registry 0x\(String(info.registryID, radix: 16)) replaces \
                0x\(String(wheel.info.registryID, radix: 16))); binding the new device
                """)
        }
        let transport = IOHIDTransport(device: device)
        try transport.open()
        return Self.makeDriver(model: wheel.model, transport: transport)
    }

    /// Starts hot-plug monitoring on the main run loop.
    ///
    /// Registers the matching/removal callbacks on the shared manager, which stays open
    /// afterwards; `stopMonitoring()` only unregisters, it does not close the manager.
    public func startMonitoring(onChange: (@Sendable ([DiscoveredWheel]) -> Void)? = nil) {
        changeCallback.set(onChange)
        let mgr = sharedManager()
        guard !monitoringLock.withLock({ running -> Bool in
            if running { return true }
            running = true
            return false
        }) else {
            // Already monitoring; just hand the caller the current list.
            onChange?(devicesLock.value)
            return
        }

        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(mgr, Self.deviceChangedCallback, context)
        IOHIDManagerRegisterDeviceRemovalCallback(mgr, Self.deviceChangedCallback, context)
        IOHIDManagerScheduleWithRunLoop(mgr, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        let list = scanConnectedDevices()
        logInfo(.hid, "HID hot-plug monitoring started (\(list.count) wheel(s) attached)")
        onChange?(list)
    }

    public func stopMonitoring() {
        guard monitoringLock.withLock({ running -> Bool in
            let prev = running
            running = false
            return prev
        }) else { return }
        guard let box = managerLock.value else { return }
        IOHIDManagerRegisterDeviceMatchingCallback(box.manager, nil, nil)
        IOHIDManagerRegisterDeviceRemovalCallback(box.manager, nil, nil)
        IOHIDManagerUnscheduleFromRunLoop(box.manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        // The manager itself stays open: it owns the IOHIDDevice references already handed out.
    }

    private static let deviceChangedCallback: IOHIDDeviceCallback = { context, _, _, _ in
        guard let context else { return }
        let mgr = Unmanaged<HIDDeviceManager>.fromOpaque(context).takeUnretainedValue()
        let updated = mgr.scanConnectedDevices()
        logInfo(.hid, "HID device list updated (\(updated.count) wheel(s))")
        mgr.changeCallback.value?(updated)
    }

    private static var matchingDictionaries: [[String: Any]] {
        [
            [kIOHIDDeviceUsagePageKey: HIDUsage.pageGenericDesktop, kIOHIDDeviceUsageKey: HIDUsage.gdJoystick],
            [kIOHIDDeviceUsagePageKey: HIDUsage.pageGenericDesktop, kIOHIDDeviceUsageKey: HIDUsage.gdGamePad],
            [kIOHIDDeviceUsagePageKey: HIDUsage.pageGenericDesktop, kIOHIDDeviceUsageKey: HIDUsage.gdMultiAxisController],
            [kIOHIDDeviceUsagePageKey: HIDUsage.pageGenericDesktop, kIOHIDDeviceUsageKey: HIDUsage.gdWheel],
            [kIOHIDDeviceUsagePageKey: HIDUsage.pageSimulation, kIOHIDDeviceUsageKey: HIDUsage.simAutomobileSimulationDevice],
        ]
    }
}
