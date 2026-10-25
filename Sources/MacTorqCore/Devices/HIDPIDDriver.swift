import Foundation

/// USB HID Physical Interface Device (PID, Usage Page `0x0F`) driver for Direct Drive
/// wheel bases (Moza, Simucube, Cammus, Asetek, VRS, OpenFFBoard, and generic PID bases).
///
/// The host mixes all DirectInput and telemetry forces at 500–1000 Hz into a single
/// high-rate Constant Force effect block (Block 1) on the device.
public final class HIDPIDDriver: WheelDriver, @unchecked Sendable {
    public let model: WheelModel
    public let capabilities: WheelCapabilities
    public let transport: HIDTransport
    public let layout: HIDPIDDescriptorLayout

    private let effectBlockIndex: UInt8 = 1

    public init(model: WheelModel, transport: HIDTransport) {
        self.model = model
        self.transport = transport
        let analyzed = HIDReportDescriptorParser.analyze(elements: transport.elements)
        self.layout = analyzed
        self.capabilities = WheelCapabilities(
            hasForceFeedback: true,
            forceAxes: 1,
            canSetRange: model.supportsHardwareRange,
            maxRotationDegrees: model.maxRotationDegrees,
            minRotationDegrees: model.minRotationDegrees,
            axisResolutionBits: model.reportedAxisBits,
            hasLEDs: model.hasRevLEDs,
            hardwareEffects: [.constantForce],
            maxUpdateRateHz: 1000,
            maxOutputReportSize: max(16, transport.info.maxOutputReportSize)
        )
    }

    public func initialize() throws {
        // 1. Device Reset (0x04) & Enable Actuators (0x01)
        try sendDeviceControl(0x04)
        try sendDeviceControl(0x01)

        // 2. Device Gain = 10000 (0x2710)
        try? transport.setReport(.output, reportID: layout.deviceGainReportID, bytes: [0x10, 0x27])

        // 3. Request new Constant Force effect block via feature report (ignored by bases with static blocks)
        try? transport.setReport(.feature, reportID: layout.createNewEffectReportID, bytes: [0x01, 0x00, 0x00])
        _ = try? transport.getReport(.feature, reportID: layout.blockLoadReportID, length: 5)

        // 4. Configure Effect Block 1 (Set Effect Report)
        try sendSetEffectReport()

        // 5. Zero initial constant force and start effect block 1
        try setTorque(0)
        try sendEffectOperation(op: 0x01, loopCount: 0xFF) // 0x01 = OpEffectStart
    }

    public func setRotationRange(_ degrees: Double) throws {
        guard model.supportsHardwareRange else {
            throw HIDTransportError.unsupported("\(model.displayName) sets rotation range in vendor software or via software soft-lock")
        }
    }

    public func setAutocenter(_ strength: Double) throws {
        // Direct-drive PID bases rely on host-rendered centring spring in ConditioningSettings.
        if strength <= 0 {
            try setTorque(0)
        }
    }

    public func setTorque(_ normalized: Double) throws {
        let mag = Self.encodeMagnitude(
            normalized,
            logicalMin: layout.constantForceLogicalMin,
            logicalMax: layout.constantForceLogicalMax
        )
        let lo = UInt8(truncatingIfNeeded: mag)
        let hi = UInt8(truncatingIfNeeded: mag >> 8)
        try transport.setReport(
            .output,
            reportID: layout.setConstantForceReportID,
            bytes: [effectBlockIndex, lo, hi]
        )
    }

    /// Maps normalised torque `-1...1` into the descriptor's signed 16-bit magnitude range (default `-10000...10000`).
    @inline(__always)
    public static func encodeMagnitude(_ normalized: Double, logicalMin: Int = -10_000, logicalMax: Int = 10_000) -> Int16 {
        guard normalized.isFinite else { return 0 }
        let clamped = clamp(normalized, -1, 1)
        let scale = Double(max(abs(logicalMin), abs(logicalMax), 10_000))
        let scaled = Int((clamped * scale).rounded())
        return Int16(clamping: clamp(scaled, logicalMin, logicalMax))
    }

