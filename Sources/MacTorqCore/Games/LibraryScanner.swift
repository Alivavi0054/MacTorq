import Foundation

/// Scans macOS Steam libraries and Windows runtime prefixes to match installed racing games
/// against `GameProfile` definitions using Steam App IDs and primary executable filenames.
public final class LibraryScanner: @unchecked Sendable {

    public let macSteamAppsDirectories: [URL]
    public let prefixInstaller: CrossOverManager

    public init(
        macSteamAppsDirectories: [URL]? = nil,
        prefixInstaller: CrossOverManager = CrossOverManager()
    ) {
        if let macSteamAppsDirectories {
            self.macSteamAppsDirectories = macSteamAppsDirectories
        } else {
            let home = URL(fileURLWithPath: NSHomeDirectory())
            self.macSteamAppsDirectories = [
                home.appendingPathComponent("Library/Application Support/Steam/steamapps", isDirectory: true),
            ]
        }
        self.prefixInstaller = prefixInstaller
    }

    /// Scans all configured Steam directories and runtime prefixes, returning a `DiscoveredGame`
    /// for every profile in `profileStore`.
    public func scan(
        profileStore: GameProfileStore,
        prefixes: [RuntimePrefix],
        runningGameIDs: Set<String> = [],
        antiCheatFailedGameIDs: Set<String> = []
    ) -> [DiscoveredGame] {
        let profiles = profileStore.allProfiles()

        // Collect all steamapps directories: macOS native Steam + inside each runtime prefix
        var steamAppsDirs: [(steamAppsURL: URL, prefix: RuntimePrefix?)] = []
        for macSteam in macSteamAppsDirectories {
            for expanded in Self.expandSteamLibraryFolders(rootSteamAppsURL: macSteam) {
                steamAppsDirs.append((expanded, nil))
            }
        }
        for prefix in prefixes {
            let prefixSteamApps = prefix.steamAppsURL
            for expanded in Self.expandSteamLibraryFolders(rootSteamAppsURL: prefixSteamApps) {
                steamAppsDirs.append((expanded, prefix))
            }
        }

        let primaryPrefix = prefixes.first(where: { $0.steamInstalled }) ?? prefixes.first

        return profiles.map { profile in
            let userSettings = profileStore.settings(for: profile)

            // 1. Anti-cheat policy check first
            if profile.isBlockedByAntiCheat || antiCheatFailedGameIDs.contains(profile.id) {
                let reason = profile.knownIssues.first
                    ?? "Not supported due to kernel-level anti-cheat incompatibility on macOS/Wine."
                return DiscoveredGame(
                    profile: profile,
                    status: .notSupported,
                    executableURL: nil,
                    installDirectoryURL: nil,
                    prefixURL: primaryPrefix?.prefixURL,
                    proxyInstalled: primaryPrefix?.proxyInstalled ?? false,
                    activePreset: userSettings.activePreset,
                    activeRenderer: userSettings.preferredRenderer,
                    statusDetail: reason
                )
            }

            // 2. Locate installed game by Steam App ID manifest or executable filename
            var foundExeURL: URL?
            var foundInstallDirURL: URL?
            var matchedPrefix: RuntimePrefix? = primaryPrefix

            for (steamAppsURL, ownerPrefix) in steamAppsDirs {
                if let match = Self.locateGame(profile: profile, inSteamApps: steamAppsURL) {
                    foundExeURL = match.executableURL
                    foundInstallDirURL = match.installDirectoryURL
                    if let ownerPrefix {
                        matchedPrefix = ownerPrefix
                    }
                    break
                }
            }

            // Fallback: standalone (non-Steam) installs in the prefix's usual install roots.
            // Searching all of drive_c used to walk C:\windows and, through the Documents /
            // Downloads / Desktop symlinks, the user's own Mac folders — once per missing game.
            if foundExeURL == nil {
                search: for prefix in prefixes {
                    // Custom games store only an executable name, so they may live anywhere on
                    // C:; Steam titles installed outside Steam use the usual install roots.
                    let roots = profile.steamAppId == 0
                        ? Self.customGameRoots(in: prefix.driveCURL)
                        : Self.standaloneInstallRoots(in: prefix.driveCURL)
                    for root in roots {
                        if let exeURL = Self.findExecutable(named: profile.executableName, under: root, maxDepth: 3) {
                            foundExeURL = exeURL
                            foundInstallDirURL = exeURL.deletingLastPathComponent()
                            matchedPrefix = prefix
                            break search
                        }
                    }
                }
            }

            // 3. Running status check
            if runningGameIDs.contains(profile.id) {
                return DiscoveredGame(
                    profile: profile,
                    status: .running,
                    executableURL: foundExeURL,
                    installDirectoryURL: foundInstallDirURL,
                    prefixURL: matchedPrefix?.prefixURL,
                    proxyInstalled: matchedPrefix?.proxyInstalled ?? false,
                    activePreset: userSettings.activePreset,
                    activeRenderer: userSettings.preferredRenderer,
                    statusDetail: "Running via \(matchedPrefix?.name ?? "MacTorq")"
                )
            }

            // A download in progress, from the manifest alone (cheap). Live staged-byte
            // progress is measured separately off the main thread by the app.
            let download = profile.steamAppId > 0
                ? steamAppsDirs.lazy.compactMap {
                    SteamClient.download(appID: profile.steamAppId, in: $0.steamAppsURL, measureStaging: false)
                }.first
                : nil

            // 4. Not installed check
            guard let exeURL = foundExeURL else {
                if let download {
                    return DiscoveredGame(
                        profile: profile,
                        status: .notInstalled,
                        prefixURL: matchedPrefix?.prefixURL,
                        proxyInstalled: matchedPrefix?.proxyInstalled ?? false,
                        activePreset: userSettings.activePreset,
                        activeRenderer: userSettings.preferredRenderer,
                        statusDetail: "Downloading in Steam",
                        steamDownload: download
                    )
                }
                return DiscoveredGame(
                    profile: profile,
                    status: .notInstalled,
                    executableURL: nil,
                    installDirectoryURL: nil,
                    prefixURL: matchedPrefix?.prefixURL,
                    proxyInstalled: matchedPrefix?.proxyInstalled ?? false,
                    activePreset: userSettings.activePreset,
                    activeRenderer: userSettings.preferredRenderer,
                    statusDetail: "Install via Steam (App ID \(profile.steamAppId))"
                )
            }

            // 5. Check proxy readiness
            let isProxyReady: Bool
            if profile.launchMethod == .native {
                isProxyReady = true
            } else if let matchedPrefix {
                // "Proxy ready" means all three pieces are in place, not just the DLL:
                // without the `dinput8` override Wine loads its builtin instead, and without
                // `winebus` `EnableHidraw` the wheel is dropped before DirectInput sees it.
                // `CrossOverBottle.isReady` is exactly that conjunction.
                isProxyReady = prefixInstaller.inspectBottle(at: matchedPrefix.prefixURL).isReady
            } else {
                isProxyReady = false
            }

            let status: GameStatus = isProxyReady ? .ready : .needsSetup
            let detail: String
            if status == .ready {
                detail = "Ready (\(userSettings.preferredRenderer.displayName), \(profile.telemetrySource.displayName))"
            } else {
                detail = "Needs MacTorqDI proxy & wheel HID setup"
            }

            return DiscoveredGame(
                profile: profile,
                status: status,
                executableURL: exeURL,
                installDirectoryURL: foundInstallDirURL ?? exeURL.deletingLastPathComponent(),
                prefixURL: matchedPrefix?.prefixURL,
                proxyInstalled: isProxyReady,
                activePreset: userSettings.activePreset,
                activeRenderer: userSettings.preferredRenderer,
                statusDetail: detail
            )
        }
    }

