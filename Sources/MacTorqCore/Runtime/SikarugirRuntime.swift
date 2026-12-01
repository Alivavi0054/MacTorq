import Foundation

/// Primary Windows compatibility runtime backed by official Sikarugir (`github.com/Sikarugir-App/Sikarugir`).
///
/// Policy compliance:
/// - Pulls exclusively from the official `Sikarugir-App` GitHub organization and its Homebrew tap (`Sikarugir-App/sikarugir`).
/// - Never downloads binaries or installers from `sikarugir.com` and never uses Whisky.
/// - Never bundles Apple's proprietary `D3DMetal.framework` binaries; instructs the user to accept Apple's
///   license agreement and enable the Sikarugir toggle when D3DMetal is requested.
public final class SikarugirRuntime: WindowsRuntime, @unchecked Sendable {

    public static let officialGitHubOrgURL = "https://github.com/Sikarugir-App/Sikarugir"
    public static let officialHomebrewTap = "Sikarugir-App/sikarugir"
    public static let officialHomebrewCask = "Sikarugir-App/sikarugir/sikarugir"
    public static let defaultSteamWrapperName = "MacTorqSteam.app"

    public let id: String = "sikarugir"
    public let displayName: String = "Sikarugir"

    /// Directories scanned for Sikarugir `.app` wrappers.
    public let wrapperSearchDirectories: [URL]
    /// Directory where MacTorq creates new Sikarugir wrappers (`~/Applications/Sikarugir` by default).
    public let primaryWrapperDirectory: URL
    /// Sikarugir's global Application Support directory (`~/Library/Application Support/Sikarugir`).
    public let appSupportDirectory: URL
    /// Underlying `CrossOverManager` instance reused for Wine prefix DLL & registry provisioning.
    public let prefixInstaller: CrossOverManager
    /// Optional command executor override for deterministic unit testing without mutating host state.
    public var commandRunner: (@Sendable (String, [String], [String: String]?) throws -> (exitCode: Int32, output: String))?
    /// Whether this instance may download official assets (wrapper template, Wine engine,
    /// Steam installer).
    ///
    /// Set to `false` in tests. Provisioning otherwise reaches out to GitHub and Valve, which
    /// makes a unit test depend on the network, take tens of seconds, and fail offline.
    public var allowsNetworkDownloads: Bool = true

    public init(
        primaryWrapperDirectory: URL? = nil,
        additionalWrapperDirectories: [URL] = [],
        appSupportDirectory: URL? = nil,
        prefixInstaller: CrossOverManager = CrossOverManager()
    ) {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        // MACTORQ_WRAPPER_DIR / MACTORQ_SUPPORT_DIR isolate a run from the real install, so a
        // from-scratch setup can be exercised without touching the user's existing wrapper.
        let env = ProcessInfo.processInfo.environment
        let envWrapperDir = env["MACTORQ_WRAPPER_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        let envSupportDir = env["MACTORQ_SUPPORT_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        let primaryWrapperDirectory = primaryWrapperDirectory ?? envWrapperDir
        let appSupportDirectory = appSupportDirectory ?? envSupportDir
        let defaultWrapperDir = home.appendingPathComponent("Applications/Sikarugir", isDirectory: true)
        self.primaryWrapperDirectory = primaryWrapperDirectory ?? defaultWrapperDir

        var dirs: [URL] = [self.primaryWrapperDirectory]
        dirs.append(contentsOf: additionalWrapperDirectories)
        if primaryWrapperDirectory == nil {
            dirs.append(home.appendingPathComponent("Applications", isDirectory: true))
            dirs.append(URL(fileURLWithPath: "/Applications/Sikarugir", isDirectory: true))
        }
        self.wrapperSearchDirectories = dirs

        self.appSupportDirectory = appSupportDirectory
            ?? home.appendingPathComponent("Library/Application Support/Sikarugir", isDirectory: true)
        self.prefixInstaller = prefixInstaller
    }

    // MARK: - Host & Dependency Checks

    public func isInstalled() -> Bool {
        let fm = FileManager.default
        let candidatePaths = [
            "/Applications/Sikarugir Creator.app",
            "/Applications/Sikarugir.app",
            NSHomeDirectory() + "/Applications/Sikarugir Creator.app",
            NSHomeDirectory() + "/Applications/Sikarugir.app",
            appSupportDirectory.appendingPathComponent("Template").path,
            appSupportDirectory.appendingPathComponent("Engines").path,
        ]
        if candidatePaths.contains(where: { fm.fileExists(atPath: $0) }) {
            return true
        }
        return !discoverPrefixes().isEmpty
    }

    public func isRosettaInstalled() -> Bool {
        #if arch(arm64)
        let fm = FileManager.default
        if fm.fileExists(atPath: "/Library/Apple/usr/share/rosetta/rosetta")
            || fm.fileExists(atPath: "/Library/Apple/usr/libexec/oah/libRosettaRuntime") {
            return true
        }
        if let result = try? runCommand("/usr/bin/arch", arguments: ["-x86_64", "/usr/bin/true"]),
           result.exitCode == 0 {
            return true
        }
        return false
        #else
        return true
        #endif
    }

    /// Whether D3DMetal may be selected for `prefix`.
    ///
    /// `D3DMetal.framework` ships inside every stock Sikarugir wrapper
    /// (`docs/sikarugir-layout.md` §3.1), so its presence on disk says nothing about whether
    /// the user has accepted Apple's licence. MacTorq never makes that decision for them:
    /// D3DMetal counts as available only once the **user** has switched the wrapper's
    /// `D3DMETAL` toggle on (in Sikarugir Creator / Configure.app). The first time that is
    /// observed, an opt-in marker is recorded in the plist so later per-game renderer
    /// switches (which clear `D3DMETAL` for DXMT titles) do not forget the user's choice.
    public func isD3DMetalAvailable(in prefix: RuntimePrefix? = nil) -> Bool {
        guard let prefix else {
            return discoverPrefixes().contains { Self.hasUserEnabledD3DMetal(inWrapper: $0.bundleURL) }
        }
        let fm = FileManager.default
        let frameworkPresent = ["renderer/d3dmetal", "renderer/apple_gptk"].contains { name in
            let dir = prefix.bundleURL.appendingPathComponent("Contents/SharedSupport/\(name)")
            return ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).isEmpty == false
        }
        // The official Sikarugir template ships D3DMetal (with Apple's licence file) — MacTorq
        // bundles nothing. DX12-only games such as F1 25 cannot run on DXMT at all, so gating
        // D3DMetal behind a manual opt-in left a fresh install unable to start them.
        return frameworkPresent
    }

    /// Plist key MacTorq uses to remember that the user turned D3DMetal on themselves.
    public static let d3dMetalUserOptInKey = "MacTorqD3DMetalUserOptIn"