    public func setLEDs(fraction: Double, flash: Bool) throws {
        // Standard USB HID PID does not define rev LEDs.
    }

    public func decodeInput(reportID: UInt32, bytes: UnsafeRawBufferPointer) -> WheelInputSample? {
        guard !bytes.isEmpty else { return nil }
        let payload: UnsafeRawBufferPointer
        if reportID != 0 && bytes.first == UInt8(clamping: reportID) && bytes.count > 1 {
            payload = UnsafeRawBufferPointer(rebasing: bytes.dropFirst())
        } else {
            payload = bytes
        }

        if let steerElem = layout.steeringElement,
           let rawSteer = HIDReportDescriptorParser.extractValue(for: steerElem, payload: payload) {
            let steering = HIDReportDescriptorParser.normalize(rawSteer, element: steerElem, signed: true)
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
            var buttons: UInt64 = 0
            for (idx, bElem) in layout.buttonElements.prefix(64).enumerated() {
                if let v = HIDReportDescriptorParser.extractValue(for: bElem, payload: payload), v != 0 {
                    buttons |= (1 << UInt64(idx))
                }
            }
            return WheelInputSample(steering: steering, throttle: throttle, brake: brake, clutch: clutch, buttons: buttons)
        }

        // Fallback for 16-bit signed steering in bytes 0..1 + optional 16-bit unsigned pedals
        guard payload.count >= 2 else { return nil }
        let rawSteer = Int16(bitPattern: UInt16(payload[0]) | (UInt16(payload[1]) << 8))
        let steering = clamp(Double(rawSteer) / 32767.0, -1, 1)
        var throttle = 0.0
        var brake = 0.0
        var clutch = 0.0
        if payload.count >= 4 {
            let rawT = UInt16(payload[2]) | (UInt16(payload[3]) << 8)
            throttle = clamp(Double(rawT) / 65535.0, 0, 1)
        }
        if payload.count >= 6 {
            let rawB = UInt16(payload[4]) | (UInt16(payload[5]) << 8)
            brake = clamp(Double(rawB) / 65535.0, 0, 1)
        }
        if payload.count >= 8 {
            let rawC = UInt16(payload[6]) | (UInt16(payload[7]) << 8)
            clutch = clamp(Double(rawC) / 65535.0, 0, 1)
        }
        return WheelInputSample(steering: steering, throttle: throttle, brake: brake, clutch: clutch, buttons: 0)
    }

    public func shutdown() {
        try? setTorque(0)
        try? sendEffectOperation(op: 0x03, loopCount: 0) // 0x03 = OpEffectStop
        try? sendDeviceControl(0x03) // Stop All Effects
        try? sendDeviceControl(0x02) // Disable Actuators
    }

    private func sendDeviceControl(_ command: UInt8) throws {
        try transport.setReport(.output, reportID: layout.deviceControlReportID, bytes: [command])
    }

    private func sendEffectOperation(op: UInt8, loopCount: UInt8) throws {
        try transport.setReport(
            .output,
            reportID: layout.effectOperationReportID,
            bytes: [effectBlockIndex, op, loopCount]
        )
    }

    private func sendSetEffectReport() throws {
        var w = ByteWriter(capacity: 14)
        w.u8(effectBlockIndex)
        w.u8(0x01)        // Effect Type: Constant Force
        w.u16(0xFFFF)     // Duration: Infinite
        w.u16(0x0000)     // Trigger Repeat Interval
        w.u16(0x0000)     // Sample Period
        w.u16(10_000)     // Gain: 10000
        w.u8(0xFF)        // Trigger Button: None
        w.u8(0x04)        // Axes/Direction Enable: Direction Enable
        w.u8(0x40)        // Direction X (90° = positive X axis)
        w.u8(0x00)        // Direction Y
        try transport.setReport(.output, reportID: layout.setEffectReportID, bytes: w.bytes)
    }
}
