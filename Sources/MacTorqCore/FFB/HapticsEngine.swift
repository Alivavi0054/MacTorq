import Foundation

/// Immutable point-in-time snapshot of the player's F1 telemetry state.
public struct TelemetrySnapshot: Sendable, Equatable {
    public var header: F1PacketHeader?
    public var motion = F1CarMotion()
    public var motionEx = F1MotionEx()
    public var carTelemetry = F1CarTelemetry()
    public var carStatus = F1CarStatus()
    public var session = F1SessionInfo()
    public var suggestedGear: Int8 = 0
    public var lastPacketNs: UInt64 = 0
    public var lastMotionExNs: UInt64 = 0
    public var lastTelemetryNs: UInt64 = 0
    public var lap = F1LapData()
    /// When lap timing last arrived; 0 for sims that send none (BeamNG).
    public var lastLapDataNs: UInt64 = 0
    public var collisionCounter: UInt64 = 0
    public var packetCount: UInt64 = 0

    public init() {}

    /// True if a telemetry packet arrived within `timeoutMs` milliseconds of `nowNs`.
    public func isFresh(nowNs: UInt64, timeoutMs: Double = 250) -> Bool {
        guard lastPacketNs > 0, nowNs >= lastPacketNs else { return false }
        let elapsedMs = Double(nowNs &- lastPacketNs) / 1_000_000
        return elapsedMs <= timeoutMs
    }

    public var hasMotionEx: Bool { lastMotionExNs > 0 }

    public var isPausedOrSpectating: Bool {
        session.gamePaused != 0 || session.isSpectating != 0 || carStatus.networkPaused != 0
    }

    public var speedMps: Double {
        Double(carTelemetry.speedKph) / 3.6
    }

    /// Engine RPM normalised to 0...1 of `maxRPM` (falls back to `revLightsPercent`).
    public var rpmFraction: Double {
        if carStatus.maxRPM > 0 {
            return clamp(Double(carTelemetry.engineRPM) / Double(carStatus.maxRPM), 0, 1)
        }
        return clamp(Double(carTelemetry.revLightsPercent) / 100.0, 0, 1)
    }
}

/// Thread-safe accumulator that merges incoming `F1Packet`s into a `TelemetrySnapshot`.
public final class TelemetryState: @unchecked Sendable {
    private let state = Locked(TelemetrySnapshot())

    public init() {}

    public func snapshot() -> TelemetrySnapshot { state.value }

    public func reset() { state.set(TelemetrySnapshot()) }

    /// Ingests one parsed F1 packet and updates the live snapshot.
    public func ingest(_ packet: F1Packet, nowNs: UInt64 = MonotonicClock.nanoseconds()) {
        state.withLock { s in
            // If the session UID changed, clear previous car dynamics to avoid spikes.
            if let prevUID = s.header?.sessionUID, prevUID != packet.header.sessionUID, packet.header.sessionUID != 0 {
                let count = s.packetCount
                s = TelemetrySnapshot()
                s.packetCount = count
            }
            s.header = packet.header
            s.lastPacketNs = nowNs
            s.packetCount &+= 1

            switch packet {
            case let .motion(_, m):
                s.motion = m
            case let .motionEx(_, mx):
                s.motionEx = mx
                s.lastMotionExNs = nowNs
            case let .carTelemetry(_, ct, suggested):
                s.carTelemetry = ct
                s.suggestedGear = suggested
                s.lastTelemetryNs = nowNs
            case let .carStatus(_, cs):
                s.carStatus = cs
            case let .session(_, sess):
                s.session = sess
            case let .lapData(_, l):
                s.lap = l
                s.lastLapDataNs = nowNs
            case let .event(hdr, ev):
                switch ev {
                case let .collision(v1, v2):
                    if v1 == hdr.playerCarIndex || v2 == hdr.playerCarIndex {
                        s.collisionCounter &+= 1
                    }
                case .sessionStarted, .sessionEnded, .flashback:
                    s.motion = F1CarMotion()
                    s.motionEx = F1MotionEx()
                case .buttons, .other:
                    break
                }
            case .ignored:
                break
            }
        }
    }
}

