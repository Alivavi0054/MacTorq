import Foundation

/// High-level coordinator managing Windows runtimes (`SikarugirRuntime` primary, `CrossOverRuntime` fallback),
/// automated unattended setup, game library discovery, proxy injection, and launch orchestration.
public final class RuntimeManager: @unchecked Sendable {

    public let sikarugirRuntime: SikarugirRuntime
    public let crossOverRuntime: CrossOverRuntime
    public let profileStore: GameProfileStore
    public let scanner: LibraryScanner
    /// Valve's command-line client: in-app Steam sign-in, the owned library, and downloads.
    public let steamCMD: SteamCMD
    public let libraryCache: SteamLibraryCache

    private struct State: Sendable {
        var preferredRuntimeID: String = "sikarugir"
        var runningGameIDs: Set<String> = []
        var launchedAt: [String: Date] = [:]
        var antiCheatFailedGameIDs: Set<String> = []
        var antiCheatLogsByGameID: [String: [String]] = [:]
        /// Executable names of launched games that have no racing profile, so
        /// `reconcileRunningGames` can tell when they quit.
        var launchedExecutables: [String: String] = [:]
    }
    private let state = Locked(State())

    /// Verified replacement DLLs (`GameProfile.dllPatches`), in Application Support.
    public var dllPatchCacheDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("MacTorq/Cache/DLLPatches", isDirectory: true)
    }

    public init(
        sikarugirRuntime: SikarugirRuntime = SikarugirRuntime(),
        crossOverRuntime: CrossOverRuntime = CrossOverRuntime(),
        profileStore: GameProfileStore = GameProfileStore(),
        scanner: LibraryScanner = LibraryScanner(),
        steamCMD: SteamCMD = SteamCMD(),
        libraryCache: SteamLibraryCache = SteamLibraryCache()
    ) {
        self.sikarugirRuntime = sikarugirRuntime
        self.crossOverRuntime = crossOverRuntime
        self.profileStore = profileStore
        self.scanner = scanner
        self.steamCMD = steamCMD
        self.libraryCache = libraryCache
    }

    // MARK: - Active Runtime Selection

    public var allRuntimes: [any WindowsRuntime] {
        [sikarugirRuntime, crossOverRuntime]
    }

    public var activeRuntime: any WindowsRuntime {
        let id = state.withLock { $0.preferredRuntimeID }
        if id == crossOverRuntime.id {
            return crossOverRuntime
        }
        return sikarugirRuntime
    }

    public func setPreferredRuntime(id: String) {
        state.withLock {
            $0.preferredRuntimeID = id
        }
        logInfo(.runtime, "Active Windows runtime set to '\(id)'")
    }

    public func discoverAllPrefixes() -> [RuntimePrefix] {
        var prefixes = sikarugirRuntime.discoverPrefixes()
        prefixes.append(contentsOf: crossOverRuntime.discoverPrefixes())
        return prefixes
    }

    // MARK: - Library Scanning

    public func scanLibrary() -> [DiscoveredGame] {
        let prefixes = discoverAllPrefixes()
        let (running, failed) = state.withLock { ($0.runningGameIDs, $0.antiCheatFailedGameIDs) }
        return scanner.scan(
            profileStore: profileStore,
            prefixes: prefixes,
            runningGameIDs: running,
            antiCheatFailedGameIDs: failed
        )
    }

    public func antiCheatLogs(for gameId: String) -> [String] {
        state.withLock { $0.antiCheatLogsByGameID[gameId] ?? [] }
    }

    // MARK: - Unattended Automated Setup Pipeline

    public struct SetupSummary: Equatable, Sendable {
        public var runtimeName: String
        public var steamPrefix: RuntimePrefix
        public var configuredGames: [String]
        public var optimalRenderers: [String: RendererChoice]
        public var stepsCompleted: [String]

        public init(
            runtimeName: String,
            steamPrefix: RuntimePrefix,
            configuredGames: [String],
            optimalRenderers: [String: RendererChoice],
            stepsCompleted: [String]
        ) {
            self.runtimeName = runtimeName
            self.steamPrefix = steamPrefix
            self.configuredGames = configuredGames
            self.optimalRenderers = optimalRenderers
            self.stepsCompleted = stepsCompleted
        }
    }

    /// Runs the complete unattended setup pipeline end-to-end without requiring user intervention:
    /// 1. Ensures Rosetta 2 and Sikarugir are installed (or falls back to CrossOver if explicitly selected).
    /// 2. Creates or updates a Windows 11 64-bit Steam wrapper and installs the `MacTorqDI` proxy + `EnableHidraw`.
    /// 3. Scans the local and runtime Steam libraries for installed racing games.
    /// 4. Configures each installed supported game (proxy DLLs, `dinput8` override, `winebus` `EnableHidraw`,
    ///    `d3dmetal` -> `dxmt` renderer probing).
    @discardableResult
    public func runUnattendedSetup(
        installMissingHostDependencies: Bool = true,
        progress: (@Sendable (String) -> Void)? = nil
    ) throws -> SetupSummary {
        var steps: [String] = []
        let runtime = activeRuntime

        let recordStep: @Sendable (String) -> Void = { msg in
            progress?(msg)
            logInfo(.setup, msg)
        }

        if installMissingHostDependencies {
            try runtime.ensureDependenciesInstalled(progress: recordStep)
            steps.append("Verified Rosetta 2 and \(runtime.displayName) runtime")
        }

        let steamPrefix = try runtime.ensureSteamWrapper(progress: recordStep)
        steps.append("Provisioned Windows 11 64-bit Steam wrapper (\(steamPrefix.name)) at \(steamPrefix.prefixURL.path)")

        let discovered = scanLibrary()
        var configuredGames: [String] = []
        var optimalRenderers: [String: RendererChoice] = [:]

        for game in discovered {
            guard !game.profile.isBlockedByAntiCheat else {
                continue
            }

            // Probe optimal renderer (d3dmetal first, fallback to dxmt) for every supported profile
            let probe = runtime.selectAndConfigureRenderer(
                preferred: game.activeRenderer,
                for: game.profile,
                in: steamPrefix
            )
            optimalRenderers[game.profile.id] = probe.selectedRenderer

            if game.executableURL != nil {
                // One game's failure must not abort an unattended run for every other title.
                do {
                    try setupDiscoveredGame(game, defaultPrefix: steamPrefix, progress: recordStep)
                    configuredGames.append(game.profile.name)
                    steps.append("Configured \(game.profile.name) (optimal renderer: \(probe.selectedRenderer.rawValue))")
                } catch {
                    let message = "\(game.profile.name) needs attention: \(error.localizedDescription)"
                    recordStep(message)
                    steps.append(message)
                }
            }
        }

        // SteamCMD is how MacTorq signs in, lists the library and downloads games, so the
        // Steam window never has to open. A failure here leaves the runtime usable (installed
        // games still launch), so it is reported rather than failing the whole setup.
        if installMissingHostDependencies, runtime is SikarugirRuntime, sikarugirRuntime.allowsNetworkDownloads {
            do {
                try steamCMD.ensureInstalled(progress: recordStep)
                steps.append("Installed Valve's SteamCMD for in-app sign-in and downloads")
            } catch {
                let message = "SteamCMD needs attention: \(error.localizedDescription)"
                recordStep(message)
                steps.append(message)
            }
        }

        return SetupSummary(
            runtimeName: runtime.displayName,
            steamPrefix: steamPrefix,
            configuredGames: configuredGames,
            optimalRenderers: optimalRenderers,
            stepsCompleted: steps
        )
    }

    /// Automatically configures a single discovered game (MacTorqDI proxy, DLL overrides, winebus hidraw,
    /// and renderer selection).
    public func setupDiscoveredGame(
        _ game: DiscoveredGame,
        defaultPrefix: RuntimePrefix? = nil,
        progress: (@Sendable (String) -> Void)? = nil
    ) throws {
        if game.profile.isBlockedByAntiCheat {
            let logs = [
                "[MacTorq Anti-Cheat Policy] '\(game.profile.name)' uses unsupported kernel-level anti-cheat. Setup halted."
            ]
            state.withLock {
                $0.antiCheatFailedGameIDs.insert(game.profile.id)
                $0.antiCheatLogsByGameID[game.profile.id] = logs
            }
            throw RuntimeError.antiCheatNotSupported(gameName: game.profile.name, capturedLogs: logs)
        }

        let runtime = activeRuntime
        let targetPrefix: RuntimePrefix
        if let prefixURL = game.prefixURL,
           let matched = discoverAllPrefixes().first(where: { $0.prefixURL == prefixURL }) {
            targetPrefix = matched
        } else if let defaultPrefix {
            targetPrefix = defaultPrefix
        } else {
            targetPrefix = try runtime.ensureSteamWrapper(progress: progress)
        }

        progress?("Installing MacTorqDI proxy and wheel hidraw rules for \(game.profile.name)...")
        _ = try runtime.installProxy(into: targetPrefix, gameExecutableURL: game.executableURL)

        let probe = runtime.selectAndConfigureRenderer(
            preferred: game.activeRenderer,
            for: game.profile,
            in: targetPrefix
        )
        progress?(probe.logMessage)

        for patch in game.profile.dllPatches {
            progress?("Installing \(patch.fileName) fix for \(game.profile.name)...")
            let dll = try patch.cachedDLL(in: dllPatchCacheDirectory, progress: progress)
            try patch.install(dll, intoPrefix: targetPrefix.prefixURL, forExecutable: game.profile.executableName)
            logInfo(.setup, "Installed \(patch.fileName) (\(patch.sha256.prefix(12))) for \(game.profile.executableName) in \(targetPrefix.name)")
        }
    }

    /// True when `data` starts with the DOS `MZ` signature every Windows PE image carries.
    public static func isWindowsExecutable(_ data: Data) -> Bool {
        data.count >= 2 && data[data.startIndex] == 0x4D && data[data.startIndex + 1] == 0x5A
    }

    public static func isZIPArchive(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        let i = data.startIndex
        return data[i] == 0x50 && data[i + 1] == 0x4B && data[i + 2] == 0x03 && data[i + 3] == 0x04
    }

    /// True when the file at `url` exists and is a Windows PE image.
    public static func isWindowsExecutable(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 2) else { return false }
        return isWindowsExecutable(head)
    }

    // MARK: - Steam Client

    /// Prefix whose Steam client MacTorq drives, preferring one that already has Steam.
    public func steamPrefix() -> RuntimePrefix? {
        let prefixes = discoverAllPrefixes()
        return prefixes.first(where: { $0.steamInstalled }) ?? prefixes.first
    }

    /// Sign-in state of the Steam client in the active prefix.
    public func steamLoginState() -> SteamLoginState {
        guard let prefix = steamPrefix() else { return .notSignedIn }
        return SteamClient.loginState(in: prefix)
    }

    /// Opens the Windows Steam client's own sign-in window, once, so games that use Steam
    /// DRM can start. MacTorq's own sign-in (SteamCMD) covers the library and downloads; this
    /// is only for the background client those games talk to. After it, MacTorq always starts
    /// the client hidden.
    public func openSteamForSignIn() throws {
        guard let prefix = steamPrefix(), let sikarugir = activeRuntime as? SikarugirRuntime else {
            throw RuntimeError.runtimeNotInstalled(
                runtimeName: activeRuntime.displayName,
                reason: "No Windows environment with Steam is provisioned yet. Run setup first.")
        }
        try sikarugir.openSteam(inWrapper: prefix.bundleURL)
    }

    // MARK: - Launch Pipeline

    public func launchGame(matching query: String) throws -> GameLaunchResult {
        guard let profile = profileStore.profile(matching: query) else {
            throw RuntimeError.launchFailed("No game profile found matching '\(query)'.")
        }
        return try launchGame(profile: profile)
    }

    public func launchGame(profile: GameProfile) throws -> GameLaunchResult {
        // 1. Strict Anti-Cheat Policy check before any setup or launch
        if profile.isBlockedByAntiCheat {
            let logs = [
                "[MacTorq Anti-Cheat Policy] Launch halted for '\(profile.name)' (Steam App ID \(profile.steamAppId)): kernel-level anti-cheat cannot run under macOS/Wine.",
                "Status marked as: Not supported."
            ] + profile.knownIssues
            state.withLock {
                $0.antiCheatFailedGameIDs.insert(profile.id)
                $0.antiCheatLogsByGameID[profile.id] = logs
            }
            logError(.runtime, "Halting execution for '\(profile.name)': Not supported due to anti-cheat.")
            throw RuntimeError.antiCheatNotSupported(gameName: profile.name, capturedLogs: logs)
        }

        let discoveredList = scanLibrary()
        let discovered = discoveredList.first(where: { $0.profile.id == profile.id })
            ?? DiscoveredGame(profile: profile, status: .notInstalled)

        let runtime = activeRuntime
        let prefix = try runtime.ensureSteamWrapper(progress: nil)

        // Automatically run per-game setup if game executable is present
        if discovered.executableURL != nil {
            try setupDiscoveredGame(discovered, defaultPrefix: prefix)
        }

        if let failure = Self.launchRequirementFailure(
            for: profile, executableURL: discovered.executableURL, in: prefix) {
            logError(.runtime, "Not launching \(profile.name): \(failure)")
            throw RuntimeError.launchFailed(failure)
        }

        let settings = profileStore.settings(for: profile)
        do {
            let result = try runtime.launchGame(
                profile: profile,
                executableURL: discovered.executableURL,
                in: prefix,
                preferredRenderer: settings.preferredRenderer
            )
            state.withLock {
                $0.runningGameIDs.insert(profile.id)
                $0.launchedAt[profile.id] = Date()
            }
            return result
        } catch let RuntimeError.antiCheatNotSupported(gameName, logs) {
            state.withLock {
                $0.antiCheatFailedGameIDs.insert(profile.id)
                $0.antiCheatLogsByGameID[profile.id] = logs
                $0.runningGameIDs.remove(profile.id)
            }
            throw RuntimeError.antiCheatNotSupported(gameName: gameName, capturedLogs: logs)
        }
    }

    /// Why a game with mandatory fixes (`dllPatches`, `needsSteamInBackground`) cannot start
    /// yet, or nil when it can. Such a game is never started half-configured: without its DLL
    /// it crashes mid-load, and through Steam's launch option it hits an anti-cheat launcher
    /// that cannot run under Wine.
    public static func launchRequirementFailure(
        for profile: GameProfile,
        executableURL: URL?,
        in prefix: RuntimePrefix
    ) -> String? {
        guard profile.needsSteamInBackground || !profile.dllPatches.isEmpty else { return nil }
        guard executableURL != nil else {
            return "\(profile.executableName) was not found. Install \(profile.name) in MacTorq first; it can only be started from its executable, not through Steam's launcher."
        }
        for patch in profile.dllPatches
        where !patch.isInstalled(inPrefix: prefix.prefixURL, forExecutable: profile.executableName) {
            return "The required \(patch.fileName) fix is not installed in \(prefix.name). Check your internet connection and press Play again so MacTorq can download and verify it."
        }
        if profile.needsSteamInBackground,
           !(prefix.steamInstalled && SteamClient.loginState(in: prefix).isSignedIn) {
            return "\(profile.name) needs Steam running in the background. In Setup, press Connect on Steam Background Service and sign in once, then press Play again."
        }
        return nil
    }

    public func markGameStopped(id: String) {
        state.withLock {
            $0.runningGameIDs.remove(id)
            $0.launchedAt[id] = nil
            $0.launchedExecutables[id] = nil
        }
    }

    /// Records a launch of a game without a racing profile.
    func markGameRunning(id: String, executableName: String) {
        state.withLock {
            $0.runningGameIDs.insert(id)
            $0.launchedAt[id] = Date()
            $0.launchedExecutables[id] = executableName
        }
    }

    public var runningGameIDs: Set<String> {
        state.withLock { $0.runningGameIDs }
    }

    /// Clears "running" for games whose executable is no longer alive, so a card does not stay
    /// stuck on Running (with Play disabled) after the user quits the game.
    ///
    /// Wine processes carry their Windows command line (`C:\...\F1_25.exe`) in the process
    /// table, so a case-insensitive match on the executable name finds them. A grace period
    /// covers launches that go through Steam, where the game process appears seconds later.
    /// Returns true when anything changed.
    @discardableResult
    public func reconcileRunningGames(
        processCommandLines: [String]? = nil,
        gracePeriod: TimeInterval = 90,
        now: Date = Date()
    ) -> Bool {
        let (running, launched) = state.withLock { ($0.runningGameIDs, $0.launchedAt) }
        guard !running.isEmpty else { return false }
        let commandLines = (processCommandLines ?? Self.currentProcessCommandLines()).map { $0.lowercased() }
        var stopped: [String] = []
        for id in running {
            if let start = launched[id], now.timeIntervalSince(start) < gracePeriod { continue }
            let exeName = profileStore.allProfiles().first(where: { $0.id == id })?.executableName
                ?? state.withLock { $0.launchedExecutables[id] }
            guard let exe = exeName?.lowercased(), !exe.isEmpty else {
                stopped.append(id)
                continue
            }
            if !commandLines.contains(where: { $0.contains(exe) }) {
                stopped.append(id)
            }
        }
        for id in stopped {
            logInfo(.runtime, "Game '\(id)' is no longer running")
            markGameStopped(id: id)
        }
        return !stopped.isEmpty
    }

    /// Test hook: marks a game running as if it had been launched at `launchedAt`.
    public func markGameRunningForTesting(id: String, launchedAt: Date) {
        state.withLock {
            $0.runningGameIDs.insert(id)
            $0.launchedAt[id] = launchedAt
        }
    }

    static func currentProcessCommandLines() -> [String] {
        let ps = Process()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-axo", "command="]
        let pipe = Pipe()
        ps.standardOutput = pipe
        ps.standardError = FileHandle.nullDevice
        guard (try? ps.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        ps.waitUntilExit()
        return String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
    }
}
