import AppKit
import Combine
import Foundation
import MacTorqCore

@MainActor
public final class AppViewModel: ObservableObject {
    public let engine: FFBEngine
    public let crossOverManager: CrossOverManager
    public let runtimeManager: RuntimeManager
    let coach: CoachViewModel

    @Published public var snapshot = FFBEngineSnapshot()
    @Published public var selectedGame: TelemetryGame = .f1_25
    @Published public var availableUpdate: ReleaseUpdateInfo?
    @Published public var presets: [Preset] = []
    @Published public var editingPreset: Preset = FactoryPresets.generic
    @Published public var bottles: [CrossOverBottle] = []
    @Published public var activeBottlesSearchPath: String = CrossOverManager.defaultBottlesDirectory.path
    @Published public var hasCustomBottlesPath: Bool = false
    @Published public var discoveredGames: [DiscoveredGame] = []
    @Published public var isRunningSetup: Bool = false
    /// Live, ordered progress lines from the automatic setup pipeline.
    @Published public var setupLog: [String] = []
    /// Set when setup fails, so the Setup tab can show the reason and the fix.
    @Published public var setupFailure: String?
    /// Sign-in state of the *Windows Steam client* inside the runtime, read from its own
    /// `loginusers.vdf`. Only games that use Steam DRM need it; MacTorq's own sign-in is
    /// `steamAccount`.
    @Published public var steamLogin: SteamLoginState = .notSignedIn

    // MARK: Standalone library

    /// The Steam account MacTorq is signed in with (through SteamCMD), if any.
    @Published public var steamAccount: SteamAccount?
    /// Owned games from the last library sync; nil until the first sync for this account.
    @Published public var ownedGames: [SteamAppInfo]?
    @Published public var librarySyncedAt: Date?
    @Published public var isSyncingLibrary = false
    @Published public var librarySyncStatus: String?
    /// Every game: owned, installed, racing and custom.
    @Published public var library: [LibraryEntry] = []
    /// Downloads, keyed by App ID. The first non-queued job is the active one.
    @Published public var installJobs: [Int: InstallJob] = [:]
    @Published public var signInPhase: SignInPhase = .idle
    @Published public var isShowingSignIn = false
    @Published public var isShowingOnboarding = false
    @Published public var setupComponents: [SetupComponent] = []
    var activeSignIn: SteamSignIn?
    var installQueue: [Int] = []
    var installCancellations: [Int: SteamCMDCancellation] = [:]
    @Published public var logs: [LogEntry] = []
    @Published public var selectedLogCategory: LogCategory?
    @Published public var minimumLogLevel: LogLevel = .info
    @Published public var statusBanner: String?
    /// Remembered across launches (and overridable with `-selectedTab N` on the command line,
    /// which UserDefaults reads from launch arguments).
    @Published public var selectedTab: Int = UserDefaults.standard.integer(forKey: "selectedTab") {
        didSet {
            UserDefaults.standard.set(selectedTab, forKey: "selectedTab")
            if selectedTab == 4 { refreshChecklistOnly() }
        }
    }

    private var refreshTimer: Timer?
    private var downloadWatch: Task<Void, Never>?
    private var lastManifestSignature = ""

