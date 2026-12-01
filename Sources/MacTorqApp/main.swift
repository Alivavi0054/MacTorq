import AppKit
import MacTorqCore
import SwiftUI

@main
struct MacTorqApp: App {
    @StateObject private var vm = AppViewModel()

    var body: some Scene {
        WindowGroup("MacTorq") {
            MainContentView(vm: vm)
                .frame(minWidth: 1060, minHeight: 700)
                .sheet(isPresented: $vm.isShowingOnboarding) {
                    OnboardingView(vm: vm)
                        .interactiveDismissDisabled()
                }
                .sheet(isPresented: $vm.isShowingSignIn) {
                    SteamSignInSheet(vm: vm)
                }
                .tint(Theme.accent)
                // Light-blue theme by default; the navy palette in Theme still serves
                // dark appearance if this is ever made a user setting.
                .preferredColorScheme(.light)
                .onOpenURL { vm.handle(url: $0) }
                // Route links into the existing window rather than opening a new one.
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
        }
        .handlesExternalEvents(matching: ["*"])
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandMenu("Go") {
                ForEach(SidebarItem.all) { item in
                    Button(item.title) { vm.selectedTab = item.id }
                        .keyboardShortcut(KeyEquivalent(Character("\(item.id + 1)")), modifiers: [.command])
                }
            }
            CommandMenu("Steam") {
                if vm.steamAccount == nil {
                    Button("Sign In to Steam…") { vm.presentSignIn() }
                } else {
                    Button("Refresh Library") { vm.syncLibrary() }
                        .keyboardShortcut("r", modifiers: [.command, .shift])
                    Button("Sign Out of Steam") { vm.signOut() }
                }
                Divider()
                Button("Add Windows Game (.exe)…") { vm.chooseCustomGameExecutable() }
                Button("Show Welcome Guide") { vm.isShowingOnboarding = true }
            }
            CommandMenu("Engine") {
                Button(vm.snapshot.demoModeActive ? "Stop Demo Lap" : "Start Demo Lap") {
                    vm.toggleDemoMode()
                }
                .keyboardShortcut("d", modifiers: [.command])

                Button("Emergency Zero Torque") {
                    vm.emergencyStop()
                }
                .keyboardShortcut(".", modifiers: [.command])

                Divider()
                Button("Rescan USB HID Wheels") {
                    vm.rescanDevices()
                }
                .keyboardShortcut("r", modifiers: [.command])

                Divider()
                Button("Check for GitHub Updates...") {
                    vm.checkForUpdates(silentIfCurrent: false)
                }
                .keyboardShortcut("u", modifiers: [.command])
            }
        }
    }
}

struct MainContentView: View {
    @ObservedObject var vm: AppViewModel

