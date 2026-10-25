import Foundation

/// Live physical state of the steering wheel, sampled from HID input reports.
///
/// Sign convention used throughout MacTorq: positive position / velocity /
/// torque = clockwise (turning right) as seen by the driver.
public struct WheelState: Sendable, Equatable {
    /// Normalised position, -1 (full lock left) ... +1 (full lock right) of the *hardware* range.
    public var position: Double = 0
    /// Steering angle in degrees relative to centre, using the configured rotation range.
    public var angleDegrees: Double = 0
    /// Angular velocity, degrees per second.
    public var velocityDegPerSec: Double = 0
    /// Angular acceleration, degrees per second squared.
    public var accelerationDegPerSec2: Double = 0
    public var throttle: Double = 0
    public var brake: Double = 0
    public var clutch: Double = 0
    /// Bitmask of pressed buttons (driver specific numbering, bit 0 = button 1).
    public var buttons: UInt64 = 0
    /// Monotonic time of the input report (ns); 0 when no input has arrived.
    public var timestampNs: UInt64 = 0

    public init() {}

    public var hasInput: Bool { timestampNs != 0 }
}

/// Raw sample decoded by a wheel driver from one input report.
public struct WheelInputSample: Sendable, Equatable {
    /// Normalised steering position -1 ... +1.
    public var steering: Double
    public var throttle: Double
    public var brake: Double
    public var clutch: Double
    public var buttons: UInt64

    public init(steering: Double, throttle: Double = 0, brake: Double = 0, clutch: Double = 0, buttons: UInt64 = 0) {
        self.steering = steering
        self.throttle = throttle
        self.brake = brake
        self.clutch = clutch
        self.buttons = buttons
    }
}

/// Integrates input samples into a filtered `WheelState`.
public struct WheelStateEstimator: Sendable {
    private var velocity = Differentiator(cutoffHz: 40)
    private var acceleration = Differentiator(cutoffHz: 20)
    private var lastNs: UInt64 = 0
    public private(set) var state = WheelState()

    public init() {}

    public mutating func reset() {
        velocity.reset()
        acceleration.reset()
        lastNs = 0
        state = WheelState()
    }

    /// - Parameters:
    ///   - hardwareRangeDegrees: Lock-to-lock rotation currently configured on the device.
    public mutating func ingest(_ s: WheelInputSample, hardwareRangeDegrees: Double, timestampNs: UInt64) {
        let dt = lastNs == 0 ? 0 : Double(timestampNs &- lastNs) / 1_000_000_000
        lastNs = timestampNs
        let angle = s.steering * hardwareRangeDegrees / 2
        let v: Double
        let a: Double
        if dt > 0 && dt < 0.1 {
            v = velocity.process(angle, dt: dt)
            a = acceleration.process(v, dt: dt)
        } else {
            // First sample or a long gap: re-seed the differentiators instead of producing a spike.
            velocity.reset()
            acceleration.reset()
            _ = velocity.process(angle, dt: 0)
            _ = acceleration.process(0, dt: 0)
            v = 0
            a = 0
        }
        state.position = clamp(s.steering, -1, 1)
        state.angleDegrees = angle
        state.velocityDegPerSec = v
        state.accelerationDegPerSec2 = a
        state.throttle = s.throttle
        state.brake = s.brake
        state.clutch = s.clutch
        state.buttons = s.buttons
        state.timestampNs = timestampNs
    }
}
