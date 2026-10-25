import Foundation

/// DirectInput effect families forwarded by the MacTorqDI bridge.
/// Raw values are part of the bridge wire protocol (see docs/bridge-protocol.md).
public enum DIEffectType: UInt8, Sendable, Codable, CaseIterable, CustomStringConvertible {
    case constantForce = 1
    case rampForce = 2
    case square = 3
    case sine = 4
    case triangle = 5
    case sawtoothUp = 6
    case sawtoothDown = 7
    case spring = 8
    case damper = 9
    case inertia = 10
    case friction = 11
    case customForce = 12

    public var isPeriodic: Bool { (3...7).contains(rawValue) }
    public var isCondition: Bool { (8...11).contains(rawValue) }

    public var description: String {
        switch self {
        case .constantForce: "Constant"
        case .rampForce: "Ramp"
        case .square: "Square"
        case .sine: "Sine"
        case .triangle: "Triangle"
        case .sawtoothUp: "Sawtooth Up"
        case .sawtoothDown: "Sawtooth Down"
        case .spring: "Spring"
        case .damper: "Damper"
        case .inertia: "Inertia"
        case .friction: "Friction"
        case .customForce: "Custom"
        }
    }
}

/// DIENVELOPE, levels 0...10000, times in microseconds.
public struct DIEnvelope: Sendable, Equatable, Codable {
    public var attackLevel: UInt32 = 0
    public var attackTimeUs: UInt32 = 0
    public var fadeLevel: UInt32 = 0
    public var fadeTimeUs: UInt32 = 0
    public init(attackLevel: UInt32 = 0, attackTimeUs: UInt32 = 0, fadeLevel: UInt32 = 0, fadeTimeUs: UInt32 = 0) {
        self.attackLevel = attackLevel
        self.attackTimeUs = attackTimeUs
        self.fadeLevel = fadeLevel
        self.fadeTimeUs = fadeTimeUs
    }
}

/// DICONDITION for the steering axis. Coefficients/offset -10000...10000, saturation/deadband 0...10000.
public struct DICondition: Sendable, Equatable, Codable {
    public var offset: Int32 = 0
    public var positiveCoefficient: Int32 = 0
    public var negativeCoefficient: Int32 = 0
    public var positiveSaturation: UInt32 = 10_000
    public var negativeSaturation: UInt32 = 10_000
    public var deadBand: Int32 = 0
    public init(offset: Int32 = 0, positiveCoefficient: Int32 = 0, negativeCoefficient: Int32 = 0,
                positiveSaturation: UInt32 = 10_000, negativeSaturation: UInt32 = 10_000, deadBand: Int32 = 0) {
        self.offset = offset
        self.positiveCoefficient = positiveCoefficient
        self.negativeCoefficient = negativeCoefficient
        self.positiveSaturation = positiveSaturation
        self.negativeSaturation = negativeSaturation
        self.deadBand = deadBand
    }
}

/// Complete parameter set of one DirectInput effect, already projected onto the steering axis.
public struct DIEffectParameters: Sendable, Equatable, Codable {
    public static let infiniteDuration: UInt32 = .max

    public var type: DIEffectType
    /// Effect gain 0...10000.
    public var gain: UInt32 = 10_000
    /// Duration in microseconds; `infiniteDuration` for INFINITE.
    public var durationUs: UInt32 = infiniteDuration
    public var startDelayUs: UInt32 = 0
    public var samplePeriodUs: UInt32 = 0
    /// Projection of the effect direction onto the steering axis in -1...1, already
    /// converted to MacTorq's convention (positive = clockwise torque).
    public var axisProjection: Double = 1
    /// DICONSTANTFORCE.lMagnitude (-10000...10000).
    public var constantMagnitude: Int32 = 0
    /// DIRAMPFORCE start/end (-10000...10000).
    public var rampStart: Int32 = 0
    public var rampEnd: Int32 = 0
    /// DIPERIODIC: magnitude 0...10000, offset -10000...10000, phase 0...35999 (hundredths of a degree), period µs.
    public var periodicMagnitude: UInt32 = 0
    public var periodicOffset: Int32 = 0
    public var periodicPhase: UInt32 = 0
    public var periodicPeriodUs: UInt32 = 0
    public var condition = DICondition()
    public var envelope: DIEnvelope?

