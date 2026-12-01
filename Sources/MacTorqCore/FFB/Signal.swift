import Foundation

/// First-order IIR low-pass filter parameterised by cutoff frequency.
public struct OnePoleLowPass: Sendable {
    public var cutoffHz: Double
    private var y: Double = 0
    private var primed = false

    public init(cutoffHz: Double) {
        self.cutoffHz = cutoffHz
    }

    public mutating func reset(to value: Double = 0) {
        y = value
        primed = true
    }

    @inline(__always)
    public mutating func process(_ x: Double, dt: Double) -> Double {
        guard cutoffHz > 0, dt > 0 else { return x }
        if !primed {
            y = x
            primed = true
            return x
        }
        let rc = 1 / (2 * Double.pi * cutoffHz)
        let a = dt / (rc + dt)
        y += a * (x - y)
        return y
    }
}

/// Second-order section (RBJ cookbook) for road-texture band filtering.
public struct Biquad: Sendable {
    public enum Kind: Sendable { case lowPass, highPass, bandPass }

    private var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
    private var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
    public private(set) var kind: Kind
    public private(set) var frequency: Double
    public private(set) var q: Double
    public private(set) var sampleRate: Double

    public init(kind: Kind, frequency: Double, q: Double = 0.7071, sampleRate: Double) {
        self.kind = kind
        self.frequency = frequency
        self.q = q
        self.sampleRate = sampleRate
        configure()
    }

    public mutating func set(frequency: Double, q: Double? = nil) {
        self.frequency = frequency
        if let q { self.q = q }
        configure()
    }

    private mutating func configure() {
        let f = min(max(frequency, 1), sampleRate * 0.45)
        let w0 = 2 * Double.pi * f / sampleRate
        let alpha = sin(w0) / (2 * max(q, 0.05))
        let cosw = cos(w0)
        var nb0: Double, nb1: Double, nb2: Double
        switch kind {
        case .lowPass:
            nb0 = (1 - cosw) / 2; nb1 = 1 - cosw; nb2 = (1 - cosw) / 2
        case .highPass:
            nb0 = (1 + cosw) / 2; nb1 = -(1 + cosw); nb2 = (1 + cosw) / 2
        case .bandPass:
            nb0 = alpha; nb1 = 0; nb2 = -alpha
        }
        let a0 = 1 + alpha
        b0 = nb0 / a0; b1 = nb1 / a0; b2 = nb2 / a0
        a1 = (-2 * cosw) / a0; a2 = (1 - alpha) / a0
    }

    public mutating func reset() { x1 = 0; x2 = 0; y1 = 0; y2 = 0 }

    @inline(__always)
    public mutating func process(_ x: Double) -> Double {
        let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
        x2 = x1; x1 = x
        y2 = y1; y1 = y.isFinite ? y : 0
        return y1
    }
}

/// Limits how fast a signal may change (units per second).
public struct SlewRateLimiter: Sendable {
    public var maxRatePerSecond: Double
    public private(set) var value: Double = 0

    public init(maxRatePerSecond: Double) {
        self.maxRatePerSecond = maxRatePerSecond
    }

    public mutating func reset(to v: Double = 0) { value = v }

    @inline(__always)
    public mutating func process(_ target: Double, dt: Double) -> Double {
        guard maxRatePerSecond > 0 else {
            value = target
            return target
        }
        let step = maxRatePerSecond * dt
        value += min(max(target - value, -step), step)
        return value
    }
}

/// Numerically differentiates a sampled position with low-pass smoothing.
public struct Differentiator: Sendable {
    private var last: Double?
    private var filter: OnePoleLowPass

    public init(cutoffHz: Double) {
        filter = OnePoleLowPass(cutoffHz: cutoffHz)
    }

    public mutating func reset() {
        last = nil
        filter.reset(to: 0)
    }

    public mutating func process(_ x: Double, dt: Double) -> Double {
        defer { last = x }
        guard let last, dt > 0 else { return 0 }
        return filter.process((x - last) / dt, dt: dt)
    }
}

