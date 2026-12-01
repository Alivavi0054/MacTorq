import Foundation

/// One way Steam can start an app, from `config/launch/<n>` in its app info.
public struct SteamLaunchOption: Codable, Equatable, Sendable {
    /// Path relative to the install directory, with forward slashes.
    public var executable: String
    public var arguments: String
    /// Relative to the install directory; empty means the executable's own directory.
    public var workingDirectory: String
    /// Steam's `type` (`default`, `option1`, `none`, …); empty when absent.
    public var type: String
    public var description: String
    /// Operating systems this option is for (`windows`, `macos`, `linux`); empty means any.
    public var osList: [String]
    /// `32` / `64` when the option is pinned to an architecture.
    public var osArch: String
    /// A beta branch this option belongs to; MacTorq installs the default branch only.
    public var betaKey: String

    public init(
        executable: String,
        arguments: String = "",
        workingDirectory: String = "",
        type: String = "",
        description: String = "",
        osList: [String] = [],
        osArch: String = "",
        betaKey: String = ""
    ) {
        self.executable = executable
        self.arguments = arguments
        self.workingDirectory = workingDirectory
        self.type = type
        self.description = description
        self.osList = osList
        self.osArch = osArch
        self.betaKey = betaKey
    }

    var runsOnWindows: Bool { osList.isEmpty || osList.contains("windows") }
}

/// What MacTorq keeps about a Steam app: enough to list it, install it into the Windows
/// environment, and start it without the Steam client.
public struct SteamAppInfo: Codable, Equatable, Identifiable, Sendable {
    public var id: Int { appID }
    public var appID: Int
    public var name: String
    /// Steam's `common/type`, lowercased: `game`, `dlc`, `tool`, `application`, `demo`, …
    public var type: String
    public var osList: [String]
    /// `config/installdir` — the folder name under `steamapps/common`.
    public var installDir: String?
    public var launchOptions: [SteamLaunchOption]
    /// Approximate download size of the Windows depots, when app info lists one.
    public var approximateSizeBytes: Int64?

    public init(
        appID: Int,
        name: String,
        type: String = "game",
        osList: [String] = ["windows"],
        installDir: String? = nil,
        launchOptions: [SteamLaunchOption] = [],
        approximateSizeBytes: Int64? = nil
    ) {
        self.appID = appID
        self.name = name
        self.type = type
        self.osList = osList
        self.installDir = installDir
        self.launchOptions = launchOptions
        self.approximateSizeBytes = approximateSizeBytes
    }

    /// Whether this is something a person would call a game in their library.
    ///
    /// Licences also grant DLC, soundtracks, dedicated servers, SDKs and the Steam client
    /// itself (app 7); listing those as games would bury the real library.
    public var isGame: Bool { type == "game" }

    /// Whether a Windows build exists. An empty `oslist` is how older titles say "Windows".
    public var hasWindowsBuild: Bool { osList.isEmpty || osList.contains("windows") }

    /// The launch option MacTorq uses to start the game directly.
    ///
    /// Preference order: Windows options on the default branch; a `default` (or untyped)
    /// option over the alternatives Steam shows in its "Play" menu; 64-bit over 32-bit; then
    /// file order, which is the order Steam itself offers them. Editors, VR modes and
    /// `none`-typed entries are only used when nothing else exists.
    public var preferredLaunchOption: SteamLaunchOption? {
        let candidates = launchOptions.filter { $0.runsOnWindows && $0.betaKey.isEmpty && !$0.executable.isEmpty }
        let pool = candidates.isEmpty ? launchOptions.filter { $0.runsOnWindows && !$0.executable.isEmpty } : candidates
        func rank(_ option: SteamLaunchOption) -> Int {
            var score = 0
            switch option.type.lowercased() {
            case "", "default": score += 0
            case "none", "editor", "vr", "server", "openvr", "othervr", "osvr": score += 20
            default: score += 10
            }
            if option.osArch == "64" { score -= 1 }
            if option.osArch == "32" { score += 1 }
            return score
        }
        return pool.enumerated()
            .min { lhs, rhs in
                let (a, b) = (rank(lhs.element), rank(rhs.element))
                return a == b ? lhs.offset < rhs.offset : a < b
            }?
            .element
    }

    /// Steam's public header art. Newer titles moved it under `store_item_assets`, which also
    /// serves older ones, so that path is tried first.
    public var headerImageURLs: [URL] {
        Self.headerImageURLs(appID: appID)
    }