    var body: some View {
        VStack(spacing: 0) {
            if let update = vm.availableUpdate, update.isUpdateAvailable {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.down.circle.fill")
                        .foregroundStyle(.green)
                    Text("Update Available: \(update.title) (\(update.tagName)) — You are running v\(update.currentVersion)")
                        .font(.caption.bold())
                    Spacer()
                    Button("View Release on GitHub") {
                        vm.openUpdateDownload(update)
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                    Button("Dismiss") {
                        vm.availableUpdate = nil
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Color.green.opacity(0.14))
            }

            if let banner = vm.statusBanner {
                // Failures are the banners that matter (device open errors, install
                // problems), so they get the warning tint rather than the neutral one.
                let isProblem = ["could not", "failed", "error", "no racing wheels"]
                    .contains { banner.localizedCaseInsensitiveContains($0) }
                let tint = isProblem ? Theme.danger : Color.accentColor
                HStack(spacing: 8) {
                    Image(systemName: isProblem ? "exclamationmark.triangle.fill" : "info.circle.fill")
                        .foregroundStyle(tint)
                    Text(banner)
                        .font(.caption)
                        .textSelection(.enabled)
                    Spacer()
                    Button("Dismiss") { vm.statusBanner = nil }
                        .buttonStyle(.plain)
                        .font(.caption.bold())
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(tint.opacity(0.15))
                .overlay(alignment: .leading) {
                    Rectangle().fill(tint).frame(width: 3)
                }
            }

            HStack(spacing: 0) {
                Sidebar(vm: vm)
                    .frame(width: 216)

                Rectangle()
                    .fill(Theme.hairline)
                    .frame(width: 1)

                ZStack {
                    Theme.canvas.ignoresSafeArea()
                    destination
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .id(vm.selectedTab)
                        .transition(.opacity)
                }
                .animation(.easeOut(duration: 0.18), value: vm.selectedTab)
            }
        }
    }

    @ViewBuilder
    private var destination: some View {
        switch vm.selectedTab {
        case 1: DashboardView(vm: vm)
        case 2: CoachView(coach: vm.coach)
        case 3: PresetEditorView(vm: vm)
        case 4: SetupView(vm: vm)
        case 5: LogViewerView(vm: vm)
        default: GameLibraryView(vm: vm)
        }
    }
}

/// One sidebar destination. The tag values match the old `TabView` tags so
/// `AppViewModel.selectedTab` (which other views set to jump between screens) is unchanged.
struct SidebarItem: Identifiable {
    let id: Int
    let title: String
    let symbol: String

    static let all: [SidebarItem] = [
        .init(id: 0, title: "Library", symbol: "square.grid.2x2.fill"),
        .init(id: 1, title: "Dashboard", symbol: "gauge.with.dots.needle.67percent"),
        .init(id: 2, title: "Driving Coach", symbol: "figure.walk.motion"),
        .init(id: 3, title: "Presets & Tuning", symbol: "slider.horizontal.3"),
        .init(id: 4, title: "Setup", symbol: "wand.and.stars"),
        .init(id: 5, title: "Diagnostics", symbol: "terminal"),
    ]
}

/// Branded navigation column: the app mark, the destinations, and live status lights
/// for the three things a driver cares about before a session.
private struct Sidebar: View {
    @ObservedObject var vm: AppViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            brand
                .padding(.horizontal, 16)
                .padding(.top, 40) // clears the traffic lights over the hidden title bar
                .padding(.bottom, 20)

            VStack(spacing: 3) {
                ForEach(SidebarItem.all) { item in
                    row(item)
                }
            }
            .padding(.horizontal, 10)

            Spacer()

            statusLights
                .padding(14)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.sidebar.ignoresSafeArea())
    }

    private var brand: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 0) {
                Text("MacTorq")
                    .font(.system(size: 17, weight: .heavy, design: .rounded))
                Text("Windows games on Mac")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func row(_ item: SidebarItem) -> some View {
        let selected = vm.selectedTab == item.id
        return Button {
            vm.selectedTab = item.id
        } label: {
            HStack(spacing: 10) {
                Image(systemName: item.symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 18)
                Text(item.title)
                    .font(.system(size: 13, weight: selected ? .semibold : .medium))
                Spacer()
            }
            .foregroundStyle(selected ? Color.white : Color.primary.opacity(0.8))
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(selected
                          ? AnyShapeStyle(LinearGradient(colors: [Theme.accent, Theme.accentSoft],
                                                         startPoint: .leading, endPoint: .trailing))
                          : AnyShapeStyle(Color.clear))
                    .shadow(color: selected ? Theme.accent.opacity(0.3) : .clear, radius: 5, y: 2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var statusLights: some View {
        let s = vm.snapshot
        return VStack(alignment: .leading, spacing: 8) {
            Text("STATUS")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.secondary)
                .tracking(0.8)
            light("Wheel", on: !s.discoveredWheels.isEmpty,
                  detail: s.discoveredWheels.isEmpty ? "Not connected" : s.activeWheelModel.displayName)
            light("Telemetry", on: s.telemetryFresh, detail: s.telemetryFresh ? "Live" : "Waiting")
            light("FFB Bridge", on: s.bridgeStatus.connected, detail: s.bridgeStatus.connected ? "Connected" : "Idle")
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func light(_ title: String, on: Bool, detail: String) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(on ? Theme.live : Color.secondary.opacity(0.45))
                .frame(width: 7, height: 7)
                .shadow(color: on ? Theme.live.opacity(0.8) : .clear, radius: 3)
            Text(title)
                .font(.caption.weight(.medium))
            Spacer(minLength: 4)
            Text(detail)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}
