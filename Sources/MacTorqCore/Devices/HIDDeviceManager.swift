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

/// Input-only fallback driver for recognised wheels whose FFB output protocol is not yet supported.
public final class InputOnlyWheelDriver: WheelDriver, @unchecked Sendable {
    public let model: WheelModel
    public let capabilities: WheelCapabilities
    public let transport: HIDTransport
    private let layout: HIDPIDDescriptorLayout

    public init(model: WheelModel, transport: HIDTransport) {
        self.model = model
        self.transport = transport
        self.layout = HIDReportDescriptorParser.analyze(elements: transport.elements)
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

    public func decodeInput(reportID: UInt32, bytes: UnsafeRawBufferPointer) -> WheelInputSample? {
        guard !bytes.isEmpty else { return nil }
        let payload: UnsafeRawBufferPointer
        if reportID != 0 && bytes.first == UInt8(clamping: reportID) && bytes.count > 1 {
            payload = UnsafeRawBufferPointer(rebasing: bytes.dropFirst())
        } else {
            payload = bytes
        }
        guard let steerElem = layout.steeringElement,
              let rawSteer = HIDReportDescriptorParser.extractValue(for: steerElem, payload: payload) else {
            return nil
        }
        let steer = HIDReportDescriptorParser.normalize(rawSteer, element: steerElem, signed: true)
        var throttle = 0.0
        var brake = 0.0
        var clutch = 0.0
        if let thElem = layout.throttleElement,
           let rawTh = HIDReportDescriptorParser.extractValue(for: thElem, payload: payload) {
            throttle = HIDReportDescriptorParser.normalize(rawTh, element: thElem, signed: false)
        }
        if let brElem = layout.brakeElement,
           let rawBr = HIDReportDescriptorParser.extractValue(for: brElem, payload: payload) {
            brake = HIDReportDescriptorParser.normalize(rawBr, element: brElem, signed: false)
        }
        if let clElem = layout.clutchElement,
           let rawCl = HIDReportDescriptorParser.extractValue(for: clElem, payload: payload) {
            clutch = HIDReportDescriptorParser.normalize(rawCl, element: clElem, signed: false)
        }
        return WheelInputSample(steering: steer, throttle: throttle, brake: brake, clutch: clutch, buttons: 0)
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
