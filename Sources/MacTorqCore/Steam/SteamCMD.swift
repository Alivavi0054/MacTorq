import Foundation

/// The Steam account MacTorq is signed in with, through SteamCMD.
public struct SteamAccount: Codable, Equatable, Sendable {
    public var username: String
    /// 64-bit SteamID, when SteamCMD reported it.
    public var steamID64: String?

    public init(username: String, steamID64: String? = nil) {
        self.username = username
        self.steamID64 = steamID64
    }
}

/// Cancels a running SteamCMD operation from another thread.
public final class SteamCMDCancellation: @unchecked Sendable {
    private let flag = Locked(false)
    public init() {}
    public func cancel() { flag.set(true) }
    public var isCancelled: Bool { flag.value }
}

/// Valve's official command-line Steam client, which MacTorq uses so the Steam window never
/// has to open: it signs in (including Steam Guard), lists every licence on the account, and
/// downloads Windows builds of games straight into the Windows environment.
///
/// **Credentials.** The password the user types into MacTorq is handed to SteamCMD once,
/// over its terminal, in answer to its own `password:` prompt. It is never put on a command
/// line (where `ps` would show it), never logged, and never written to disk by MacTorq.
/// After a successful sign-in SteamCMD keeps its own login token in its `config` folder, and
/// later sessions sign in with the username alone. Signing out deletes that token.
///
/// **Isolation.** SteamCMD runs from `~/Library/Application Support/MacTorq/SteamCMD` with
/// `HOME` pointed inside that folder, so it can never touch a native Mac Steam install or
/// its sign-in.
///
/// SteamCMD's bootstrapper assumes it sits in a Mac app bundle and creates a sibling
/// `Frameworks -> MacOS/Frameworks` link in its *parent* folder
/// (`~/Library/Application Support/MacTorq/Frameworks`). The link dangles and is harmless.
///
/// SteamCMD allows one instance per installation (it locks its own directory), so every
/// session is serialized through `sessionLock`. Callers run these methods off the main thread.
public final class SteamCMD: @unchecked Sendable {

    /// Valve's official macOS SteamCMD bootstrapper.
    public static let downloadURL = "https://steamcdn-a.akamaihd.net/client/installer/steamcmd_osx.tar.gz"

    public let rootDirectory: URL
    private let sessionLock = NSLock()

    public init(rootDirectory: URL? = nil) {
        if let rootDirectory {
            self.rootDirectory = rootDirectory
        } else if let override = ProcessInfo.processInfo.environment["MACTORQ_STEAMCMD_DIR"] {
            self.rootDirectory = URL(fileURLWithPath: override, isDirectory: true)
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            self.rootDirectory = support.appendingPathComponent("MacTorq/SteamCMD", isDirectory: true)
        }
    }

    var scriptURL: URL { rootDirectory.appendingPathComponent("steamcmd.sh") }
    var homeURL: URL { rootDirectory.appendingPathComponent("home", isDirectory: true) }
    var accountFileURL: URL { rootDirectory.appendingPathComponent("mactorq-account.json") }

    public var isInstalled: Bool {
        FileManager.default.isExecutableFile(atPath: scriptURL.path)
    }

    // MARK: - Install

    /// Downloads and bootstraps SteamCMD if it is not already present.
    ///
    /// The first run updates itself (~40 MB), so this waits for the first prompt with a
    /// generous timeout. SteamCMD is an x86_64 binary and needs Rosetta 2 on Apple Silicon,
    /// which `SikarugirRuntime.ensureDependenciesInstalled` installs.
    public func ensureInstalled(progress: (@Sendable (String) -> Void)? = nil) throws {
        let fm = FileManager.default
        if !isInstalled {
            try fm.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
            let archive = rootDirectory.appendingPathComponent("steamcmd_osx.tar.gz")
            progress?("Downloading Valve's SteamCMD...")
            try SikarugirAssets.downloadFile(from: Self.downloadURL, to: archive, timeout: 300, progress: nil)
            defer { try? fm.removeItem(at: archive) }

            let tar = Process()
            tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            tar.arguments = ["-xzf", archive.path, "-C", rootDirectory.path]
            try tar.run()
            tar.waitUntilExit()
            guard tar.terminationStatus == 0, isInstalled else {
                throw RuntimeError.dependencyInstallationFailed(
                    step: "SteamCMD", detail: "steamcmd_osx.tar.gz did not expand to a runnable steamcmd.sh")
            }
            _ = try? Self.run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", rootDirectory.path])
        }

        // Bootstrap (or confirm) by starting it once and waiting for the console.
        progress?("Preparing SteamCMD (first run updates itself)...")
        try withConsole(timeout: 900) { _ in }
        progress?("SteamCMD ready.")
    }

    // MARK: - Account

    /// The account MacTorq last signed in with. SteamCMD itself holds the login token.
    public var savedAccount: SteamAccount? {
        guard let data = try? Data(contentsOf: accountFileURL) else { return nil }
        return try? JSONDecoder().decode(SteamAccount.self, from: data)
    }

