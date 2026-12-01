import MacTorqCore
import SwiftUI

/// The Library: every game on the user's Steam account plus anything installed or added by
/// hand, with Install / Play right on the card. Nothing here opens the Steam window.
public struct GameLibraryView: View {
    @ObservedObject var vm: AppViewModel

    @StateObject private var searchState = ViewState("")
    @StateObject private var filterState = ViewState(LibraryFilter.all)
    @StateObject private var uninstallState = ViewState<LibraryEntry?>(nil)

    private var search: String { searchState.value }
    private var filter: LibraryFilter { filterState.value }
    private var pendingUninstall: LibraryEntry? { uninstallState.value }

    enum LibraryFilter: String, CaseIterable, Identifiable {
        case all = "All Games"
        case installed = "Installed"
        case racing = "Racing"
        var id: String { rawValue }
    }

    private let columns = [GridItem(.adaptive(minimum: 236, maximum: 320), spacing: 16)]

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                notices
                if !activeJobs.isEmpty {
                    downloads
                }
                if visibleEntries.isEmpty {
                    emptyState
                } else {
                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(visibleEntries) { entry in
                            GameCard(vm: vm, entry: entry, onUninstall: { uninstallState.value = entry })
                        }
                    }
                }
            }
            .padding(20)
        }
        .alert(
            "Remove \(pendingUninstall?.name ?? "this game")?",
            isPresented: Binding(get: { pendingUninstall != nil }, set: { if !$0 { uninstallState.value = nil } }),
            presenting: pendingUninstall
        ) { entry in
            Button("Remove", role: .destructive) { vm.uninstall(entry) }
            Button("Cancel", role: .cancel) {}
        } message: { entry in
            Text("This deletes \(entry.sizeBytes.map(formatBytes) ?? "the game's files") from the Windows environment. It stays in your Steam library and can be installed again.")
        }
    }

    // MARK: - Filtering

    private var visibleEntries: [LibraryEntry] {
        let query = search.trimmingCharacters(in: .whitespaces)
        return vm.library.filter { entry in
            switch filter {
            case .all:
                // Racing titles the account does not own are shown under Racing only, so the
                // main list is the user's own library.
                if entry.isRacing && !entry.isOwned && !entry.isInstalled && vm.steamAccount != nil { return false }
            case .installed:
                if !entry.isInstalled { return false }
            case .racing:
                if !entry.isRacing { return false }
            }
            return query.isEmpty || entry.name.localizedCaseInsensitiveContains(query)
        }
        .sorted { lhs, rhs in
            // Installed games first; the list is otherwise alphabetical.
            if lhs.isInstalled != rhs.isInstalled { return lhs.isInstalled }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    private var activeJobs: [InstallJob] {
        vm.installJobs.values.sorted { lhs, rhs in
            if lhs.isQueued != rhs.isQueued { return !lhs.isQueued }
            return lhs.name < rhs.name
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            PageHeader(title: "Library", subtitle: subtitle, symbol: "square.grid.2x2.fill") {
                HStack(spacing: 8) {
                    Button {
                        vm.chooseCustomGameExecutable()
                    } label: {
                        Label("Add .exe", systemImage: "plus")
                    }
                    .help("Add a Windows game that is not on Steam")

                    Button {
                        vm.syncLibrary()
                    } label: {
                        if vm.isSyncingLibrary {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .disabled(vm.isSyncingLibrary)
                    .help(vm.steamAccount == nil ? "Sign in to load your Steam library" : "Refresh your Steam library")

                    AccountButton(vm: vm)
                }
                .controlSize(.large)
            }

            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search your games", text: $searchState.value)
                        .textFieldStyle(.plain)
                    if !search.isEmpty {
                        Button { searchState.value = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: 320)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(Theme.hairline))

                Picker("", selection: $filterState.value) {
                    ForEach(LibraryFilter.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 300)

                Spacer()
            }
        }
    }

    private var subtitle: String {
        let installed = vm.library.filter(\.isInstalled).count
        if vm.steamAccount == nil {
            return installed == 0
                ? "Sign in to Steam to see your games."
                : "\(installed) installed · sign in to see your whole Steam library"
        }
        let owned = vm.library.filter(\.isOwned).count
        return "\(owned) games · \(installed) installed"
    }

    // MARK: - Notices

    @ViewBuilder
    private var notices: some View {
        if vm.isRunningSetup {
            NoticeCard(
                symbol: "gearshape.2.fill", tint: Theme.accent,
                title: "Setting up the Windows runtime…",
                detail: vm.setupLog.last ?? "Downloading and configuring. The first run takes a few minutes.",
                showsProgress: true)
        } else if !vm.isRuntimeReady {
            NoticeCard(
                symbol: "shippingbox.fill", tint: Theme.waiting,
                title: "The Windows runtime isn't set up yet",
                detail: "MacTorq downloads and configures everything it needs — no bottles to manage.",
                actionTitle: "Set Up Now") { vm.runAutomatedSetup() }
        }

        if vm.steamAccount == nil {
            NoticeCard(
                symbol: "person.crop.circle.badge.plus", tint: Theme.accent,
                title: "Sign in to Steam to see your whole library",
                detail: "Sign in right here — MacTorq lists, installs and launches your games without opening Steam.",
                actionTitle: "Sign In") { vm.presentSignIn() }
        } else if vm.isSyncingLibrary, let status = vm.librarySyncStatus {
            NoticeCard(symbol: "arrow.triangle.2.circlepath", tint: Theme.accent,
                       title: "Updating your library", detail: status, showsProgress: true)
        }
    }

    // MARK: - Downloads

    private var downloads: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Downloads", systemImage: "arrow.down.circle.fill")
                .font(.headline)
            ForEach(activeJobs, id: \.appID) { job in
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(job.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                            Spacer()
                            Text(job.isQueued ? "Queued" : jobDetail(job))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        if job.isQueued {
                            ProgressView(value: 0).tint(.secondary)
                        } else if job.bytesTotal > 0 {
                            ProgressView(value: job.fraction).tint(Theme.accent)
                        } else {
                            ProgressView().progressViewStyle(.linear).tint(Theme.accent)
                        }
                    }
                    Button {
                        vm.cancelInstall(appID: job.appID)
                    } label: {
                        Image(systemName: "xmark.circle.fill").font(.title3)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Cancel")
                }
            }
        }
        .card(accent: Theme.accent)
    }

    private func jobDetail(_ job: InstallJob) -> String {
        guard job.bytesTotal > 0 else { return job.phase }
        return "\(job.phase) · \(formatBytes(job.bytesDone)) of \(formatBytes(job.bytesTotal)) · \(Int(job.fraction * 100))%"
    }

    // MARK: - Empty

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: search.isEmpty ? "gamecontroller" : "magnifyingglass")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.secondary)
            Text(emptyMessage)
                .font(.headline)
            if filter == .installed && search.isEmpty {
                Text("Pick a game under All Games and press Install.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 60)
    }

    private var emptyMessage: String {
        if !search.isEmpty { return "No games match “\(search)”" }
        switch filter {
        case .installed: return "No games installed yet"
        case .racing: return "No racing games found"
        case .all: return vm.steamAccount == nil ? "Your games will appear here" : "Your library is empty"
        }
    }
}

