import Foundation

/// Configuration of the hardware-protection stage that sits between the force
/// mixer and the wheel driver.
public struct TorqueLimiterSettings: Sendable, Equatable, Codable {
    /// Master output gain 0...1 (the preset's "Maximum Force Feedback Gain").
    public var masterGain: Double = 0.8
    /// Hard ceiling as a fraction of the wheel's rated torque (0...1). Never exceeded.
    public var torqueCeiling: Double = 1.0
    /// Point (fraction of ceiling) where soft-knee compression starts. 1.0 = hard clip only.
    public var softKnee: Double = 0.85
    /// Maximum change of output per second (fraction of full scale / s). Protects gears and belts.
    public var slewRatePerSecond: Double = 60
    /// Output smoothing cutoff (Hz). 0 disables.
    public var smoothingHz: Double = 0
    /// Torque fades to zero when no fresh force source has updated for this long (ms).
    public var staleTimeoutMs: Double = 150

    public init() {}
}

/// Output of one limiter step.
public struct LimiterOutput: Sendable, Equatable {
    /// Final command in -1...1 (fraction of rated torque).
    public var command: Double
    /// Mixer value before limiting (may exceed ±1).
    public var requested: Double
    /// True when the requested torque exceeded the ceiling this sample.
    public var clipped: Bool

    public init(command: Double = 0, requested: Double = 0, clipped: Bool = false) {
        self.command = command
        self.requested = requested
        self.clipped = clipped
    }
}

/// Real-time torque limiter: gain, NaN guard, soft-knee compression, hard
/// ceiling, slew-rate limiting, optional smoothing and stale-source fade-out.
///
/// Soft-knee compression maps the region above `softKnee` asymptotically into
/// the remaining headroom, so heavy forces keep their detail instead of
/// flattening into a clipped plateau.
public struct TorqueLimiter: Sendable {
    public var settings: TorqueLimiterSettings {
        didSet { apply() }
    }

    private var slew: SlewRateLimiter
    private var smoother: OnePoleLowPass
    private var fade = 1.0
    public private(set) var clipCount: UInt64 = 0
    public private(set) var sampleCount: UInt64 = 0
    /// Exponentially decaying clipping indicator 0...1 for the UI meter.
    public private(set) var clipLevel = 0.0
    /// Peak absolute output over a decaying window, for the UI meter.
    public private(set) var peak = 0.0

    public init(settings: TorqueLimiterSettings = TorqueLimiterSettings()) {
        self.settings = settings
        slew = SlewRateLimiter(maxRatePerSecond: settings.slewRatePerSecond)
        smoother = OnePoleLowPass(cutoffHz: settings.smoothingHz)
    }

    private mutating func apply() {
        slew.maxRatePerSecond = settings.slewRatePerSecond
        smoother.cutoffHz = settings.smoothingHz
    }

    public mutating func reset() {
        slew.reset()
        smoother.reset()
        fade = 1
        clipLevel = 0
        peak = 0
    }

    /// Soft-knee saturation of `x` into ±`ceiling`.
    @inline(__always)
    public static func softClip(_ x: Double, knee: Double, ceiling: Double) -> Double {
        let c = max(0, ceiling)
        let k = clamp(knee, 0, 1) * c
        let a = abs(x)
        guard a > k else { return x }
        let headroom = c - k
        guard headroom > 1e-9 else { return x < 0 ? -c : c }
        // Exponential approach: continuous value and slope at the knee, asymptote at the ceiling.
        let y = k + headroom * (1 - exp(-(a - k) / headroom))
        return x < 0 ? -y : y
    }

    /// Processes one sample.
    /// - Parameters:
    ///   - requested: Mixed torque request (normalised, may exceed ±1).
    ///   - sourceFresh: Whether a force source (bridge or telemetry) is currently live.
    public mutating func process(_ requested: Double, dt: Double, sourceFresh: Bool) -> LimiterOutput {
        sampleCount &+= 1
        let req = requested.isFinite ? requested * settings.masterGain : 0
        let ceiling = clamp(settings.torqueCeiling, 0, 1)
        let clipped = abs(req) > ceiling
        if clipped { clipCount &+= 1 }
        var y = Self.softClip(req, knee: settings.softKnee, ceiling: ceiling)
        y = clamp(y, -ceiling, ceiling)

        // Fade out when the source goes stale (game paused/closed, bridge lost) instead of
        // holding the last torque — a stuck full-lock force is the classic way to hurt someone.
        let fadeRate = 1 / max(0.001, settings.staleTimeoutMs / 1000)
        fade = sourceFresh ? min(1, fade + dt * fadeRate * 4) : max(0, fade - dt * fadeRate)
        y *= fade

        y = slew.process(y, dt: dt)
        if settings.smoothingHz > 0 { y = smoother.process(y, dt: dt) }
        y = clamp(y, -ceiling, ceiling)

        let decay = exp(-dt / 0.3)
        clipLevel = max(clipped ? 1 : 0, clipLevel * decay)
        peak = max(abs(y), peak * decay)
        return LimiterOutput(command: y, requested: req, clipped: clipped)
    }

    /// Fraction of samples that clipped since the last `resetCounters()`.
    public var clipRatio: Double { sampleCount == 0 ? 0 : Double(clipCount) / Double(sampleCount) }

    public mutating func resetCounters() {
        clipCount = 0
        sampleCount = 0
    }
}
