import AppKit
import MacTorqCore
import SwiftUI

@main
struct MacTorqApp: App {
    @StateObject private var vm = AppViewModel()

    var body: some Scene {
        WindowGroup("MacTorq v\(MacTorqVersion.current) — Multi-Sim Force Feedback & Telemetry") {
            MainContentView(vm: vm)
                .frame(minWidth: 980, minHeight: 680)
        }
        .commands {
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
                HStack {
                    Image(systemName: "info.circle.fill")
                    Text(banner)
                        .font(.caption)
                    Spacer()
                    Button("Dismiss") { vm.statusBanner = nil }
                        .buttonStyle(.plain)
                        .font(.caption.bold())
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Color.accentColor.opacity(0.15))
            }

            TabView(selection: $vm.selectedTab) {
                DashboardView(vm: vm)
                    .tabItem { Label("Dashboard", systemImage: "gauge.with.dots.needle.67percent") }
                    .tag(0)

                PresetEditorView(vm: vm)
                    .tabItem { Label("Presets & Tuning", systemImage: "slider.horizontal.3") }
                    .tag(1)

                CrossOverView(vm: vm)
                    .tabItem { Label("CrossOver Installer", systemImage: "shippingbox.and.arrow.backward") }
                    .tag(2)

                LogViewerView(vm: vm)
                    .tabItem { Label("Diagnostics & Logs", systemImage: "terminal") }
                    .tag(3)
            }
        }
    }
}