    public init(type: DIEffectType) {
        self.type = type
    }
}

/// Runtime state of one effect slot in the host-side effect store.
public struct DIEffectSlot: Sendable, Equatable {
    public var id: UInt32
    public var params: DIEffectParameters
    public var playing = false
    /// Monotonic start time (ns) of the current playback.
    public var startNs: UInt64 = 0
    /// Remaining loop iterations (`UInt32.max` = infinite).
    public var iterations: UInt32 = 1

    public init(id: UInt32, params: DIEffectParameters) {
        self.id = id
        self.params = params
    }
}

/// Scaling constants that map physical wheel motion to DirectInput's normalised condition metrics.
public struct ConditionScaling: Sendable, Equatable, Codable {
    /// Velocity (deg/s) treated as full-scale (10000) for damper effects.
    public var damperFullScaleDegPerSec: Double = 720
    /// Acceleration (deg/s²) treated as full-scale for inertia effects.
    public var inertiaFullScaleDegPerSec2: Double = 20_000
    /// Velocity (deg/s) below which friction blends linearly to zero (prevents chatter at rest).
    public var frictionVelocityEpsilon: Double = 4
    public init() {}
}

/// Pure DirectInput effect mathematics (Microsoft DirectInput 8 semantics).
///
/// Every function returns a normalised torque in -1...1 where +1 is full
/// clockwise torque. Device gain is applied by the caller.
public enum DIEffectMath {
    /// Envelope-shaped magnitude scale for `elapsed` µs into an effect with sustain level `sustain` (0...10000).
    public static func envelopeLevel(_ env: DIEnvelope?, sustain: Double, elapsedUs: Double, durationUs: UInt32) -> Double {
        guard let env else { return sustain }
        var level = sustain
        if env.attackTimeUs > 0 && elapsedUs < Double(env.attackTimeUs) {
            let t = elapsedUs / Double(env.attackTimeUs)
            level = Double(env.attackLevel) + (sustain - Double(env.attackLevel)) * t
        }
        if durationUs != DIEffectParameters.infiniteDuration && env.fadeTimeUs > 0 {
            let fadeStart = Double(durationUs) - Double(env.fadeTimeUs)
            if elapsedUs > fadeStart {
                let t = min(1, (elapsedUs - fadeStart) / Double(env.fadeTimeUs))
                level = level + (Double(env.fadeLevel) - level) * t
            }
        }
        return level
    }

    /// Normalised periodic waveform value at `cycle` (0...1).
    @inline(__always)
    public static func waveform(_ type: DIEffectType, cycle: Double) -> Double {
        let c = cycle - floor(cycle)
        switch type {
        case .square: return c < 0.5 ? 1 : -1
        case .sine: return sin(2 * .pi * c)
        case .triangle:
            // Starts at +1 like DirectInput's reference triangle (phase 0 = maximum).
            return c < 0.5 ? 1 - 4 * c : -3 + 4 * c
        case .sawtoothUp: return -1 + 2 * c
        case .sawtoothDown: return 1 - 2 * c
        default: return 0
        }
    }

    /// Force of a condition effect for a normalised metric (-1...1) relative to the effect.
    /// Condition effects resist displacement from `offset`, so the force sign opposes the metric.
    @inline(__always)
    public static func conditionForce(_ c: DICondition, metric: Double) -> Double {
        let offset = Double(c.offset) / 10_000
        let dead = Double(max(0, c.deadBand)) / 10_000
        let d = metric - offset
        var f = 0.0
        if d > dead {
            f = -(Double(c.positiveCoefficient) / 10_000) * (d - dead)
            let sat = Double(c.positiveSaturation) / 10_000
            f = clamp(f, -sat, sat)
        } else if d < -dead {
            f = -(Double(c.negativeCoefficient) / 10_000) * (d + dead)
            let sat = Double(c.negativeSaturation) / 10_000
            f = clamp(f, -sat, sat)
        }
        return f
    }

