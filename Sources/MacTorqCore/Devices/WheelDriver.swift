import Foundation

/// HID report types (mirrors IOHIDReportType without importing IOKit into driver code).
public enum HIDReportKind: Sendable, Equatable {
    case input, output, feature
}

/// Description of one HID element, used by descriptor-driven drivers (HID PID).
public struct HIDElementInfo: Sendable, Equatable, Hashable {
    public enum Kind: Sendable, Equatable, Hashable { case input, output, feature, collection }
    public var cookie: UInt32
    public var kind: Kind
    public var usagePage: UInt32
    public var usage: UInt32
    public var reportID: UInt32
    public var reportSize: UInt32
    public var reportCount: UInt32
    public var logicalMin: Int
    public var logicalMax: Int
    public var physicalMin: Int
    public var physicalMax: Int
    public var unitExponent: Int
    /// Cookie of the parent collection element (0 at top level).
    public var parentCookie: UInt32
    /// Bit offset of this element inside its report payload (excluding the report ID byte), when known.
    public var bitOffset: Int?

    public init(cookie: UInt32, kind: Kind, usagePage: UInt32, usage: UInt32, reportID: UInt32, reportSize: UInt32,
                reportCount: UInt32, logicalMin: Int, logicalMax: Int, physicalMin: Int = 0, physicalMax: Int = 0,
                unitExponent: Int = 0, parentCookie: UInt32 = 0, bitOffset: Int? = nil) {
        self.cookie = cookie
        self.kind = kind
        self.usagePage = usagePage
        self.usage = usage
        self.reportID = reportID
        self.reportSize = reportSize
        self.reportCount = reportCount
        self.logicalMin = logicalMin
        self.logicalMax = logicalMax
        self.physicalMin = physicalMin
        self.physicalMax = physicalMax
        self.unitExponent = unitExponent
        self.parentCookie = parentCookie
        self.bitOffset = bitOffset
    }
}

/// Identity of an attached HID device.
public struct HIDDeviceInfo: Sendable, Equatable, Hashable, Identifiable {
    public var id: UInt64 { registryID }
    /// IORegistry entry ID — stable for the lifetime of the attachment.
    public var registryID: UInt64
    public var vendorID: UInt16
    public var productID: UInt16
    public var product: String
    public var manufacturer: String
    public var serialNumber: String
    public var locationID: UInt32
    public var primaryUsagePage: UInt32
    public var primaryUsage: UInt32
    public var maxInputReportSize: Int
    public var maxOutputReportSize: Int
    public var maxFeatureReportSize: Int
    public var transport: String
    public var versionNumber: UInt32

    public init(registryID: UInt64, vendorID: UInt16, productID: UInt16, product: String, manufacturer: String = "",
                serialNumber: String = "", locationID: UInt32 = 0, primaryUsagePage: UInt32 = 1, primaryUsage: UInt32 = 4,
                maxInputReportSize: Int = 0, maxOutputReportSize: Int = 0, maxFeatureReportSize: Int = 0,
                transport: String = "USB", versionNumber: UInt32 = 0) {
        self.registryID = registryID
        self.vendorID = vendorID
        self.productID = productID
        self.product = product
        self.manufacturer = manufacturer
        self.serialNumber = serialNumber
        self.locationID = locationID
        self.primaryUsagePage = primaryUsagePage
        self.primaryUsage = primaryUsage
        self.maxInputReportSize = maxInputReportSize
        self.maxOutputReportSize = maxOutputReportSize
        self.maxFeatureReportSize = maxFeatureReportSize
        self.transport = transport
        self.versionNumber = versionNumber
    }

    public var vidPid: String { String(format: "%04x:%04x", vendorID, productID) }
}

public enum HIDTransportError: Error, CustomStringConvertible, Equatable {
    case notOpen
    case ioReturn(Int32, String)
    case unsupported(String)
    case timeout
    case protocolError(String)

    public var description: String {
        switch self {
        case .notOpen: "device is not open"
        case let .ioReturn(code, op): String(format: "%@ failed (IOReturn 0x%08X)", op, UInt32(bitPattern: code))
        case let .unsupported(s): "unsupported: \(s)"
        case .timeout: "timed out waiting for the device"
        case let .protocolError(s): "protocol error: \(s)"
        }
    }
}

/// Byte-level access to a HID device. Implemented by `IOHIDTransport` for real
/// hardware and by `MockHIDTransport` in tests.
public protocol HIDTransport: AnyObject, Sendable {
    var info: HIDDeviceInfo { get }
    /// All elements from the report descriptor (inputs, outputs, features, collections).
    var elements: [HIDElementInfo] { get }
    /// Sends a report. For devices with report IDs, `bytes[0]` must NOT include the ID; pass it as `reportID`.
    func setReport(_ kind: HIDReportKind, reportID: UInt8, bytes: [UInt8]) throws
    /// Reads a feature/input report synchronously.
    func getReport(_ kind: HIDReportKind, reportID: UInt8, length: Int) throws -> [UInt8]
    /// Registers a handler for incoming input reports (report ID, payload including the ID byte if any).
    func setInputReportHandler(_ handler: (@Sendable (_ reportID: UInt32, _ bytes: UnsafeRawBufferPointer, _ timestampNs: UInt64) -> Void)?)
    /// Releases the underlying OS device handle.
    ///
    /// Must be called before another transport opens the same device: leaving the previous
    /// `IOHIDDevice` open and scheduled on the run loop is what made re-selecting the active
    /// wheel fail. Transports with no OS handle (simulated, mock) inherit a no-op default.
    func close()
}