/// Detailed force breakdown produced by `HapticsEngine` for one render tick.
public struct HapticsBreakdown: Sendable, Equatable {
    /// Telemetry-synthesised steering force (self-aligning torque + speed centring).
    public var aligningTorque: Double = 0
    public var curbs: Double = 0
    public var roadTexture: Double = 0
    public var offTrack: Double = 0
    public var absVibration: Double = 0
    public var tractionSlip: Double = 0
    public var wheelLock: Double = 0
    public var gearShift: Double = 0
    public var impacts: Double = 0
    public var engine: Double = 0
    /// Total haptic contribution (all 9 layers * `haptics.masterGain`).
    public var hapticsTotal: Double = 0
    /// Conditioning force (friction + damping + inertia + centre spring + soft lock).
    public var conditioning: Double = 0
    /// Rev-light bar fraction 0...1.
    public var ledFraction: Double = 0
    /// True when the rev LEDs should flash at the shift limit.
    public var ledFlash: Bool = false

    public init() {}
}

/// Real-time telemetry force, haptic layer, and wheel-conditioning synthesizer.
public struct HapticsEngine: Sendable {
    private var roadFilter: Biquad
    private var roadLowPass = OnePoleLowPass(cutoffHz: 85)
    private var curbLowPass = OnePoleLowPass(cutoffHz: 95)
    private var curbOsc = Oscillator()
    private var offTrackOsc = Oscillator()
    private var absOsc = Oscillator()
    private var tractionOsc = Oscillator()
    private var lockOsc = Oscillator()
    private var engineOsc = Oscillator()
    private var gearImpulse = ImpulseGenerator()
    private var impactImpulse = ImpulseGenerator()
    private var aligningFilter = OnePoleLowPass(cutoffHz: 45)

    private var lastGear: Int8?
    private var lastCollisionCounter: UInt64 = 0
    private var lastLatG: Float = 0
    private var lastLongG: Float = 0
    private var sampleRateHz: Double

    public init(sampleRateHz: Double = 500) {
        let sr = max(50, sampleRateHz)
        self.sampleRateHz = sr
        self.roadFilter = Biquad(kind: .bandPass, frequency: 38, q: 0.85, sampleRate: sr)
    }

    public mutating func reset() {
        roadFilter.reset()
        roadLowPass.reset()
        curbLowPass.reset()
        aligningFilter.reset()
        gearImpulse = ImpulseGenerator()
        impactImpulse = ImpulseGenerator()
        lastGear = nil
        lastCollisionCounter = 0
        lastLatG = 0
        lastLongG = 0
    }