    /// Instantaneous force of a playing effect. Returns `nil` when the effect has finished.
    public static func force(of slot: DIEffectSlot, nowNs: UInt64, wheel: WheelState,
                             scaling: ConditionScaling, halfRangeDegrees: Double) -> Double? {
        let p = slot.params
        guard slot.playing else { return 0 }
        let elapsedTotalUs = Double(nowNs &- slot.startNs) / 1_000
        let delay = Double(p.startDelayUs)
        if elapsedTotalUs < delay { return 0 }
        var elapsedUs = elapsedTotalUs - delay
        if p.durationUs != DIEffectParameters.infiniteDuration {
            let dur = Double(max(p.durationUs, 1))
            if slot.iterations != .max {
                if elapsedUs >= dur * Double(max(slot.iterations, 1)) { return nil }
            }
            elapsedUs = elapsedUs.truncatingRemainder(dividingBy: dur)
        }
        let gain = Double(min(p.gain, 10_000)) / 10_000
        var value: Double
        switch p.type {
        case .constantForce:
            let mag = Double(p.constantMagnitude)
            let level = envelopeLevel(p.envelope, sustain: abs(mag), elapsedUs: elapsedUs, durationUs: p.durationUs)
            value = (mag < 0 ? -level : level) / 10_000 * p.axisProjection
        case .rampForce:
            let t = p.durationUs == DIEffectParameters.infiniteDuration ? 0 : elapsedUs / Double(max(p.durationUs, 1))
            let mag = Double(p.rampStart) + (Double(p.rampEnd) - Double(p.rampStart)) * t
            let level = envelopeLevel(p.envelope, sustain: abs(mag), elapsedUs: elapsedUs, durationUs: p.durationUs)
            value = (mag < 0 ? -level : level) / 10_000 * p.axisProjection
        case .square, .sine, .triangle, .sawtoothUp, .sawtoothDown:
            guard p.periodicPeriodUs > 0 else {
                value = Double(p.periodicOffset) / 10_000 * p.axisProjection
                break
            }
            let level = envelopeLevel(p.envelope, sustain: Double(p.periodicMagnitude), elapsedUs: elapsedUs, durationUs: p.durationUs)
            let cycle = elapsedUs / Double(p.periodicPeriodUs) + Double(p.periodicPhase) / 36_000
            let wave = waveform(p.type, cycle: cycle)
            value = (Double(p.periodicOffset) + level * wave) / 10_000 * p.axisProjection
        case .spring:
            let metric = halfRangeDegrees > 0 ? clamp(wheel.angleDegrees / halfRangeDegrees, -1, 1) : wheel.position
            value = conditionForce(p.condition, metric: metric)
        case .damper:
            let metric = clamp(wheel.velocityDegPerSec / scaling.damperFullScaleDegPerSec, -1, 1)
            value = conditionForce(p.condition, metric: metric)
        case .inertia:
            let metric = clamp(wheel.accelerationDegPerSec2 / scaling.inertiaFullScaleDegPerSec2, -1, 1)
            value = conditionForce(p.condition, metric: metric)
        case .friction:
            // Friction: constant-magnitude resistance opposing motion, blended near zero velocity.
            let v = wheel.velocityDegPerSec
            let blend = clamp(v / max(scaling.frictionVelocityEpsilon, 0.001), -1, 1)
            let coef = Double(v >= 0 ? p.condition.positiveCoefficient : p.condition.negativeCoefficient) / 10_000
            let sat = Double(v >= 0 ? p.condition.positiveSaturation : p.condition.negativeSaturation) / 10_000
            value = clamp(-coef * blend, -sat, sat)
        case .customForce:
            value = 0
        }
        return clamp(value * gain, -1, 1)
    }
}

/// Host-side store of the effects created by the game through the bridge.
/// Mutated from the bridge receive thread, read by the render thread.
public final class DIEffectStore: @unchecked Sendable {
    private struct State {
        var slots: [UInt32: DIEffectSlot] = [:]
        var deviceGain: Double = 1
        var actuatorsEnabled = true
        var paused = false
        var autocenterRequested = false
        var lastUpdateNs: UInt64 = 0
    }