extension HIDTransport {
    public func close() {}
}

/// A force-feedback wheel driver speaking one protocol family.
///
/// Thread-safety contract: `setTorque` is called only from the real-time
/// render thread; every other method is called from the engine's control
/// queue. `decodeInput` is called from the HID input thread. Implementations
/// must be internally synchronised for state shared across those threads.
public protocol WheelDriver: AnyObject, Sendable {
    var model: WheelModel { get }
    var capabilities: WheelCapabilities { get }
    var transport: HIDTransport { get }

    /// Brings the device into a known FFB-ready state (native mode, autocenter off, actuators on).
    func initialize() throws

    /// Sets lock-to-lock rotation in degrees. Throws `.unsupported` if the device cannot.
    func setRotationRange(_ degrees: Double) throws

    /// Built-in centring spring 0...1 (0 = off). Used when no game is running.
    func setAutocenter(_ strength: Double) throws

    /// Commands the steering torque. `normalized` is -1...1 of rated torque, +1 = clockwise.
    func setTorque(_ normalized: Double) throws

    /// Rev lights: `fraction` 0...1 of the LED bar; `flash` when at the limiter.
    func setLEDs(fraction: Double, flash: Bool) throws

    /// Decodes an input report into a normalised sample, or nil if the report is not the main input report.
    func decodeInput(reportID: UInt32, bytes: UnsafeRawBufferPointer) -> WheelInputSample?

    /// Updates the pedal axis mapping, polarity, and calibration profile used when decoding input reports.
    func setPedalSettings(_ settings: PedalSettings)

    /// Zeroes force and restores a safe idle state (autocenter on, LEDs off).
    func shutdown()

    /// Preferred force update rate in Hz for this transport.
    var preferredUpdateRateHz: Double { get }
}

extension WheelDriver {
    public var preferredUpdateRateHz: Double { capabilities.maxUpdateRateHz }
    public func setPedalSettings(_ settings: PedalSettings) {}
}

/// Records every report written; returns scripted responses for `getReport`. Used by tests and
/// `mactorqctl --dry-run`.
public final class MockHIDTransport: HIDTransport, @unchecked Sendable {
    public struct Write: Sendable, Equatable {
        public var kind: HIDReportKind
        public var reportID: UInt8
        public var bytes: [UInt8]
    }

    public let info: HIDDeviceInfo
    public let elements: [HIDElementInfo]
    private let lock = Locked<[Write]>([])
    private let responses = Locked<[UInt8: [[UInt8]]]>([:])
    private let handlerBox = Locked<(@Sendable (UInt32, UnsafeRawBufferPointer, UInt64) -> Void)?>(nil)
    /// Optional hook invoked synchronously on each write (lets tests emulate device replies).
    public var onWrite: (@Sendable (Write, MockHIDTransport) -> Void)?

    public init(info: HIDDeviceInfo, elements: [HIDElementInfo] = []) {
        self.info = info
        self.elements = elements
    }

    public var writes: [Write] { lock.value }
    public func clearWrites() { lock.set([]) }

    private let closeCountLock = Locked(0)
    /// Number of times `close()` was called — lets tests assert that the engine releases a
    /// previous transport before binding a new one.
    public var closeCount: Int { closeCountLock.value }

    public func close() {
        closeCountLock.withLock { $0 += 1 }
        handlerBox.set(nil)
    }

    /// Queues a response returned by the next `getReport` for `reportID`.
    public func enqueueResponse(reportID: UInt8, _ bytes: [UInt8]) {
        responses.withLock { $0[reportID, default: []].append(bytes) }
    }

    public func setReport(_ kind: HIDReportKind, reportID: UInt8, bytes: [UInt8]) throws {
        let w = Write(kind: kind, reportID: reportID, bytes: bytes)
        lock.withLock { $0.append(w) }
        onWrite?(w, self)
    }

    public func getReport(_ kind: HIDReportKind, reportID: UInt8, length: Int) throws -> [UInt8] {
        let r: [UInt8]? = responses.withLock { map in
            guard var q = map[reportID], !q.isEmpty else { return nil }
            let first = q.removeFirst()
            map[reportID] = q
            return first
        }
        guard let r else { throw HIDTransportError.timeout }
        return r
    }

    public func setInputReportHandler(_ handler: (@Sendable (UInt32, UnsafeRawBufferPointer, UInt64) -> Void)?) {
        handlerBox.set(handler)
    }

    /// Simulates an input report arriving from the device.
    public func inject(reportID: UInt32, _ bytes: [UInt8], timestampNs: UInt64 = MonotonicClock.nanoseconds()) {
        guard let h = handlerBox.value else { return }
        bytes.withUnsafeBytes { h(reportID, $0, timestampNs) }
    }
}
