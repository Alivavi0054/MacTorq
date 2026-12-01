import Foundation

/// How MacTorq launches a racing title.
public enum LaunchMethod: String, Codable, CaseIterable, Sendable {
    case native
    case runtime

    public var displayName: String {
        switch self {
        case .native:  return "Native macOS"
        case .runtime: return "Windows Runtime"
        }
    }
}

/// Telemetry parser source identifier for a game profile.
public enum TelemetrySourceType: String, Codable, CaseIterable, Sendable {
    case f1
    case ac
    case beamng
    case none

    public var displayName: String {
        switch self {
        case .f1:     return "F1 25 UDP (:20777)"
        case .ac:     return "Assetto Corsa SHM"
        case .beamng: return "BeamNG UDP (:4444)"
        case .none:   return "DirectInput FFB Only"
        }
    }

    /// Maps the profile telemetry source to the engine's `TelemetryGame` when applicable.
    public var telemetryGame: TelemetryGame? {
        switch self {
        case .f1:     return .f1_25
        case .ac:     return .assettoCorsa
        case .beamng: return .beamNG
        case .none:   return nil
        }
    }
}

/// Graphics translation backend inside the Windows runtime wrapper.
public enum RendererChoice: String, Codable, CaseIterable, Sendable {
    case d3dmetal
    case dxmt
    case dxvk

    public var displayName: String {
        switch self {
        case .d3dmetal: return "D3DMetal"
        case .dxmt:     return "DXMT"
        case .dxvk:     return "DXVK"
        }
    }
}

/// Installation and readiness status of a game in the MacTorq Library.
public enum GameStatus: String, Codable, CaseIterable, Sendable {
    case notInstalled = "Not installed"
    case needsSetup   = "Needs setup"
    case ready        = "Ready"
    case running      = "Running"
    case notSupported = "Not supported"
}

/// Modular JSON schema defining a racing game in MacTorq's Game Library.
public struct GameProfile: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var steamAppId: Int
    public var executableName: String
    public var launchMethod: LaunchMethod
    public var telemetrySource: TelemetrySourceType
    public var defaultPreset: String
    public var rendererChoice: RendererChoice
    public var knownIssues: [String]
    public var antiCheatFlag: Bool
    /// Replacement DLLs installed into the prefix and enabled for `executableName` only.
    public var dllPatches: [NativeDLLPatch]
    /// Start the Steam client hidden before running `executableName` directly. For games whose
    /// Steam launch option is an anti-cheat bootstrapper that cannot run under Wine but whose
    /// executable still needs the client for Steamworks.
    public var needsSteamInBackground: Bool

    public init(
        id: String? = nil,
        name: String,
        steamAppId: Int,
        executableName: String,
        launchMethod: LaunchMethod = .runtime,
        telemetrySource: TelemetrySourceType = .none,
        defaultPreset: String = "F1 25 — Direct Drive (8 Nm)",
        rendererChoice: RendererChoice = .d3dmetal,
        knownIssues: [String] = [],
        antiCheatFlag: Bool = false,
        dllPatches: [NativeDLLPatch] = [],
        needsSteamInBackground: Bool = false
    ) {
        self.id = id ?? Self.makeSlug(from: name, steamAppId: steamAppId)
        self.name = name
        self.steamAppId = steamAppId
        self.executableName = executableName
        self.launchMethod = launchMethod
        self.telemetrySource = telemetrySource
        self.defaultPreset = defaultPreset
        self.rendererChoice = rendererChoice
        self.knownIssues = knownIssues
        self.antiCheatFlag = antiCheatFlag
        self.dllPatches = dllPatches
        self.needsSteamInBackground = needsSteamInBackground
    }

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case steamAppId
        case executableName
        case launchMethod
        case telemetrySource
        case defaultPreset
        case rendererChoice
        case knownIssues
        case antiCheatFlag
        case dllPatches
        case needsSteamInBackground
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let name = try container.decode(String.self, forKey: .name)
        let steamAppId = (try? container.decode(Int.self, forKey: .steamAppId)) ?? 0
        self.id = (try? container.decode(String.self, forKey: .id))
            ?? Self.makeSlug(from: name, steamAppId: steamAppId)
        self.name = name
        self.steamAppId = steamAppId
        self.executableName = try container.decode(String.self, forKey: .executableName)
        self.launchMethod = (try? container.decode(LaunchMethod.self, forKey: .launchMethod)) ?? .runtime
        self.telemetrySource = (try? container.decode(TelemetrySourceType.self, forKey: .telemetrySource)) ?? .none
        self.defaultPreset = (try? container.decode(String.self, forKey: .defaultPreset)) ?? "F1 25 — Direct Drive (8 Nm)"
        self.rendererChoice = (try? container.decode(RendererChoice.self, forKey: .rendererChoice)) ?? .d3dmetal

        if let issuesArray = try? container.decode([String].self, forKey: .knownIssues) {
            self.knownIssues = issuesArray
        } else if let singleIssue = try? container.decode(String.self, forKey: .knownIssues), !singleIssue.isEmpty {
            self.knownIssues = [singleIssue]
        } else {
            self.knownIssues = []
        }

        if let boolFlag = try? container.decode(Bool.self, forKey: .antiCheatFlag) {
            self.antiCheatFlag = boolFlag
        } else if let strFlag = try? container.decode(String.self, forKey: .antiCheatFlag) {
            let normalized = strFlag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            self.antiCheatFlag = !(normalized.isEmpty || normalized == "none" || normalized == "false" || normalized == "supported")
        } else {
            self.antiCheatFlag = false
        }

        self.dllPatches = (try? container.decodeIfPresent([NativeDLLPatch].self, forKey: .dllPatches)) ?? []
        self.needsSteamInBackground = (try? container.decodeIfPresent(Bool.self, forKey: .needsSteamInBackground)) ?? false
    }

    /// Whether this game is blocked by kernel-level anti-cheat on macOS/Wine.
    public var isBlockedByAntiCheat: Bool {
        antiCheatFlag
    }

    public static func makeSlug(from name: String, steamAppId: Int) -> String {
        let cleaned = name.lowercased()
            .replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if !cleaned.isEmpty { return cleaned }
        return "game-\(steamAppId)"
    }
}

