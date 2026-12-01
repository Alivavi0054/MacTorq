import Foundation

/// Sign-in state of the Steam client inside a runtime prefix.
///
/// Derived entirely from `config/loginusers.vdf`, which Steam writes itself. MacTorq reads
/// only the account and persona names and the `MostRecent` flag — never a password, and never
/// a session token. There is deliberately no credential path anywhere in MacTorq:
///
/// - The Steam client has no login CLI. `steam.exe -login <user> <pass>` was removed years
///   ago and never worked with Steam Guard.
/// - `steamcmd` does accept `+login`, but it is a separate dedicated-server tool, still
///   requires interactive Steam Guard, and is not a supported way to install normal games.
/// - Collecting a user's Steam password in a third-party app is the shape of a phishing
///   attack regardless of intent, and would put their account at risk.
///
/// So MacTorq launches Valve's own client for sign-in and observes the result.
public struct SteamLoginState: Equatable, Sendable {
    public var isSignedIn: Bool
    /// Display name of the most recent account, when Steam has recorded one.
    public var personaName: String?
    /// Steam account login name, when recorded.
    public var accountName: String?

    public init(isSignedIn: Bool, personaName: String? = nil, accountName: String? = nil) {
        self.isSignedIn = isSignedIn
        self.personaName = personaName
        self.accountName = accountName
    }

    public static let notSignedIn = SteamLoginState(isSignedIn: false)

    /// Short description for the Setup tab.
    public var summary: String {
        guard isSignedIn else { return "Not signed in" }
        if let name = personaName ?? accountName {
            return "Signed in as \(name)"
        }
        return "Signed in"
    }
}

/// Reads Steam client state out of a runtime prefix.
public enum SteamClient {

    /// `config/loginusers.vdf`, relative to the Steam install inside a prefix.
    public static func loginUsersURL(in prefix: RuntimePrefix) -> URL {
        prefix.steamDirectoryURL.appendingPathComponent("config/loginusers.vdf")
    }

    public static func libraryFoldersURL(in prefix: RuntimePrefix) -> URL {
        prefix.steamDirectoryURL.appendingPathComponent("config/libraryfolders.vdf")
    }

