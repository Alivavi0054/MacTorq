import Foundation

/// Software-simulated force-feedback wheel with a 1-DOF rotational physics model
/// (virtual rim inertia, viscous damping, centring spring, and user-applied hand torque).
///
/// Used by `mactorqctl run --simulate`, the SwiftUI demo mode when no hardware is
/// attached, and end-to-end engine self-tests.
public final class SimulatedWheelDriver: WheelDriver, @unchecked Sendable {
    public struct PhysicsState: Sendable, Equatable {
        public var steering: Double = 0       // -1...1
        public var velocity: Double = 0       // normalised units / s
        public var throttle: Double = 0       // 0...1
        public var brake: Double = 0          // 0...1
        public var clutch: Double = 0         // 0...1
        public var buttons: UInt64 = 0
        public var lastTorque: Double = 0     // -1...1
        public var rotationDegrees: Double = 360
        public var autocenter: Double = 0
        public var ledFraction: Double = 0
        public var ledFlash: Bool = false
        public var initialized: Bool = false
        public var lastStepNs: UInt64 = 0
        /// Optional virtual driver hand target (-1...1); when non-nil, virtual hands gently steer toward this target.
        public var handTarget: Double?
        public init() {}
    }

    public let model: WheelModel
    public let capabilities: WheelCapabilities
    public let transport: HIDTransport
    public let mockTransport: MockHIDTransport?

    private let state = Locked(PhysicsState())

    public init(
        model: WheelModel = WheelCatalog.simulated,
        transport: HIDTransport? = nil
    ) {
        self.model = model
        if let transport {
            self.transport = transport
            self.mockTransport = transport as? MockHIDTransport
        } else {
            let info = HIDDeviceInfo(
                registryID: 0xDEAD_BEEF,
                vendorID: model.vendorID,
                productID: model.productIDs.first ?? 0,
                product: model.name,
                manufacturer: model.manufacturer,
                serialNumber: "SIM-0001",
                transport: "Virtual"
            )
            let mock = MockHIDTransport(info: info)
            self.transport = mock
            self.mockTransport = mock
        }
        self.capabilities = WheelCapabilities(
            hasForceFeedback: true,
            forceAxes: 1,
            canSetRange: true,
            maxRotationDegrees: model.maxRotationDegrees,
            minRotationDegrees: model.minRotationDegrees,
            axisResolutionBits: 16,
            hasLEDs: true,
            hardwareEffects: [.constantForce],
            maxUpdateRateHz: 500,
            maxOutputReportSize: 8
        )
    }

    public var currentState: PhysicsState { state.value }

    /// Sets virtual driver hand target and pedal inputs.
    public func setUserControls(
        handTarget: Double? = nil,
        throttle: Double? = nil,
        brake: Double? = nil,
        clutch: Double? = nil,
        buttons: UInt64? = nil
    ) {
        state.withLock { s in
            s.handTarget = handTarget
            if let throttle { s.throttle = clamp(throttle, 0, 1) }
            if let brake { s.brake = clamp(brake, 0, 1) }
            if let clutch { s.clutch = clamp(clutch, 0, 1) }
            if let buttons { s.buttons = buttons }
        }
    }

    /// Directly sets the simulated wheel position (-1...1) and emits an input report.
    public func setPosition(_ steering: Double, velocity: Double = 0) {
        let nowNs = MonotonicClock.nanoseconds()
        let report = state.withLock { s -> [UInt8] in
            s.steering = clamp(steering, -1, 1)
            s.velocity = velocity
            s.lastStepNs = nowNs
            return Self.encodeInputReport(s)
        }
        mockTransport?.inject(reportID: 0, report, timestampNs: nowNs)
    }

    public func initialize() throws {
        state.withLock { s in
            s.initialized = true
            s.lastTorque = 0
            s.lastStepNs = MonotonicClock.nanoseconds()
        }
        let report = state.withLock { Self.encodeInputReport($0) }
        mockTransport?.inject(reportID: 0, report)
    }

    public func setRotationRange(_ degrees: Double) throws {
        state.withLock { s in
            s.rotationDegrees = clamp(degrees, model.minRotationDegrees, model.maxRotationDegrees)
        }
    }

