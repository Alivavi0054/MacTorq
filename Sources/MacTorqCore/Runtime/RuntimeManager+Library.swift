import Foundation

/// The whole-library side of the runtime: every Steam game on the account (not only racing
/// titles), installed and launched without the Steam window.
extension RuntimeManager {

    // MARK: - Detecting installs

    /// Every Steam app installed in any Windows environment MacTorq knows about, including
    /// extra library folders listed in `libraryfolders.vdf`.
    public func installedSteamApps() -> [InstalledSteamApp] {
        var seen: Set<Int> = []
        var result: [InstalledSteamApp] = []
        for prefix in discoverAllPrefixes() {
            for steamApps in LibraryScanner.expandSteamLibraryFolders(rootSteamAppsURL: prefix.steamAppsURL) {
                for app in InstalledSteamApp.scan(steamAppsURL: steamApps) where !seen.contains(app.appID) {
                    seen.insert(app.appID)
                    result.append(app)
                }
            }
        }
        return result
    }

    /// The merged library: owned games (from the cache of the last sync), installed games,
    /// racing profiles and custom executables.
    public func buildLibrary(owned: [SteamAppInfo]?) -> [LibraryEntry] {
        var entries = LibraryEntry.build(owned: owned, installed: installedSteamApps(), racing: scanLibrary())
        let running = runningGameIDs
        for index in entries.indices where running.contains(entries[index].id) {
            entries[index].launched = true
        }
        return entries
    }

    // MARK: - Installing

    /// Downloads a Steam game's Windows build into the Windows environment with SteamCMD,
    /// then registers it so the Steam client (when used for DRM) sees it as installed.
    public func installSteamGame(
        appID: Int,
        name: String,
        account: SteamAccount,
        cancellation: SteamCMDCancellation,
        progress: @escaping @Sendable (SteamCMDOutput.InstallProgress) -> Void,
        status: (@Sendable (String) -> Void)? = nil
    ) throws {
        let prefix: RuntimePrefix
        if let existing = steamPrefix() {
            prefix = existing
        } else {
            status?("Setting up the Windows environment first...")
            prefix = try activeRuntime.ensureSteamWrapper(progress: status)
        }
        if !steamCMD.isInstalled {
            status?("Installing SteamCMD...")
            try steamCMD.ensureInstalled(progress: status)
        }

        var info = libraryCache.info(appID: appID)
        if info?.installDir == nil {
            status?("Reading game details...")
            info = (try? steamCMD.fetchAppInfo(appIDs: [appID], account: account))?.first ?? info
        }
        let installDir = info?.installDir ?? Self.folderName(for: name, appID: appID)
        let directory = prefix.steamAppsURL.appendingPathComponent("common/\(installDir)", isDirectory: true)

        logInfo(.runtime, "Installing \(name) (\(appID)) into \(directory.path)")
        try steamCMD.installApp(
            appID: appID,
            into: directory,
            account: account,
            cancellation: cancellation,
            progress: progress,
            status: status)

        try registerInstall(appID: appID, name: name, installDir: installDir, directory: directory, in: prefix)
        if let option = info?.preferredLaunchOption {
            Self.writeSteamAppIDFile(appID: appID, executable: directory.appendingPathComponent(option.executable))
        }
        logInfo(.runtime, "Installed \(name) (\(appID))")
    }

    /// Places the app manifest where the Steam client looks for it.
    ///
    /// With `force_install_dir`, SteamCMD writes the manifest inside the game folder
    /// (`<game>/steamapps/appmanifest_<id>.acf`). Copying it to the Steam library's own
    /// `steamapps` (with `installdir` pointing at the game folder) makes the install visible
    /// to MacTorq's scanner and to the Steam client. A minimal manifest is written when
    /// SteamCMD left none.
    func registerInstall(appID: Int, name: String, installDir: String, directory: URL, in prefix: RuntimePrefix) throws {
        let fm = FileManager.default
        let source = directory.appendingPathComponent("steamapps/appmanifest_\(appID).acf")
        let destination = prefix.steamAppsURL.appendingPathComponent("appmanifest_\(appID).acf")
        try fm.createDirectory(at: prefix.steamAppsURL, withIntermediateDirectories: true)

        var text = (try? String(contentsOf: source, encoding: .utf8))
            ?? Self.minimalManifest(appID: appID, name: name, installDir: installDir)
        text = Self.settingManifestValue(text, key: "installdir", value: installDir)
        text = Self.settingManifestValue(text, key: "StateFlags", value: String(SteamClient.stateFullyInstalled))
        try text.write(to: destination, atomically: true, encoding: .utf8)
    }