    /// Synthesises one tick of telemetry steering forces, haptic vibrations, conditioning, and LED state.
    public mutating func process(
        telemetry: TelemetrySnapshot,
        wheel: WheelState,
        preset: Preset,
        dt: Double,
        telemetryFresh: Bool
    ) -> HapticsBreakdown {
        var out = HapticsBreakdown()

        // Always compute software conditioning & soft-lock from physical wheel state.
        out.conditioning = synthesizeConditioning(wheel: wheel, preset: preset)

        // Rev LED calculation
        if preset.leds.enabled && telemetryFresh {
            let rpmFrac = telemetry.rpmFraction
            let start = preset.leds.rpmStartFraction
            let full = max(start + 0.005, preset.leds.rpmFullFraction)
            if rpmFrac <= start {
                out.ledFraction = 0
                out.ledFlash = false
            } else {
                out.ledFraction = clamp((rpmFrac - start) / (full - start), 0, 1)
                out.ledFlash = rpmFrac >= full
            }
        }

        guard telemetryFresh, !telemetry.isPausedOrSpectating else {
            lastGear = nil
            return out
        }

        // 1. Telemetry-synthesised steering aligning torque
        out.aligningTorque = synthesizeSteeringForce(telemetry: telemetry, wheel: wheel, settings: preset.telemetryForce, dt: dt)

        // 2. Haptic layers
        let h = preset.haptics
        guard h.enabled, h.masterGain > 0 else { return out }

        let speedMps = telemetry.speedMps
        let speedScale = clamp(speedMps / 12.0, 0, 1)
        let mx = telemetry.motionEx
        let ct = telemetry.carTelemetry

        // 2a. Rumble strips & kerbs
        if h.curbs.effectiveGain > 0 {
            let flKerb = ct.surface(F1Wheel.frontLeft).isKerb ? 1.0 : 0.0
            let frKerb = ct.surface(F1Wheel.frontRight).isKerb ? 1.0 : 0.0
            let rlKerb = ct.surface(F1Wheel.rearLeft).isKerb ? 0.5 : 0.0
            let rrKerb = ct.surface(F1Wheel.rearRight).isKerb ? 0.5 : 0.0
            let kerbPresence = max(flKerb, frKerb, rlKerb, rrKerb)
            if kerbPresence > 0 && speedMps > 1.5 {
                let baseFreq = h.curbs.frequencyHz > 0 ? h.curbs.frequencyHz : 40
                let speedFreq = clamp(baseFreq * (0.6 + 0.4 * min(2.0, speedMps / 45.0)), 15, 110)
                let wave = curbOsc.process(frequency: speedFreq, shape: .sawtooth, dt: dt)
                let suspBoost = clamp(Double(abs(mx.suspensionVelocity[F1Wheel.frontLeft]) + abs(mx.suspensionVelocity[F1Wheel.frontRight])) * 0.8, 0, 0.6)
                let bias = (flKerb - frKerb) * 0.12
                let rawCurb = (wave * (0.28 + suspBoost) * kerbPresence + bias) * speedScale * h.curbs.effectiveGain
                curbLowPass.cutoffHz = clamp(h.curbsLowPassHz, 10, 200)
                out.curbs = clamp(curbLowPass.process(rawCurb, dt: dt), -1, 1)
            }
        }

        // 2b. Road texture (band-filtered + low-pass filtered front suspension velocity)
        if h.roadTexture.effectiveGain > 0 && telemetry.hasMotionEx {
            let targetFreq = h.roadTexture.frequencyHz > 0 ? h.roadTexture.frequencyHz : 38
            if abs(roadFilter.frequency - targetFreq) > 0.5 {
                roadFilter.set(frequency: targetFreq)
            }
            let flVel = Double(mx.suspensionVelocity[F1Wheel.frontLeft])
            let frVel = Double(mx.suspensionVelocity[F1Wheel.frontRight])
            let rawRoad = (flVel - frVel) * 0.65 + (flVel + frVel) * 0.25
            let bandFiltered = roadFilter.process(rawRoad)
            roadLowPass.cutoffHz = clamp(h.roadTextureLowPassHz, 10, 200)
            let lowPassed = roadLowPass.process(bandFiltered, dt: dt)
            out.roadTexture = clamp(lowPassed * 0.45 * speedScale * h.roadTexture.effectiveGain, -1, 1)
        }

        // 2c. Grass & gravel (off-track rumble)
        if h.offTrack.effectiveGain > 0 {
            let roughness = max(
                ct.surface(F1Wheel.frontLeft).offTrackRoughness,
                ct.surface(F1Wheel.frontRight).offTrackRoughness,
                ct.surface(F1Wheel.rearLeft).offTrackRoughness * 0.7,
                ct.surface(F1Wheel.rearRight).offTrackRoughness * 0.7
            )
            if roughness > 0 && speedMps > 1.5 {
                let freq = h.offTrack.frequencyHz > 0 ? h.offTrack.frequencyHz : 18
                let wave = offTrackOsc.process(frequency: freq, shape: .triangle, dt: dt)
                out.offTrack = clamp(wave * 0.32 * roughness * speedScale * h.offTrack.effectiveGain, -1, 1)
            }
        }

        // 2d. ABS vibration
        if h.absVibration.effectiveGain > 0 {
            let brake = Double(ct.brake)
            let minFrontSlip = Double(min(mx.wheelSlipRatio[F1Wheel.frontLeft], mx.wheelSlipRatio[F1Wheel.frontRight]))
            let absActive = brake > 0.25 && speedMps > 3.0 && (
                (telemetry.carStatus.antiLockBrakes != 0 && brake > 0.75) ||
                (minFrontSlip < -0.10 && minFrontSlip > -0.45)
            )
            if absActive {
                let freq = h.absVibration.frequencyHz > 0 ? h.absVibration.frequencyHz : 22
                let wave = absOsc.process(frequency: freq, shape: .sine, dt: dt)
                let intensity = clamp((brake - 0.2) / 0.8, 0.2, 1)
                out.absVibration = clamp(wave * 0.30 * intensity * h.absVibration.effectiveGain, -1, 1)
            }
        }

        // 2e. Traction slip (rear wheelspin under throttle)
        if h.tractionSlip.effectiveGain > 0 {
            let throttle = Double(ct.throttle)
            let maxRearSlip = Double(max(mx.wheelSlipRatio[F1Wheel.rearLeft], mx.wheelSlipRatio[F1Wheel.rearRight]))
            if throttle > 0.15 && maxRearSlip > 0.08 {
                let severity = clamp((maxRearSlip - 0.08) / 0.45, 0, 1)
                let freq = h.tractionSlip.frequencyHz > 0 ? h.tractionSlip.frequencyHz : 30
                let wave = tractionOsc.process(frequency: freq, shape: .sine, dt: dt)
                out.tractionSlip = clamp(wave * 0.28 * severity * h.tractionSlip.effectiveGain, -1, 1)
            }
        }

        // 2f. Wheel lock-up (front tyres locking under braking)
        if h.wheelLock.effectiveGain > 0 {
            let brake = Double(ct.brake)
            let minFrontSlip = Double(min(mx.wheelSlipRatio[F1Wheel.frontLeft], mx.wheelSlipRatio[F1Wheel.frontRight]))
            if brake > 0.15 && speedMps > 3.0 && minFrontSlip < -0.16 {
                let severity = clamp((-minFrontSlip - 0.16) / 0.55, 0, 1)
                let freq = h.wheelLock.frequencyHz > 0 ? h.wheelLock.frequencyHz : 15
                let wave = lockOsc.process(frequency: freq, shape: .square, dt: dt)
                out.wheelLock = clamp(wave * 0.32 * severity * h.wheelLock.effectiveGain, -1, 1)
            }
        }

        // 2g. Gear shift thump
        let currentGear = ct.gear
        if let prevGear = lastGear, prevGear != currentGear, currentGear != 0, h.gearShift.effectiveGain > 0 {
            gearImpulse.trigger(amplitude: 0.32 * h.gearShift.effectiveGain, frequency: 48, decay: 0.045)
        }
        lastGear = currentGear
        if gearImpulse.isActive {
            out.gearShift = clamp(gearImpulse.process(dt: dt), -1, 1)
        }

        // 2h. Impacts (collision event or sharp G-force spike)
        let gJump = hypot(Double(telemetry.motion.gForceLateral - lastLatG), Double(telemetry.motion.gForceLongitudinal - lastLongG))
        lastLatG = telemetry.motion.gForceLateral
        lastLongG = telemetry.motion.gForceLongitudinal
        if h.impacts.effectiveGain > 0 {
            if telemetry.collisionCounter != lastCollisionCounter {
                lastCollisionCounter = telemetry.collisionCounter
                impactImpulse.trigger(amplitude: 0.65 * h.impacts.effectiveGain, frequency: 26, decay: 0.09)
            } else if gJump > 3.5 && dt < 0.05 {
                let amp = clamp((gJump - 3.5) / 6.0, 0.25, 0.75) * h.impacts.effectiveGain
                impactImpulse.trigger(amplitude: amp, frequency: 28, decay: 0.075)
            }
        } else {
            lastCollisionCounter = telemetry.collisionCounter
        }
        if impactImpulse.isActive {
            out.impacts = clamp(impactImpulse.process(dt: dt), -1, 1)
        }

        // 2i. Engine RPM vibration
        if h.engine.effectiveGain > 0 && ct.engineRPM > 0 {
            let rpm = Double(ct.engineRPM)
            let defaultFreq = clamp(rpm / 60.0 * 0.5, 25, 160)
            let freq = h.engine.frequencyHz > 0 ? h.engine.frequencyHz : defaultFreq
            let wave = engineOsc.process(frequency: freq, shape: .sine, dt: dt)
            let load = 0.4 + 0.6 * Double(ct.throttle)
            out.engine = clamp(wave * 0.12 * load * h.engine.effectiveGain, -1, 1)
        }

        let sumLayers = out.curbs + out.roadTexture + out.offTrack + out.absVibration
            + out.tractionSlip + out.wheelLock + out.gearShift + out.impacts + out.engine
        out.hapticsTotal = clamp(sumLayers * h.masterGain, -1.5, 1.5)
        return out
    }

