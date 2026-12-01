import Foundation

/// Loads, persists, and imports modular `GameProfile` JSON definitions and per-game settings.
public final class GameProfileStore: @unchecked Sendable {

    public let directoryURL: URL
    public let bundleDirectoryURL: URL?
    public let settingsFileURL: URL

    private struct State: Sendable {
        var cachedProfiles: [GameProfile] = []
        var perGameSettings: [String: PerGameSettings] = [:]
    }
    private let state = Locked(State())

    public init(
        directoryURL: URL? = nil,
        bundleDirectoryURL: URL? = Bundle.main.resourceURL?.appendingPathComponent("Games", isDirectory: true)
    ) {
        if let directoryURL {
            self.directoryURL = directoryURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            self.directoryURL = appSupport
                .appendingPathComponent("MacTorq", isDirectory: true)
                .appendingPathComponent("Games", isDirectory: true)
        }
        self.bundleDirectoryURL = bundleDirectoryURL
        self.settingsFileURL = self.directoryURL.appendingPathComponent("_per_game_settings.json")

        try? FileManager.default.createDirectory(at: self.directoryURL, withIntermediateDirectories: true)
        seedStarterProfilesIfNeeded()
        loadSettings()
        reload()
    }

    /// Seeds the 9 starter profiles into `~/Library/Application Support/MacTorq/Games/` if not present.
    public func seedStarterProfilesIfNeeded() {
        let fm = FileManager.default
        try? fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        for profile in StarterProfiles.all {
            let fileURL = directoryURL.appendingPathComponent("\(profile.id).json")
            if !fm.fileExists(atPath: fileURL.path) {
                if let data = try? encoder.encode(profile) {
                    try? data.write(to: fileURL, options: .atomic)
                }
            }
        }
    }

    /// Reloads all profiles from starter catalog, app bundle `Games/`, and user `Games/` directory.
    @discardableResult
    public func reload() -> [GameProfile] {
        var byID: [String: GameProfile] = [:]
        var orderedIDs: [String] = []

        func upsert(_ profile: GameProfile) {
            if byID[profile.id] == nil {
                orderedIDs.append(profile.id)
            }
            byID[profile.id] = profile
        }

        // 1. Built-in starter catalog baseline
        for starter in StarterProfiles.all {
            upsert(starter)
        }

        // 2. App bundle Resources/Games/*.json
        if let bundleDir = bundleDirectoryURL {
            for profile in Self.loadProfilesFromDirectory(bundleDir) {
                upsert(profile)
            }
        }

        // 3. User Application Support/MacTorq/Games/*.json (overrides or adds custom profiles)
        for profile in Self.loadProfilesFromDirectory(directoryURL) {
            upsert(profile)
        }

        let result = orderedIDs.compactMap { byID[$0] }
        state.withLock {
            $0.cachedProfiles = result
        }
        return result
    }

    public func allProfiles() -> [GameProfile] {
        state.withLock { $0.cachedProfiles }
    }

    public func profile(forID id: String) -> GameProfile? {
        state.withLock {
            $0.cachedProfiles.first { $0.id.caseInsensitiveCompare(id) == .orderedSame }
        }
    }