    public static func headerImageURLs(appID: Int) -> [URL] {
        guard appID > 0 else { return [] }
        return [
            "https://shared.akamai.steamstatic.com/store_item_assets/steam/apps/\(appID)/header.jpg",
            "https://cdn.akamai.steamstatic.com/steam/apps/\(appID)/header.jpg",
        ].compactMap(URL.init(string:))
    }

    // MARK: - From app info

    /// Builds an app from one `app_info_print` block (the object keyed by the App ID).
    public init?(appID: Int, appInfo kv: KeyValues) {
        guard let common = kv["common"], let name = common["name"]?.string, !name.isEmpty else { return nil }
        self.appID = appID
        self.name = name
        self.type = (common["type"]?.string ?? "").lowercased()
        self.osList = Self.splitList(common["oslist"]?.string)
        self.installDir = kv[path: "config", "installdir"]?.string.flatMap { $0.isEmpty ? nil : $0 }

        self.launchOptions = (kv[path: "config", "launch"]?.children ?? []).compactMap { entry in
            let option = entry.value
            guard let exe = option["executable"]?.string else { return nil }
            return SteamLaunchOption(
                executable: Self.normalizeRelativePath(exe),
                arguments: option["arguments"]?.string ?? "",
                workingDirectory: Self.normalizeRelativePath(option["workingdir"]?.string ?? ""),
                type: option["type"]?.string ?? "",
                description: option["description"]?.string ?? "",
                osList: Self.splitList(option[path: "config", "oslist"]?.string),
                osArch: option[path: "config", "osarch"]?.string ?? "",
                betaKey: option[path: "config", "betakey"]?.string ?? "")
        }

        // Sum the base-game Windows depots. DLC depots (`dlcappid`), optional language packs
        // and other platforms are excluded, so this approximates what an install fetches.
        var total: Int64 = 0
        for depot in kv["depots"]?.children ?? [] where Int(depot.key) != nil {
            let d = depot.value
            if d["dlcappid"] != nil || d["sharedinstall"]?.string == "1" { continue }
            let os = Self.splitList(d[path: "config", "oslist"]?.string)
            if !os.isEmpty && !os.contains("windows") { continue }
            if let lang = d[path: "config", "language"]?.string, !lang.isEmpty, lang != "english" { continue }
            if let size = d["maxsize"]?.string.flatMap({ Int64($0) }) { total += size }
        }
        self.approximateSizeBytes = total > 0 ? total : nil
    }

    static func splitList(_ raw: String?) -> [String] {
        (raw ?? "").lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// `bin\win64\game.exe` → `bin/win64/game.exe`, without a leading `./` or slash.
    static func normalizeRelativePath(_ raw: String) -> String {
        var path = raw.replacingOccurrences(of: "\\", with: "/")
        while path.hasPrefix("./") { path.removeFirst(2) }
        while path.hasPrefix("/") { path.removeFirst() }
        return path
    }
}

/// A Steam app installed in a `steamapps` folder, read from its `appmanifest_<id>.acf`.
public struct InstalledSteamApp: Equatable, Sendable {
    public var appID: Int
    public var name: String
    public var installDirectoryURL: URL
    /// `StateFlags == 4`: fully installed and not mid-update.
    public var isFullyInstalled: Bool
    public var sizeOnDisk: Int64?

    public init(appID: Int, name: String, installDirectoryURL: URL, isFullyInstalled: Bool, sizeOnDisk: Int64? = nil) {
        self.appID = appID
        self.name = name
        self.installDirectoryURL = installDirectoryURL
        self.isFullyInstalled = isFullyInstalled
        self.sizeOnDisk = sizeOnDisk
    }

    /// Reads every app manifest in `steamAppsURL`.
    public static func scan(steamAppsURL: URL) -> [InstalledSteamApp] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: steamAppsURL.path) else { return [] }
        return names.filter { $0.hasPrefix("appmanifest_") && $0.hasSuffix(".acf") }.compactMap { name in
            let url = steamAppsURL.appendingPathComponent(name)
            guard let text = try? String(contentsOf: url, encoding: .utf8),
                  let state = (try? KeyValues.parse(text))?["AppState"],
                  let appID = state["appid"]?.int,
                  let installDir = state["installdir"]?.string, !installDir.isEmpty else { return nil }
            return InstalledSteamApp(
                appID: appID,
                name: state["name"]?.string ?? "App \(appID)",
                installDirectoryURL: steamAppsURL.appendingPathComponent("common/\(installDir)", isDirectory: true),
                isFullyInstalled: state["StateFlags"]?.int == SteamClient.stateFullyInstalled,
                sizeOnDisk: state["SizeOnDisk"]?.string.flatMap { Int64($0) })
        }
    }
}
