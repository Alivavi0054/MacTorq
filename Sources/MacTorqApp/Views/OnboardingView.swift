import MacTorqCore
import SwiftUI

/// First-run walkthrough: welcome → Windows runtime (installs itself) → Steam sign-in →
/// library. Each step can be skipped; everything it does is also on the Setup tab.
struct OnboardingView: View {
    @ObservedObject var vm: AppViewModel
    @StateObject private var stepState = ViewState(0)
    private var step: Int {
        get { stepState.value }
        nonmutating set { stepState.value = newValue }
    }

    private let stepTitles = ["Welcome", "Windows", "Steam", "Library"]

    var body: some View {
        VStack(spacing: 0) {
            stepper
                .padding(.top, 22)
                .padding(.bottom, 8)

            Group {
                switch step {
                case 0: welcome
                case 1: runtime
                case 2: account
                default: library
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.horizontal, 40)
            .padding(.top, 18)
            .transition(.opacity)
            .animation(.easeOut(duration: 0.2), value: step)
        }
        .frame(width: 640, height: 540)
        .background(Theme.canvas)
    }

    // MARK: - Stepper

    private var stepper: some View {
        HStack(spacing: 6) {
            ForEach(stepTitles.indices, id: \.self) { index in
                HStack(spacing: 6) {
                    Circle()
                        .fill(index <= step ? Theme.accent : Color.secondary.opacity(0.3))
                        .frame(width: 8, height: 8)
                    Text(stepTitles[index])
                        .font(.caption.weight(index == step ? .bold : .regular))
                        .foregroundStyle(index == step ? .primary : .secondary)
                }
                if index < stepTitles.count - 1 {
                    Rectangle()
                        .fill(index < step ? Theme.accent : Color.secondary.opacity(0.25))
                        .frame(width: 28, height: 2)
                }
            }
        }
    }

    // MARK: - Welcome

    private var welcome: some View {
        VStack(spacing: 18) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .frame(width: 112, height: 112)
                .shadow(color: Theme.accent.opacity(0.3), radius: 12, y: 6)
            Text("Welcome to MacTorq")
                .font(.system(size: 30, weight: .heavy, design: .rounded))
            Text("Play your Windows games on your Mac. MacTorq sets up everything for you — there are no bottles to manage and you never have to open Steam.")
                .font(.title3)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 10) {
                feature("shippingbox.fill", "Installs its own Windows runtime, ready in a few minutes")
                feature("person.crop.circle.badge.checkmark", "Sign in to Steam right here in MacTorq")
                feature("square.grid.2x2.fill", "Your whole library, with one-click Install and Play")
                feature("steeringwheel", "Native force feedback for racing wheels")
            }
            .padding(.top, 4)

            Spacer()
            footer(primary: "Get Started", onPrimary: { step = 1 })
        }
    }

    private func feature(_ symbol: String, _ text: String) -> some View {
        Label {
            Text(text).font(.callout)
        } icon: {
            Image(systemName: symbol).foregroundStyle(Theme.accent).frame(width: 22)
        }
    }

    // MARK: - Runtime

    private var runtimeIDs: Set<String> { ["rosetta", "runtime", "prefix", "steamcmd"] }

    private var runtime: some View {
        VStack(alignment: .leading, spacing: 16) {
            stepHeader(
                "Setting up Windows",
                "MacTorq is downloading a Windows runtime and building a Windows 11 environment. This takes a few minutes the first time — you can leave it running.")

            VStack(alignment: .leading, spacing: 10) {
                ForEach(vm.setupComponents.filter { runtimeIDs.contains($0.id) }) { component in
                    HStack(spacing: 10) {
                        if component.isReady {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.live)
                        } else if vm.isRunningSetup {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "circle.dashed").foregroundStyle(.secondary)
                        }
                        Text(component.title).font(.callout.weight(.medium))
                        Spacer()
                    }
                }
            }
            .card(accent: Theme.accent)

            if vm.isRunningSetup, let last = vm.setupLog.last {
                Text(last)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            if let failure = vm.setupFailure, !vm.isRunningSetup {
                Label(failure, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(Theme.danger)
                    .lineLimit(4)
                    .textSelection(.enabled)
            }

            Spacer()
            footer(
                primary: vm.isRunningSetup ? "Setting Up…" : (vm.isRuntimeReady ? "Continue" : "Retry Setup"),
                primaryDisabled: vm.isRunningSetup,
                secondary: "Skip for Now"
            ) {
                if vm.isRuntimeReady {
                    step = 2
                } else {
                    vm.runAutomatedSetup()
                }
            } onSecondary: {
                step = 2
            }
        }
        .onAppear {
            if !vm.isRuntimeReady && !vm.isRunningSetup { vm.runAutomatedSetup() }
        }
    }

    // MARK: - Account

    private var account: some View {
        VStack(alignment: .leading, spacing: 16) {
            stepHeader(
                "Sign in to Steam",
                "MacTorq uses Valve's official SteamCMD to list your games and download them, so the Steam window never needs to open.")
            SteamSignInPanel(vm: vm, onFinished: { step = 3 }, finishTitle: "Continue")
                .card(accent: Theme.accent)
            Spacer()
            if vm.steamAccount == nil {
                footer(primary: nil, secondary: "Skip for Now", onSecondary: { step = 3 })
            }
        }
    }

    // MARK: - Library

    private var library: some View {
        VStack(spacing: 18) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 56))
                .foregroundStyle(Theme.live)
                .padding(.top, 20)
            Text("You're all set")
                .font(.system(size: 28, weight: .heavy, design: .rounded))
            Text(librarySummary)
                .font(.title3)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if vm.isSyncingLibrary {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(vm.librarySyncStatus ?? "Loading your library…").font(.callout)
                }
            }
            Spacer()
            footer(primary: "Open My Library", onPrimary: { vm.finishOnboarding() })
        }
    }

    private var librarySummary: String {
        if vm.steamAccount == nil {
            return "Sign in to Steam from the Library whenever you're ready. Installed games and anything you add by hand show up there too."
        }
        if let owned = vm.ownedGames {
            return "\(owned.count) Windows games found on your Steam account. Pick one and press Install — MacTorq does the rest."
        }
        return "Your Steam library is loading. Pick a game and press Install — MacTorq does the rest."
    }

    // MARK: - Pieces

    private func stepHeader(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 24, weight: .bold, design: .rounded))
            Text(detail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func footer(
        primary: String?,
        primaryDisabled: Bool = false,
        secondary: String? = nil,
        onPrimary: @escaping () -> Void = {},
        onSecondary: @escaping () -> Void = {}
    ) -> some View {
        HStack {
            if let secondary {
                Button(secondary, action: onSecondary)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let primary {
                Button(primary, action: onPrimary)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .disabled(primaryDisabled)
            }
        }
        .padding(.bottom, 26)
    }
}