// MARK: - Game card

private struct GameCard: View {
    @ObservedObject var vm: AppViewModel
    let entry: LibraryEntry
    let onUninstall: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            GameArtwork(appID: entry.appID, name: entry.name, localURL: vm.localArtwork(appId: entry.appID))
                .overlay(alignment: .topLeading) { badges.padding(8) }

            HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.name)
                        .font(.system(.subheadline, design: .rounded).weight(.bold))
                        .lineLimit(1)
                        .help(entry.name)
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                GameMenu(vm: vm, entry: entry, onUninstall: onUninstall)
            }

            primaryAction
        }
        .card(accent: entry.isRunning ? Theme.live : Theme.accent)
        .contextMenu { GameMenuItems(vm: vm, entry: entry, onUninstall: onUninstall) }
    }

    private var caption: String {
        if entry.isBlockedByAntiCheat { return "Anti-cheat blocks it on Mac" }
        if entry.isInstalled {
            return entry.sizeBytes.map { "Installed · \(formatBytes($0))" } ?? "Installed"
        }
        if entry.source == .custom { return "Executable not found" }
        if !entry.isOwned && vm.steamAccount != nil { return "Not in your Steam library" }
        return entry.sizeBytes.map { "About \(formatBytes($0))" } ?? "Not installed"
    }

    private var badges: some View {
        HStack(spacing: 5) {
            if entry.isRacing {
                Badge(text: "FFB", symbol: "steeringwheel", tint: Theme.accent)
            }
            if entry.isRunning {
                Badge(text: "Playing", symbol: "play.fill", tint: Theme.live)
            }
        }
    }

    @ViewBuilder
    private var primaryAction: some View {
        if let job = vm.installJobs[entry.appID] {
            HStack(spacing: 8) {
                ProgressView(value: job.isQueued ? 0 : job.fraction)
                    .tint(Theme.accent)
                Text(job.isQueued ? "Queued" : "\(Int(job.fraction * 100))%")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .frame(minWidth: 40, alignment: .trailing)
                Button { vm.cancelInstall(appID: entry.appID) } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .help("Cancel download")
            }
            .frame(height: 28)
        } else if entry.isBlockedByAntiCheat {
            wideButton("Not Supported", symbol: "nosign", style: .secondary) {}
                .disabled(true)
        } else if entry.isRunning {
            wideButton("Playing", symbol: "waveform", style: .secondary) {}
                .disabled(true)
        } else if entry.isInstalled {
            if vm.launchingGameID == entry.id {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Starting…").font(.callout.weight(.medium))
                }
                .frame(maxWidth: .infinity, minHeight: 28)
            } else {
                wideButton("Play", symbol: "play.fill", style: .play) { vm.play(entry) }
                    .disabled(vm.launchingGameID != nil || !vm.isRuntimeReady)
            }
        } else if entry.appID > 0 && (entry.isOwned || vm.steamAccount == nil) {
            wideButton("Install", symbol: "arrow.down.circle.fill", style: .primary) { vm.install(entry) }
        } else if entry.appID > 0 {
            wideButton("View in Store", symbol: "cart", style: .secondary) { vm.openStorePage(entry) }
        } else {
            wideButton("Missing", symbol: "questionmark.folder", style: .secondary) {}
                .disabled(true)
        }
    }

    enum ActionStyle { case primary, play, secondary }

    private func wideButton(_ title: String, symbol: String, style: ActionStyle, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.callout.weight(.semibold))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .tint(style == .play ? Theme.live : style == .primary ? Theme.accent : Color.secondary.opacity(0.5))
    }
}