/// Exponentially decaying impulse used for one-shot thumps (gear shifts, impacts).
public struct ImpulseGenerator: Sendable {
    private var amplitude = 0.0
    private var phase = 0.0
    private var frequency = 0.0
    private var decayPerSecond = 0.0

    public init() {}

    /// Fires a decaying sinusoidal impulse.
    /// - Parameters:
    ///   - amplitude: Peak amplitude (normalised torque).
    ///   - frequency: Oscillation frequency in Hz (0 for a single-sided kick).
    ///   - decay: Time constant in seconds.
    public mutating func trigger(amplitude: Double, frequency: Double, decay: Double) {
        self.amplitude = amplitude
        self.frequency = frequency
        self.phase = 0
        self.decayPerSecond = decay > 0 ? 1 / decay : 1000
    }

    public var isActive: Bool { abs(amplitude) > 1e-4 }

    @inline(__always)
    public mutating func process(dt: Double) -> Double {
        guard isActive else { return 0 }
        let out: Double
        if frequency > 0 {
            out = amplitude * sin(2 * .pi * phase)
            phase += frequency * dt
            if phase > 1 { phase -= floor(phase) }
        } else {
            out = amplitude
        }
        amplitude *= exp(-decayPerSecond * dt)
        return out
    }
}

/// Phase-continuous oscillator whose frequency can change every sample.
public struct Oscillator: Sendable {
    public enum Shape: String, Codable, Sendable { case sine, square, triangle, sawtooth }
    private var phase = 0.0
    public init() {}

    @inline(__always)
    public mutating func process(frequency: Double, shape: Shape = .sine, dt: Double) -> Double {
        phase += max(0, frequency) * dt
        if phase >= 1 { phase -= floor(phase) }
        switch shape {
        case .sine: return sin(2 * .pi * phase)
        case .square: return phase < 0.5 ? 1 : -1
        case .triangle: return phase < 0.5 ? 4 * phase - 1 : 3 - 4 * phase
        case .sawtooth: return 2 * phase - 1
        }
    }
}

@inline(__always)
public func clamp<T: Comparable>(_ x: T, _ lo: T, _ hi: T) -> T { min(max(x, lo), hi) }

// MARK: - Non-trapping numeric conversion

/// Converts a floating-point value to `Int` without ever trapping.
///
/// `Int(someFloat)` is a *trapping* conversion in Swift: NaN, infinity, or a magnitude
/// beyond `Int`'s range terminates the process with `SIGTRAP`. Wrapping the result in
/// `UInt16(clamping:)` does not help, because the trap happens in the inner conversion.
///
/// Every telemetry field reaching this code comes from a UDP datagram, and the telemetry
/// socket is bound to `0.0.0.0`, so any datagram on the network can supply arbitrary bit
/// patterns. Parsing must therefore degrade to a defined value instead of crashing.
/// NaN maps to `0`; infinities and out-of-range magnitudes clamp to `Int.min`/`Int.max`,
/// matching the semantics of the integer `Int(clamping:)` initialisers.
@inlinable
public func safeInt<T: BinaryFloatingPoint>(_ value: T) -> Int {
    if value.isNaN { return 0 }
    // T(Int.max) rounds to 2^63, which is itself out of range for Int, so compare with
    // >= / <= to catch the boundary before the trapping conversion runs.
    if value >= T(Int.max) { return Int.max }
    if value <= T(Int.min) { return Int.min }
    return Int(value)
}

/// Rounds then converts without trapping. See `safeInt(_:)`.
@inlinable
public func safeRoundedInt<T: BinaryFloatingPoint>(_ value: T) -> Int {
    safeInt(value.rounded())
}

/// Replaces a non-finite value with `fallback`, so NaN never propagates into the
/// force-feedback pipeline (where it would silently zero or spike the output torque).
@inlinable
public func finiteOr<T: BinaryFloatingPoint>(_ value: T, _ fallback: T = 0) -> T {
    value.isFinite ? value : fallback
}
