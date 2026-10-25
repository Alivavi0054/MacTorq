import Foundation

/// How forces are produced for the wheel.
public enum FFBMode: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Game's own DirectInput force feedback via the MacTorqDI bridge.
    case native
    /// Native FFB plus telemetry-driven haptic layers (curbs, ABS, shifts...).
    case hybrid
    /// Steering forces and haptics synthesised purely from UDP telemetry.
    case telemetry

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .native: "Native (game FFB)"
        case .hybrid: "Hybrid (native + haptics)"
        case .telemetry: "Telemetry only"
        }
    }

    public var usesBridge: Bool { self != .telemetry }
    public var usesTelemetry: Bool { self != .native }
}

/// One adjustable haptic layer.
public struct HapticLayer: Codable, Sendable, Equatable {
    public var enabled: Bool
    /// Intensity multiplier, 0...2 (1 = reference strength).
    public var gain: Double
    /// Characteristic vibration frequency in Hz (where applicable).
    public var frequencyHz: Double

    public init(enabled: Bool = true, gain: Double = 1, frequencyHz: Double = 0) {
        self.enabled = enabled
        self.gain = gain
        self.frequencyHz = frequencyHz
    }

    public var effectiveGain: Double { enabled ? clamp(gain, 0, 2) : 0 }
}

/// Telemetry-driven haptic layers.
public struct HapticSettings: Codable, Sendable, Equatable {
    public var enabled = true
    /// Master multiplier for all haptic layers, 0...2.
    public var masterGain = 1.0
    /// Rumble strips / kerbs (surface type + suspension velocity).
    public var curbs = HapticLayer(gain: 1, frequencyHz: 40)
    /// Fine road texture derived from suspension velocity.
    public var roadTexture = HapticLayer(gain: 0.5, frequencyHz: 0)
    /// Grass, gravel, sand: low-frequency rumble when off track.
    public var offTrack = HapticLayer(gain: 0.8, frequencyHz: 18)
    /// ABS pulsing under braking.
    public var absVibration = HapticLayer(gain: 0.8, frequencyHz: 22)
    /// Rear-wheel spin / traction-control intervention.
    public var tractionSlip = HapticLayer(gain: 0.6, frequencyHz: 30)
    /// Front wheel lock-up under braking.
    public var wheelLock = HapticLayer(gain: 0.7, frequencyHz: 15)
    /// Gear shift thump.
    public var gearShift = HapticLayer(gain: 0.6, frequencyHz: 0)
    /// Collisions and heavy impacts.
    public var impacts = HapticLayer(gain: 1, frequencyHz: 0)
    /// Engine vibration tied to RPM.
    public var engine = HapticLayer(enabled: false, gain: 0.15, frequencyHz: 0)

    public init() {}
}

/// Software conditioning effects added on top of game forces (all 0...1 of full scale).
public struct ConditioningSettings: Codable, Sendable, Equatable {
    /// Coulomb friction (constant resistance to motion).
    public var friction = 0.0
    /// Viscous damping proportional to wheel velocity.
    public var damping = 0.05
    /// Simulated rim inertia proportional to angular acceleration.
    public var inertia = 0.0
    /// Centre spring (used in telemetry-only mode or when the game provides none).
    public var centerSpring = 0.0
    public init() {}
}

/// Steering geometry settings.
public struct SteeringSettings: Codable, Sendable, Equatable {
    /// Lock-to-lock rotation applied to the hardware, degrees.
    public var rotationDegrees = 360.0
    /// Invert the direction of all forces (fixes games/wheels with reversed sign).
    public var invertForce = false
    /// Software end-stop beyond the configured rotation (for wheels that cannot set range in hardware).
    public var softLock = true
    /// End-stop stiffness 0...1.
    public var softLockStrength = 0.8
    public init() {}
}

/// Output-stage settings (map to `TorqueLimiterSettings`).
public struct OutputSettings: Codable, Sendable, Equatable {
    /// Maximum force feedback gain, 0...1.
    public var masterGain = 0.8
    /// Hard torque ceiling as a fraction of the wheel's rated torque, 0...1.
    public var torqueCeiling = 1.0
    /// Soft-knee start as a fraction of the ceiling, 0.5...1.
    public var softKnee = 0.85
    /// Slew limit, full-scale per second.
    public var slewRatePerSecond = 60.0
    /// Output smoothing filter cutoff (Hz), 0 = off.
    public var smoothingHz = 0.0
    /// Minimum force (fraction) added to overcome gear/belt deadband, 0...0.2.
    public var minimumForce = 0.0
    public init() {}
}