/// The ⋯ menu on a card.
private struct GameMenu: View {
    @ObservedObject var vm: AppViewModel
    let entry: LibraryEntry
    let onUninstall: () -> Void

    var body: some View {
        Menu {
            GameMenuItems(vm: vm, entry: entry, onUninstall: onUninstall)
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

private struct GameMenuItems: View {
    @ObservedObject var vm: AppViewModel
    let entry: LibraryEntry
    let onUninstall: () -> Void

    var body: some View {
        if entry.isInstalled {
            Button("Play") { vm.play(entry) }
                .disabled(entry.isRunning || entry.isBlockedByAntiCheat)
            Divider()
        }

        Picker("Graphics", selection: Binding(
            get: { vm.renderer(for: entry) },
            set: { vm.setRenderer($0, for: entry) }
        )) {
            ForEach(RendererChoice.allCases, id: \.self) { Text($0.displayName).tag($0) }
        }

        if entry.racing == nil && entry.appID > 0 {
            Picker("Launch", selection: Binding(
                get: { vm.launchMode(for: entry) },
                set: { vm.setLaunchMode($0, for: entry) }
            )) {
                ForEach(SteamLaunchMode.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
        }

        if let racing = entry.racing {
            Picker("Force Feedback Preset", selection: Binding(
                get: { vm.resolvedPreset(for: racing)?.name ?? racing.activePreset },
                set: { vm.updateGamePreset(gameId: racing.id, preset: $0) }
            )) {
                ForEach(vm.presets) { Text($0.name).tag($0.name) }
            }
        }

        Divider()
        if entry.isInstalled {
            Button("Show in Finder") { vm.revealInFinder(entry) }
            if entry.appID > 0 && entry.isOwned && vm.steamAccount != nil {
                Button("Verify Game Files") { vm.install(entry) }
                    .disabled(vm.installJobs[entry.appID] != nil)
            }
        }
        if entry.appID > 0 {
            Button("View in Steam Store") { vm.openStorePage(entry) }
        }
        if entry.isInstalled && entry.appID > 0 && entry.source == .steam {
            Divider()
            Button("Uninstall…", role: .destructive) { onUninstall() }
                .disabled(entry.isRunning || vm.installJobs[entry.appID] != nil)
        }
    }
}

// MARK: - Shared pieces

private struct Badge: View {
    var text: String
    var symbol: String
    var tint: Color

    var body: some View {
        Label(text, systemImage: symbol)
            .font(.caption2.weight(.bold))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .foregroundStyle(.white)
            .background(tint.opacity(0.9), in: Capsule())
            .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
    }
}

/// A one-line status or call to action at the top of a page.
struct NoticeCard: View {
    var symbol: String
    var tint: Color
    var title: String
    var detail: String
    var showsProgress = false
    var actionTitle: String?
    var action: (() -> Void)?

    init(symbol: String, tint: Color, title: String, detail: String, showsProgress: Bool = false,
         actionTitle: String? = nil, action: (() -> Void)? = nil) {
        self.symbol = symbol
        self.tint = tint
        self.title = title
        self.detail = detail
        self.showsProgress = showsProgress
        self.actionTitle = actionTitle
        self.action = action
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 34, height: 34)
                .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer()
            if showsProgress {
                ProgressView().controlSize(.small)
            }
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.borderedProminent)
                    .tint(tint)
            }
        }
        .card(accent: tint)
    }
}

/// Signed-in account chip with a menu, or a Sign In button.
struct AccountButton: View {
    @ObservedObject var vm: AppViewModel

