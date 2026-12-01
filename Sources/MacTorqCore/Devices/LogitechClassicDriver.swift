import Foundation

/// Driver for Logitech's classic 7-byte USB HID slot protocol (G29, G27, G25, DFGT, DFP).
///
/// Reference: Linux kernel `drivers/hid/hid-lg4ff.c`.
/// Every command is a 7-byte output report:
/// - `0x11 0x00 <level> 0x00 0x00 0x00 0x00`: Slot 1 constant force (`0x80` = neutral, `0x01` = -1.0, `0xFF` = +1.0)
/// - `0xF3 0x00 ...`: Stop all forces
/// - `0xF5 0x00 ...`: Deactivate autocenter spring
/// - `0x14 0x00 ...` + `0xFE 0x0D <s1> <s2> <clip> 0x00 0x00`: Custom autocenter spring
/// - `0xF8 0x81 <lo> <hi> 0x00 0x00 0x00`: Set hardware lock-to-lock range (40...900°)
/// - `0xF8 0x12 <mask> 0x00 0x00 0x00 0x00`: Set 5-LED RPM bar (`0x00...0x1F`)
public final class LogitechClassicDriver: WheelDriver, @unchecked Sendable {
    public let model: WheelModel
    public let capabilities: WheelCapabilities
    public let transport: HIDTransport

    private let descriptorLayout: HIDPIDDescriptorLayout
    private let stateLock = Locked(DriverState())

    private struct DriverState: Sendable {
        var lastLEDMask: UInt8 = 0xFF
        var flashPhase: Bool = false
        var lastFlashToggleNs: UInt64 = 0
        var pedalSettings: PedalSettings = .logitechG29G920
        /// Last constant-force level written, nil after a stop so the next level always goes out.
        var lastTorqueLevel: UInt8?
        var lastTorqueSendNs: UInt64 = 0
    }

    public init(model: WheelModel, transport: HIDTransport) {
        self.model = model
        self.transport = transport
        self.descriptorLayout = HIDReportDescriptorParser.analyze(elements: transport.elements)
        self.capabilities = WheelCapabilities(
            hasForceFeedback: true,
            forceAxes: 1,
            canSetRange: model.supportsHardwareRange,
            maxRotationDegrees: model.maxRotationDegrees,
            minRotationDegrees: model.minRotationDegrees,
            axisResolutionBits: model.reportedAxisBits,
            hasLEDs: model.hasRevLEDs,
            hardwareEffects: [.constantForce],
            maxUpdateRateHz: 500,
            maxOutputReportSize: 7
        )
    }

    public func initialize() throws {
        // If the wheel enumerated in compatibility mode (0xC294), send the native mode switch sequence.
        if transport.info.productID == WheelCatalog.logitechCompatibilityPID {
            try switchCompatibilityDeviceToNativeMode()
        }
        try stopAllForces()
        try setAutocenter(0)
        try setTorque(0)
        if model.hasRevLEDs {
            try setLEDs(fraction: 0, flash: false)
        }
    }

    public func switchCompatibilityDeviceToNativeMode() throws {
        // Revert mode upon USB reset
        try send7([0xF8, 0x0A, 0x00, 0x00, 0x00, 0x00, 0x00])
        switch model.id {
        case "logitech.g29":
            try send7([0xF8, 0x09, 0x05, 0x01, 0x01, 0x00, 0x00])
        case "logitech.g27":
            try send7([0xF8, 0x09, 0x04, 0x01, 0x00, 0x00, 0x00])
        case "logitech.g25":
            try send7([0xF8, 0x10, 0x00, 0x00, 0x00, 0x00, 0x00])
        case "logitech.dfgt":
            try send7([0xF8, 0x09, 0x03, 0x01, 0x00, 0x00, 0x00])
        case "logitech.dfp":
            try send7([0xF8, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00])
        default:
            try send7([0xF8, 0x09, 0x05, 0x01, 0x01, 0x00, 0x00])
        }
    }