    /// Synthesises self-aligning torque (SAT), understeer drop-off, and speed-dependent centring.
    private mutating func synthesizeSteeringForce(
        telemetry: TelemetrySnapshot,
        wheel: WheelState,
        settings: TelemetryForceSettings,
        dt: Double
    ) -> Double {
        let mx = telemetry.motionEx
        let flLat = Double(mx.wheelLatForce[F1Wheel.frontLeft])
        let frLat = Double(mx.wheelLatForce[F1Wheel.frontRight])
        let rawAxleLatForce = flLat + frLat

        // Normalise front lateral force (~7500 N peak for an F1 front axle); fall back to lateral G if motionEx is absent.
        let normalisedLat: Double
        if telemetry.hasMotionEx && abs(rawAxleLatForce) > 1e-3 {
            normalisedLat = clamp(-rawAxleLatForce / 7500.0, -1.2, 1.2)
        } else {
            normalisedLat = clamp(-Double(telemetry.motion.gForceLateral) / 3.8, -1.2, 1.2)
        }

        // Understeer lightening: when front slip angle exceeds peakSlipAngleDegrees, reduce SAT.
        let meanFrontSlipRad = Double(abs(mx.wheelSlipAngle[F1Wheel.frontLeft]) + abs(mx.wheelSlipAngle[F1Wheel.frontRight])) * 0.5
        let slipDeg = meanFrontSlipRad * 180.0 / .pi
        let peakDeg = max(1.0, settings.peakSlipAngleDegrees)
        var understeerScale = 1.0
        if slipDeg > peakDeg {
            let excess = clamp((slipDeg - peakDeg) / peakDeg, 0, 1.5)
            let drop = (1 - exp(-excess * 1.4)) * clamp(settings.understeerLightening, 0, 1)
            understeerScale = max(0.15, 1.0 - drop)
        }

        let gamma = clamp(settings.responseCurveGamma, 0.4, 2.5)
        let shapedLat = normalisedLat >= 0
            ? pow(abs(normalisedLat), gamma)
            : -pow(abs(normalisedLat), gamma)
        let sat = shapedLat * settings.aligningTorqueGain * understeerScale

        // Speed-dependent centring pull opposing current steering angle.
        let speedFactor = clamp(telemetry.speedMps / 55.0, 0, 1)
        let steerPos = wheel.hasInput ? wheel.position : Double(telemetry.carTelemetry.steer)
        let centring = -steerPos * speedFactor * settings.speedWeighting * 0.45

        let combined = sat + centring
        return clamp(aligningFilter.process(combined, dt: dt), -1.5, 1.5)
    }