    /// Whether the full client is in place, not just the installer's bootstrapper.
    ///
    /// `SteamSetup.exe /S` leaves only `steam.exe`; the first run downloads `steamclient64.dll`
    /// and writes `config/config.vdf` plus the `SteamPath`/`ActiveProcess` registry keys that
    /// Steamworks games read to find the client.
    public static func isBootstrapped(in prefix: RuntimePrefix) -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: prefix.steamDirectoryURL.appendingPathComponent("steamclient64.dll").path)
            && fm.fileExists(atPath: prefix.steamDirectoryURL.appendingPathComponent("config/config.vdf").path)
    }

    /// Reads the sign-in state from `loginusers.vdf`.
    public static func loginState(in prefix: RuntimePrefix) -> SteamLoginState {
        guard let text = try? String(contentsOf: loginUsersURL(in: prefix), encoding: .utf8) else {
            return .notSignedIn
        }
        return parseLoginUsers(text)
    }

    /// Parses Valve's KeyValues `loginusers.vdf`.
    ///
    /// Shape, with the 17-digit SteamID64 as the block key:
    ///
    ///     "users"
    ///     {
    ///         "76561198000000000"
    ///         {
    ///             "AccountName"  "someone"
    ///             "PersonaName"  "Someone"
    ///             "MostRecent"   "1"
    ///         }
    ///     }
    ///
    /// Prefers the `MostRecent` block, falling back to the first account present — a user who
    /// signed in once and then signed out still has a block, but `MostRecent` is what Steam
    /// will actually resume, so it is the honest thing to report.
    public static func parseLoginUsers(_ text: String) -> SteamLoginState {
        var blocks: [(id: String, fields: [String: String])] = []
        var currentID: String?
        var currentFields: [String: String] = [:]
        var depth = 0

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line == "{" {
                depth += 1
                continue
            }
            if line == "}" {
                // Closing a user block: commit it.
                if depth == 2, let id = currentID {
                    blocks.append((id, currentFields))
                    currentID = nil
                    currentFields = [:]
                }
                depth = max(0, depth - 1)
                continue
            }

            let parts = line.split(separator: "\"", omittingEmptySubsequences: false)
            // A bare quoted key on its own line opens a block: ["", key, ""].
            if parts.count == 3, depth == 1 {
                let key = String(parts[1])
                if key.count == 17, key.allSatisfy(\.isNumber) {
                    currentID = key
                    currentFields = [:]
                }
                continue
            }
            // A key/value pair: ["", key, whitespace, value, ""].
            if parts.count >= 4, depth == 2, currentID != nil {
                currentFields[String(parts[1]).lowercased()] = String(parts[3])
            }
        }

        guard !blocks.isEmpty else { return .notSignedIn }
        let chosen = blocks.first(where: { $0.fields["mostrecent"] == "1" }) ?? blocks[0]
        return SteamLoginState(
            isSignedIn: true,
            personaName: chosen.fields["personaname"],
            accountName: chosen.fields["accountname"]
        )
    }

    /// Steam App IDs that appear as installed in the prefix's `steamapps` directory.
    public static func installedAppIDs(in prefix: RuntimePrefix) -> Set<Int> {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: prefix.steamAppsURL.path) else {
            return []
        }
        var ids: Set<Int> = []
        for name in entries where name.hasPrefix("appmanifest_") && name.hasSuffix(".acf") {
            let middle = name.dropFirst("appmanifest_".count).dropLast(".acf".count)
            if let id = Int(middle) { ids.insert(id) }
        }
        return ids
    }

    // MARK: - Downloads

    /// An in-progress Steam download or update for one app.
    public struct Download: Equatable, Sendable {
        public var appID: Int
        /// 0...1, or nil when Steam has not recorded a size yet.
        public var fraction: Double?
    }

    /// Bit 2 of `StateFlags` is "fully installed"; a manifest whose flags are exactly 4 is a
    /// finished install. Anything else with a size to fetch is queued, downloading or staging.
    static let stateFullyInstalled = 4

    /// Reads one `appmanifest_<appid>.acf` and reports whether Steam is still fetching it.
    ///
    /// Steam rewrites the manifest's byte counters only on state changes, so they lag a running
    /// download badly (59% in the file while the client showed 85%). When `measureStaging` is
    /// set, progress is instead measured from what is physically staged in
    /// `steamapps/downloading/<appid>` against `BytesToStage`. That walks every staged file
    /// (~50,000 for F1 25, ~0.3 s), so callers must keep it off the main thread.
    public static func download(
        appID: Int,
        in steamAppsURL: URL,
        measureStaging: Bool
    ) -> Download? {
        let manifestURL = steamAppsURL.appendingPathComponent("appmanifest_\(appID).acf")
        guard let text = try? String(contentsOf: manifestURL, encoding: .utf8) else { return nil }
        let fields = manifestFields(text)
        guard let flags = fields["stateflags"].flatMap(Int.init), flags != stateFullyInstalled else {
            return nil
        }

        func ratio(_ done: String, _ total: String) -> Double? {
            guard let d = fields[done].flatMap(Double.init),
                  let t = fields[total].flatMap(Double.init), t > 0 else { return nil }
            return min(d / t, 1)
        }

        var fraction = ratio("bytesstaged", "bytestostage") ?? ratio("bytesdownloaded", "bytestodownload")
        if measureStaging,
           let total = fields["bytestostage"].flatMap(Double.init), total > 0 {
            let staging = steamAppsURL.appendingPathComponent("downloading/\(appID)")
            if let staged = allocatedBytes(under: staging) {
                // Never report 100% while Steam still says "not installed".
                fraction = min(max(staged / total, fraction ?? 0), 0.99)
            }
        }
        return Download(appID: appID, fraction: fraction)
    }

    /// Names and modification times of every app manifest, so a caller can tell cheaply when
    /// Steam has started, finished or removed an install.
    public static func manifestSignature(in steamAppsURL: URL) -> String {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: steamAppsURL.path) else { return "" }
        return names.filter { $0.hasPrefix("appmanifest_") }.sorted().map { name -> String in
            let date = (try? fm.attributesOfItem(atPath: steamAppsURL.appendingPathComponent(name).path))?[.modificationDate] as? Date
            return "\(name)@\(date?.timeIntervalSince1970 ?? 0)"
        }.joined(separator: ",")
    }

    /// Top-level `"key" "value"` pairs of an app manifest, keys lowercased.
    static func manifestFields(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for line in text.components(separatedBy: .newlines) {
            let parts = line.split(separator: "\"", omittingEmptySubsequences: false)
            if parts.count >= 4 {
                let key = parts[1].lowercased()
                if result[key] == nil { result[key] = String(parts[3]) }
            }
        }
        return result
    }

    private static func allocatedBytes(under directory: URL) -> Double? {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        guard let walker = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: keys) else {
            return nil
        }
        var total = 0.0
        for case let url as URL in walker {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            total += Double(values.totalFileAllocatedSize ?? 0)
        }
        return total
    }
}
