import MacTorqCore
import SwiftUI

/// The Setup tab: MacTorq's own Windows runtime, start to finish.
///
/// Wine prefixes, bottles, DLL overrides and `winebus` registry keys are plumbing, not
/// features — the user wants to play their games. So this screen shows what is ready, one
/// button that does everything that is not, and the one thing only the user can do: sign in
/// to Steam, which happens here in MacTorq rather than in Steam's window.
public struct SetupView: View {
    @ObservedObject public var vm: AppViewModel

    public init(vm: AppViewModel) {
        self.vm = vm
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                componentChecklist
                    .card(accent: Theme.accent)
                manualSteps
                    .card(accent: Theme.accent)
                advanced
                    .card(accent: Theme.accent)
                if !vm.setupLog.isEmpty {
                    progressLog
                        .card(accent: Theme.accent)
                }
            }
            .padding(20)
        }
    }

    // MARK: - Header & primary action

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            PageHeader(
                title: "Setup",
                subtitle: """
                    MacTorq runs Windows games on your Mac, and drives racing wheels natively \
                    at 500 Hz. Everything below installs itself — press the button and leave it running.
                    """,
                symbol: "wand.and.stars"
            ) {
                VStack(alignment: .trailing, spacing: 6) {
                    Button {
                        vm.runAutomatedSetup()
                    } label: {
                        HStack(spacing: 6) {
                            if vm.isRunningSetup {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "wand.and.stars")
                            }
                            Text(vm.isRunningSetup ? "Setting up…" : "Set Up Everything")
                                .fontWeight(.semibold)
                        }
                        .frame(minWidth: 150)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(vm.isRunningSetup)

                    Button("Re-check") { vm.refreshLibrary() }
                        .buttonStyle(.plain)
                        .font(.caption)
                        .disabled(vm.isRunningSetup)
                }
            }

            if vm.isRunningSetup {
                // A first run pulls ~260 MB (wrapper template + Wine engine) and runs
                // wineboot, so saying "a few minutes" up front stops it reading as a hang.
                Label(
                    "Downloading and configuring. First run takes several minutes — it is safe to leave this and come back.",
                    systemImage: "clock"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            if let failure = vm.setupFailure {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.danger)
                    Text(failure)
                        .font(.caption)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .background(Theme.danger.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    // MARK: - Component status

    private var componentChecklist: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Components")
                .font(.headline)

            ForEach(vm.setupComponents) { component in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: component.isReady ? "checkmark.circle.fill" : "circle.dashed")
                        .foregroundStyle(component.isReady ? Theme.live : Theme.waiting)
                        .font(.system(size: 15))
                        .frame(width: 18)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(component.title)
                            .font(.subheadline.weight(.medium))
                        Text(component.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    if component.id == "account", vm.steamAccount == nil {
                        Button("Sign In") { vm.presentSignIn() }
                            .controlSize(.small)
                            .buttonStyle(.borderedProminent)
                    }
                    if component.id == "steam", component.isReady, !vm.steamLogin.isSignedIn {
                        Button("Connect…") { vm.connectSteamBackgroundService() }
                            .controlSize(.small)
                            .help("Only needed for games that use Steam DRM. Opens Steam's sign-in once; it stays hidden afterwards.")
                    }
                    Text(component.isReady ? "Ready" : "Pending")
                        .font(.caption2.bold())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(
                            Capsule().fill((component.isReady ? Theme.live : Theme.waiting).opacity(0.18))
                        )
                        .foregroundStyle(component.isReady ? Theme.live : Theme.waiting)
                }
                .padding(.vertical, 2)
            }
        }
    }

    // MARK: - What only the user can do

    private var manualSteps: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("What's Left for You")
                .font(.headline)
            Text("""
                MacTorq handles the runtime, Steam, drivers and graphics. These involve your \
                account and your purchases, so they are yours.
                """)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            instructionRow(
                number: 1,
                title: vm.steamAccount.map { "Signed in to Steam as \($0.username) ✓" } ?? "Sign in to Steam",
                body: vm.steamAccount == nil
                    ? """
                        Press Sign In above and use your Steam account name, password and Steam Guard \
                        code. It happens here in MacTorq — Steam's window never opens. Your password goes \
                        to Valve's official SteamCMD and is never saved.
                        """
                    : """
                        Your library comes from your Steam account and refreshes by itself. Sign out from \
                        the account button in the Library at any time.
                        """
            )
            instructionRow(
                number: 2,
                title: "Install games from the Library",
                body: """
                    Every game on your account has an Install button. Downloads run in the background \
                    straight into the Windows environment, and MacTorq picks the right graphics backend \
                    and launch options when you press Play.
                    """
            )
            instructionRow(
                number: 3,
                title: vm.steamLogin.isSignedIn
                    ? "Steam background service connected ✓"
                    : "Only if a game asks for Steam: connect the background service",
                body: """
                    Games that use Steam DRM need Steam running in the background. MacTorq starts it \
                    hidden for those games. It has to be signed in once — press Connect on the Steam \
                    Background Service row, sign in, and close the window. Most players never need this.
                    """
            )

            if vm.needsD3DMetalOptIn {
                instructionRow(
                    number: 4,
                    title: "Optional: enable D3DMetal for best performance",
                    body: """
                        D3DMetal is Apple's Direct3D-to-Metal translator and is covered by Apple's own licence, \
                        so MacTorq cannot enable it for you. Open Sikarugir Creator, tick D3DMetal for the \
                        MacTorqSteam wrapper, and accept Apple's agreement. Until then MacTorq uses DXMT, \
                        which needs no licence and works out of the box.
                        """
                )
            }
        }
    }

    // MARK: - Advanced

    private var advanced: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Advanced")
                .font(.headline)
            Text("""
                Direct access to the Windows environment (the bottle) for tweaks MacTorq does not \
                make itself: DLL overrides, Windows version, registry keys, installers for games \
                outside Steam. Changes here can stop games from starting; Set Up Everything \
                re-applies MacTorq's own settings.
                """)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), alignment: .leading)], alignment: .leading, spacing: 8) {
                ForEach(SikarugirRuntime.WrapperTool.allCases) { tool in
                    Button(tool.title) { vm.openWrapperTool(tool) }
                }
                Button("Run Windows Program…") { vm.runWindowsProgram() }
                Button("Show C: Drive in Finder") { vm.revealCDrive() }
                Button("Open Wine Log") { vm.openWineLog() }
            }
            .disabled(vm.advancedWrapper == nil)

            if vm.advancedWrapper == nil {
                Text("Available once the Windows environment is set up.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func instructionRow(number: Int, title: String, body: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)")
                .font(.caption.bold())
                .frame(width: 20, height: 20)
                .background(Circle().fill(Color.accentColor.opacity(0.18)))
                .foregroundStyle(Color.accentColor)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                Text(body)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Live progress

    private var progressLog: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Setup Progress")
                    .font(.headline)
                Spacer()
                Button("Clear") { vm.setupLog = [] }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .disabled(vm.isRunningSetup)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(vm.setupLog.enumerated()), id: \.offset) { index, line in
                            Text(line)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(line.hasPrefix("FAILED:") ? Theme.danger : .primary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(index)
                        }
                    }
                    .padding(8)
                }
                .frame(height: 180)
                .background(Theme.well, in: RoundedRectangle(cornerRadius: 8))
                .onChange(of: vm.setupLog.count) { _, newCount in
                    // Keep the newest line visible; a stalled view during a long install is
                    // indistinguishable from a stalled install.
                    withAnimation { proxy.scrollTo(newCount - 1, anchor: .bottom) }
                }
            }
        }
    }
}