    public static func minimalManifest(appID: Int, name: String, installDir: String) -> String {
        let clean = name.replacingOccurrences(of: "\"", with: "")
        return """
            "AppState"
            {
            \t"appid"\t\t"\(appID)"
            \t"Universe"\t\t"1"
            \t"name"\t\t"\(clean)"
            \t"StateFlags"\t\t"4"
            \t"installdir"\t\t"\(installDir)"
            }

            """
    }

    /// Replaces the value of a top-level `"key" "value"` line, or inserts one after `{`.
    public static func settingManifestValue(_ text: String, key: String, value: String) -> String {
        var lines = text.components(separatedBy: "\n")
        for index in lines.indices {
            let parts = lines[index].split(separator: "\"", omittingEmptySubsequences: false)
            if parts.count >= 4, parts[1].caseInsensitiveCompare(key) == .orderedSame {
                let indent = lines[index].prefix { $0 == "\t" || $0 == " " }
                lines[index] = "\(indent)\"\(parts[1])\"\t\t\"\(value)\""
                return lines.joined(separator: "\n")
            }
        }
        if let open = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "{" }) {
            lines.insert("\t\"\(key)\"\t\t\"\(value)\"", at: open + 1)
        }
        return lines.joined(separator: "\n")
    }

    /// A folder name for a game whose app info gave none.
    public static func folderName(for name: String, appID: Int) -> String {
        let cleaned = name.unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0) || $0 == " " || $0 == "-" || $0 == "_"
        }
        let folder = String(String.UnicodeScalarView(cleaned)).trimmingCharacters(in: .whitespaces)
        return folder.isEmpty ? "app_\(appID)" : folder
    }

    /// `steam_appid.txt` next to the executable lets Steamworks identify the game when it is
    /// started directly rather than by the Steam client.
    static func writeSteamAppIDFile(appID: Int, executable: URL) {
        let file = executable.deletingLastPathComponent().appendingPathComponent("steam_appid.txt")
        guard !FileManager.default.fileExists(atPath: file.path) else { return }
        try? "\(appID)".write(to: file, atomically: true, encoding: .utf8)
    }

    // MARK: - Uninstalling

    /// Deletes a Steam game's files and manifest from the Windows environment.
    public func uninstallSteamGame(_ entry: LibraryEntry) throws {
        guard entry.appID > 0, let directory = entry.installDirectoryURL else {
            throw RuntimeError.gameNotInstalled(gameName: entry.name)
        }
        let fm = FileManager.default
        // Only ever delete inside a steamapps/common folder of a known prefix.
        let allowedRoots = discoverAllPrefixes().flatMap {
            LibraryScanner.expandSteamLibraryFolders(rootSteamAppsURL: $0.steamAppsURL)
        }
        let standardized = directory.standardizedFileURL.path
        guard let steamApps = allowedRoots.first(where: {
            standardized.hasPrefix($0.appendingPathComponent("common").standardizedFileURL.path + "/")
        }) else {
            throw RuntimeError.launchFailed("Refusing to delete \(directory.path): it is not inside a Steam library.")
        }
        if fm.fileExists(atPath: directory.path) {
            try fm.removeItem(at: directory)
        }
        try? fm.removeItem(at: steamApps.appendingPathComponent("appmanifest_\(entry.appID).acf"))
        logInfo(.runtime, "Uninstalled \(entry.name) (\(entry.appID))")
    }

    // MARK: - Launching

    /// Starts any library game.
    ///
    /// Racing titles go through the force-feedback pipeline (`launchGame(profile:)`). Other
    /// Steam games start either through the Steam client running hidden — needed for games
    /// that use Steam DRM — or directly from their executable.
    public func launchLibraryEntry(_ entry: LibraryEntry, mode: SteamLaunchMode) throws -> GameLaunchResult {
        if let racing = entry.racing {
            return try launchGame(profile: racing.profile)
        }
        guard entry.isInstalled, let installDir = entry.installDirectoryURL else {
            throw RuntimeError.gameNotInstalled(gameName: entry.name)
        }
        guard let prefix = steamPrefix(), prefix.runtimeID == sikarugirRuntime.id else {
            throw RuntimeError.runtimeNotInstalled(
                runtimeName: sikarugirRuntime.displayName,
                reason: "The Windows environment is not set up yet. Run setup first.")
        }

        // Steam's own launch options name the executable; fall back to the most likely
        // .exe in the folder when app info is unavailable (offline, or a non-owned install).
        let info = entry.info ?? libraryCache.info(appID: entry.appID)
        let option = info?.preferredLaunchOption
        let executable = option.map { installDir.appendingPathComponent($0.executable) }
            ?? Self.guessExecutable(in: installDir)

        let clientSignedIn = prefix.steamInstalled && SteamClient.loginState(in: prefix).isSignedIn
        let viaSteam: Bool
        switch mode {
        case .steam: viaSteam = true
        case .direct: viaSteam = false
        case .automatic:
            // Started without the client, a Steamworks game only gets as far as "Failed to
            // initialize the Steamworks SDK". Say what fixes it instead.
            if !clientSignedIn, Self.usesSteamworks(installDir) {
                throw RuntimeError.launchFailed("""
                    \(entry.name) needs Steam running in the background. In Setup, press Connect on \
                    Steam Background Service and sign in once, then press Play again.
                    """)
            }
            viaSteam = clientSignedIn || executable == nil
        }
        if viaSteam && !prefix.steamInstalled {
            throw RuntimeError.launchFailed("The Steam client is not installed in the Windows environment. Run setup again.")
        }

        let profile = entry.settingsProfile
        let settings = profileStore.settings(for: profile)
        let probe = sikarugirRuntime.selectAndConfigureRenderer(
            preferred: settings.preferredRenderer, for: profile, in: prefix)
        // Keep wheels and pads working through DirectInput in every game, not just racers.
        _ = try? sikarugirRuntime.installProxy(into: prefix, gameExecutableURL: executable)

        let script: String
        if viaSteam {
            script = SikarugirRuntime.steamLaunchScript(appID: entry.appID)
        } else {
            guard let executable,
                  let exePath = SikarugirRuntime.windowsPath(for: executable, in: prefix) else {
                throw RuntimeError.launchFailed("Could not find \(entry.name)'s executable in \(installDir.path).")
            }
            let workingURL = option.flatMap { $0.workingDirectory.isEmpty ? nil : installDir.appendingPathComponent($0.workingDirectory) }
                ?? executable.deletingLastPathComponent()
            let workingPath = SikarugirRuntime.windowsPath(for: workingURL, in: prefix) ?? exePath
            Self.writeSteamAppIDFile(appID: entry.appID, executable: executable)
            script = SikarugirRuntime.directLaunchScript(
                executableWindowsPath: exePath,
                workingDirectoryWindowsPath: workingPath,
                arguments: option?.arguments ?? "")
        }

        let pid = try sikarugirRuntime.runLaunchScript(
            script, name: "launch_\(entry.appID)", in: prefix, renderer: probe.selectedRenderer)
        markGameRunning(id: entry.id, executableName: executable?.lastPathComponent ?? "steam.exe")
        logInfo(.runtime, "Launched \(entry.name) \(viaSteam ? "through hidden Steam" : "directly") (\(probe.selectedRenderer.rawValue))")
        return GameLaunchResult(
            gameId: entry.id,
            gameName: entry.name,
            status: .running,
            selectedRenderer: probe.selectedRenderer,
            processIdentifier: pid,
            capturedLogs: [probe.logMessage],
            message: "Launched \(entry.name) using \(probe.selectedRenderer.displayName).")
    }

    /// The most likely game executable in a folder, for installs without app info.
    ///
    /// Installers, crash reporters, redistributables and anti-cheat helpers are skipped;
    /// among the rest the largest wins, which is the game binary far more often than not.
    public static func guessExecutable(in directory: URL) -> URL? {
        let skip = ["unins", "setup", "install", "crash", "redist", "vcredist", "vc_redist", "dxsetup",
                    "dotnet", "directx", "easyanticheat", "battleye", "report", "helper", "updater", "cefprocess"]
        var best: (url: URL, size: Int)?
        let keys: [URLResourceKey] = [.fileSizeKey, .isSymbolicLinkKey]
        guard let walker = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return nil }
        for case let url as URL in walker {
            if walker.level > 3 { walker.skipDescendants(); continue }
            guard url.pathExtension.lowercased() == "exe" else { continue }
            let lower = url.lastPathComponent.lowercased()
            if skip.contains(where: { lower.contains($0) }) { continue }
            let size = (try? url.resourceValues(forKeys: Set(keys)))?.fileSize ?? 0
            // Prefer shallower files when sizes are close: the top-level exe is usually the game.
            let weighted = size / max(1, walker.level)
            if best == nil || weighted > best!.size { best = (url, weighted) }
        }
        return best?.url
    }

    /// Whether a game ships Valve's `steam_api(64).dll`, so it cannot start without the client.
    ///
    /// Deep enough for Unreal's `Engine/Binaries/ThirdParty/Steamworks/<ver>/Win64` layout.
    public static func usesSteamworks(_ directory: URL) -> Bool {
        guard let walker = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: [], options: [.skipsHiddenFiles]) else { return false }
        for case let url as URL in walker {
            if walker.level > 8 { walker.skipDescendants(); continue }
            let name = url.lastPathComponent.lowercased()
            if name == "steam_api64.dll" || name == "steam_api.dll" { return true }
        }
        return false
    }
}
