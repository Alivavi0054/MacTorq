import Foundation

/// How a Steam game is started.
public enum SteamLaunchMode: String, Codable, CaseIterable, Sendable {
    /// Through Steam when the background Steam client is signed in, directly otherwise.
    case automatic
    /// Run the game's own executable; no Steam client at all. Works for DRM-free games.
    case direct
    /// Start the Steam client hidden (`-silent`) and let it launch the game, which is what
    /// games using Steam DRM or Steamworks need.
    case steam

    public var displayName: String {
        switch self {
        case .automatic: return "Automatic"
        case .direct: return "Direct (no Steam)"
        case .steam: return "Through Steam (hidden)"
        }
    }
}

/// One game in MacTorq's library: anything owned on Steam, installed in the Windows
/// environment, or added by hand — racing or not.
public struct LibraryEntry: Identifiable, Equatable, Sendable {
    public enum Source: String, Sendable {
        case steam
        case custom
    }

    /// `steam-<appid>` for Steam titles without a racing profile, else the profile's ID.
    public var id: String
    public var appID: Int
    public var name: String
    public var source: Source
    /// In the signed-in account's Steam library. False when signed out or not owned.
    public var isOwned: Bool
    public var installed: InstalledSteamApp?
    public var info: SteamAppInfo?
    /// The racing profile for this game, with its force-feedback setup state.
    public var racing: DiscoveredGame?
    /// Launched by MacTorq and not yet seen to quit.
    public var launched: Bool = false

    public init(
        id: String,
        appID: Int,
        name: String,
        source: Source,
        isOwned: Bool,
        installed: InstalledSteamApp? = nil,
        info: SteamAppInfo? = nil,
        racing: DiscoveredGame? = nil
    ) {
        self.id = id
        self.appID = appID
        self.name = name
        self.source = source
        self.isOwned = isOwned
        self.installed = installed
        self.info = info
        self.racing = racing
    }

    public static func steamID(appID: Int) -> String { "steam-\(appID)" }

    /// Support packages Steam installs next to games (redistributables, runtimes, Proton).
    /// They have app manifests like games do, but are not something to play.
    public static let nonGameAppIDs: Set<Int> = [
        228980,                                       // Steamworks Common Redistributables
        1070560, 1391110, 1628350, 2180100, 3658110,  // Steam Linux Runtime 1.0 / 2.0 / 3.0 / 4.0
        961940, 1054830, 1113280, 1245040, 1420170, 1493710, 1580130, 1887720, 2348590, 2805730, // Proton
    ]

    public var isRacing: Bool { racing != nil }

    public var isInstalled: Bool {
        if let racing, racing.executableURL != nil { return true }
        return installed?.isFullyInstalled == true
    }

    public var isRunning: Bool { launched || racing?.status == .running }

    public var isBlockedByAntiCheat: Bool { racing?.status == .notSupported }

    /// Size on disk once installed, else the approximate download size.
    public var sizeBytes: Int64? {
        if let size = installed?.sizeOnDisk, size > 0 { return size }
        return info?.approximateSizeBytes
    }

    public var installDirectoryURL: URL? {
        racing?.installDirectoryURL ?? installed?.installDirectoryURL
    }

    /// The profile used for per-game settings (renderer, preset). Steam games without a
    /// racing profile get a transient one keyed by `id`.
    public var settingsProfile: GameProfile {
        if let racing { return racing.profile }
        return GameProfile(
            id: id,
            name: name,
            steamAppId: appID,
            executableName: info?.preferredLaunchOption.map { URL(fileURLWithPath: $0.executable).lastPathComponent } ?? "",
            launchMethod: .runtime,
            telemetrySource: .none,
            defaultPreset: "",
            rendererChoice: .d3dmetal)
    }

    /// Merges the owned Steam library, what is installed in the Windows environment, and the
    /// racing profiles into one list.
    ///
    /// - Owned games always appear, installed or not.
    /// - Installed Steam games appear even if not in the owned list (signed out, or shared
    ///   through Family Sharing).
    /// - Racing profiles match by App ID and enrich the Steam entry. Unowned racing titles
    ///   still appear, marked not owned, so the Racing view keeps showing what MacTorq
    ///   supports. Custom (`.exe`) profiles appear as their own entries.
    public static func build(
        owned: [SteamAppInfo]?,
        installed: [InstalledSteamApp],
        racing: [DiscoveredGame]
    ) -> [LibraryEntry] {
        var byAppID: [Int: LibraryEntry] = [:]
        let ownedIDs = Set(owned?.map(\.appID) ?? [])

        for info in owned ?? [] where !nonGameAppIDs.contains(info.appID) {
            byAppID[info.appID] = LibraryEntry(
                id: steamID(appID: info.appID), appID: info.appID, name: info.name,
                source: .steam, isOwned: true, info: info)
        }

        for app in installed where !nonGameAppIDs.contains(app.appID) {
            if var entry = byAppID[app.appID] {
                // Prefer a fully installed copy if the same app shows up in two libraries.
                if entry.installed == nil || (!(entry.installed!.isFullyInstalled) && app.isFullyInstalled) {
                    entry.installed = app
                }
                byAppID[app.appID] = entry
            } else {
                byAppID[app.appID] = LibraryEntry(
                    id: steamID(appID: app.appID), appID: app.appID, name: app.name,
                    source: .steam, isOwned: ownedIDs.contains(app.appID), installed: app)
            }
        }

        var custom: [LibraryEntry] = []
        for game in racing {
            let appID = game.profile.steamAppId
            guard appID > 0 else {
                custom.append(LibraryEntry(
                    id: game.profile.id, appID: 0, name: game.profile.name,
                    source: .custom, isOwned: true, racing: game))
                continue
            }
            if var entry = byAppID[appID] {
                entry.id = game.profile.id
                entry.racing = game
                byAppID[appID] = entry
            } else {
                byAppID[appID] = LibraryEntry(
                    id: game.profile.id, appID: appID, name: game.profile.name,
                    source: .steam, isOwned: owned == nil ? false : ownedIDs.contains(appID), racing: game)
            }
        }

        return (Array(byAppID.values) + custom).sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }
}

/// The owned-games list from the last successful library sync, so the library shows
/// instantly at launch instead of waiting on Steam.
public final class SteamLibraryCache: @unchecked Sendable {
    public let fileURL: URL

    private struct Payload: Codable {
        var account: String
        var updatedAt: Date
        var games: [SteamAppInfo]
    }

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            self.fileURL = support.appendingPathComponent("MacTorq/Library/steam-owned-games.json")
        }
    }

    /// Cached games for `account`, ignoring a cache written for a different account.
    public func load(account: String) -> (games: [SteamAppInfo], updatedAt: Date)? {
        guard let data = try? Data(contentsOf: fileURL),
              let payload = try? Self.decoder.decode(Payload.self, from: data),
              payload.account.caseInsensitiveCompare(account) == .orderedSame else { return nil }
        return (payload.games, payload.updatedAt)
    }

    public func save(_ games: [SteamAppInfo], account: String, at date: Date = Date()) {
        let payload = Payload(account: account, updatedAt: date, games: games)
        guard let data = try? Self.encoder.encode(payload) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }

    public func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }

    /// App info for one game from the cache, regardless of account.
    public func info(appID: Int) -> SteamAppInfo? {
        guard let data = try? Data(contentsOf: fileURL),
              let payload = try? Self.decoder.decode(Payload.self, from: data) else { return nil }
        return payload.games.first { $0.appID == appID }
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}
