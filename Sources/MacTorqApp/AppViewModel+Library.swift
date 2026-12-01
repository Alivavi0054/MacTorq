import AppKit
import Foundation
import MacTorqCore

/// A game download, from queued through finished.
public struct InstallJob: Equatable, Sendable {
    public var appID: Int
    public var name: String
    public var isQueued = true
    public var phase = "Queued"
    /// 0...1
    public var fraction: Double = 0
    public var bytesDone: Int64 = 0
    public var bytesTotal: Int64 = 0
}

/// Where the in-app Steam sign-in is.
public enum SignInPhase: Equatable, Sendable {
    case idle
    case working(String)
    case needsCode(SteamCMDOutput.SteamGuardKind)
    case awaitingMobileApproval
    case failed(String)
    case signedIn
}

/// Forwards values from background work to the main actor without capturing the view model
/// in a `@Sendable` closure, which Swift 6 rejects.
final class EventSink<Value: Sendable>: Sendable {
    private let handler: @Sendable (Value) -> Void
    init(_ handler: @escaping @Sendable (Value) -> Void) { self.handler = handler }
    func emit(_ value: Value) { handler(value) }
}

extension AppViewModel {
    static let onboardingCompleteKey = "onboardingComplete"

    // MARK: - Account

    /// Restores the saved account and its cached library, and refreshes the library from
    /// Steam if the cache is more than a few hours old.
    func loadSteamAccount() {
        steamAccount = runtimeManager.steamCMD.savedAccount
        if let account = steamAccount, let cached = runtimeManager.libraryCache.load(account: account.username) {
            ownedGames = cached.games
            librarySyncedAt = cached.updatedAt
        }
        refreshLibrary()
        if steamAccount != nil, librarySyncedAt.map({ Date().timeIntervalSince($0) > 6 * 3600 }) ?? true {
            syncLibrary(userInitiated: false)
        }
    }

    public func beginSignIn(username: String, password: String) {
        activeSignIn?.cancel()
        signInPhase = .working("Connecting to Steam...")
        let sink = EventSink<SteamSignIn.Event> { [weak self] event in
            Task { @MainActor in self?.handleSignInEvent(event) }
        }
        let session = SteamSignIn(
            steamCMD: runtimeManager.steamCMD,
            username: username,
            password: password,
            onEvent: { sink.emit($0) })
        activeSignIn = session
        session.start()
    }

    private func handleSignInEvent(_ event: SteamSignIn.Event) {
        switch event {
        case .status(let text):
            signInPhase = .working(text)
        case .needsGuardCode(let kind):
            signInPhase = .needsCode(kind)
        case .awaitingMobileConfirmation:
            signInPhase = .awaitingMobileApproval
        case .succeeded(let account):
            activeSignIn = nil
            steamAccount = account
            signInPhase = .signedIn
            ownedGames = runtimeManager.libraryCache.load(account: account.username)?.games
            statusBanner = "Signed in to Steam as \(account.username). Loading your library…"
            syncLibrary(userInitiated: true)
        case .failed(let message):
            activeSignIn = nil
            signInPhase = .failed(message)
        }
    }

    public func submitGuardCode(_ code: String) {
        activeSignIn?.submitCode(code)
        signInPhase = .working("Verifying code...")
    }

    public func cancelSignIn() {
        activeSignIn?.cancel()
        activeSignIn = nil
        signInPhase = steamAccount == nil ? .idle : .signedIn
    }

    public func presentSignIn() {
        if steamAccount == nil, case .signedIn = signInPhase { signInPhase = .idle }
        if case .failed = signInPhase { signInPhase = .idle }
        isShowingSignIn = true
    }

    public func signOut() {
        for cancellation in installCancellations.values { cancellation.cancel() }
        installQueue.removeAll()
        installJobs = installJobs.filter { !$0.value.isQueued }
        let steamCMD = runtimeManager.steamCMD
        let cache = runtimeManager.libraryCache
        Task.detached(priority: .userInitiated) {
            steamCMD.signOut()
            cache.clear()
        }
        steamAccount = nil
        ownedGames = nil
        librarySyncedAt = nil
        signInPhase = .idle
        statusBanner = "Signed out of Steam. MacTorq deleted its saved sign-in."
        refreshLibrary()
    }

    // MARK: - Library sync