    public func setAutocenter(_ strength: Double) throws {
        state.withLock { s in
            s.autocenter = clamp(strength, 0, 1)
        }
    }

    public func setTorque(_ normalized: Double) throws {
        let nowNs = MonotonicClock.nanoseconds()
        let clamped = normalized.isFinite ? clamp(normalized, -1, 1) : 0
        let report = state.withLock { s -> [UInt8] in
            let dt: Double
            if s.lastStepNs == 0 || nowNs <= s.lastStepNs {
                dt = 1.0 / 500.0
            } else {
                dt = clamp(Double(nowNs &- s.lastStepNs) / 1_000_000_000, 0.0002, 0.02)
            }
            s.lastStepNs = nowNs
            s.lastTorque = clamped

            // 1-DOF rim dynamics: motor torque + virtual hand spring + hardware autocenter - viscous damping
            let handForce: Double
            if let target = s.handTarget {
                handForce = (target - s.steering) * 3.5 - s.velocity * 0.6
            } else {
                // Light virtual grip keeping the wheel from spinning uncontrollably to full lock
                handForce = -s.steering * 1.1 - s.velocity * 0.45
            }
            let autoForce = -s.steering * s.autocenter * 1.5
            let netForce = clamped * 1.8 + handForce + autoForce
            let accel = netForce * 4.0
            s.velocity = clamp((s.velocity + accel * dt) * exp(-2.5 * dt), -8, 8)
            s.steering = clamp(s.steering + s.velocity * dt, -1, 1)
            if abs(s.steering) >= 0.999 && s.steering * s.velocity > 0 {
                s.velocity = 0
            }
            return Self.encodeInputReport(s)
        }
        let mag = Int16(clamping: Int((clamped * 10_000).rounded()))
        try transport.setReport(
            .output,
            reportID: 0x01,
            bytes: [UInt8(truncatingIfNeeded: mag), UInt8(truncatingIfNeeded: mag >> 8)]
        )
        mockTransport?.inject(reportID: 0, report, timestampNs: nowNs)
    }

    public func setLEDs(fraction: Double, flash: Bool) throws {
        state.withLock { s in
            s.ledFraction = clamp(fraction, 0, 1)
            s.ledFlash = flash
        }
    }

    public func decodeInput(reportID: UInt32, bytes: UnsafeRawBufferPointer) -> WheelInputSample? {
        guard bytes.count >= 8 else { return nil }
        let rawSteer = Int16(bitPattern: UInt16(bytes[0]) | (UInt16(bytes[1]) << 8))
        let steering = clamp(Double(rawSteer) / 32767.0, -1, 1)
        let throttle = clamp(Double(bytes[2]) / 255.0, 0, 1)
        let brake = clamp(Double(bytes[3]) / 255.0, 0, 1)
        let clutch = clamp(Double(bytes[4]) / 255.0, 0, 1)
        let buttons = UInt64(bytes[5]) | (UInt64(bytes[6]) << 8) | (UInt64(bytes[7]) << 16)
        return WheelInputSample(steering: steering, throttle: throttle, brake: brake, clutch: clutch, buttons: buttons)
    }

    public func shutdown() {
        state.withLock { s in
            s.lastTorque = 0
            s.velocity = 0
            s.ledFraction = 0
            s.ledFlash = false
            s.initialized = false
        }
    }

    private static func encodeInputReport(_ s: PhysicsState) -> [UInt8] {
        let rawSteer = Int16(clamping: Int((clamp(s.steering, -1, 1) * 32767.0).rounded()))
        let uSteer = UInt16(bitPattern: rawSteer)
        let th = UInt8(clamping: Int((clamp(s.throttle, 0, 1) * 255.0).rounded()))
        let br = UInt8(clamping: Int((clamp(s.brake, 0, 1) * 255.0).rounded()))
        let cl = UInt8(clamping: Int((clamp(s.clutch, 0, 1) * 255.0).rounded()))
        return [
            UInt8(uSteer & 0xFF),
            UInt8((uSteer >> 8) & 0xFF),
            th,
            br,
            cl,
            UInt8(s.buttons & 0xFF),
            UInt8((s.buttons >> 8) & 0xFF),
            UInt8((s.buttons >> 16) & 0xFF),
        ]
    }
}