    private let state = Locked(State())

    public init() {}

    public func upsert(id: UInt32, params: DIEffectParameters, nowNs: UInt64) {
        state.withLock { s in
            if var existing = s.slots[id] {
                existing.params = params
                s.slots[id] = existing
            } else {
                s.slots[id] = DIEffectSlot(id: id, params: params)
            }
            s.lastUpdateNs = nowNs
        }
    }

    public func start(id: UInt32, iterations: UInt32, solo: Bool, nowNs: UInt64) {
        state.withLock { s in
            if solo {
                for key in s.slots.keys { s.slots[key]?.playing = false }
            }
            s.slots[id]?.playing = true
            s.slots[id]?.startNs = nowNs
            s.slots[id]?.iterations = iterations == 0 ? 1 : iterations
            s.lastUpdateNs = nowNs
        }
    }

    public func stop(id: UInt32, nowNs: UInt64) {
        state.withLock { s in
            s.slots[id]?.playing = false
            s.lastUpdateNs = nowNs
        }
    }

    public func unload(id: UInt32, nowNs: UInt64) {
        state.withLock { s in
            s.slots.removeValue(forKey: id)
            s.lastUpdateNs = nowNs
        }
    }

    public func stopAll(nowNs: UInt64) {
        state.withLock { s in
            for key in s.slots.keys { s.slots[key]?.playing = false }
            s.lastUpdateNs = nowNs
        }
    }

    public func reset(nowNs: UInt64) {
        state.withLock { s in
            s.slots.removeAll()
            s.paused = false
            s.actuatorsEnabled = true
            s.lastUpdateNs = nowNs
        }
    }

    public func setDeviceGain(_ gain: Double) { state.withLock { $0.deviceGain = clamp(gain, 0, 1) } }
    public func setPaused(_ paused: Bool) { state.withLock { $0.paused = paused } }
    public func setActuators(_ on: Bool) { state.withLock { $0.actuatorsEnabled = on } }
    public func setAutocenterRequested(_ on: Bool) { state.withLock { $0.autocenterRequested = on } }

    public var autocenterRequested: Bool { state.withLock { $0.autocenterRequested } }
    public var lastUpdateNs: UInt64 { state.withLock { $0.lastUpdateNs } }
    public var effectCount: Int { state.withLock { $0.slots.count } }
    public var playingCount: Int { state.withLock { s in s.slots.values.filter(\.playing).count } }

    public func snapshot() -> [DIEffectSlot] {
        state.withLock { s in s.slots.values.sorted { $0.id < $1.id } }
    }

    /// Sums all playing effects. Finished effects are marked stopped.
    /// - Returns: total normalised torque and the number of playing effects.
    public func render(nowNs: UInt64, wheel: WheelState, scaling: ConditionScaling,
                       halfRangeDegrees: Double, nativeSettings: NativeFFBSettings = .init()) -> (total: Double, playing: Int) {
        state.withLock { s in
            guard s.actuatorsEnabled, !s.paused else { return (0, 0) }
            var total = 0.0
            var playing = 0
            var finished: [UInt32] = []
            for (id, slot) in s.slots where slot.playing {
                if let f = DIEffectMath.force(of: slot, nowNs: nowNs, wheel: wheel, scaling: scaling,
                                              halfRangeDegrees: halfRangeDegrees) {
                    let familyGain: Double
                    switch slot.params.type {
                    case .constantForce, .rampForce, .customForce:
                        familyGain = nativeSettings.constantGain
                    case _ where slot.params.type.isPeriodic:
                        familyGain = nativeSettings.periodicGain
                    case _ where slot.params.type.isCondition:
                        familyGain = nativeSettings.conditionGain
                    default:
                        familyGain = 1.0
                    }
                    total += f * familyGain
                    playing += 1
                } else {
                    finished.append(id)
                }
            }
            for id in finished { s.slots[id]?.playing = false }
            return (total * s.deviceGain * nativeSettings.gain, playing)
        }
    }
}