/// Gains applied to game-generated DirectInput effects.
public struct NativeFFBSettings: Codable, Sendable, Equatable {
    /// Overall native FFB gain 0...2.
    public var gain = 1.0
    /// Gain for constant/ramp effects (the main steering force).
    public var constantGain = 1.0
    /// Gain for periodic effects (game rumble/vibration).
    public var periodicGain = 1.0
    /// Gain for spring/damper/friction/inertia effects the game requests.
    public var conditionGain = 1.0
    public init() {}
}

/// Telemetry-synthesised steering force (telemetry mode).
public struct TelemetryForceSettings: Codable, Sendable, Equatable {
    /// Self-aligning torque gain derived from front-axle lateral force, 0...2.
    public var aligningTorqueGain = 0.8
    /// How much the force lightens as front slip angle grows past the peak (understeer feel), 0...1.
    public var understeerLightening = 0.6
    /// Front slip angle (degrees) where tyre force peaks.
    public var peakSlipAngleDegrees = 6.0
    /// Speed-dependent centring weight, 0...1.
    public var speedWeighting = 0.5
    public init() {}
}

/// Rev-light settings for wheels with LEDs.
public struct LEDSettings: Codable, Sendable, Equatable {
    public var enabled = true
    /// Fraction of max RPM where the first LED lights.
    public var rpmStartFraction = 0.80
    /// Fraction of max RPM where all LEDs are lit (flashing above).
    public var rpmFullFraction = 0.97
    public init() {}
}

/// A complete, user-selectable configuration for one wheel model.
public struct Preset: Codable, Sendable, Equatable, Identifiable, Hashable {
    public static let schemaVersion = 1

    public var schemaVersion: Int = Preset.schemaVersion
    public var id: String
    public var name: String
    /// `WheelModel.id` this preset was tuned for ("generic" for any).
    public var wheelModelID: String
    /// Game identifier, e.g. "f1-25".
    public var game: String
    public var isFactory: Bool
    public var notes: String
    public var mode: FFBMode
    public var steering: SteeringSettings
    public var output: OutputSettings
    public var native: NativeFFBSettings
    public var conditioning: ConditioningSettings
    public var haptics: HapticSettings
    public var telemetryForce: TelemetryForceSettings
    public var leds: LEDSettings

    public init(id: String, name: String, wheelModelID: String, game: String = "f1-25", isFactory: Bool = false,
                notes: String = "", mode: FFBMode = .hybrid, steering: SteeringSettings = .init(),
                output: OutputSettings = .init(), native: NativeFFBSettings = .init(),
                conditioning: ConditioningSettings = .init(), haptics: HapticSettings = .init(),
                telemetryForce: TelemetryForceSettings = .init(), leds: LEDSettings = .init()) {
        self.id = id
        self.name = name
        self.wheelModelID = wheelModelID
        self.game = game
        self.isFactory = isFactory
        self.notes = notes
        self.mode = mode
        self.steering = steering
        self.output = output
        self.native = native
        self.conditioning = conditioning
        self.haptics = haptics
        self.telemetryForce = telemetryForce
        self.leds = leds
    }

    public static func == (a: Preset, b: Preset) -> Bool {
        a.id == b.id && a.name == b.name && a.wheelModelID == b.wheelModelID && a.game == b.game
            && a.isFactory == b.isFactory && a.notes == b.notes && a.mode == b.mode && a.steering == b.steering
            && a.output == b.output && a.native == b.native && a.conditioning == b.conditioning
            && a.haptics == b.haptics && a.telemetryForce == b.telemetryForce && a.leds == b.leds
    }

    public func hash(into hasher: inout Hasher) { hasher.combine(id) }