    public func profile(matching query: String) -> GameProfile? {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return nil }
        let profiles = allProfiles()
        if let exactID = profiles.first(where: { $0.id.caseInsensitiveCompare(q) == .orderedSame }) {
            return exactID
        }
        if let exactName = profiles.first(where: { $0.name.caseInsensitiveCompare(q) == .orderedSame }) {
            return exactName
        }
        // A purely numeric query is a Steam App ID and nothing else. Falling through to the
        // substring pass would make `launch 0` resolve to "DiRT Rally 2.0" — and App ID 0 is
        // the sentinel on every profile generated from a user-picked .exe, so a wrong match
        // here launches an arbitrary game.
        if let appID = Int(q) {
            return appID > 0 ? profiles.first(where: { $0.steamAppId == appID }) : nil
        }
        if let exactExe = profiles.first(where: { $0.executableName.caseInsensitiveCompare(q) == .orderedSame }) {
            return exactExe
        }
        let lower = q.lowercased()
        return profiles.first(where: {
            $0.name.lowercased().contains(lower) || $0.id.lowercased().contains(lower)
        })
    }

    /// Saves or updates a game profile JSON in the user's `Games/` directory.
    public func saveProfile(_ profile: GameProfile) throws -> URL {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(profile)
        let fileURL = directoryURL.appendingPathComponent("\(profile.id).json")
        try data.write(to: fileURL, options: .atomic)
        reload()
        return fileURL
    }

    /// Generates and persists a new `GameProfile` from a user-selected Windows `.exe` file ("Add game" action).
    @discardableResult
    public func addGameFromExecutable(
        executableURL: URL,
        customName: String? = nil,
        steamAppId: Int = 0,
        telemetrySource: TelemetrySourceType = .none,
        defaultPreset: String = "F1 25 — Direct Drive (8 Nm)",
        rendererChoice: RendererChoice = .d3dmetal
    ) throws -> GameProfile {
        let exeName = executableURL.lastPathComponent
        let baseName = executableURL.deletingPathExtension().lastPathComponent
        let inferredName: String
        if let customName, !customName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            inferredName = customName.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            let parentName = executableURL.deletingLastPathComponent().lastPathComponent
            let genericFolders: Set<String> = ["bin", "win64", "x64", "binaries", "shipping", "common", "drive_c"]
            if !parentName.isEmpty && !genericFolders.contains(parentName.lowercased()) {
                inferredName = parentName
            } else {
                inferredName = baseName
            }
        }

        let profile = GameProfile(
            name: inferredName,
            steamAppId: steamAppId,
            executableName: exeName,
            launchMethod: .runtime,
            telemetrySource: telemetrySource,
            defaultPreset: defaultPreset,
            rendererChoice: rendererChoice,
            knownIssues: [],
            antiCheatFlag: false
        )
        _ = try saveProfile(profile)
        return profile
    }

    // MARK: - Per-Game Settings (Preset & Renderer)

    public func settings(for profile: GameProfile) -> PerGameSettings {
        state.withLock {
            if let existing = $0.perGameSettings[profile.id] {
                return existing
            }
            return PerGameSettings(
                gameId: profile.id,
                activePreset: profile.defaultPreset,
                preferredRenderer: profile.rendererChoice
            )
        }
    }

    public func updateSettings(
        for gameId: String,
        activePreset: String? = nil,
        preferredRenderer: RendererChoice? = nil
    ) {
        let baseProfile = profile(forID: gameId)
        state.withLock {
            var current = $0.perGameSettings[gameId] ?? PerGameSettings(
                gameId: gameId,
                activePreset: baseProfile?.defaultPreset ?? "F1 25 — Direct Drive (8 Nm)",
                preferredRenderer: baseProfile?.rendererChoice ?? .d3dmetal
            )
            if let activePreset {
                current.activePreset = activePreset
            }
            if let preferredRenderer {
                current.preferredRenderer = preferredRenderer
            }
            $0.perGameSettings[gameId] = current
        }
        saveSettings()

        // Also update the profile JSON on disk so the user's preferred renderer and preset persist in the profile file.
        if var updatedProfile = baseProfile {
            if let activePreset {
                updatedProfile.defaultPreset = activePreset
            }
            if let preferredRenderer {
                updatedProfile.rendererChoice = preferredRenderer
            }
            _ = try? saveProfile(updatedProfile)
        }
    }

    private func loadSettings() {
        guard let data = try? Data(contentsOf: settingsFileURL),
              let decoded = try? JSONDecoder().decode([String: PerGameSettings].self, from: data) else {
            return
        }
        state.withLock {
            $0.perGameSettings = decoded
        }
    }

    private func saveSettings() {
        let snapshot = state.withLock { $0.perGameSettings }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(snapshot) {
            try? data.write(to: settingsFileURL, options: .atomic)
        }
    }

    public static func loadProfilesFromDirectory(_ dir: URL) -> [GameProfile] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let decoder = JSONDecoder()
        var loaded: [GameProfile] = []
        let sortedItems = items.sorted { $0.lastPathComponent < $1.lastPathComponent }
        for url in sortedItems {
            guard url.pathExtension.lowercased() == "json",
                  !url.lastPathComponent.hasPrefix("_") else {
                continue
            }
            if let data = try? Data(contentsOf: url),
               let profile = try? decoder.decode(GameProfile.self, from: data) {
                loaded.append(profile)
            }
        }
        return loaded
    }
}
