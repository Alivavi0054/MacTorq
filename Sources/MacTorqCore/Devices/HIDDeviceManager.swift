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
public final class HIDDeviceManager: @unchecked Sendable {
    private struct SendableHIDDevice: @unchecked Sendable {
        let device: IOHIDDevice
    }

    private var manager: IOHIDManager?
    private let devicesLock = Locked<[DiscoveredWheel]>([])
    private let rawDevicesLock = Locked<[UInt64: SendableHIDDevice]>([:])
    private let changeCallback = Locked<(@Sendable ([DiscoveredWheel]) -> Void)?>(nil)

    public init() {}

    deinit {
        stopMonitoring()
    }

    public var discoveredDevices: [DiscoveredWheel] { devicesLock.value }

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
    @discardableResult
    public func scanConnectedDevices() -> [DiscoveredWheel] {
        let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatchingMultiple(mgr, Self.matchingDictionaries as CFArray)
        _ = IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
        defer { _ = IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone)) }

        guard let cfSet = IOHIDManagerCopyDevices(mgr) as? Set<IOHIDDevice> else {
            devicesLock.set([])
            return []
        }

        var discovered: [DiscoveredWheel] = []
        var rawMap: [UInt64: SendableHIDDevice] = [:]
        for dev in cfSet {
            let info = IOHIDTransport.extractDeviceInfo(dev)
            let elements = IOHIDTransport.extractElements(dev)
            if let item = Self.classify(info: info, elements: elements) {
                discovered.append(item)
                rawMap[info.registryID] = SendableHIDDevice(device: dev)
            }
        }
        discovered.sort { $0.model.displayName < $1.model.displayName }
        rawDevicesLock.set(rawMap)
        devicesLock.set(discovered)
        return discovered
    }

    /// Opens a real `IOHIDTransport` and creates a `WheelDriver` for a discovered device.
    public func openDriver(for wheel: DiscoveredWheel) throws -> WheelDriver {
        if rawDevicesLock.value[wheel.id] == nil {
            _ = scanConnectedDevices()
        }
        guard let box = rawDevicesLock.value[wheel.id] else {
            throw HIDTransportError.notOpen
        }
        let transport = IOHIDTransport(device: box.device)
        try transport.open()
        return Self.makeDriver(model: wheel.model, transport: transport)
    }

    /// Starts hot-plug monitoring on the main run loop.
    public func startMonitoring(onChange: (@Sendable ([DiscoveredWheel]) -> Void)? = nil) {
        stopMonitoring()
        changeCallback.set(onChange)
        let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatchingMultiple(mgr, Self.matchingDictionaries as CFArray)
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(mgr, Self.deviceChangedCallback, context)
        IOHIDManagerRegisterDeviceRemovalCallback(mgr, Self.deviceChangedCallback, context)
        IOHIDManagerScheduleWithRunLoop(mgr, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        _ = IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
        manager = mgr
        let list = scanConnectedDevices()
        onChange?(list)
    }

    public func stopMonitoring() {
        guard let mgr = manager else { return }
        IOHIDManagerUnscheduleFromRunLoop(mgr, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        _ = IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
        manager = nil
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
