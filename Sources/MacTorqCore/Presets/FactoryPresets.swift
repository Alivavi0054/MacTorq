import Foundation

/// Built-in, read-only presets for F1 25. Users duplicate them to customise.
///
/// Tuning rationale:
/// - F1 cars use roughly 360° lock-to-lock, so every preset defaults to 360°.
/// - Gear-driven Logitech bases have a deadband around zero torque and notchy
///   gears: a small minimum force, extra damping and a gentler slew limit.
/// - Direct-drive bases are fast and strong: lower master gain, a torque ceiling
///   for safety, light damping and a high slew limit to keep detail.
public enum FactoryPresets {
    public static var generic: Preset {
        var p = Preset(id: "factory.generic.f1-25", name: "F1 25 — Generic", wheelModelID: "generic", isFactory: true,
                       notes: "Balanced starting point for any wheel.")
        p.steering.rotationDegrees = 360
        return p
    }

    static var logitechGear: Preset {
        var p = Preset(id: "factory.logitech.f1-25", name: "F1 25 — Logitech G29/G27", wheelModelID: "logitech.g29",
                       isFactory: true,
                       notes: "Gear-driven: minimum force hides the gear deadband, damping smooths the rattle.")
        p.steering.rotationDegrees = 360
        p.pedals = .logitechG29G920
        p.output.masterGain = 0.9
        p.output.minimumForce = 0.06
        p.output.slewRatePerSecond = 40
        p.output.softKnee = 0.8
        p.conditioning.damping = 0.08
        p.haptics.roadTexture.gain = 0.35
        p.haptics.engine.enabled = false
        return p
    }

    static var directDrive: Preset {
        var p = Preset(id: "factory.dd.f1-25", name: "F1 25 — Direct drive", wheelModelID: "generic", isFactory: true,
                       notes: "For direct-drive bases (Moza, Simucube, Cammus, Asetek, VRS). Start low and raise gain.")
        p.steering.rotationDegrees = 360
        p.output.masterGain = 0.45
        p.output.torqueCeiling = 0.7
        p.output.slewRatePerSecond = 200
        p.output.smoothingHz = 120
        p.conditioning.damping = 0.03
        p.conditioning.friction = 0.02
        p.haptics.roadTexture.gain = 0.6
        return p
    }

    static var telemetryOnly: Preset {
        var p = Preset(id: "factory.telemetry.f1-25", name: "F1 25 — Telemetry only", wheelModelID: "generic",
                       isFactory: true, mode: .telemetry)
        p.notes = "No bridge required: steering weight and effects are synthesised from UDP telemetry."
        p.steering.rotationDegrees = 360
        p.conditioning.centerSpring = 0.1
        p.conditioning.damping = 0.06
        return p
    }

    static var nativeOnly: Preset {
        var p = Preset(id: "factory.native.f1-25", name: "F1 25 — Native FFB only", wheelModelID: "generic",
                       isFactory: true, mode: .native)
        p.notes = "Only the game's own force feedback via the MacTorqDI bridge, no extra haptics."
        p.steering.rotationDegrees = 360
        p.haptics.enabled = false
        return p
    }

    public static var all: [Preset] { [generic, logitechGear, directDrive, telemetryOnly, nativeOnly] }
}