    func saveAccount(_ account: SteamAccount?) {
        if let account, let data = try? JSONEncoder().encode(account) {
            try? data.write(to: accountFileURL, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: accountFileURL)
        }
    }

    /// Forgets the account and deletes SteamCMD's saved login token.
    public func signOut() {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        saveAccount(nil)
        let fm = FileManager.default
        for config in [
            rootDirectory.appendingPathComponent("config", isDirectory: true),
            homeURL.appendingPathComponent("Library/Application Support/Steam/config", isDirectory: true),
            homeURL.appendingPathComponent("Steam/config", isDirectory: true),
        ] {
            for name in ["config.vdf", "loginusers.vdf"] {
                try? fm.removeItem(at: config.appendingPathComponent(name))
            }
        }
        logInfo(.runtime, "Signed out of Steam; SteamCMD's saved login removed")
    }

    // MARK: - Sessions

    func makeConsole() -> SteamCMDConsole {
        try? FileManager.default.createDirectory(at: homeURL, withIntermediateDirectories: true)
        return SteamCMDConsole(
            executableURL: URL(fileURLWithPath: "/bin/bash"),
            arguments: [scriptURL.path],
            workingDirectory: rootDirectory,
            environment: ["HOME": homeURL.path, "TERM": "dumb"])
    }

    /// Runs `body` with a console that is sitting at its first `Steam>` prompt, then quits it.
    func withConsole<T>(timeout: TimeInterval = 300, _ body: (SteamCMDConsole) throws -> T) throws -> T {
        guard isInstalled else {
            throw RuntimeError.runtimeNotInstalled(runtimeName: "SteamCMD", reason: "Run setup to install it.")
        }
        sessionLock.lock()
        defer { sessionLock.unlock() }
        // Also across processes: the app and `mactorqctl` share this SteamCMD folder.
        let lockFD = open(rootDirectory.appendingPathComponent(".mactorq.lock").path, O_CREAT | O_RDWR, 0o644)
        if lockFD >= 0 { flock(lockFD, LOCK_EX) }
        defer { if lockFD >= 0 { close(lockFD) } }
        let console = makeConsole()
        console.onLine = { line in logDebug(.runtime, "steamcmd: \(line)") }
        try console.start()
        defer { console.shutdown() }
        guard console.waitForPrompt(timeout: timeout) != nil else {
            let tail = console.collected.suffix(600)
            throw RuntimeError.launchFailed("SteamCMD did not start. Output: \(tail)")
        }
        return try body(console)
    }

    /// Signs in with the saved login token. Throws `SteamCMDError.signInRequired` when the
    /// token is missing or expired; never prompts.
    func loginWithSavedToken(_ console: SteamCMDConsole, username: String) throws {
        console.mark()
        console.send("login \(Self.quoted(username))")
        let output = console.waitFor(timeout: 120) { text in
            switch SteamCMDOutput.loginSignal(in: text) {
            case .none: return SteamCMDOutput.endsAtPrompt(text)
            default: return true
            }
        } ?? console.collected
        switch SteamCMDOutput.loginSignal(in: output) {
        case .succeeded:
            _ = console.waitForPrompt(timeout: 60)
            return
        case .needsPassword, .needsGuardCode, .awaitingMobileConfirmation:
            // Abandon the prompt; the console is shut down by the caller.
            throw SteamCMDError.signInRequired
        case .failed(let reason):
            throw SteamCMDError.loginFailed(SteamCMDOutput.explainLoginFailure(reason))
        case .none:
            // No answer (timeout): never assume success, or the next command runs signed out.
            throw SteamCMDError.loginFailed("Steam did not confirm the sign-in. Check your connection and try again.")
        }
    }

    // MARK: - Library