    public init(
        engine: FFBEngine = FFBEngine(),
        crossOverManager: CrossOverManager = CrossOverManager(),
        runtimeManager: RuntimeManager = RuntimeManager()
    ) {
        self.engine = engine
        self.crossOverManager = crossOverManager
        self.runtimeManager = runtimeManager
        self.coach = CoachViewModel(engine: engine)
        self.presets = engine.presetStore.all
        self.editingPreset = engine.activePreset
        self.activeBottlesSearchPath = crossOverManager.bottlesDirectory.path
        self.hasCustomBottlesPath = crossOverManager.hasCustomBottlesDirectory
        self.bottles = crossOverManager.discoverBottles()
        self.logs = Log.shared.snapshot()

        // MACTORQ_UI_PREVIEW=1 runs the interface on the simulated wheel with no sockets, so a
        // development build can be opened alongside a running MacTorq without taking over its
        // wheel or its telemetry port.
        let uiPreview = ProcessInfo.processInfo.environment["MACTORQ_UI_PREVIEW"] != nil
        _ = engine.autoSelectWheel(forceSimulated: uiPreview)
        try? engine.start(bindSockets: !uiPreview)
        self.selectedGame = engine.activeGame
        refresh()
        refreshLibrary()
        checkForUpdates(silentIfCurrent: true)

        loadSteamAccount()

        // First launch: the onboarding sheet walks through setup, sign-in and the first
        // library sync. A Mac that finished onboarding but has lost its Windows environment
        // (deleted wrapper) rebuilds it unattended, as before.
        if !UserDefaults.standard.bool(forKey: Self.onboardingCompleteKey) {
            isShowingOnboarding = true
        } else if runtimeManager.steamPrefix() == nil {
            selectedTab = 4
            runAutomatedSetup()
        }

        self.refreshTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }

        // Steam finishes downloads on its own schedule, so watch for it rather than waiting
        // for the user to press refresh: a game that lands overnight should show up as
        // detected (and set up) by morning.
        downloadWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self else { return }
                await self.pollSteamDownloads()
            }
        }
    }

    /// Clears "Playing" for games that quit, and rescans the library when Steam's manifests
    /// change (an install started, finished, or was removed).
    private func pollSteamDownloads() async {
        let manager = runtimeManager
        if library.contains(where: \.isRunning),
           await Task.detached(priority: .utility, operation: { manager.reconcileRunningGames() }).value {
            refreshLibrary()
        }

        guard let steamApps = runtimeManager.steamPrefix()?.steamAppsURL else { return }
        let signature = await Task.detached(priority: .utility) {
            SteamClient.manifestSignature(in: steamApps)
        }.value
        if signature != lastManifestSignature {
            lastManifestSignature = signature
            refreshLibrary()
        }
    }

    private var lastChecklistRefresh = Date.distantPast
    private var lastSnapshotPublish = Date.distantPast

    public func refresh() {
        // Every publish re-evaluates the visible screen. Only the Dashboard and Presets draw
        // live force, so elsewhere 2 Hz keeps the sidebar lights current without taking CPU
        // from a running game. The same while another app (the game) is in front: the
        // window is hidden, so redrawing charts at 30 Hz only steals CPU from it.
        let now = Date()
        // Each publish re-lays out the whole window (~60 ms), so behind a game only the
        // sidebar status needs it, and every 2 s is plenty.
        let active = NSApp.isActive
        let live = active && (selectedTab == 1 || selectedTab == 3)
        guard live || now.timeIntervalSince(lastSnapshotPublish) >= (active ? 0.5 : 2) else { return }
        lastSnapshotPublish = now
        snapshot = engine.snapshot()
        if selectedGame != snapshot.selectedGame { selectedGame = snapshot.selectedGame }
        // Republishing an unchanged log array re-diffed the whole log list each frame.
        let latest = Log.shared.snapshot()
        if latest.count != logs.count || latest.last?.id != logs.last?.id {
            logs = latest
        }
        if now.timeIntervalSince(lastChecklistRefresh) >= 1 {
            refreshChecklistOnly()
        }
    }

    /// Re-reads the Setup tab's component status. It walks Wine prefixes on disk, so it runs
    /// only while Setup or the welcome guide is on screen.
    public func refreshChecklistOnly() {
        lastChecklistRefresh = Date()
        guard selectedTab == 4 || isShowingOnboarding else { return }
        setupComponents = computeSetupComponents()
    }

    private var libraryScanGeneration = 0

    /// Rescans games in the background. A scan walks every Steam library and, for games that
    /// are not installed, the prefix's drive_c — about a second of disk work that used to run
    /// on the main thread at startup and after every launch, freezing the UI. Only the newest
    /// scan's result is published, so overlapping refreshes cannot go backwards.
    public func refreshLibrary() {
        libraryScanGeneration += 1
        let generation = libraryScanGeneration
        let manager = runtimeManager
        let owned = ownedGames
        Task.detached(priority: .userInitiated) { [weak self] in
            let games = manager.scanLibrary()
            let login = manager.steamLoginState()
            let library = manager.buildLibrary(owned: owned)
            await MainActor.run { [weak self] in
                guard let self, generation == self.libraryScanGeneration else { return }
                self.discoveredGames = games
                self.steamLogin = login
                self.library = library
                self.refreshChecklistOnly()
            }
        }
    }

    // MARK: - Game Library Actions

    private var artworkCache: [Int: URL?] = [:]
    private var artworkMisses: [Int: Date] = [:]

    /// Steam's own cached store art for `appId` inside the runtime prefix, if the client has
    /// fetched it. Newer titles (F1 25 among them) serve their header from a hashed CDN path,
    /// so the local cache is the only stable source; game cards fall back to the public CDN.
    public func localArtwork(appId: Int) -> URL? {
        guard appId > 0 else { return nil }
        if let cached = artworkCache[appId] { return cached }
        // A miss is remembered briefly: this runs for every visible card on every redraw.
        if let missed = artworkMisses[appId], Date().timeIntervalSince(missed) < 120 { return nil }
        var found: URL?
        if let root = runtimeManager.steamPrefix()?.steamDirectoryURL
            .appendingPathComponent("appcache/librarycache/\(appId)"),
           let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) {
            let all = files.compactMap { $0 as? URL }
            found = all.first { $0.lastPathComponent == "library_header.jpg" }
                ?? all.first { $0.lastPathComponent == "header.jpg" }
        }
        // Hits are kept; a miss may just mean Steam has not fetched the art yet.
        if found != nil { artworkCache[appId] = found } else { artworkMisses[appId] = Date() }
        return found
    }

    /// The preset a game will actually drive with.
    ///
    /// Game profiles store a preset by name, and the bundled profiles name presets that do
    /// not exist (e.g. "Assetto Corsa — GT3 / Road"), which left the per-game picker blank
    /// and the choice ignored at launch. Resolve the stored name, else fall back to the
    /// preset tuned for the connected wheel, else the first available.
    public func resolvedPreset(for game: DiscoveredGame) -> Preset? {
        if let exact = presets.first(where: { $0.name == game.activePreset }) {
            return exact
        }
        let wheelID = snapshot.activeWheelModel.id
        return presets.first(where: { $0.wheelModelID == wheelID })
            ?? presets.first(where: { $0.wheelModelID == "logitech.g29" })
            ?? presets.first
    }

    /// Handles `mactorq://play/<game>` (id or name, e.g. `mactorq://play/f1-25`), so a
    /// Spotlight/Raycast/desktop shortcut can start a game in one click, and
    /// `mactorq://open/<tab>` to jump to a screen.
    public func handle(url: URL) {
        guard url.scheme?.lowercased() == "mactorq" else { return }
        let target = url.pathComponents.dropFirst().joined(separator: "/").removingPercentEncoding ?? ""
        switch url.host?.lowercased() {
        case "play":
            let query = target.lowercased()
            if let entry = library.first(where: {
                $0.id.lowercased() == query || $0.name.lowercased() == query || "\($0.appID)" == query
            }), entry.racing == nil {
                selectedTab = 0
                if entry.isRunning {
                    statusBanner = "\(entry.name) is already running"
                } else {
                    play(entry)
                }
                return
            }
            // The library may still be scanning right after launch; the profile is all a
            // launch needs (the runtime re-resolves the install itself).
            guard let game = discoveredGames.first(where: {
                $0.id.lowercased() == query || $0.profile.name.lowercased() == query
            }) ?? runtimeManager.profileStore.profile(matching: target).map({ p in
                discoveredGames.first { $0.id == p.id } ?? DiscoveredGame(profile: p, status: .ready)
            }) else {
                statusBanner = "No game matches '\(target)'"
                return
            }
            selectedTab = 0
            if game.status == .running {
                statusBanner = "\(game.profile.name) is already running"
            } else {
                launchGame(game)
            }
        case "open":
            if let tab = SidebarItem.all.first(where: {
                $0.title.lowercased().hasPrefix(target.lowercased()) || "\($0.id)" == target
            }) {
                selectedTab = tab.id
            }
        default:
            break
        }
    }

    /// The game whose launch is in flight, so its card can show progress instead of Play.
    @Published public var launchingGameID: String?

    /// Launches off the main actor. A launch scans the library, verifies the wrapper, runs
    /// per-game setup and writes launch files — several seconds in which the UI used to
    /// freeze, which read as the app itself being slow.
    public func launchGame(_ game: DiscoveredGame) {
        guard launchingGameID == nil else { return }
        if let preset = resolvedPreset(for: game) {
            selectPreset(preset)
        }
        launchingGameID = game.id
        statusBanner = "Starting \(game.profile.name)…"
        let manager = runtimeManager
        let profile = game.profile
        Task.detached(priority: .userInitiated) { [weak self] in
            let outcome: String
            do {
                let result = try manager.launchGame(profile: profile)
                outcome = "Launched \(profile.name) (\(result.selectedRenderer.displayName))"
            } catch {
                outcome = "Launch failed: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.statusBanner = outcome
                self.launchingGameID = nil
                self.refreshLibrary()
            }
        }
    }

    public func setupGame(_ game: DiscoveredGame) {
        // Proxy install and registry merges touch the prefix on disk; keep them off the main
        // thread like launches and scans.
        statusBanner = "Setting up \(game.profile.name)…"
        let manager = runtimeManager
        Task.detached(priority: .userInitiated) { [weak self] in
            let outcome: String
            do {
                try manager.setupDiscoveredGame(game)
                outcome = "Setup complete for \(game.profile.name)"
            } catch {
                outcome = "Setup error: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
            }
            await MainActor.run { [weak self] in
                self?.statusBanner = outcome
                self?.refreshLibrary()
            }
        }
    }

    /// Runs the whole unattended provisioning pipeline: install Rosetta 2 and the Wine
    /// runtime, download the wrapper template and engine, create the Windows prefix, install
    /// Steam, inject the force-feedback proxy, and configure every installed game.
    ///
    /// The work runs on a detached task, never the main actor. `runUnattendedSetup` is
    /// synchronous and spends minutes in `brew`, `tar`, `wineboot` and ~260 MB of downloads;
    /// awaiting that on the main actor freezes the window for the entire install, which looks
    /// exactly like a hang right when the user most needs to see progress.
    public func runAutomatedSetup() {
        guard !isRunningSetup else { return }
        isRunningSetup = true
        setupLog = []
        setupFailure = nil
        appendSetupLog("Starting automatic setup…")

        let manager = runtimeManager
        // Built here, on the main actor, so the @Sendable callback never captures `self` from
        // inside the detached task — Swift 6 rejects re-capturing an already-weak `self` var.
        let sink = SetupProgressSink { [weak self] message in
            Task { @MainActor in self?.appendSetupLog(message) }
        }
        let onProgress: @Sendable (String) -> Void = { sink.emit($0) }

        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let summary = try manager.runUnattendedSetup(progress: onProgress)
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.appendSetupLog("Setup complete — \(summary.runtimeName) ready.")
                    self.statusBanner = """
                        Setup complete: \(summary.runtimeName) ready, \
                        \(summary.configuredGames.count) game(s) configured.
                        """
                }
            } catch {
                let description = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.appendSetupLog("FAILED: \(description)")
                    self.setupFailure = description
                    self.statusBanner = "Setup failed: \(description)"
                }
            }
            await MainActor.run { [weak self] in
                self?.isRunningSetup = false
                self?.refreshLibrary()
            }
        }
    }

    // MARK: - Setup Tab Status

    /// One row of the Setup tab's component list.
    public struct SetupComponent: Identifiable, Sendable {
        public var id: String
        public var title: String
        public var detail: String
        public var isReady: Bool
    }

    /// True when the runtime is installed but D3DMetal has not been enabled by the user.
    ///
    /// MacTorq cannot tick that box on their behalf: D3DMetal ships inside the Sikarugir
    /// wrapper under Apple's own licence, which the user has to accept themselves. DXMT is
    /// the no-licence default, so this is an optional upgrade rather than a blocker.
    public var needsD3DMetalOptIn: Bool {
        let prefixes = runtimeManager.discoverAllPrefixes()
        guard !prefixes.isEmpty else { return false }
        return !runtimeManager.sikarugirRuntime.isD3DMetalAvailable(in: prefixes.first)
    }

    /// Live status of everything the automatic pipeline provisions.
    ///
    /// Computed once a second by `refreshChecklistOnly`, not per frame: the checks walk Wine
    /// prefixes on disk and can spawn `arch` to probe Rosetta, which is far too much work to
    /// repeat on every 30 Hz redraw.
    func computeSetupComponents() -> [SetupComponent] {
        let sikarugir = runtimeManager.sikarugirRuntime
        let prefixes = runtimeManager.discoverAllPrefixes()
        let steamPrefix = prefixes.first(where: { $0.steamInstalled })
        let proxyPrefix = prefixes.first(where: { $0.proxyInstalled })
        let (x64Proxy, _) = crossOverManager.locateProxyDLLs()

        let wheel = engine.activeDriver
        let wheelConnected = wheel.transport.info.vendorID != 0 && !wheel.model.id.contains("simulated")

        let readyGames = library.filter(\.isInstalled)

        return [
            SetupComponent(
                id: "rosetta",
                title: "Rosetta 2",
                detail: sikarugir.isRosettaInstalled()
                    ? "Installed — Apple Silicon can run x86_64 Windows binaries."
                    : "Missing. Setup installs it automatically.",
                isReady: sikarugir.isRosettaInstalled()
            ),
            SetupComponent(
                id: "runtime",
                title: "Windows Runtime",
                detail: sikarugir.isInstalled()
                    ? "Installed from the official Sikarugir-App release."
                    : "Not installed yet. Setup downloads it from the official Sikarugir-App GitHub releases — no Homebrew needed.",
                isReady: sikarugir.isInstalled()
            ),
            SetupComponent(
                id: "prefix",
                title: "Windows Environment",
                detail: prefixes.first.map { "Ready at \($0.bundleURL.path)" }
                    ?? "Not created yet. Setup builds a Windows 11 64-bit environment.",
                isReady: !prefixes.isEmpty
            ),
            SetupComponent(
                id: "steamcmd",
                title: "Steam Downloader",
                detail: runtimeManager.steamCMD.isInstalled
                    ? "Valve's SteamCMD is installed — games download without opening Steam."
                    : "Not installed yet. Setup downloads Valve's official SteamCMD.",
                isReady: runtimeManager.steamCMD.isInstalled
            ),
            SetupComponent(
                id: "account",
                title: "Steam Account",
                detail: steamAccount.map { "Signed in as \($0.username) — \(ownedGames?.count ?? 0) games in your library." }
                    ?? "Not signed in. Sign in here in MacTorq to see and install your games.",
                isReady: steamAccount != nil
            ),
            SetupComponent(
                id: "steam",
                title: "Steam Background Service",
                detail: {
                    guard steamPrefix != nil else {
                        return "Not installed yet. Setup installs it silently; it only ever runs hidden."
                    }
                    return steamLogin.isSignedIn
                        ? "Connected (\(steamLogin.personaName ?? steamLogin.accountName ?? "signed in")). Games with Steam DRM start through it, hidden."
                        : "Installed. Optional: connect it once so games with Steam DRM can start."
                }(),
                isReady: steamPrefix != nil
            ),
            SetupComponent(
                id: "proxy",
                title: "Force Feedback Proxy",
                detail: {
                    if proxyPrefix != nil {
                        return "Active — DirectInput 8 force feedback is routed to MacTorq at 500 Hz."
                    }
                    if x64Proxy == nil {
                        return "Proxy binary missing. Run `make -C Windows/MacTorqDI` (needs mingw-w64)."
                    }
                    return "Built, not injected yet. Setup installs it into the Windows environment."
                }(),
                isReady: proxyPrefix != nil
            ),
            SetupComponent(
                id: "wheel",
                title: "Steering Wheel",
                detail: wheelConnected
                    ? "\(wheel.model.displayName) connected over USB — \(String(format: "%.1f", wheel.model.maxTorqueNm)) Nm."
                    : "No wheel detected. Plug it in over USB; MacTorq picks it up automatically.",
                isReady: wheelConnected
            ),
            SetupComponent(
                id: "games",
                title: "Games",
                detail: {
                    if !readyGames.isEmpty {
                        let names = readyGames.prefix(6).map(\.name).joined(separator: ", ")
                        return "\(readyGames.count) installed: \(names)\(readyGames.count > 6 ? ", …" : "")"
                    }
                    return "None installed yet. Install games from the Library — no Steam window needed."
                }(),
                isReady: !readyGames.isEmpty
            ),
        ]
    }

    func appendSetupLog(_ message: String) {
        // Bounded so a long provision cannot grow the array without limit.
        setupLog.append(message)
        if setupLog.count > 400 {
            setupLog.removeFirst(setupLog.count - 400)
        }
    }

    public func chooseCustomGameExecutable() {
        let panel = NSOpenPanel()
        panel.title = "Add Game Executable"
        panel.message = "Select a Windows game executable (.exe) to add it to your library."
        panel.prompt = "Add Game"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false

        if panel.runModal() == .OK, let selectedURL = panel.url {
            do {
                let profile = try runtimeManager.profileStore.addGameFromExecutable(executableURL: selectedURL)
                refreshLibrary()
                statusBanner = "Added game profile for '\(profile.name)'"
            } catch {
                statusBanner = "Could not add game: \(error.localizedDescription)"
            }
        }
    }

    public func updateGamePreset(gameId: String, preset: String) {
        runtimeManager.profileStore.updateSettings(for: gameId, activePreset: preset)
        refreshLibrary()
    }

    public func updateGameRenderer(gameId: String, renderer: RendererChoice) {
        runtimeManager.profileStore.updateSettings(for: gameId, preferredRenderer: renderer)
        refreshLibrary()
    }

    public func selectTelemetryGame(_ game: TelemetryGame) {
        selectedGame = game
        engine.setTelemetryGame(game)
        statusBanner = "Switched telemetry source to \(game.displayName) (\(game.transportSummary))"
        refresh()
    }

    public func checkForUpdates(silentIfCurrent: Bool = false) {
        Task { @MainActor in
            do {
                let info = try await UpdateChecker.shared.checkForUpdates(currentVersion: MacTorqVersion.current)
                if info.isUpdateAvailable {
                    self.availableUpdate = info
                } else if !silentIfCurrent {
                    self.statusBanner = "MacTorq v\(MacTorqVersion.current) is up to date (latest: \(info.tagName))"
                }
            } catch {
                if !silentIfCurrent {
                    self.statusBanner = "Update check failed: \(error.localizedDescription)"
                }
            }
        }
    }

    public func openUpdateDownload(_ info: ReleaseUpdateInfo) {
        if let url = URL(string: info.htmlURL) {
            NSWorkspace.shared.open(url)
        }
    }

    public func toggleEngine() {
        if engine.isRunning {
            engine.stop()
        } else {
            try? engine.start(bindSockets: true)
        }
        refresh()
    }

    public func toggleDemoMode() {
        engine.isDemoModeActive.toggle()
        refresh()
    }

    public func emergencyStop() {
        engine.emergencyStop()
        refresh()
    }

    public func resetClipping() {
        engine.resetClippingStats()
        refresh()
    }

    public func rescanDevices() {
        let found = engine.deviceManager.scanConnectedDevices()
        statusBanner = found.isEmpty
            ? "No racing wheels found on USB HID"
            : "Found \(found.count) wheel(s): \(found.map(\.model.displayName).joined(separator: ", "))"
        refresh()
    }

    public func selectDiscoveredWheel(_ wheel: DiscoveredWheel) {
        // Hand the wheel over to the simulated driver first. That runs the real driver's
        // shutdown and closes its IOHIDDevice, so opening the selected wheel can never
        // collide with a handle MacTorq itself still holds — which is what made
        // re-selecting the active wheel fail with IOHIDDeviceOpen 0xE00002C2.
        if engine.activeDriver.transport.info.registryID == wheel.info.registryID {
            engine.setDriver(SimulatedWheelDriver())
        }
        do {
            let drv = try engine.deviceManager.openDriver(for: wheel)
            engine.setDriver(drv)
            statusBanner = "Activated \(drv.model.displayName) [\(drv.transport.info.vidPid)]"
        } catch {
            statusBanner = """
                Could not open \(wheel.model.displayName): \(error). \
                If a game is running in CrossOver, try Rescan USB HID Devices.
                """
        }
        refresh()
    }

    public func selectSimulatedWheel() {
        engine.setDriver(SimulatedWheelDriver())
        statusBanner = "Switched to Simulated Physics Wheel"
        refresh()
    }

    // MARK: - Presets

    public func selectPreset(_ preset: Preset) {
        editingPreset = preset
        engine.applyPreset(preset)
        refresh()
    }

    public func applyEditingPresetLive() {
        engine.applyPreset(editingPreset)
        if !editingPreset.isFactory {
            try? engine.presetStore.save(editingPreset)
            presets = engine.presetStore.all
        }
        refresh()
    }

    public func duplicateCurrentPreset() {
        do {
            let copy = try engine.presetStore.duplicate(id: editingPreset.id)
            presets = engine.presetStore.all
            selectPreset(copy)
            statusBanner = "Created editable preset '\(copy.name)'"
        } catch {
            statusBanner = "\(error)"
        }
    }

    public func deleteCurrentPreset() {
        guard !editingPreset.isFactory else { return }
        do {
            try engine.presetStore.delete(id: editingPreset.id)
            presets = engine.presetStore.all
            selectPreset(FactoryPresets.generic)
            statusBanner = "Deleted preset"
        } catch {
            statusBanner = "\(error)"
        }
    }

    // MARK: - Legacy Wine Prefix Import

    /// Re-scans for pre-existing Wine prefixes created outside MacTorq.
    ///
    /// Kept so a user who already has a working CrossOver bottle keeps working after
    /// switching to MacTorq's own runtime — the prefix is detected and provisioned silently.
    /// It is no longer a tab: bottles, DLL overrides and registry keys are plumbing, and the
    /// Setup tab reports "Windows Environment: Ready" instead of asking the user to manage them.
    public func refreshLegacyPrefixes() {
        bottles = crossOverManager.discoverBottles()
    }

    // MARK: - Logs

    public var filteredLogs: [LogEntry] {
        logs.filter { entry in
            guard entry.level >= minimumLogLevel else { return false }
            if let cat = selectedLogCategory, entry.category != cat { return false }
            return true
        }
    }

    public func clearLogs() {
        Log.shared.clear()
        logs = []
    }
}

/// Forwards setup progress strings from the background provisioning task to the main actor.
///
/// Exists so the `@Sendable` progress callback does not have to capture the `@MainActor`
/// view model directly, which Swift 6 rejects.
final class SetupProgressSink: Sendable {
    private let handler: @Sendable (String) -> Void

    init(_ handler: @escaping @Sendable (String) -> Void) {
        self.handler = handler
    }

    func emit(_ message: String) {
        handler(message)
    }
}