    // MARK: - Steam Manifest & Executable Matching

    public static func locateGame(
        profile: GameProfile,
        inSteamApps steamAppsURL: URL
    ) -> (installDirectoryURL: URL, executableURL: URL)? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: steamAppsURL.path) else { return nil }

        let commonURL = steamAppsURL.appendingPathComponent("common", isDirectory: true)

        // 1. Check appmanifest_<steamAppId>.acf if steamAppId > 0
        if profile.steamAppId > 0 {
            let manifestURL = steamAppsURL.appendingPathComponent("appmanifest_\(profile.steamAppId).acf")
            if let installDirName = parseInstallDir(fromManifest: manifestURL) {
                let gameDir = commonURL.appendingPathComponent(installDirName, isDirectory: true)
                if let exe = findExecutable(named: profile.executableName, under: gameDir, maxDepth: 4) {
                    return (gameDir, exe)
                }
            }
        }

        // 2. Scan steamapps/common/* for the primary executable filename — only for games
        // without a Steam App ID. Steam writes an appmanifest for everything it installs, so a
        // Steam title with no manifest here is not installed here, and walking every game's
        // folder (F1 25 alone is ~100 GB of directories) once per missing title was most of
        // the scan's cost.
        guard profile.steamAppId == 0 else { return nil }
        guard let commonDirs = try? fm.contentsOfDirectory(
            at: commonURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        for dir in commonDirs {
            if let exe = findExecutable(named: profile.executableName, under: dir, maxDepth: 4) {
                return (dir, exe)
            }
        }
        return nil
    }

    /// Parses `"installdir"` from a Valve KeyValue `appmanifest_<appid>.acf` file.
    public static func parseInstallDir(fromManifest manifestURL: URL) -> String? {
        guard let content = try? String(contentsOf: manifestURL, encoding: .utf8) else {
            return nil
        }
        for rawLine in content.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            // Format: "installdir"        "F1 25"
            let parts = trimmed.split(separator: "\"", omittingEmptySubsequences: false)
            // parts for `"installdir"\t\t"F1 25"` -> ["", "installdir", "\t\t", "F1 25", ""]
            if parts.count >= 4, parts[1].caseInsensitiveCompare("installdir") == .orderedSame {
                let value = String(parts[3])
                if !value.isEmpty {
                    return value
                }
            }
        }
        return nil
    }

    /// Expands a primary `steamapps` directory using `libraryfolders.vdf` if present.
    public static func expandSteamLibraryFolders(rootSteamAppsURL: URL) -> [URL] {
        var result: [URL] = []
        let fm = FileManager.default
        if fm.fileExists(atPath: rootSteamAppsURL.path) {
            result.append(rootSteamAppsURL)
        }
        let vdfURL = rootSteamAppsURL.appendingPathComponent("libraryfolders.vdf")
        guard let content = try? String(contentsOf: vdfURL, encoding: .utf8) else {
            return result
        }
        for rawLine in content.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = trimmed.split(separator: "\"", omittingEmptySubsequences: false)
            if parts.count >= 4, parts[1].caseInsensitiveCompare("path") == .orderedSame {
                let rawPath = String(parts[3]).replacingOccurrences(of: "\\\\", with: "\\")
                if rawPath.hasPrefix("/") {
                    let candidate = URL(fileURLWithPath: rawPath).appendingPathComponent("steamapps", isDirectory: true)
                    if fm.fileExists(atPath: candidate.path) && !result.contains(candidate) {
                        result.append(candidate)
                    }
                }
            }
        }
        return result
    }

    /// Where non-Steam Windows games are normally installed inside a prefix.
    static func standaloneInstallRoots(in driveC: URL) -> [URL] {
        ["Program Files", "Program Files (x86)", "Games", "GOG Games", "EA Games"].map {
            driveC.appendingPathComponent($0, isDirectory: true)
        }
    }

    /// Every top-level folder of C: except Wine's system tree and the user profiles (whose
    /// Documents/Desktop/Downloads are symlinks into the Mac's home folder).
    public static func customGameRoots(in driveC: URL) -> [URL] {
        let skip: Set<String> = ["windows", "users", "programdata"]
        let children = (try? FileManager.default.contentsOfDirectory(
            at: driveC, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return children.filter { !skip.contains($0.lastPathComponent.lowercased()) }
    }

    public static func findExecutable(named exeName: String, under directory: URL, maxDepth: Int) -> URL? {
        let fm = FileManager.default
        let directCandidate = directory.appendingPathComponent(exeName)
        if fm.fileExists(atPath: directCandidate.path) {
            return directCandidate
        }
        guard maxDepth > 0,
              let children = try? fm.contentsOfDirectory(
                  at: directory,
                  includingPropertiesForKeys: [.isDirectoryKey],
                  options: [.skipsHiddenFiles]
              ) else {
            return nil
        }

        for child in children {
            if child.lastPathComponent.caseInsensitiveCompare(exeName) == .orderedSame {
                return child
            }
        }
        for child in children {
            // Never follow symlinks: Wine links user folders to the Mac's home directory.
            if (try? child.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true { continue }
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: child.path, isDirectory: &isDir), isDir.boolValue {
                if let match = findExecutable(named: exeName, under: child, maxDepth: maxDepth - 1) {
                    return match
                }
            }
        }
        return nil
    }
}