    /// Fetches the owned-games list from Steam (through SteamCMD) and caches it.
    public func syncLibrary(userInitiated: Bool = true) {
        guard let account = steamAccount, !isSyncingLibrary else {
            if steamAccount == nil && userInitiated { presentSignIn() }
            return
        }
        isSyncingLibrary = true
        librarySyncStatus = installJobs.values.contains(where: { !$0.isQueued })
            ? "Waiting for the current download to finish…"
            : "Contacting Steam…"
        let manager = runtimeManager
        let status = EventSink<String> { [weak self] text in
            Task { @MainActor in self?.librarySyncStatus = text }
        }
        Task.detached(priority: .userInitiated) { [weak self] in
            let result: Result<[SteamAppInfo], Error>
            do {
                if !manager.steamCMD.isInstalled {
                    status.emit("Installing SteamCMD…")
                    try manager.steamCMD.ensureInstalled { status.emit($0) }
                }
                let games = try manager.steamCMD.fetchOwnedGames(account: account) { status.emit($0) }
                manager.libraryCache.save(games, account: account.username)
                result = .success(games)
            } catch {
                result = .failure(error)
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isSyncingLibrary = false
                self.librarySyncStatus = nil
                switch result {
                case .success(let games):
                    self.ownedGames = games
                    self.librarySyncedAt = Date()
                    if userInitiated {
                        self.statusBanner = "Library updated — \(games.count) Windows games on your Steam account."
                    }
                case .failure(SteamCMDError.signInRequired):
                    self.statusBanner = "Your Steam sign-in has expired. Sign in again to refresh your library."
                    if userInitiated { self.presentSignIn() }
                case .failure(let error):
                    if userInitiated {
                        self.statusBanner = "Could not load your Steam library: \(error.localizedDescription)"
                    }
                    logWarning(.app, "Library sync failed: \(error.localizedDescription)")
                }
                self.refreshLibrary()
            }
        }
    }

    // MARK: - Installing

    public func install(_ entry: LibraryEntry) {
        guard entry.appID > 0 else { return }
        guard steamAccount != nil else {
            presentSignIn()
            return
        }
        guard installJobs[entry.appID] == nil else { return }
        installJobs[entry.appID] = InstallJob(appID: entry.appID, name: entry.name)
        installQueue.append(entry.appID)
        processInstallQueue()
    }

    /// Starts the next queued download when none is running. SteamCMD handles one session at
    /// a time, so downloads run in order rather than in parallel.
    func processInstallQueue() {
        guard !installJobs.values.contains(where: { !$0.isQueued }),
              let account = steamAccount,
              let appID = installQueue.first,
              var job = installJobs[appID] else { return }
        installQueue.removeFirst()
        job.isQueued = false
        job.phase = "Preparing"
        installJobs[appID] = job

        let cancellation = SteamCMDCancellation()
        installCancellations[appID] = cancellation
        let manager = runtimeManager
        let name = job.name
        let progress = EventSink<SteamCMDOutput.InstallProgress> { [weak self] update in
            Task { @MainActor in self?.applyInstallProgress(appID: appID, update) }
        }
        let status = EventSink<String> { [weak self] text in
            Task { @MainActor in
                guard let self, var job = self.installJobs[appID] else { return }
                job.phase = text.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
                self.installJobs[appID] = job
            }
        }

        Task.detached(priority: .userInitiated) { [weak self] in
            let outcome: String
            do {
                try manager.installSteamGame(
                    appID: appID, name: name, account: account, cancellation: cancellation,
                    progress: { progress.emit($0) }, status: { status.emit($0) })
                outcome = "\(name) is installed and ready to play."
            } catch SteamCMDError.cancelled {
                outcome = "Cancelled the download of \(name)."
            } catch SteamCMDError.signInRequired {
                outcome = "Your Steam sign-in has expired — sign in again, then retry \(name)."
            } catch {
                outcome = "Could not install \(name): \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.installJobs[appID] = nil
                self.installCancellations[appID] = nil
                self.statusBanner = outcome
                self.refreshLibrary()
                self.processInstallQueue()
            }
        }
    }

    private func applyInstallProgress(appID: Int, _ update: SteamCMDOutput.InstallProgress) {
        guard var job = installJobs[appID] else { return }
        job.phase = update.phase.prefix(1).uppercased() + update.phase.dropFirst()
        job.fraction = update.fraction
        job.bytesDone = update.bytesDone
        job.bytesTotal = update.bytesTotal
        installJobs[appID] = job
    }

    public func cancelInstall(appID: Int) {
        if let index = installQueue.firstIndex(of: appID) {
            installQueue.remove(at: index)
            installJobs[appID] = nil
            return
        }
        installCancellations[appID]?.cancel()
        if var job = installJobs[appID] {
            job.phase = "Cancelling"
            installJobs[appID] = job
        }
    }

    public func uninstall(_ entry: LibraryEntry) {
        let manager = runtimeManager
        statusBanner = "Removing \(entry.name)…"
        Task.detached(priority: .userInitiated) { [weak self] in
            let outcome: String
            do {
                try manager.uninstallSteamGame(entry)
                outcome = "Removed \(entry.name) from the Windows environment."
            } catch {
                outcome = "Could not remove \(entry.name): \(error.localizedDescription)"
            }
            await MainActor.run { [weak self] in
                self?.statusBanner = outcome
                self?.refreshLibrary()
            }
        }
    }

    // MARK: - Playing