    /// Evaluates the steady-state torque output vs. normalized telemetry input `0.0...1.0` for UI response curve visualization.
    public static func evaluateResponseCurve(
        input: Double,
        preset: Preset
    ) -> (shaped: Double, limited: Double, clipped: Bool) {
        let x = clamp(abs(input), 0, 1)
        guard x > 1e-5 else { return (0, 0, false) }
        let gamma = clamp(preset.telemetryForce.responseCurveGamma, 0.4, 2.5)
        let satRaw = pow(x, gamma) * preset.telemetryForce.aligningTorqueGain
        let withMin = applyMinimumForce(satRaw, minimumForce: preset.output.minimumForce)
        let gained = withMin * preset.output.masterGain
        let ceiling = clamp(preset.output.torqueCeiling, 0.05, 1.0)
        let kneeFraction = clamp(preset.output.softKnee, 0.5, 1.0)
        let kneeStart = ceiling * kneeFraction
        let clipped = gained > ceiling
        let limited: Double
        if gained <= kneeStart || kneeFraction >= 0.999 {
            limited = min(gained, ceiling)
        } else {
            let span = max(1e-6, ceiling - kneeStart)
            let excess = (gained - kneeStart) / span
            limited = min(ceiling, kneeStart + span * tanh(excess))
        }
        return (satRaw, clamp(limited, 0, 1), clipped)
    }