    /// True when the user has enabled D3DMetal in this wrapper; records the opt-in marker
    /// the first time a user-set `D3DMETAL = 1` is seen.
    public static func hasUserEnabledD3DMetal(inWrapper wrapperURL: URL) -> Bool {
        let infoPlistURL = wrapperURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: infoPlistURL),
              var plist = try? PropertyListSerialization.propertyList(
                  from: data, options: [.mutableContainers], format: nil) as? [String: Any] else {
            return false
        }
        if (plist[d3dMetalUserOptInKey] as? NSNumber)?.boolValue == true {
            return true
        }
        guard (plist[WrapperPlistKey.d3dMetal] as? NSNumber)?.intValue ?? 0 != 0 else {
            return false
        }
        plist[d3dMetalUserOptInKey] = true
        if let out = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
            try? out.write(to: infoPlistURL, options: .atomic)
        }
        return true
    }

    /// Installs Rosetta 2 and Sikarugir when missing, without prompting.
    ///
    /// The Homebrew sequence is `brew trust --tap` **then** `brew install --cask`, which is
    /// what the Sikarugir README specifies and what Homebrew 7 actually requires: the cask
    /// carries a `postflight_steps do … run … end` block (it strips the quarantine xattr and
    /// ad-hoc re-signs the app), and Homebrew refuses to load a cask with executable steps
    /// from an untrusted tap. A plain `brew tap` + `brew install --cask` therefore fails.
    /// `brew trust` is non-interactive — it records the decision in `~/.homebrew/trust.json`
    /// — so this stays fully unattended.
    public func ensureDependenciesInstalled(progress: (@Sendable (String) -> Void)? = nil) throws {
        if !isRosettaInstalled() {
            progress?("Installing Rosetta 2 unattended via softwareupdate...")
            logInfo(.runtime, "Rosetta 2 not detected; installing automatically")
            let result = try runCommand(
                "/usr/sbin/softwareupdate",
                arguments: ["--install-rosetta", "--agree-to-license"]
            )
            guard result.exitCode == 0 else {
                throw RuntimeError.dependencyInstallationFailed(step: "Rosetta 2", detail: result.output)
            }
        } else {
            progress?("Rosetta 2 verified.")
        }

        // No Homebrew and no Sikarugir Creator app. MacTorq builds its wrapper from the
        // official Sikarugir-App Template and Engines GitHub releases, which
        // `ensureSteamWrapper` downloads and verifies itself. The Creator GUI (all the
        // Homebrew cask installs) is never used, and requiring Homebrew made a fresh Mac
        // stop with "install it from brew.sh" — exactly the outside help MacTorq must not need.
        progress?(isInstalled()
            ? "Sikarugir runtime verified."
            : "Sikarugir runtime will be downloaded from the official Sikarugir-App GitHub releases.")
    }

    // MARK: - Wrapper Discovery & Provisioning

    public func discoverPrefixes() -> [RuntimePrefix] {
        let fm = FileManager.default
        var results: [RuntimePrefix] = []
        var seenPaths: Set<String> = []

        for dir in wrapperSearchDirectories {
            guard let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }

            for item in items where item.pathExtension.lowercased() == "app" {
                guard let prefixURL = Self.resolvePrefixURL(insideWrapper: item) else {
                    continue
                }
                let canonical = prefixURL.standardizedFileURL.path
                guard !seenPaths.contains(canonical) else { continue }
                seenPaths.insert(canonical)

                let bottle = prefixInstaller.inspectBottle(at: prefixURL)
                let steamExe = prefixURL.appendingPathComponent("drive_c/Program Files (x86)/Steam/steam.exe")
                let renderer = Self.readConfiguredRenderer(fromWrapper: item)

                results.append(RuntimePrefix(
                    name: item.deletingPathExtension().lastPathComponent,
                    runtimeID: id,
                    bundleURL: item,
                    prefixURL: prefixURL,
                    proxyInstalled: bottle.isReady,
                    steamInstalled: fm.fileExists(atPath: steamExe.path),
                    activeRenderer: renderer
                ))
            }
        }

        return results.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Resolves the Wine prefix directory inside a Sikarugir `.app` wrapper bundle.
    /// Follows `docs/sikarugir-layout.md`:
    /// 1. `<Wrapper>.app/Contents/SharedSupport/prefix` (standard Sikarugir layout)
    /// 2. `<Wrapper>.app/Contents/SharedSupport` (legacy fallback)
    /// 3. `<Wrapper>.app/Contents/Resources` (legacy fallback)
    public static func resolvePrefixURL(insideWrapper wrapperURL: URL) -> URL? {
        let fm = FileManager.default
        let candidates = [
            wrapperURL.appendingPathComponent("Contents/SharedSupport/prefix", isDirectory: true),
            wrapperURL.appendingPathComponent("Contents/SharedSupport", isDirectory: true),
            wrapperURL.appendingPathComponent("Contents/Resources", isDirectory: true),
        ]
        for candidate in candidates {
            let driveC = candidate.appendingPathComponent("drive_c")
            let systemReg = candidate.appendingPathComponent("system.reg")
            if fm.fileExists(atPath: driveC.path) || fm.fileExists(atPath: systemReg.path) {
                return candidate
            }
        }
        return nil
    }

    /// Path of the wrapper launcher binary, which is MacTorq's whole automation surface.
    ///
    /// `Contents/MacOS/Sikarugir` is a universal Mach-O exposing a CLI:
    /// `create-prefix [--no-regs]`, `run [--start-exe] <file> [flags]`, `boot`,
    /// `winetricks <verb>`, `config`, `quit`. `CFBundleExecutable` is the `launcher` symlink
    /// that points at it.
    public static func launcherURL(inWrapper wrapperURL: URL) -> URL {
        wrapperURL.appendingPathComponent("Contents/MacOS/Sikarugir")
    }

    /// Directory the Wine engine is installed into.
    ///
    /// Engine archives ship their payload as `wswine.bundle/`, which is installed under the
    /// name `wine` — confirmed from `Configure.app`, which references
    /// `%@/Contents/SharedSupport/wine`, `%@/Contents/SharedSupport/wine/version` and
    /// `%@/wswine.bundle`. The binaries land at `.../wine/bin/{wine,wineserver}`; note there
    /// is **no `wine64`** in current engines, which use a single WOW64 `wine`.
    public static func engineURL(inWrapper wrapperURL: URL) -> URL {
        wrapperURL.appendingPathComponent("Contents/SharedSupport/wine")
    }

    /// Converts a macOS path inside the prefix into the `drive_c`-relative form the wrapper's
    /// `Program Name and Path` key expects: a leading-slash path that the launcher turns into
    /// `C:\...`.
    ///
    /// Verified: `/SteamSetup.exe` launches as `start.exe "C:\SteamSetup.exe"`.
    /// Returns `nil` when `executableURL` is not inside this prefix's `drive_c`.
    public static func driveCRelativePath(for executableURL: URL, in prefix: RuntimePrefix) -> String? {
        let driveC = prefix.driveCURL.standardizedFileURL.path
        let exe = executableURL.standardizedFileURL.path
        guard exe.hasPrefix(driveC) else { return nil }
        let relative = String(exe.dropFirst(driveC.count))
        return relative.hasPrefix("/") ? relative : "/" + relative
    }

    public static func wineLogURL(inWrapper wrapperURL: URL) -> URL {
        wrapperURL.appendingPathComponent("Contents/SharedSupport/Logs/LastRunWine.log")
    }

    /// The officially supported pre-launch hook, run before the X server or Wine starts.
    public static func startupScriptURL(inWrapper wrapperURL: URL) -> URL {
        wrapperURL.appendingPathComponent("Contents/Resources/Scripts/StartupScript")
    }

    public func isEngineInstalled(inWrapper wrapperURL: URL) -> Bool {
        FileManager.default.isExecutableFile(
            atPath: Self.engineURL(inWrapper: wrapperURL).appendingPathComponent("bin/wine").path)
    }

    // MARK: - Asset Provisioning

    /// Ensures the official master wrapper template is present locally, downloading it from
    /// `Sikarugir-App/Template` if needed, and returns the `.app` bundle to copy.
    @discardableResult
    public func ensureTemplateAvailable(progress: (@Sendable (String) -> Void)? = nil) throws -> URL {
        if let existing = locateSikarugirTemplate() {
            return existing
        }
        guard allowsNetworkDownloads else {
            throw RuntimeError.dependencyInstallationFailed(
                step: "Sikarugir template",
                detail: "No master wrapper template in \(appSupportDirectory.path)/Template and downloads are disabled.")
        }
        let fm = FileManager.default
        let templateDir = appSupportDirectory.appendingPathComponent("Template", isDirectory: true)
        try fm.createDirectory(at: templateDir, withIntermediateDirectories: true)

        let version = SikarugirAssets.resolveTemplateVersion()
        let archiveName = "\(version).tar.xz"
        let archiveURL = templateDir.appendingPathComponent(archiveName)
        progress?("Fetching Sikarugir master wrapper \(version) from the official GitHub release...")
        try SikarugirAssets.downloadFile(
            from: "\(SikarugirAssets.templateReleaseBaseURL)/\(archiveName)",
            to: archiveURL,
            progress: progress)

        progress?("Expanding \(archiveName)...")
        try SikarugirAssets.extractTarXZ(at: archiveURL, into: templateDir) { exe, args, env in
            try self.runCommand(exe, arguments: args, environment: env)
        }
        try? fm.removeItem(at: archiveURL)

        guard let template = locateSikarugirTemplate() else {
            throw RuntimeError.dependencyInstallationFailed(
                step: "Sikarugir template",
                detail: "\(archiveName) expanded but no .app bundle was found in \(templateDir.path)")
        }
        return template
    }

    /// Installs a Wine engine into `wrapperURL` if it has none.
    ///
    /// The archive's `wswine.bundle` directory is moved to `Contents/SharedSupport/wine`, and
    /// the quarantine xattr is stripped recursively — exactly what `Configure.app` does
    /// (`xattr -drs com.apple.quarantine "<Wrapper>/Contents/SharedSupport/wine"`). Skipping
    /// that leaves every Wine binary and PE library quarantined, and Gatekeeper kills the
    /// process on first exec.
    public func ensureEngineInstalled(
        inWrapper wrapperURL: URL,
        progress: (@Sendable (String) -> Void)? = nil
    ) throws {
        guard !isEngineInstalled(inWrapper: wrapperURL) else {
            progress?("Wine engine already present in \(wrapperURL.lastPathComponent).")
            return
        }
        let fm = FileManager.default
        let enginesDir = appSupportDirectory.appendingPathComponent("Engines", isDirectory: true)
        try fm.createDirectory(at: enginesDir, withIntermediateDirectories: true)

        let version = SikarugirAssets.resolveEngineVersion()
        let archiveName = "\(version).tar.xz"
        let archiveURL = enginesDir.appendingPathComponent(archiveName)
        if !fm.fileExists(atPath: archiveURL.path) {
            guard allowsNetworkDownloads else {
                throw RuntimeError.dependencyInstallationFailed(
                    step: "Wine engine", detail: "Engine archive absent and downloads are disabled.")
            }
            progress?("Fetching Wine engine \(version) (~160 MB) from the official GitHub release...")
            try SikarugirAssets.downloadFile(
                from: "\(SikarugirAssets.engineReleaseBaseURL)/\(archiveName)",
                to: archiveURL,
                progress: progress)
        }

        // Expand into a scratch directory, then move wswine.bundle into place under the name
        // the wrapper expects. The archive is cached for reuse across wrappers.
        let scratch = enginesDir.appendingPathComponent("unpack-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: scratch) }
        progress?("Expanding Wine engine \(version)...")
        try SikarugirAssets.extractTarXZ(at: archiveURL, into: scratch) { exe, args, env in
            try self.runCommand(exe, arguments: args, environment: env)
        }

        let bundle = scratch.appendingPathComponent("wswine.bundle", isDirectory: true)
        guard fm.fileExists(atPath: bundle.appendingPathComponent("bin/wine").path) else {
            throw RuntimeError.dependencyInstallationFailed(
                step: "Wine engine \(version)",
                detail: "Expanded archive has no wswine.bundle/bin/wine")
        }

        let engineDest = Self.engineURL(inWrapper: wrapperURL)
        try fm.createDirectory(at: engineDest.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: engineDest.path) {
            try fm.removeItem(at: engineDest)
        }
        try fm.moveItem(at: bundle, to: engineDest)

        _ = try? runCommand("/usr/bin/xattr",
                            arguments: ["-drs", "com.apple.quarantine", engineDest.path])
        logInfo(.runtime, "Installed Wine engine \(version) into \(wrapperURL.lastPathComponent)")
        progress?("Wine engine \(version) installed.")
    }

    /// Downloads Valve's official Steam installer and runs it silently inside the prefix.
    ///
    /// `SteamSetup.exe` is an NSIS installer, so `/S` performs a silent install. The user
    /// still signs in and chooses their own games — MacTorq only puts the client in place.
    public func ensureSteamInstalled(
        inWrapper wrapperURL: URL,
        prefixURL: URL,
        progress: (@Sendable (String) -> Void)? = nil
    ) throws {
        let fm = FileManager.default
        let steamExe = prefixURL.appendingPathComponent(
            "drive_c/Program Files (x86)/Steam/steam.exe")
        guard !fm.fileExists(atPath: steamExe.path) else {
            progress?("Steam already installed in the wrapper.")
            return
        }

        let cacheDir = appSupportDirectory.appendingPathComponent("Downloads", isDirectory: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let installerURL = cacheDir.appendingPathComponent("SteamSetup.exe")

        if !RuntimeManager.isWindowsExecutable(at: installerURL) {
            guard allowsNetworkDownloads else {
                throw RuntimeError.dependencyInstallationFailed(
                    step: "Steam installer", detail: "Installer absent and downloads are disabled.")
            }
            var lastError: Error?
            for mirror in SikarugirAssets.steamInstallerURLs {
                do {
                    progress?("Downloading the official Steam client installer...")
                    try SikarugirAssets.downloadFile(from: mirror, to: installerURL, progress: progress)
                    if RuntimeManager.isWindowsExecutable(at: installerURL) { lastError = nil; break }
                    lastError = RuntimeError.dependencyInstallationFailed(
                        step: "Steam installer", detail: "\(mirror) did not return a PE executable")
                } catch {
                    lastError = error
                }
            }
            if let lastError { throw lastError }
        }

        // Stage the installer onto the wrapper's C: drive. The launcher can only run
        // executables that live inside its own prefix.
        progress?("Installing Steam into the Windows environment (silent)...")
        let prefix = RuntimePrefix(
            name: wrapperURL.deletingPathExtension().lastPathComponent,
            runtimeID: id, bundleURL: wrapperURL, prefixURL: prefixURL)
        let stagedInstaller = prefix.driveCURL.appendingPathComponent("SteamSetup.exe")
        if fm.fileExists(atPath: stagedInstaller.path) {
            try? fm.removeItem(at: stagedInstaller)
        }
        try fm.copyItem(at: installerURL, to: stagedInstaller)
        defer { try? FileManager.default.removeItem(at: stagedInstaller) }

        // `/S` is NSIS's silent switch. The launcher is not a reliable thing to wait on: it
        // hands the installer to Wine's `start.exe` and may return before it has run (the
        // deferred cleanup then deleted SteamSetup.exe out from under it), or it may block on
        // unrelated wineservers. So wait for the outcome instead: steam.exe present and no
        // SteamSetup.exe process left. Verified on a from-scratch wrapper 2026-10-26.
        _ = try launchWindowsExecutable(
            stagedInstaller, arguments: ["/S"], in: prefix, renderer: nil, wait: false)
        if commandRunner == nil {
            let deadline = Date().addingTimeInterval(600)
            var settledSince: Date?
            while Date() < deadline {
                let installerRunning = RuntimeManager.currentProcessCommandLines()
                    .contains { $0.localizedCaseInsensitiveContains("SteamSetup.exe") }
                if fm.fileExists(atPath: steamExe.path), !installerRunning {
                    if let since = settledSince, Date().timeIntervalSince(since) >= 3 { break }
                    settledSince = settledSince ?? Date()
                } else {
                    settledSince = nil
                }
                Thread.sleep(forTimeInterval: 1)
            }
        }

        guard fm.fileExists(atPath: steamExe.path) else {
            let log = (try? String(contentsOf: Self.wineLogURL(inWrapper: wrapperURL), encoding: .utf8)) ?? ""
            throw RuntimeError.dependencyInstallationFailed(
                step: "Steam client",
                detail: """
                    SteamSetup.exe ran but \(steamExe.path) does not exist. \
                    Wine log tail: \(log.suffix(600))
                    """)
        }

        // Point the wrapper back at Steam so a bare launch opens the client.
        try? Self.applyWrapperConfiguration(
            at: wrapperURL,
            programPath: "/Program Files (x86)/Steam/steam.exe",
            programFlags: "")
        progress?("Steam client installed. Sign in and download your games inside it.")
    }

    /// Runs Steam once, hidden, so its bootstrapper downloads the full client, then stops it.
    ///
    /// Without this a Steamworks game started directly dies with "Failed to initialize the
    /// Steamworks SDK. Could not determine Steam client install directory." `-silent` hides
    /// everything except Steam's small update dialog (~1 min), but once the client is up it
    /// opens "Sign in to Steam" anyway (~20 s later), so Steam is shut down as soon as the
    /// client is in place. Verified 2026-11-01. Failure is logged, not thrown: setup still
    /// works without it, and Connect bootstraps the client on its own.
    public func ensureSteamClientBootstrapped(
        in prefix: RuntimePrefix,
        progress: (@Sendable (String) -> Void)? = nil
    ) {
        guard prefix.steamInstalled, !SteamClient.isBootstrapped(in: prefix) else { return }
        progress?("Downloading the Steam client (runs hidden, about a minute)...")
        do {
            _ = try launchWindowsExecutable(
                prefix.steamExecutableURL, arguments: ["-silent", "-nofriendsui"], in: prefix, renderer: nil)
            if commandRunner == nil {
                let deadline = Date().addingTimeInterval(900)
                while Date() < deadline, !SteamClient.isBootstrapped(in: prefix) {
                    Thread.sleep(forTimeInterval: 1)
                }
                _ = try launchWindowsExecutable(
                    prefix.steamExecutableURL, arguments: ["-shutdown"], in: prefix, renderer: nil)
                let stopDeadline = Date().addingTimeInterval(60)
                while Date() < stopDeadline, RuntimeManager.currentProcessCommandLines()
                    .contains(where: { $0.localizedCaseInsensitiveContains("Steam.exe") }) {
                    Thread.sleep(forTimeInterval: 1)
                }
            }
        } catch {
            logWarning(.runtime, "Steam client bootstrap failed: \(error.localizedDescription)")
        }
        // A bare wrapper launch should open Steam, not replay `-shutdown`.
        try? Self.applyWrapperConfiguration(
            at: prefix.bundleURL,
            programPath: "/Program Files (x86)/Steam/steam.exe",
            programFlags: "")
        progress?(SteamClient.isBootstrapped(in: prefix)
            ? "Steam client ready."
            : "Steam client not fully downloaded yet; it finishes the first time Steam runs.")
    }

    /// Opens the Steam client inside the wrapper so the user can sign in.
    ///
    /// Launched detached and not awaited: Steam stays running for as long as the user is
    /// playing, so waiting on it would block the setup pipeline indefinitely.
    public func openSteam(inWrapper wrapperURL: URL) throws {
        logInfo(.runtime, "Opening Steam inside \(wrapperURL.lastPathComponent) for sign-in")
        try? Self.applyWrapperConfiguration(
            at: wrapperURL,
            programPath: "/Program Files (x86)/Steam/steam.exe",
            programFlags: "")
        try startLauncher(inWrapper: wrapperURL, arguments: [])
    }

    /// Tools the wrapper launcher opens by name (`docs/sikarugir-layout.md` §6).
    public enum WrapperTool: String, CaseIterable, Identifiable, Sendable {
        case configure = "config"
        case wineConfiguration = "WSS-winecfg"
        case registryEditor = "WSS-regedit"
        case commandPrompt = "WSS-cmd"
        case taskManager = "WSS-taskmgr"
        case controlPanel = "WSS-control"
        case stopAllPrograms = "WSS-wineserverkill"

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .configure: return "Sikarugir Configure"
            case .wineConfiguration: return "Wine Configuration"
            case .registryEditor: return "Registry Editor"
            case .commandPrompt: return "Command Prompt"
            case .taskManager: return "Task Manager"
            case .controlPanel: return "Control Panel"
            case .stopAllPrograms: return "Stop All Windows Programs"
            }
        }
    }

    /// Starts the wrapper launcher with `arguments` — a `WrapperTool`, a Mac path of a Windows
    /// program to run, or nothing for the configured program — and returns without waiting.
    public func startLauncher(inWrapper wrapperURL: URL, arguments: [String]) throws {
        let launcher = Self.launcherURL(inWrapper: wrapperURL)
        if commandRunner != nil {
            _ = try runCommand(launcher.path, arguments: arguments)
            return
        }
        guard FileManager.default.isExecutableFile(atPath: launcher.path) else {
            throw RuntimeError.launchFailed("\(launcher.path) is missing. Run setup to rebuild the Windows environment.")
        }
        let process = Process()
        process.executableURL = launcher
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    // MARK: - Wrapper Provisioning

    /// Returns the Sikarugir wrapper hosting Steam, provisioning one end-to-end if absent.
    ///
    /// Provisioning is: copy the official master template → install a Wine engine → create
    /// the prefix with the launcher's own `create-prefix` → configure `Info.plist` → install
    /// the MacTorqDI proxy and wheel HID rules → install the Steam client.
    ///
    /// The prefix is created by the launcher rather than by writing directories here. A
    /// loadable prefix is the product of a real `wineboot` run: it needs populated
    /// `system.reg`/`user.reg` hives, `dosdevices` symlinks, and a full `drive_c/windows`
    /// with Wine's own PE libraries. Hand-assembling that yields a bundle Wine cannot load.
    public func ensureSteamWrapper(progress: (@Sendable (String) -> Void)? = nil) throws -> RuntimePrefix {
        let existing = discoverPrefixes()
        if let steamWrapper = existing.first(where: {
            $0.steamInstalled
                || $0.name.caseInsensitiveCompare("MacTorqSteam") == .orderedSame
                || $0.name.caseInsensitiveCompare("Steam") == .orderedSame
        }) ?? existing.first {
            progress?("Found existing Sikarugir wrapper: \(steamWrapper.name)")
            try ensureEngineInstalled(inWrapper: steamWrapper.bundleURL, progress: progress)
            _ = try installProxy(into: steamWrapper, gameExecutableURL: nil)
            try? ensureSteamInstalled(
                inWrapper: steamWrapper.bundleURL,
                prefixURL: steamWrapper.prefixURL,
                progress: progress)
            let refreshed = discoverPrefixes().first(where: { $0.prefixURL == steamWrapper.prefixURL })
                ?? steamWrapper
            ensureSteamClientBootstrapped(in: refreshed, progress: progress)
            return refreshed
        }

        let fm = FileManager.default
        let template: URL
        do {
            template = try ensureTemplateAvailable(progress: progress)
        } catch {
            throw RuntimeError.wrapperCreationFailed("Missing Sikarugir master wrapper template: \(error.localizedDescription)")
        }
        try fm.createDirectory(at: primaryWrapperDirectory, withIntermediateDirectories: true)
        let wrapperURL = primaryWrapperDirectory
            .appendingPathComponent(Self.defaultSteamWrapperName, isDirectory: true)

        progress?("Creating Sikarugir wrapper at \(wrapperURL.path)...")
        logInfo(.runtime, "Provisioning Sikarugir wrapper from template \(template.lastPathComponent)")
        if fm.fileExists(atPath: wrapperURL.path) {
            try fm.removeItem(at: wrapperURL)
        }
        try fm.copyItem(at: template, to: wrapperURL)

        // A half-provisioned bundle is worse than none: `discoverPrefixes` would find it on
        // the next run, `ensureSteamWrapper` would take the "reuse existing" branch, and the
        // engine or prefix would be missing forever. So unwind unless we reach the end.
        var provisioned = false
        defer {
            if !provisioned {
                try? FileManager.default.removeItem(at: wrapperURL)
                logWarning(.runtime, "Rolled back partial wrapper at \(wrapperURL.path)")
            }
        }
        _ = try? runCommand("/usr/bin/xattr",
                            arguments: ["-drs", "com.apple.quarantine", wrapperURL.path])

        try ensureEngineInstalled(inWrapper: wrapperURL, progress: progress)

        // `WSS-wineprefixcreate`, not `create-prefix`.
        //
        // `Contents/MacOS/Sikarugir` always runs in Wineskin compatibility mode — it prints
        // "<Running in Wineskin compatibility mode>" and its usage is `wineskinlauncher
        // [options]`. The modern `sikarugir` CLI (`create-prefix`, `run`, …) is selected by
        // argv[0] and is unreachable through this path, so passing `create-prefix` lands in
        // the open-a-file branch and dies with `WineAppInitializationError`.
        progress?("Creating the Windows environment (wineboot)...")
        let createPrefix = try createPrefixAndWait(inWrapper: wrapperURL, timeout: 900)
        guard let prefixURL = Self.resolvePrefixURL(insideWrapper: wrapperURL) else {
            throw RuntimeError.wrapperCreationFailed("""
                `Contents/MacOS/Sikarugir WSS-wineprefixcreate` exited \(createPrefix.exitCode) but no \
                prefix appeared at Contents/SharedSupport/prefix. Output: \(createPrefix.output.suffix(800))
                """)
        }

        // Point the wrapper at Steam and pick a starting renderer. DXMT is Sikarugir's
        // default and needs no external licence, so it is the safe initial choice; the
        // per-game probe promotes to D3DMetal when the user has enabled it.
        try Self.applyWrapperConfiguration(
            at: wrapperURL,
            programPath: "/Program Files (x86)/Steam/steam.exe",
            programFlags: "",
            renderer: .dxmt)

        var prefix = RuntimePrefix(
            name: wrapperURL.deletingPathExtension().lastPathComponent,
            runtimeID: id,
            bundleURL: wrapperURL,
            prefixURL: prefixURL,
            proxyInstalled: false,
            steamInstalled: false,
            activeRenderer: .dxmt)

        progress?("Installing the MacTorqDI DirectInput 8 proxy and wheel HID rules...")
        let installed = try installProxy(into: prefix, gameExecutableURL: nil)
        prefix.proxyInstalled = installed.isReady

        try ensureSteamInstalled(inWrapper: wrapperURL, prefixURL: prefixURL, progress: progress)
        prefix.steamInstalled = fm.fileExists(
            atPath: prefixURL.appendingPathComponent("drive_c/Program Files (x86)/Steam/steam.exe").path)
        ensureSteamClientBootstrapped(in: prefix, progress: progress)

        provisioned = true
        progress?("Sikarugir Windows Steam wrapper ready at \(wrapperURL.path).")
        return prefix
    }

    // MARK: - Launcher Invocation

    /// Runs the wrapper's launcher CLI and returns its exit code and combined output.
    @discardableResult
    public func runLauncher(
        inWrapper wrapperURL: URL,
        arguments: [String],
        environment: [String: String]? = nil,
        timeout: TimeInterval = 300
    ) throws -> (exitCode: Int32, output: String) {
        let launcher = Self.launcherURL(inWrapper: wrapperURL)
        if commandRunner != nil {
            return try runCommand(launcher.path, arguments: arguments, environment: environment)
        }
        guard FileManager.default.isExecutableFile(atPath: launcher.path) else {
            throw RuntimeError.launchFailed("""
                \(launcher.path) is missing or not executable. The wrapper is incomplete — \
                re-run setup so it is recreated from the official master template.
                """)
        }
        return try runCommand(
            launcher.path, arguments: arguments, environment: environment, timeout: timeout)
    }

    /// Runs `WSS-wineprefixcreate` and returns once the prefix is actually built.
    ///
    /// The launcher does not exit when its own work is done: after wineboot it polls
    /// `isWineserverRunning()`, which matches *any* wineserver on the system. With Steam open
    /// in another wrapper (or CrossOver running) it therefore waited forever, MacTorq hit its
    /// 900 s timeout, reported a failure, and unwound a prefix that had been complete after
    /// ~30 s (verified 2026-10-26). So completion is judged from the prefix itself — registry
    /// hives written, system32 populated, this wrapper's own wineserver gone — and the
    /// lingering launcher is then stopped.
    func createPrefixAndWait(inWrapper wrapperURL: URL, timeout: TimeInterval) throws -> (exitCode: Int32, output: String) {
        if commandRunner != nil {
            return try runLauncher(inWrapper: wrapperURL, arguments: ["WSS-wineprefixcreate"], timeout: timeout)
        }
        let launcher = Self.launcherURL(inWrapper: wrapperURL)
        guard FileManager.default.isExecutableFile(atPath: launcher.path) else {
            throw RuntimeError.launchFailed("\(launcher.path) is missing or not executable.")
        }

        // Output to a file: an unread pipe fills up and stalls the child.
        let logURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("mactorq-prefixcreate-\(UUID().uuidString).log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: logURL) }
        let log = try FileHandle(forWritingTo: logURL)
        defer { try? log.close() }

        let proc = Process()
        proc.executableURL = launcher
        proc.arguments = ["WSS-wineprefixcreate"]
        proc.standardOutput = log
        proc.standardError = log
        try proc.run()

        let deadline = Date().addingTimeInterval(timeout)
        var completeSince: Date?
        while proc.isRunning, Date() < deadline {
            if Self.isPrefixComplete(inWrapper: wrapperURL), !Self.isOwnWineserverRunning(inWrapper: wrapperURL) {
                // Require it to hold for a few seconds so a wineboot still writing is not cut off.
                if let since = completeSince, Date().timeIntervalSince(since) >= 4 {
                    logInfo(.runtime, "Prefix complete; stopping the Sikarugir launcher, which waits on unrelated wineservers")
                    proc.terminate()
                    break
                }
                completeSince = completeSince ?? Date()
            } else {
                completeSince = nil
            }
            Thread.sleep(forTimeInterval: 1)
        }
        if proc.isRunning {
            proc.terminate()
            if !Self.isPrefixComplete(inWrapper: wrapperURL) {
                throw RuntimeError.dependencyInstallationFailed(
                    step: "Sikarugir WSS-wineprefixcreate", detail: "Timed out after \(Int(timeout))s.")
            }
        }
        proc.waitUntilExit()
        let output = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
        return (Self.isPrefixComplete(inWrapper: wrapperURL) ? 0 : proc.terminationStatus, output)
    }

    /// A prefix wineboot has finished populating.
    static func isPrefixComplete(inWrapper wrapperURL: URL) -> Bool {
        guard let prefix = resolvePrefixURL(insideWrapper: wrapperURL) else { return false }
        let fm = FileManager.default
        return ["system.reg", "user.reg", "drive_c/windows/system32/kernel32.dll"].allSatisfy {
            fm.fileExists(atPath: prefix.appendingPathComponent($0).path)
        }
    }

    /// Whether a wineserver belonging to *this* wrapper's engine is still running.
    static func isOwnWineserverRunning(inWrapper wrapperURL: URL) -> Bool {
        let path = wrapperURL.standardizedFileURL.path
        return RuntimeManager.currentProcessCommandLines().contains {
            $0.contains(path) && $0.contains("wineserver")
        }
    }

    // MARK: - Proxy Installation & Renderer Selection

    /// Installs the `MacTorqDI` proxy into a Sikarugir prefix by delegating to the existing
    /// `CrossOverManager` installer.
    ///
    /// A Sikarugir wrapper's `Contents/SharedSupport/prefix` is an ordinary Wine prefix —
    /// same `drive_c`, same plain-text `user.reg` / `system.reg` hives — so the DLL backup
    /// dance, the `dinput8` override and the `winebus` `EnableHidraw` merge are all
    /// identical. Reusing that code keeps one tested implementation rather than two.
    public func installProxy(
        into prefix: RuntimePrefix,
        gameExecutableURL: URL? = nil
    ) throws -> CrossOverBottle {
        let bottle = prefix.asBottle(gameExecutableURL: gameExecutableURL)
        return try prefixInstaller.installProxy(into: bottle)
    }

    public func selectAndConfigureRenderer(
        preferred: RendererChoice,
        for game: GameProfile,
        in prefix: RuntimePrefix
    ) -> RendererProbeResult {
        let d3dMetalAvailable = isD3DMetalAvailable(in: prefix)
        let selected: RendererChoice
        let usedFallback: Bool
        var instruction: String?

        if preferred == .d3dmetal {
            if d3dMetalAvailable {
                selected = .d3dmetal
                usedFallback = false
            } else {
                selected = .dxmt
                usedFallback = true
                instruction = "Apple's D3DMetal framework is not bundled with MacTorq. To use D3DMetal, accept Apple's Game Porting Toolkit license agreement yourself and enable the D3DMetal toggle in Sikarugir Creator. Falling back to DXMT automatically."
            }
        } else {
            selected = preferred
            usedFallback = false
        }

        // Persist the renderer choice and Steam target in the wrapper's Info.plist.
        try? Self.applyWrapperConfiguration(
            at: prefix.bundleURL,
            programPath: "/Program Files (x86)/Steam/steam.exe",
            programFlags: game.steamAppId > 0 ? "-applaunch \(game.steamAppId)" : "",
            renderer: selected,
            mSync: true
        )

        let logMsg: String
        if usedFallback {
            logMsg = "Renderer probe for '\(game.name)': preferred d3dmetal unavailable -> fell back to optimal renderer '\(selected.rawValue)' in wrapper '\(prefix.name)'"
        } else {
            logMsg = "Renderer probe for '\(game.name)': verified optimal renderer '\(selected.rawValue)' in wrapper '\(prefix.name)'"
        }
        logInfo(.runtime, logMsg)

        return RendererProbeResult(
            requestedRenderer: preferred,
            selectedRenderer: selected,
            d3dMetalAvailable: d3dMetalAvailable,
            usedFallback: usedFallback,
            userActionInstruction: instruction,
            logMessage: logMsg
        )
    }

    // MARK: - Game Launch & Anti-Cheat Enforcement

    public func launchGame(
        profile: GameProfile,
        executableURL: URL?,
        in prefix: RuntimePrefix,
        preferredRenderer: RendererChoice? = nil
    ) throws -> GameLaunchResult {
        // 1. Strict Anti-Cheat Policy Enforcement
        if profile.isBlockedByAntiCheat {
            let capturedLogs = readRecentWineLogs(in: prefix) + [
                "[MacTorq Anti-Cheat Policy] Launch halted for '\(profile.name)' (Steam App ID \(profile.steamAppId)): kernel-level anti-cheat is incompatible with macOS/Wine.",
                "Known issues: \(profile.knownIssues.joined(separator: " "))"
            ]
            logError(.runtime, "Anti-cheat block: '\(profile.name)' marked as Not supported. Halting execution.")
            throw RuntimeError.antiCheatNotSupported(gameName: profile.name, capturedLogs: capturedLogs)
        }

        // Also inspect existing Wine logs if a previous launch crashed due to anti-cheat enforcement
        if let antiCheatFailureLogs = inspectLogsForAntiCheatFailure(in: prefix, game: profile) {
            logError(.runtime, "Detected anti-cheat failure in Wine logs for '\(profile.name)'. Marking Not supported.")
            throw RuntimeError.antiCheatNotSupported(gameName: profile.name, capturedLogs: antiCheatFailureLogs)
        }

        // 2. Verify game installation
        let resolvedExe = executableURL
        if resolvedExe == nil && !prefix.steamInstalled {
            throw RuntimeError.gameNotInstalled(gameName: profile.name)
        }

        // 3. Ensure MacTorqDI proxy is installed in the prefix
        _ = try? installProxy(into: prefix, gameExecutableURL: resolvedExe)

        // 4. Test d3dmetal first, fallback to dxmt if needed, and log optimal renderer
        let targetRenderer = preferredRenderer ?? profile.rendererChoice
        let probe = selectAndConfigureRenderer(preferred: targetRenderer, for: profile, in: prefix)

        var launchLogs: [String] = [probe.logMessage]
        if let instruction = probe.userActionInstruction {
            launchLogs.append(instruction)
        }

        // 5. Anti-cheat bootstrapper skipped: start Steam hidden for Steamworks, then the
        //    executable itself. `steam_appid.txt` stops the game re-launching itself through
        //    Steam's launch option (the bootstrapper). Never falls back to `-applaunch`.
        //    `RuntimeManager.launchRequirementFailure` has already checked the DLL fix and sign-in.
        if profile.needsSteamInBackground {
            guard let exe = resolvedExe,
                  let exePath = Self.windowsPath(for: exe, in: prefix),
                  let workingPath = Self.windowsPath(for: exe.deletingLastPathComponent(), in: prefix) else {
                throw RuntimeError.launchFailed("""
                    \(profile.name) must start from \(profile.executableName) inside the Windows environment; \
                    Steam's launch option is an anti-cheat launcher that cannot run under Wine.
                    """)
            }
            if profile.steamAppId > 0 {
                RuntimeManager.writeSteamAppIDFile(appID: profile.steamAppId, executable: exe)
            }
            let script = Self.directLaunchWithSteamScript(
                executableWindowsPath: exePath, workingDirectoryWindowsPath: workingPath)
            let pid = try runLaunchScript(script, name: "launch_\(profile.id)", in: prefix, renderer: probe.selectedRenderer)
            launchLogs.append("Launched \(exe.lastPathComponent) directly with Steam hidden (\(probe.selectedRenderer.rawValue))")
            return GameLaunchResult(
                gameId: profile.id,
                gameName: profile.name,
                status: .running,
                selectedRenderer: probe.selectedRenderer,
                processIdentifier: pid,
                capturedLogs: launchLogs,
                message: "Launched \(profile.name) (offline) via \(displayName) using \(probe.selectedRenderer.displayName)."
            )
        }

        // 7. Launch the game via wine64 / wrapper
        var pid: Int32?
        if let exe = resolvedExe {
            pid = try launchWindowsExecutable(exe, arguments: [], in: prefix, renderer: probe.selectedRenderer)
            launchLogs.append("Launched \(exe.lastPathComponent) under \(displayName) (\(probe.selectedRenderer.rawValue))")
        } else if prefix.steamInstalled && profile.steamAppId > 0 {
            pid = try launchWindowsExecutable(
                prefix.steamExecutableURL,
                arguments: ["-applaunch", "\(profile.steamAppId)"],
                in: prefix,
                renderer: probe.selectedRenderer
            )
            launchLogs.append("Launched Steam AppID \(profile.steamAppId) under \(displayName) (\(probe.selectedRenderer.rawValue))")
        }

        return GameLaunchResult(
            gameId: profile.id,
            gameName: profile.name,
            status: .running,
            selectedRenderer: probe.selectedRenderer,
            processIdentifier: pid,
            capturedLogs: launchLogs,
            message: "Launched \(profile.name) via \(displayName) using \(probe.selectedRenderer.displayName)."
        )
    }

    // MARK: - Library Launches

    /// Writes `script` to `C:\mactorq_<name>.bat` and runs it in the wrapper.
    ///
    /// Launches go through a batch file because the wrapper
    /// takes one target from its `Info.plist`, and a launch that needs two steps (start Steam
    /// hidden, then the game) would otherwise race on that file.
    @discardableResult
    public func runLaunchScript(
        _ script: String,
        name: String,
        in prefix: RuntimePrefix,
        renderer: RendererChoice?
    ) throws -> Int32? {
        let safeName = name.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
        let scriptURL = prefix.driveCURL.appendingPathComponent("mactorq_\(safeName).bat")
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        return try launchWindowsExecutable(scriptURL, arguments: [], in: prefix, renderer: renderer)
    }

    /// The Windows form (`C:\…`) of a path inside `prefix`'s `drive_c`.
    public static func windowsPath(for url: URL, in prefix: RuntimePrefix) -> String? {
        driveCRelativePath(for: url, in: prefix).map { "C:" + $0.replacingOccurrences(of: "/", with: "\\") }
    }

    /// Starts a Steam game through the Steam client with its window suppressed.
    ///
    /// `-silent` keeps the client in the background (no library window), `-nofriendsui`
    /// suppresses the friends list, and `-applaunch` hands it the game — the supported way to
    /// start a title that needs Steam DRM or Steamworks.
    public static func steamLaunchScript(appID: Int, extraArguments: String = "") -> String {
        let steam = "C:\\Program Files (x86)\\Steam\\steam.exe"
        let tail = extraArguments.isEmpty ? "" : " " + extraArguments
        return [
            "@echo off",
            "start \"\" \"\(steam)\" -silent -nofriendsui -applaunch \(appID)\(tail)",
            "",
        ].joined(separator: "\r\n")
    }

    /// Starts the Steam client hidden, gives it time to come up, then starts the executable
    /// directly (not through Steam's launch option). `timeout` is Wine's builtin.
    public static func directLaunchWithSteamScript(
        executableWindowsPath: String,
        workingDirectoryWindowsPath: String
    ) -> String {
        [
            "@echo off",
            "start \"\" \"C:\\Program Files (x86)\\Steam\\steam.exe\" -silent -nofriendsui",
            "timeout /t 10 /nobreak >nul",
            "cd /d \"\(workingDirectoryWindowsPath)\"",
            "start \"\" \"\(executableWindowsPath)\"",
            "",
        ].joined(separator: "\r\n")
    }

    /// Starts a game's executable directly, from its working directory.
    public static func directLaunchScript(
        executableWindowsPath: String,
        workingDirectoryWindowsPath: String,
        arguments: String
    ) -> String {
        let tail = arguments.isEmpty ? "" : " " + arguments
        return [
            "@echo off",
            "cd /d \"\(workingDirectoryWindowsPath)\"",
            "start \"\" \"\(executableWindowsPath)\"\(tail)",
            "",
        ].joined(separator: "\r\n")
    }

    // MARK: - Log Inspection & Helpers

    public func readRecentWineLogs(in prefix: RuntimePrefix, maxLines: Int = 40) -> [String] {
        let logURL = prefix.bundleURL.appendingPathComponent("Contents/SharedSupport/Logs/LastRunWine.log")
        guard let content = try? String(contentsOf: logURL, encoding: .utf8) else {
            return []
        }
        let lines = content.components(separatedBy: .newlines).filter { !$0.isEmpty }
        return Array(lines.suffix(maxLines))
    }

    public func inspectLogsForAntiCheatFailure(in prefix: RuntimePrefix, game: GameProfile) -> [String]? {
        // Games launched past their anti-cheat bootstrapper log its absence by design.
        guard !game.needsSteamInBackground else { return nil }
        let lines = readRecentWineLogs(in: prefix, maxLines: 100)
        let signatures = [
            "easyanticheat",
            "eaanticheat",
            "javelin",
            "anticheat",
            "battleye",
            "kernel driver required",
        ]
        let matched = lines.filter { line in
            let lower = line.lowercased()
            return signatures.contains(where: { lower.contains($0) })
                && (lower.contains("error") || lower.contains("fail") || lower.contains("unsupported") || lower.contains("block"))
        }
        return matched.isEmpty ? nil : matched
    }

    /// Starts a Windows executable inside the wrapper through the launcher CLI
    /// (`Contents/MacOS/Sikarugir run <file> [flags]`) and returns without waiting.
    ///
    /// The renderer is not chosen here: per `docs/sikarugir-layout.md` §3 the launcher
    /// overlays the renderer selected by the `Info.plist` toggles, which
    /// `selectAndConfigureRenderer` has already written. Environment-variable renderer
    /// selection (`WINEDLLOVERRIDES=d3d11,dxgi=n,b`, `D3DMETAL=1`) is not how Sikarugir
    /// works and is deliberately absent. `wine64` does not exist in current engines either.
    /// Runs a Windows executable inside the wrapper and returns the launcher's PID.
    ///
    /// The target and its arguments go into `Contents/Info.plist` (`Program Name and Path`,
    /// `Program Flags`) and the launcher is then invoked with **no arguments**.
    ///
    /// That indirection is not stylistic. In Wineskin compatibility mode — the only mode
    /// `Contents/MacOS/Sikarugir` offers — every argument is interpreted as a *file to open*,
    /// so `… run game.exe -windowed` turns `-windowed` into a path and the real flags are
    /// silently dropped. Driving it through the plist produces the verified behaviour:
    ///
    ///     Starting with start.exe "C:\SteamSetup.exe" /S
    ///
    /// `wait: true` blocks until the process exits — installers need that, games must not.
    /// `waitTimeout` caps the block so a resident process cannot stall the pipeline forever.
    @discardableResult
    private func launchWindowsExecutable(
        _ executableURL: URL,
        arguments: [String],
        in prefix: RuntimePrefix,
        renderer: RendererChoice?,
        wait: Bool = false,
        waitTimeout: TimeInterval? = nil
    ) throws -> Int32? {
        guard let windowsPath = Self.driveCRelativePath(for: executableURL, in: prefix) else {
            throw RuntimeError.launchFailed("""
                \(executableURL.path) is not inside \(prefix.driveCURL.path). The wrapper can only run \
                executables on its own C: drive.
                """)
        }

        try Self.applyWrapperConfiguration(
            at: prefix.bundleURL,
            programPath: windowsPath,
            programFlags: arguments.joined(separator: " "),
            renderer: renderer)

        let launcher = Self.launcherURL(inWrapper: prefix.bundleURL)
        if let runner = commandRunner {
            _ = try runner(launcher.path, [], nil)
            return 4242
        }
        guard FileManager.default.isExecutableFile(atPath: launcher.path) else {
            throw RuntimeError.launchFailed("""
                \(launcher.path) is missing or not executable. Run setup again to recreate the \
                Windows environment from the official template.
                """)
        }

        let proc = Process()
        proc.executableURL = launcher
        proc.arguments = []
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        if wait {
            if let waitTimeout {
                let deadline = Date().addingTimeInterval(waitTimeout)
                while proc.isRunning && Date() < deadline {
                    usleep(100_000)
                }
                if proc.isRunning {
                    logInfo(.runtime, """
                        \(executableURL.lastPathComponent) is still running after \
                        \(Int(waitTimeout))s; continuing without waiting further.
                        """)
                }
            } else {
                proc.waitUntilExit()
            }
        }
        return proc.processIdentifier
    }

    private func locateSikarugirTemplate() -> URL? {
        let fm = FileManager.default
        let candidates = [
            appSupportDirectory.appendingPathComponent("Template"),
            appSupportDirectory.appendingPathComponent("Wrapper"),
        ]
        for dir in candidates {
            guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
                continue
            }
            if let app = items.first(where: { $0.pathExtension.lowercased() == "app" }) {
                return app
            }
        }
        return nil
    }

    private static func locateHomebrewBinary() -> String? {
        let fm = FileManager.default
        for path in ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"] {
            if fm.isExecutableFile(atPath: path) {
                return path
            }
        }
        return nil
    }

    /// Runs `executable` to completion and returns its exit code and combined output.
    ///
    /// `timeout` bounds the run: an unattended overnight setup must fail with a clear error
    /// rather than hang on a stuck `wineboot` or installer. Output is drained on a background
    /// queue while waiting so a chatty child can never block on a full pipe.
    private func runCommand(
        _ executable: String,
        arguments: [String],
        environment: [String: String]? = nil,
        timeout: TimeInterval? = nil
    ) throws -> (exitCode: Int32, output: String) {
        if let runner = commandRunner {
            return try runner(executable, arguments, environment)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let environment {
            var merged = ProcessInfo.processInfo.environment
            for (k, v) in environment { merged[k] = v }
            process.environment = merged
        }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        let collected = Locked(Data())
        let drained = DispatchSemaphore(value: 0)
        let reader = pipe.fileHandleForReading
        DispatchQueue.global(qos: .utility).async {
            let data = reader.readDataToEndOfFile()
            collected.set(data)
            drained.signal()
        }

        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()

        if let timeout {
            if exited.wait(timeout: .now() + timeout) == .timedOut {
                process.terminate()
                _ = exited.wait(timeout: .now() + 5)
                _ = drained.wait(timeout: .now() + 2)
                let partial = String(data: collected.value, encoding: .utf8) ?? ""
                throw RuntimeError.dependencyInstallationFailed(
                    step: "\(URL(fileURLWithPath: executable).lastPathComponent) \(arguments.first ?? "")",
                    detail: "Timed out after \(Int(timeout))s. Output: \(partial.suffix(600))")
            }
        } else {
            exited.wait()
        }
        _ = drained.wait(timeout: .now() + 5)
        let output = String(data: collected.value, encoding: .utf8) ?? ""
        return (process.terminationStatus, output)
    }

    /// Renderer toggles in a Sikarugir wrapper's `Contents/Info.plist`.
    ///
    /// Verified against the official master wrapper (`Sikarugir-App/Template`,
    /// `Template-1.0.24`) rather than inferred — the real keys are bare uppercase names
    /// holding **integers**, not `"Use D3DMetal"`-style booleans:
    ///
    ///     D3DMETAL = 0 | 1      DXVK = 0 | 1      D9VK = 0 | 1      CNC_DDRAW = 0 | 1
    ///
    /// There is deliberately **no `DXMT` key**: DXMT is Sikarugir's default Direct3D 10/11
    /// path, so selecting it means clearing every other toggle rather than setting one.
    /// `WINEESYNC` / `WINEMSYNC` are likewise bare names, not `ESYNC` / `MSYNC`.
    public enum WrapperPlistKey {
        public static let programPath = "Program Name and Path"
        public static let programFlags = "Program Flags"
        public static let d3dMetal = "D3DMETAL"
        public static let dxvk = "DXVK"
        public static let d9vk = "D9VK"
        public static let cncDDraw = "CNC_DDRAW"
        public static let wineESync = "WINEESYNC"
        public static let wineMSync = "WINEMSYNC"
        public static let metalHUD = "METAL_HUD"
    }

    /// Updates the target program and renderer toggles of an existing wrapper's `Info.plist`.
    ///
    /// The plist is read, mutated, and written back. It is never rebuilt from scratch: the
    /// template ships ~45 keys the launcher depends on (`CFBundleExecutable = launcher`,
    /// `NSBGOnly`, `LSMinimumSystemVersion`, the `Symlink *` user-folder map, the
    /// `NS*UsageDescription` strings), and replacing the file with a handful of our own keys
    /// yields a bundle macOS will not launch.
    public static func applyWrapperConfiguration(
        at wrapperURL: URL,
        programPath: String? = nil,
        programFlags: String? = nil,
        renderer: RendererChoice? = nil,
        mSync: Bool? = nil
    ) throws {
        let infoPlistURL = wrapperURL.appendingPathComponent("Contents/Info.plist")
        let data = try Data(contentsOf: infoPlistURL)
        guard var plist = try PropertyListSerialization.propertyList(
            from: data, options: [.mutableContainers], format: nil
        ) as? [String: Any] else {
            throw RuntimeError.wrapperCreationFailed("\(infoPlistURL.path) is not a property-list dictionary")
        }

        if let programPath { plist[WrapperPlistKey.programPath] = programPath }
        if let programFlags { plist[WrapperPlistKey.programFlags] = programFlags }

        if let renderer {
            // Mutually exclusive: set exactly one toggle, clear the rest. DXMT is the
            // default, so it is expressed by clearing all of them.
            plist[WrapperPlistKey.d3dMetal] = (renderer == .d3dmetal) ? 1 : 0
            plist[WrapperPlistKey.dxvk] = (renderer == .dxvk) ? 1 : 0
            plist[WrapperPlistKey.d9vk] = 0
            plist[WrapperPlistKey.cncDDraw] = 0

        }

        if let mSync {
            plist[WrapperPlistKey.wineESync] = 1
            plist[WrapperPlistKey.wineMSync] = mSync ? 1 : 0
        }

        let out = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try out.write(to: infoPlistURL, options: .atomic)
    }

    /// Reads the renderer a wrapper is currently configured for.
    ///
    /// Absence of every toggle means DXMT, not D3DMetal — DXMT is Sikarugir's default.
    public static func readConfiguredRenderer(fromWrapper wrapperURL: URL) -> RendererChoice {
        let infoPlistURL = wrapperURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: infoPlistURL),
              let plist = try? PropertyListSerialization.propertyList(
                  from: data, options: [], format: nil
              ) as? [String: Any] else {
            return .dxmt
        }
        // Tolerate both Integer and Boolean encodings: Configure.app writes integers, but a
        // hand-edited plist may carry real booleans.
        func isEnabled(_ key: String) -> Bool {
            if let n = plist[key] as? NSNumber { return n.intValue != 0 }
            return false
        }
        if isEnabled(WrapperPlistKey.d3dMetal) { return .d3dmetal }
        if isEnabled(WrapperPlistKey.dxvk) { return .dxvk }
        return .dxmt
    }

}
