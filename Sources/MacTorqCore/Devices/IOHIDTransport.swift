import CoreFoundation
import Foundation
import IOKit
import IOKit.hid

/// Real hardware `HIDTransport` backed by `IOHIDDevice` (macOS `IOKit.hid`).
public final class IOHIDTransport: HIDTransport, @unchecked Sendable {
    public let device: IOHIDDevice
    public let info: HIDDeviceInfo
    public let elements: [HIDElementInfo]

    private let isOpen = Locked(false)
    private let handlerBox = Locked<(@Sendable (UInt32, UnsafeRawBufferPointer, UInt64) -> Void)?>(nil)
    private let inputBuffer: UnsafeMutablePointer<UInt8>
    private let inputBufferSize: Int

    public init(device: IOHIDDevice) {
        self.device = device
        let devInfo = Self.extractDeviceInfo(device)
        self.info = devInfo
        self.elements = Self.extractElements(device)
        self.inputBufferSize = max(64, devInfo.maxInputReportSize)
        self.inputBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: inputBufferSize)
        self.inputBuffer.initialize(repeating: 0, count: inputBufferSize)
    }

    deinit {
        close()
        inputBuffer.deallocate()
    }

    public func open() throws {
        guard !isOpen.value else { return }
        let kr = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
        guard kr == kIOReturnSuccess else {
            throw HIDTransportError.ioReturn(kr, "IOHIDDeviceOpen")
        }
        isOpen.set(true)

        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputReportWithTimeStampCallback(
            device,
            inputBuffer,
            inputBufferSize,
            Self.inputReportCallback,
            context
        )
        IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
    }

    public func close() {
        let wasOpen = isOpen.withLock { open -> Bool in
            let prev = open
            open = false
            return prev
        }
        guard wasOpen else { return }
        IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        _ = IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    public func setReport(_ kind: HIDReportKind, reportID: UInt8, bytes: [UInt8]) throws {
        if !isOpen.value {
            try open()
        }
        let reportType = Self.ioReportType(kind)
        // If reportID is non-zero and bytes does not start with reportID, IOHIDDeviceSetReport expects
        // the buffer to start with the reportID byte on macOS when the descriptor uses report IDs.
        var payload = bytes
        if reportID != 0 && payload.first != reportID {
            payload.insert(reportID, at: 0)
        }
        let kr = payload.withUnsafeBufferPointer { buf -> IOReturn in
            guard let base = buf.baseAddress else { return kIOReturnBadArgument }
            return IOHIDDeviceSetReport(device, reportType, CFIndex(reportID), base, buf.count)
        }
        guard kr == kIOReturnSuccess else {
            throw HIDTransportError.ioReturn(kr, "IOHIDDeviceSetReport")
        }
    }

    public func getReport(_ kind: HIDReportKind, reportID: UInt8, length: Int) throws -> [UInt8] {
        if !isOpen.value {
            try open()
        }
        let reportType = Self.ioReportType(kind)
        var buffer = [UInt8](repeating: 0, count: max(1, length))
        var count: CFIndex = buffer.count
        let kr = buffer.withUnsafeMutableBufferPointer { buf -> IOReturn in
            guard let base = buf.baseAddress else { return kIOReturnBadArgument }
            return IOHIDDeviceGetReport(device, reportType, CFIndex(reportID), base, &count)
        }
        guard kr == kIOReturnSuccess else {
            throw HIDTransportError.ioReturn(kr, "IOHIDDeviceGetReport")
        }
        return Array(buffer.prefix(max(0, count)))
    }

    public func setInputReportHandler(_ handler: (@Sendable (UInt32, UnsafeRawBufferPointer, UInt64) -> Void)?) {
        handlerBox.set(handler)
    }

    private static let inputReportCallback: IOHIDReportWithTimeStampCallback = {
        context, _, _, _, reportID, report, reportLength, timestamp in
        guard let context else { return }
        let transport = Unmanaged<IOHIDTransport>.fromOpaque(context).takeUnretainedValue()
        guard let handler = transport.handlerBox.value, reportLength > 0 else { return }
        let buf = UnsafeRawBufferPointer(start: report, count: reportLength)
        let ns = MonotonicClock.machToNanoseconds(timestamp)
        handler(reportID, buf, ns)
    }

    private static func ioReportType(_ kind: HIDReportKind) -> IOHIDReportType {
        switch kind {
        case .input: kIOHIDReportTypeInput
        case .output: kIOHIDReportTypeOutput
        case .feature: kIOHIDReportTypeFeature
        }
    }

    public static func extractDeviceInfo(_ device: IOHIDDevice) -> HIDDeviceInfo {
        func intProp(_ key: String) -> Int {
            (IOHIDDeviceGetProperty(device, key as CFString) as? NSNumber)?.intValue ?? 0
        }
        func strProp(_ key: String) -> String {
            (IOHIDDeviceGetProperty(device, key as CFString) as? String) ?? ""
        }

        var regID: UInt64 = 0
        let service = IOHIDDeviceGetService(device)
        if service != MACH_PORT_NULL {
            IORegistryEntryGetRegistryEntryID(service, &regID)
        }
        if regID == 0 {
            regID = UInt64(intProp(kIOHIDLocationIDKey)) ^ UInt64(intProp(kIOHIDProductIDKey) << 16)
        }

        return HIDDeviceInfo(
            registryID: regID,
            vendorID: UInt16(clamping: intProp(kIOHIDVendorIDKey)),
            productID: UInt16(clamping: intProp(kIOHIDProductIDKey)),
            product: strProp(kIOHIDProductKey),
            manufacturer: strProp(kIOHIDManufacturerKey),
            serialNumber: strProp(kIOHIDSerialNumberKey),
            locationID: UInt32(truncatingIfNeeded: intProp(kIOHIDLocationIDKey)),
            primaryUsagePage: UInt32(clamping: intProp(kIOHIDPrimaryUsagePageKey)),
            primaryUsage: UInt32(clamping: intProp(kIOHIDPrimaryUsageKey)),
            maxInputReportSize: intProp(kIOHIDMaxInputReportSizeKey),
            maxOutputReportSize: intProp(kIOHIDMaxOutputReportSizeKey),
            maxFeatureReportSize: intProp(kIOHIDMaxFeatureReportSizeKey),
            transport: strProp(kIOHIDTransportKey).isEmpty ? "USB" : strProp(kIOHIDTransportKey),
            versionNumber: UInt32(clamping: intProp(kIOHIDVersionNumberKey))
        )
    }

    public static func extractElements(_ device: IOHIDDevice) -> [HIDElementInfo] {
        if let data = IOHIDDeviceGetProperty(device, kIOHIDReportDescriptorKey as CFString) as? Data, !data.isEmpty {
            let parsed = HIDReportDescriptorParser.parse(bytes: [UInt8](data))
            if !parsed.isEmpty {
                return parsed
            }
        }
        guard let cfArray = IOHIDDeviceCopyMatchingElements(device, nil, IOOptionBits(kIOHIDOptionsTypeNone)) as? [IOHIDElement] else {
            return []
        }
        var rawElements: [HIDElementInfo] = []
        rawElements.reserveCapacity(cfArray.count)
        for elem in cfArray {
            let kind: HIDElementInfo.Kind
            switch IOHIDElementGetType(elem) {
            case kIOHIDElementTypeInput_Misc, kIOHIDElementTypeInput_Button, kIOHIDElementTypeInput_Axis, kIOHIDElementTypeInput_ScanCodes:
                kind = .input
            case kIOHIDElementTypeOutput:
                kind = .output
            case kIOHIDElementTypeFeature:
                kind = .feature
            case kIOHIDElementTypeCollection:
                kind = .collection
            default:
                continue
            }
            let parent = IOHIDElementGetParent(elem)
            let parentCookie = parent.map { UInt32(IOHIDElementGetCookie($0)) } ?? 0
            let reportSize = IOHIDElementGetReportSize(elem)
            let logicalMin = IOHIDElementGetLogicalMin(elem)
            var logicalMax = IOHIDElementGetLogicalMax(elem)
            if logicalMin >= 0 && logicalMax < logicalMin && reportSize > 0 && reportSize <= 31 {
                logicalMax = (1 << Int(reportSize)) - 1
            }
            rawElements.append(
                HIDElementInfo(
                    cookie: UInt32(IOHIDElementGetCookie(elem)),
                    kind: kind,
                    usagePage: IOHIDElementGetUsagePage(elem),
                    usage: IOHIDElementGetUsage(elem),
                    reportID: IOHIDElementGetReportID(elem),
                    reportSize: reportSize,
                    reportCount: IOHIDElementGetReportCount(elem),
                    logicalMin: logicalMin,
                    logicalMax: logicalMax,
                    physicalMin: IOHIDElementGetPhysicalMin(elem),
                    physicalMax: IOHIDElementGetPhysicalMax(elem),
                    unitExponent: Int(Int32(bitPattern: IOHIDElementGetUnitExponent(elem))),
                    parentCookie: parentCookie,
                    bitOffset: nil
                )
            )
        }
        // Sort by cookie (descriptor order) and compute sequential bit offsets for leaf items
        rawElements.sort { $0.cookie < $1.cookie }
        struct OffsetKey: Hashable {
            var kind: HIDElementInfo.Kind
            var reportID: UInt32
        }
        var bitOffsets: [OffsetKey: Int] = [:]
        for idx in rawElements.indices {
            let elem = rawElements[idx]
            guard elem.kind != .collection, elem.reportCount == 1, elem.reportSize > 0 else { continue }
            let key = OffsetKey(kind: elem.kind, reportID: elem.reportID)
            let cur = bitOffsets[key, default: 0]
            rawElements[idx].bitOffset = cur
            bitOffsets[key] = cur + Int(elem.reportSize)
        }
        return rawElements
    }
}