    var body: some View {
        if let account = vm.steamAccount {
            Menu {
                Text("Signed in as \(account.username)")
                Button("Refresh Library") { vm.syncLibrary() }
                Divider()
                Button("Sign Out of Steam") { vm.signOut() }
            } label: {
                HStack(spacing: 6) {
                    Text(String(account.username.prefix(1)).uppercased())
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 20, height: 20)
                        .background(Theme.accent, in: Circle())
                    Text(account.username).lineLimit(1)
                }
            }
            .fixedSize()
        } else {
            Button {
                vm.presentSignIn()
            } label: {
                Label("Sign In", systemImage: "person.crop.circle")
            }
            .buttonStyle(.borderedProminent)
        }
    }
}

/// Cover art for a game card: Steam's local cache, then its public CDN, then a gradient
/// monogram when neither has art (custom games, or offline).
struct GameArtwork: View {
    var appID: Int
    var name: String
    var localURL: URL?

    @StateObject private var attemptState = ViewState(0)
    private var attempt: Int { attemptState.value }

    private var urls: [URL] {
        (localURL.map { [$0] } ?? []) + SteamAppInfo.headerImageURLs(appID: appID)
    }

    var body: some View {
        // Steam headers are 460×215; holding that ratio keeps every card the same height.
        Color.clear
            .aspectRatio(460.0 / 215.0, contentMode: .fit)
            .overlay {
                if attempt < urls.count {
                    AsyncImage(url: urls[attempt], transaction: Transaction(animation: .easeOut(duration: 0.25))) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().aspectRatio(contentMode: .fill)
                        case .failure:
                            placeholder.onAppear { attemptState.value += 1 }
                        default:
                            placeholder
                        }
                    }
                    .id(attempt)
                } else {
                    placeholder
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var placeholder: some View {
        LinearGradient(
            colors: [Theme.accentSoft, Theme.accent, Color(red: 0.06, green: 0.15, blue: 0.29)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .overlay(alignment: .bottomLeading) {
            Text(monogram)
                .font(.system(size: 40, weight: .heavy, design: .rounded))
                .foregroundStyle(.white.opacity(0.28))
                .padding(12)
        }
    }

    private var monogram: String {
        name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined()
    }
}

func formatBytes(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}