    /// Returns a copy with every parameter clamped to its legal range.
    /// `maxRotation` is the wheel's hardware rotation limit.
    public func validated(maxRotation: Double = 2520) -> Preset {
        var p = self
        p.schemaVersion = Preset.schemaVersion
        p.steering.rotationDegrees = clamp(p.steering.rotationDegrees.rounded(), 90, max(90, maxRotation))
        p.steering.softLockStrength = clamp(p.steering.softLockStrength, 0, 1)
        p.output.masterGain = clamp(p.output.masterGain, 0, 1)
        p.output.torqueCeiling = clamp(p.output.torqueCeiling, 0.05, 1)
        p.output.softKnee = clamp(p.output.softKnee, 0.5, 1)
        p.output.slewRatePerSecond = clamp(p.output.slewRatePerSecond, 0, 1000)
        p.output.smoothingHz = clamp(p.output.smoothingHz, 0, 500)
        p.output.minimumForce = clamp(p.output.minimumForce, 0, 0.2)
        p.native.gain = clamp(p.native.gain, 0, 2)
        p.native.constantGain = clamp(p.native.constantGain, 0, 2)
        p.native.periodicGain = clamp(p.native.periodicGain, 0, 2)
        p.native.conditionGain = clamp(p.native.conditionGain, 0, 2)
        p.conditioning.friction = clamp(p.conditioning.friction, 0, 1)
        p.conditioning.damping = clamp(p.conditioning.damping, 0, 1)
        p.conditioning.inertia = clamp(p.conditioning.inertia, 0, 1)
        p.conditioning.centerSpring = clamp(p.conditioning.centerSpring, 0, 1)
        p.haptics.masterGain = clamp(p.haptics.masterGain, 0, 2)
        for kp in HapticSettings.layerKeyPaths {
            p.haptics[keyPath: kp].gain = clamp(p.haptics[keyPath: kp].gain, 0, 2)
            p.haptics[keyPath: kp].frequencyHz = clamp(p.haptics[keyPath: kp].frequencyHz, 0, 200)
        }
        p.telemetryForce.aligningTorqueGain = clamp(p.telemetryForce.aligningTorqueGain, 0, 2)
        p.telemetryForce.understeerLightening = clamp(p.telemetryForce.understeerLightening, 0, 1)
        p.telemetryForce.peakSlipAngleDegrees = clamp(p.telemetryForce.peakSlipAngleDegrees, 1, 20)
        p.telemetryForce.speedWeighting = clamp(p.telemetryForce.speedWeighting, 0, 1)
        p.leds.rpmStartFraction = clamp(p.leds.rpmStartFraction, 0.3, 0.99)
        p.leds.rpmFullFraction = clamp(p.leds.rpmFullFraction, p.leds.rpmStartFraction + 0.005, 1)
        return p
    }

    /// Limiter settings derived from this preset.
    public var limiterSettings: TorqueLimiterSettings {
        var s = TorqueLimiterSettings()
        s.masterGain = output.masterGain
        s.torqueCeiling = output.torqueCeiling
        s.softKnee = output.softKnee
        s.slewRatePerSecond = output.slewRatePerSecond
        s.smoothingHz = output.smoothingHz
        return s
    }
}

extension HapticSettings {
    /// All layers, in UI order, with display names.
    /// Computed (not stored) because key paths are not `Sendable`, so a stored static would be global mutable state.
    public static var layers: [(name: String, keyPath: WritableKeyPath<HapticSettings, HapticLayer>)] {
        [
        ("Rumble strips & kerbs", \.curbs),
        ("Road texture", \.roadTexture),
        ("Grass & gravel", \.offTrack),
        ("ABS vibration", \.absVibration),
        ("Traction slip", \.tractionSlip),
        ("Wheel lock-up", \.wheelLock),
        ("Gear shift thump", \.gearShift),
        ("Impacts", \.impacts),
        ("Engine vibration", \.engine),
        ]
    }

    static var layerKeyPaths: [WritableKeyPath<HapticSettings, HapticLayer>] { layers.map(\.keyPath) }
}

// Top-level decoding tolerates missing sections and rejects presets from a newer schema.
// `PresetCodec.decode` additionally deep-merges over defaults so missing nested keys load too.
extension Preset {
    private enum CodingKeys: String, CodingKey {
        case schemaVersion, id, name, wheelModelID, game, isFactory, notes, mode, steering, output, native
        case conditioning, haptics, telemetryForce, leds
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let version = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        guard version <= Preset.schemaVersion else {
            throw DecodingError.dataCorruptedError(forKey: .schemaVersion, in: c,
                debugDescription: "Preset schema \(version) is newer than supported (\(Preset.schemaVersion))")
        }
        schemaVersion = Preset.schemaVersion
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        wheelModelID = try c.decodeIfPresent(String.self, forKey: .wheelModelID) ?? "generic"
        game = try c.decodeIfPresent(String.self, forKey: .game) ?? "f1-25"
        isFactory = try c.decodeIfPresent(Bool.self, forKey: .isFactory) ?? false
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        mode = try c.decodeIfPresent(FFBMode.self, forKey: .mode) ?? .hybrid
        steering = try c.decodeIfPresent(SteeringSettings.self, forKey: .steering) ?? .init()
        output = try c.decodeIfPresent(OutputSettings.self, forKey: .output) ?? .init()
        native = try c.decodeIfPresent(NativeFFBSettings.self, forKey: .native) ?? .init()
        conditioning = try c.decodeIfPresent(ConditioningSettings.self, forKey: .conditioning) ?? .init()
        haptics = try c.decodeIfPresent(HapticSettings.self, forKey: .haptics) ?? .init()
        telemetryForce = try c.decodeIfPresent(TelemetryForceSettings.self, forKey: .telemetryForce) ?? .init()
        leds = try c.decodeIfPresent(LEDSettings.self, forKey: .leds) ?? .init()
    }
}