    public func launchMode(for entry: LibraryEntry) -> SteamLaunchMode {
        UserDefaults.standard.string(forKey: "launchMode.\(entry.id)").flatMap(SteamLaunchMode.init(rawValue:)) ?? .automatic
    }

    public func setLaunchMode(_ mode: SteamLaunchMode, for entry: LibraryEntry) {
        UserDefaults.standard.set(mode.rawValue, forKey: "launchMode.\(entry.id)")
        objectWillChange.send()
    }

    public func play(_ entry: LibraryEntry) {
        if let racing = entry.racing {
            launchGame(racing)
            return
        }
        guard launchingGameID == nil else { return }
        launchingGameID = entry.id
        statusBanner = "Starting \(entry.name)…"
        let manager = runtimeManager
        let mode = launchMode(for: entry)
        Task.detached(priority: .userInitiated) { [weak self] in
            let outcome: String
            do {
                let result = try manager.launchLibraryEntry(entry, mode: mode)
                outcome = "Launched \(entry.name) (\(result.selectedRenderer.displayName))"
            } catch {
                outcome = "Could not start \(entry.name): \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.statusBanner = outcome
                self.launchingGameID = nil
                self.refreshLibrary()
            }
        }
    }

    public func revealInFinder(_ entry: LibraryEntry) {
        guard let directory = entry.installDirectoryURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([directory])
    }

    public func openStorePage(_ entry: LibraryEntry) {
        guard entry.appID > 0, let url = URL(string: "https://store.steampowered.com/app/\(entry.appID)") else { return }
        NSWorkspace.shared.open(url)
    }

    public func renderer(for entry: LibraryEntry) -> RendererChoice {
        runtimeManager.profileStore.settings(for: entry.settingsProfile).preferredRenderer
    }

    public func setRenderer(_ renderer: RendererChoice, for entry: LibraryEntry) {
        runtimeManager.profileStore.updateSettings(for: entry.id, preferredRenderer: renderer)
        refreshLibrary()
    }

    /// Opens the Windows Steam client's sign-in window once, for games that use Steam DRM.
    /// MacTorq starts the client hidden for every launch after that.
    public func connectSteamBackgroundService() {
        do {
            try runtimeManager.openSteamForSignIn()
            statusBanner = """
                Steam's sign-in window is open. Sign in once (tick "Remember me") and close it — \
                MacTorq keeps Steam hidden from now on.
                """
        } catch {
            statusBanner = "Could not open Steam's sign-in: \(error.localizedDescription)"
        }
    }

    // MARK: - Advanced (the Windows environment itself)

    /// The Sikarugir wrapper the Advanced tools act on.
    var advancedWrapper: RuntimePrefix? {
        runtimeManager.steamPrefix().flatMap { $0.runtimeID == runtimeManager.sikarugirRuntime.id ? $0 : nil }
    }

    public func openWrapperTool(_ tool: SikarugirRuntime.WrapperTool) {
        guard let wrapper = advancedWrapper else { return }
        do {
            try runtimeManager.sikarugirRuntime.startLauncher(inWrapper: wrapper.bundleURL, arguments: [tool.rawValue])
            statusBanner = tool == .stopAllPrograms ? "Stopping every Windows program…" : "Opening \(tool.title)…"
            if tool == .stopAllPrograms {
                for id in runtimeManager.runningGameIDs { runtimeManager.markGameStopped(id: id) }
                refreshLibrary()
            }
        } catch {
            statusBanner = "Could not open \(tool.title): \(error.localizedDescription)"
        }
    }

    /// Runs any Windows program (an installer, a tool, a non-Steam game) in the environment.
    public func runWindowsProgram() {
        guard let wrapper = advancedWrapper else { return }
        let panel = NSOpenPanel()
        panel.message = "Choose a Windows program (.exe, .msi or .bat) to run in MacTorq's Windows environment."
        panel.prompt = "Run"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            // The launcher runs any argument starting with "/" as a file to open.
            try runtimeManager.sikarugirRuntime.startLauncher(inWrapper: wrapper.bundleURL, arguments: [url.path])
            statusBanner = "Running \(url.lastPathComponent)…"
        } catch {
            statusBanner = "Could not run \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    public func revealCDrive() {
        guard let wrapper = advancedWrapper else { return }
        NSWorkspace.shared.open(wrapper.driveCURL)
    }

    public func openWineLog() {
        guard let wrapper = advancedWrapper else { return }
        NSWorkspace.shared.open(SikarugirRuntime.wineLogURL(inWrapper: wrapper.bundleURL))
    }

    // MARK: - Onboarding

    public func finishOnboarding() {
        UserDefaults.standard.set(true, forKey: Self.onboardingCompleteKey)
        isShowingOnboarding = false
        selectedTab = 0
    }

    public var isRuntimeReady: Bool {
        runtimeManager.steamPrefix() != nil
    }
}
