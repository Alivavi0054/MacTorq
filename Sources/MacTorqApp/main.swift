import AppKit
import MacTorqCore
import SwiftUI

@main
struct MacTorqApp: App {
    @StateObject private var vm = AppViewModel()

    var body: some Scene {
        WindowGroup("MacTorq — F1 25 Force Feedback & Telemetry") {
            MainContentView(vm: vm)
                .frame(minWidth: 960, minHeight: 660)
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
            }
        }
    }
}

struct MainContentView: View {
    @ObservedObject var vm: AppViewModel

    var body: some View {
        VStack(spacing: 0) {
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