    /// Computes friction, viscous damping, rim inertia, centre spring, and software end-stop forces.
    public func synthesizeConditioning(wheel: WheelState, preset: Preset) -> Double {
        let c = preset.conditioning
        var total = 0.0

        // Coulomb friction opposing angular velocity, blended smoothly inside ±4 deg/s.
        if c.friction > 0 {
            let blend = clamp(wheel.velocityDegPerSec / 4.0, -1, 1)
            total += -blend * c.friction * 0.35
        }

        // Viscous damping proportional to angular velocity (540 deg/s full scale).
        if c.damping > 0 {
            let velNorm = clamp(wheel.velocityDegPerSec / 540.0, -1, 1)
            total += -velNorm * c.damping * 0.65
        }

        // Simulated rim inertia opposing angular acceleration.
        if c.inertia > 0 {
            let accNorm = clamp(wheel.accelerationDegPerSec2 / 15_000.0, -1, 1)
            total += -accNorm * c.inertia * 0.45
        }

        // Centre spring opposing displacement from 0°.
        let halfLock = max(45.0, preset.steering.rotationDegrees * 0.5)
        if c.centerSpring > 0 {
            let posNorm = clamp(wheel.angleDegrees / halfLock, -1, 1)
            total += -posNorm * c.centerSpring * 0.75
        }

        // Software end-stop beyond the configured rotation lock.
        if preset.steering.softLock && preset.steering.softLockStrength > 0 {
            let angle = wheel.angleDegrees
            if abs(angle) > halfLock {
                let overshoot = (abs(angle) - halfLock) / 15.0 // full stop within 15° past lock
                let springStop = clamp(overshoot, 0, 1) * preset.steering.softLockStrength
                let stopSign: Double = angle > 0 ? -1 : 1
                // Add directional damping when moving deeper into the end-stop.
                let movingIntoStop = (angle > 0 && wheel.velocityDegPerSec > 0) || (angle < 0 && wheel.velocityDegPerSec < 0)
                let stopDamper = movingIntoStop ? clamp(abs(wheel.velocityDegPerSec) / 180.0, 0, 0.35) * preset.steering.softLockStrength : 0
                total += stopSign * (springStop + stopDamper)
            }
        }

        return clamp(total, -1.2, 1.2)
    }

    /// Applies deadband compensation (`minimumForce`) to a normalised torque command.
    ///
    /// The boost fades in over the first `minimumForceRamp` of request. A hard step at zero
    /// flips the output between ±minimumForce whenever the game's force crosses centre,
    /// which rocks the wheel back and forth on straights.
    @inline(__always)
    public static func applyMinimumForce(_ torque: Double, minimumForce: Double) -> Double {
        let minF = clamp(minimumForce, 0, 0.2)
        guard minF > 0 else { return torque }
        let a = min(1.0, abs(torque))
        let mag = a + minF * (1.0 - a) * min(1.0, a / minimumForceRamp)
        return torque < 0 ? -mag : mag
    }

    static let minimumForceRamp = 0.05
}