/// Per-game user overrides persisted across launches.
public struct PerGameSettings: Codable, Equatable, Sendable {
    public var gameId: String
    public var activePreset: String
    public var preferredRenderer: RendererChoice

    public init(gameId: String, activePreset: String, preferredRenderer: RendererChoice) {
        self.gameId = gameId
        self.activePreset = activePreset
        self.preferredRenderer = preferredRenderer
    }
}

/// Discovered state of a game profile combined with on-disk installation and runtime status.
public struct DiscoveredGame: Identifiable, Equatable, Sendable {
    public var profile: GameProfile
    public var status: GameStatus
    public var executableURL: URL?
    public var installDirectoryURL: URL?
    public var prefixURL: URL?
    public var proxyInstalled: Bool
    public var activePreset: String
    public var activeRenderer: RendererChoice
    public var statusDetail: String
    /// Set while Steam is downloading or updating this game; the value is the last known
    /// fraction (nil if Steam has not recorded a size yet).
    public var steamDownload: SteamClient.Download?

    public var id: String { profile.id }

    public init(
        profile: GameProfile,
        status: GameStatus,
        executableURL: URL? = nil,
        installDirectoryURL: URL? = nil,
        prefixURL: URL? = nil,
        proxyInstalled: Bool = false,
        activePreset: String? = nil,
        activeRenderer: RendererChoice? = nil,
        statusDetail: String = "",
        steamDownload: SteamClient.Download? = nil
    ) {
        self.profile = profile
        self.status = status
        self.executableURL = executableURL
        self.installDirectoryURL = installDirectoryURL
        self.prefixURL = prefixURL
        self.proxyInstalled = proxyInstalled
        self.activePreset = activePreset ?? profile.defaultPreset
        self.activeRenderer = activeRenderer ?? profile.rendererChoice
        self.statusDetail = statusDetail
        self.steamDownload = steamDownload
    }
}
