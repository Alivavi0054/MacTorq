import Foundation

/// Tunes F1 25's `hardware_settings_config.xml` for Apple Silicon under D3DMetal.
///
/// The game's own auto-detect sees "VirtualApple" and an unknown GPU, picks low presets, but
/// leaves on the effects that cost the most once translated to Metal (volumetric fog, motion
/// blur, planar reflections, large shadow maps) and holds a fixed render resolution. On an
/// M4 MacBook Air that ran "really slow". The profile below instead lets dynamic resolution
/// hold 60 fps and drops the effects with the worst cost-to-visibility ratio.
///
/// The performance profile is applied once (a marker file records it) so later changes the
/// driver makes in the game's menus are respected. The UDP telemetry settings MacTorq depends
/// on are enforced on every launch.
public enum F1HardwareSettings {
    public static let fileName = "hardware_settings_config.xml"
    static let tunedMarker = ".mactorq-tuned"

    /// Every `hardwaresettings` directory for F1 25 under the prefix's Windows user profiles.
    /// `Documents` is usually a symlink to the Mac's own `~/Documents`.
    public static func settingsDirectories(in prefix: RuntimePrefix) -> [URL] {
        let users = prefix.driveCURL.appendingPathComponent("users", isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: users.path)) ?? []
        var seen = Set<String>()
        return names.compactMap { name -> URL? in
            let dir = users.appendingPathComponent("\(name)/Documents/My Games/F1 25/hardwaresettings", isDirectory: true)
            let resolved = dir.resolvingSymlinksInPath().path
            guard FileManager.default.fileExists(atPath: dir.appendingPathComponent(fileName).path),
                  seen.insert(resolved).inserted else { return nil }
            return dir
        }
    }

    /// Attribute edits as (element, attribute, value).
    static let performanceProfile: [(String, String, String)] = [
        ("dynamicresolution_enabled", "value", "true"),
        ("dynamicresolution_target_fps", "value", "60"),
        ("lighting", "volumetricFog", "false"),
        ("postprocess", "motionBlur", "false"),
        ("weather_effects", "planarReflectionsEnabled", "false"),
        ("shadows", "worldShadowMapSize", "512"),
        ("shadows", "nightShadowMapSize", "512"),
        ("shadows", "skyShadowCascadeCount", "2"),
        ("vehicle_reflections", "cubeMapEnabled", "false"),
    ]

    static let telemetryProfile: [(String, String, String)] = [
        ("udp", "enabled", "true"),
        ("udp", "ip", "127.0.0.1"),
        ("udp", "port", "\(F1TelemetryParser.defaultPort)"),
    ]

    /// Applies the telemetry settings, plus the performance profile the first time.
    /// Returns a description of what changed, empty when nothing did.
    @discardableResult
    public static func apply(inDirectory dir: URL) throws -> [String] {
        let url = dir.appendingPathComponent(fileName)
        var xml = try String(contentsOf: url, encoding: .utf8)
        let marker = dir.appendingPathComponent(tunedMarker)
        let firstRun = !FileManager.default.fileExists(atPath: marker.path)

        var changes: [String] = []
        for (element, attribute, value) in (firstRun ? performanceProfile : []) + telemetryProfile {
            if let updated = setAttribute(attribute, of: element, to: value, in: xml), updated != xml {
                xml = updated
                changes.append("\(element).\(attribute)=\(value)")
            }
        }

        if !changes.isEmpty {
            let backup = dir.appendingPathComponent(fileName + ".mactorq-original")
            if !FileManager.default.fileExists(atPath: backup.path) {
                try? FileManager.default.copyItem(at: url, to: backup)
            }
            try xml.write(to: url, atomically: true, encoding: .utf8)
        }
        if firstRun {
            try? Data().write(to: marker)
        }
        return changes
    }

    /// Replaces `attribute="..."` on the first `<element ...>` tag. Returns nil when the
    /// element or attribute is absent, so unknown layouts are left untouched.
    static func setAttribute(_ attribute: String, of element: String, to value: String, in xml: String) -> String? {
        guard let tagStart = xml.range(of: "<\(element) ") ?? xml.range(of: "<\(element)\t"),
              let tagEnd = xml.range(of: ">", range: tagStart.upperBound..<xml.endIndex) else {
            return nil
        }
        let tag = tagStart.lowerBound..<tagEnd.upperBound
        guard let attr = xml.range(of: " \(attribute)=\"", range: tag),
              let close = xml.range(of: "\"", range: attr.upperBound..<tag.upperBound) else {
            return nil
        }
        var result = xml
        result.replaceSubrange(attr.upperBound..<close.lowerBound, with: value)
        return result
    }
}