    public func stopAllForces() throws {
        stateLock.withLock { $0.lastTorqueLevel = nil }
        try send7([0xF3, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
    }

    public func setRotationRange(_ degrees: Double) throws {
        guard model.supportsHardwareRange else {
            throw HIDTransportError.unsupported("\(model.displayName) does not support hardware range switching")
        }
        let clamped = UInt16(clamp(degrees.rounded(), model.minRotationDegrees, model.maxRotationDegrees))
        let lo = UInt8(clamped & 0xFF)
        let hi = UInt8((clamped >> 8) & 0xFF)
        try send7([0xF8, 0x81, lo, hi, 0x00, 0x00, 0x00])
    }

    public func setAutocenter(_ strength: Double) throws {
        let s = clamp(strength, 0, 1)
        if s <= 0.001 {
            try send7([0xF5, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        } else {
            let slope = UInt8(clamping: Int((s * 7).rounded()))
            let clip = UInt8(clamping: Int((s * 255).rounded()))
            try send7([0x14, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
            try send7([0xFE, 0x0D, slope, slope, clip, 0x00, 0x00])
        }
    }

    /// Each write blocks ~2 ms on USB (one G29 interval) and costs CPU in the HID driver, so an
    /// unchanged level is skipped; it is still re-sent every 100 ms in case a write was lost.
    public func setTorque(_ normalized: Double) throws {
        let level = Self.encodeTorqueLevel(normalized)
        let now = MonotonicClock.nanoseconds()
        let skip = stateLock.withLock { st -> Bool in
            if st.lastTorqueLevel == level && now &- st.lastTorqueSendNs < 100_000_000 { return true }
            st.lastTorqueLevel = level
            st.lastTorqueSendNs = now
            return false
        }
        if skip { return }
        do {
            try send7([0x11, 0x00, level, 0x00, 0x00, 0x00, 0x00])
        } catch {
            stateLock.withLock { $0.lastTorqueLevel = nil }
            throw error
        }
    }

    /// Encodes a normalised torque `-1...1` into the Logitech 8-bit level (`0x01...0xFF`, `0x80` = 0).
    @inline(__always)
    public static func encodeTorqueLevel(_ normalized: Double) -> UInt8 {
        guard normalized.isFinite else { return 0x80 }
        let clamped = clamp(normalized, -1, 1)
        let raw = Int((128.0 + clamped * 127.0).rounded())
        return UInt8(clamp(raw, 1, 255))
    }

    public func setLEDs(fraction: Double, flash: Bool) throws {
        guard model.hasRevLEDs else { return }
        let nowNs = MonotonicClock.nanoseconds()
        let mask: UInt8 = stateLock.withLock { st in
            if flash {
                if nowNs &- st.lastFlashToggleNs >= 80_000_000 { // 12.5 Hz flash
                    st.flashPhase.toggle()
                    st.lastFlashToggleNs = nowNs
                }
                return st.flashPhase ? 0x1F : 0x00
            } else {
                let count = Int((clamp(fraction, 0, 1) * 5.0).rounded())
                guard count > 0 else { return 0x00 }
                return UInt8((1 << min(5, count)) - 1)
            }
        }

        let shouldSend = stateLock.withLock { st -> Bool in
            if st.lastLEDMask == mask { return false }
            st.lastLEDMask = mask
            return true
        }
        if shouldSend {
            try send7([0xF8, 0x12, mask, 0x00, 0x00, 0x00, 0x00])
        }
    }

    public func setPedalSettings(_ settings: PedalSettings) {
        stateLock.withLock { $0.pedalSettings = settings }
    }

    public func decodeInput(reportID: UInt32, bytes: UnsafeRawBufferPointer) -> WheelInputSample? {
        guard bytes.count >= 7 else { return nil }

        // Strip report ID byte if present and non-zero
        let payload: UnsafeRawBufferPointer
        if reportID != 0 && bytes.first == UInt8(clamping: reportID) && bytes.count >= 8 {
            payload = UnsafeRawBufferPointer(rebasing: bytes.dropFirst())
        } else {
            payload = bytes
        }

        let currentPedalSettings = stateLock.withLock { $0.pedalSettings }

        // If descriptor elements with bit offsets are available, use them.
        if let steerElem = descriptorLayout.steeringElement,
           (steerElem.reportID == 0 || reportID == 0 || steerElem.reportID == reportID),
           let rawSteer = HIDReportDescriptorParser.extractValue(for: steerElem, payload: payload) {
            let steer = HIDReportDescriptorParser.normalize(rawSteer, element: steerElem, signed: true)
            let hasDescriptorPedals = descriptorLayout.throttleElement != nil
                || descriptorLayout.brakeElement != nil
                || descriptorLayout.clutchElement != nil
                || !descriptorLayout.pedalAxisElements.isEmpty

            let pedals: (throttle: Double, brake: Double, clutch: Double)
            if hasDescriptorPedals {
                pedals = HIDReportDescriptorParser.extractPedals(
                    layout: descriptorLayout,
                    payload: payload,
                    settings: currentPedalSettings,
                    isLogitechDevice: true
                )
            } else {
                pedals = Self.decodeRawLogitechPedals(payload: payload, settings: currentPedalSettings)
            }

            var buttons: UInt64 = 0
            for (idx, bElem) in descriptorLayout.buttonElements.prefix(64).enumerated() {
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

        // Raw Logitech native HID report fallback:
        // - Extended G29 PS4/PC native report (10..12 bytes):
        //   Bytes 0..3: D-pad (low nibble) + 24/25 buttons
        //   Bytes 4..5: 16-bit unsigned steering (0..65535, 32768 = centre)
        //   Byte 6: Throttle / Axis.Y (255 = unpressed 0%, 0 = full 100%)
        //   Byte 7: Brake / Axis.Rz (255 = unpressed 0%, 0 = full 100%)
        //   Byte 8: Clutch / Axis.X or Axis.Slider (255 = unpressed 0%, 0 = full 100%)
        // - Classic 7/8-byte G27/G25/G29 report:
        //   Bytes 0..2: D-pad + 20 buttons
        //   Bytes 3..4: 16-bit unsigned steering (0..65535, 32768 = centre)
        //   Byte 5: Throttle / Axis.Y (255 = unpressed 0%, 0 = full 100%)
        //   Byte 6: Brake / Axis.Rz (255 = unpressed 0%, 0 = full 100%)
        //   Byte 7 (optional): Clutch / Axis.X or Axis.Slider (255 = unpressed 0%, 0 = full 100%)
        guard payload.count >= 7 else { return nil }
        let buttons: UInt64
        let rawSteer: UInt16
        if payload.count >= 10 {
            buttons = UInt64(payload[0] >> 4)
                | (UInt64(payload[1]) << 4)
                | (UInt64(payload[2]) << 12)
                | (UInt64(payload[3]) << 20)
            rawSteer = UInt16(payload[4]) | (UInt16(payload[5]) << 8)
        } else {
            buttons = UInt64(payload[0] >> 4) | (UInt64(payload[1]) << 4) | (UInt64(payload[2]) << 12)
            rawSteer = UInt16(payload[3]) | (UInt16(payload[4]) << 8)
        }
        let steering = clamp((Double(rawSteer) - 32767.5) / 32767.5, -1, 1)
        let pedals = Self.decodeRawLogitechPedals(payload: payload, settings: currentPedalSettings)
        return WheelInputSample(
            steering: steering,
            throttle: pedals.throttle,
            brake: pedals.brake,
            clutch: pedals.clutch,
            buttons: buttons
        )
    }

    private static func decodeRawLogitechPedals(
        payload: UnsafeRawBufferPointer,
        settings: PedalSettings
    ) -> (throttle: Double, brake: Double, clutch: Double) {
        if payload.count >= 10 {
            let axisY = payload[6]
            let axisRz = payload[7]
            let axisClutch: UInt8? = payload.count >= 9 ? payload[8] : nil
            return HIDReportDescriptorParser.resolveRawPedalBytes(
                axisY: axisY,
                axisRz: axisRz,
                axisClutch: axisClutch,
                settings: settings,
                isLogitechDevice: true
            )
        } else {
            let axisY = payload[5]
            let axisRz = payload[6]
            let axisClutch: UInt8? = payload.count >= 8 ? payload[7] : nil
            return HIDReportDescriptorParser.resolveRawPedalBytes(
                axisY: axisY,
                axisRz: axisRz,
                axisClutch: axisClutch,
                settings: settings,
                isLogitechDevice: true
            )
        }
    }

    public func shutdown() {
        try? setTorque(0)
        try? stopAllForces()
        if model.hasRevLEDs {
            try? setLEDs(fraction: 0, flash: false)
        }
        try? setAutocenter(0.25)
    }

    private func send7(_ bytes: [UInt8]) throws {
        precondition(bytes.count == 7)
        try transport.setReport(.output, reportID: 0, bytes: bytes)
    }
}