    /// Every game on the account with a Windows build, with the details needed to install
    /// and launch it.
    public func fetchOwnedGames(
        account: SteamAccount,
        progress: (@Sendable (String) -> Void)? = nil
    ) throws -> [SteamAppInfo] {
        try withConsole { console in
            progress?("Signing in to Steam...")
            try loginWithSavedToken(console, username: account.username)

            progress?("Reading your Steam licences...")
            console.mark()
            console.send("licenses_print")
            guard let licences = console.waitForPrompt(timeout: 120) else {
                throw SteamCMDError.commandFailed("licenses_print did not finish")
            }
            let appIDs = SteamCMDOutput.licensedAppIDs(in: licences)
            // Every account has at least Steam's own licence; none means the output was not read.
            guard !appIDs.isEmpty else {
                throw SteamCMDError.commandFailed("Steam returned no licences; the library was left unchanged.")
            }
            logInfo(.runtime, "Steam account owns \(appIDs.count) app(s) across its licences")

            let infos = try appInfo(for: appIDs.sorted(), console: console, progress: progress)
            return infos.filter { $0.isGame && $0.hasWindowsBuild }
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
    }

    /// App info for specific apps. Works signed out (anonymous) for public app info.
    public func fetchAppInfo(appIDs: [Int], account: SteamAccount?) throws -> [SteamAppInfo] {
        try withConsole { console in
            if let account {
                try loginWithSavedToken(console, username: account.username)
            } else {
                console.mark()
                console.send("login anonymous")
                _ = console.waitForPrompt(timeout: 120)
            }
            return try appInfo(for: appIDs, console: console, progress: nil)
        }
    }

    private func appInfo(
        for appIDs: [Int],
        console: SteamCMDConsole,
        progress: (@Sendable (String) -> Void)?
    ) throws -> [SteamAppInfo] {
        guard !appIDs.isEmpty else { return [] }
        // Ask Steam for current app info first; without this, `app_info_print` can answer
        // "No app info for AppID … found" for anything not yet in SteamCMD's local cache.
        console.mark()
        console.send("app_info_update 1")
        _ = console.waitForPrompt(timeout: 300)

        var found: [Int: SteamAppInfo] = [:]
        var missing: [Int] = []
        for (index, id) in appIDs.enumerated() {
            if index % 25 == 0 {
                progress?("Reading game details (\(index + 1) of \(appIDs.count))...")
            }
            console.mark()
            console.send("app_info_print \(id)")
            guard let output = console.waitForPrompt(timeout: 60) else { continue }
            if let block = SteamCMDOutput.appInfoBlocks(in: output)[id] {
                if let info = SteamAppInfo(appID: id, appInfo: block) { found[id] = info }
            } else {
                missing.append(id)
            }
        }

        // One retry for apps whose info had not arrived yet.
        if !missing.isEmpty {
            for id in missing {
                console.mark()
                console.send("app_info_request \(id)")
                _ = console.waitForPrompt(timeout: 30)
            }
            Thread.sleep(forTimeInterval: 3)
            for id in missing {
                console.mark()
                console.send("app_info_print \(id)")
                if let output = console.waitForPrompt(timeout: 60),
                   let block = SteamCMDOutput.appInfoBlocks(in: output)[id],
                   let info = SteamAppInfo(appID: id, appInfo: block) {
                    found[id] = info
                }
            }
        }
        return appIDs.compactMap { found[$0] }
    }

    // MARK: - Installing games

    /// Downloads the Windows build of `appID` into `directory` (validating existing files),
    /// reporting progress as SteamCMD prints it.
    public func installApp(
        appID: Int,
        into directory: URL,
        account: SteamAccount,
        cancellation: SteamCMDCancellation,
        progress: @escaping @Sendable (SteamCMDOutput.InstallProgress) -> Void,
        status: (@Sendable (String) -> Void)? = nil
    ) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try withConsole { console in
            // Both must precede `login`: SteamCMD warns that a later force_install_dir is
            // ignored for the session.
            console.mark()
            console.send("@sSteamCmdForcePlatformType windows")
            _ = console.waitForPrompt(timeout: 30)
            console.mark()
            console.send("force_install_dir \(Self.quoted(directory.path))")
            _ = console.waitForPrompt(timeout: 30)

            status?("Signing in to Steam...")
            try loginWithSavedToken(console, username: account.username)

            status?("Starting download...")
            console.onLine = { line in
                if let update = SteamCMDOutput.installProgress(in: line) {
                    progress(update)
                } else {
                    logDebug(.runtime, "steamcmd: \(line)")
                }
            }
            console.mark()
            console.send("app_update \(appID) validate")

            // A large game can legitimately take many hours, so there is no overall timeout;
            // the loop ends on the prompt, an exit, or cancellation.
            var output: String?
            while output == nil {
                if cancellation.isCancelled {
                    console.terminate()
                    throw SteamCMDError.cancelled
                }
                output = console.waitForPrompt(timeout: 5, isCancelled: { cancellation.isCancelled })
                if output == nil && !console.isRunning { break }
            }
            let transcript = output ?? console.collected
            switch SteamCMDOutput.installResult(in: transcript, appID: appID) {
            case .succeeded:
                return
            case .failed(let reason):
                throw SteamCMDError.installFailed(reason)
            case .none:
                throw SteamCMDError.installFailed(
                    "SteamCMD stopped without reporting a result. \(transcript.suffix(400))")
            }
        }
    }

    // MARK: - Helpers

    /// Quotes an argument for SteamCMD's console parser.
    static func quoted(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\"", with: "") + "\""
    }

    @discardableResult
    static func run(_ executable: String, _ arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }
}

public enum SteamCMDError: Error, LocalizedError, Equatable {
    case signInRequired
    case loginFailed(String)
    case commandFailed(String)
    case installFailed(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .signInRequired: return "Sign in to Steam in MacTorq first."
        case .loginFailed(let reason): return reason
        case .commandFailed(let detail): return "SteamCMD: \(detail)"
        case .installFailed(let reason): return reason
        case .cancelled: return "Cancelled."
        }
    }
}
