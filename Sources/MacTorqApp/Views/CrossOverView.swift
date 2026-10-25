import MacTorqCore
import SwiftUI

public struct CrossOverView: View {
    @ObservedObject public var vm: AppViewModel

    public init(vm: AppViewModel) {
        self.vm = vm
    }

    public var body: some View {
        let dlls = vm.crossOverManager.locateProxyDLLs()

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("CrossOver & DirectInput 8 Proxy Installer")
                                .font(.title2.bold())
                            Text("Injects MacTorqDI dinput8.dll into your F1 25 CrossOver bottle and configures Wine DLL overrides.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if vm.hasCustomBottlesPath {
                            Button("Reset to Default") {
                                vm.resetBottlesFolderToDefault()
                            }
                            .buttonStyle(.bordered)
                        }
                        Button("Choose Custom Bottles Folder...") {
                            vm.chooseCustomBottlesFolder()
                        }
                        .buttonStyle(.bordered)
                        Button("Rescan Bottles") {
                            vm.refreshBottles()
                        }
                        .buttonStyle(.borderedProminent)
                    }

                    Divider()

                    HStack(spacing: 8) {
                        Image(systemName: vm.hasCustomBottlesPath ? "folder.fill.badge.gearshape" : "folder")
                            .foregroundStyle(vm.hasCustomBottlesPath ? .cyan : .secondary)
                        Text("Active Search Path:")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        Text(vm.activeBottlesSearchPath)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                        Spacer()
                        Text(vm.hasCustomBottlesPath ? "Custom Path" : "Default Path")
                            .font(.caption2.bold())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(Capsule().fill((vm.hasCustomBottlesPath ? Color.cyan : Color.secondary).opacity(0.2)))
                            .foregroundStyle(vm.hasCustomBottlesPath ? .cyan : .secondary)
                    }
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))

                HStack(spacing: 16) {
                    dllBadge("64-bit Proxy (x64/dinput8.dll)", url: dlls.x64)
                    dllBadge("32-bit Proxy (x86/dinput8.dll)", url: dlls.x86)
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("Discovered CrossOver Bottles (\(vm.bottles.count))")
                        .font(.headline)

                    if vm.bottles.isEmpty {
                        Text("No CrossOver bottles found in \(vm.activeBottlesSearchPath).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 12)
                    } else {
                        ForEach(vm.bottles) { b in
                            HStack(spacing: 14) {
                                Image(systemName: b.isReady ? "checkmark.seal.fill" : "shippingbox")
                                    .font(.title2)
                                    .foregroundStyle(b.isReady ? .green : .secondary)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(b.name)
                                        .font(.headline)
                                    Text(b.url.path)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    HStack(spacing: 8) {
                                        Text(b.proxyInstalled ? "dinput8.dll Installed" : "Stock Wine DLL")
                                            .font(.caption2.bold())
                                            .foregroundStyle(b.proxyInstalled ? .green : .orange)
                                        Text("•")
                                        Text(b.dllOverrideConfigured ? "Override: native,builtin" : "Override Not Set")
                                            .font(.caption2)
                                            .foregroundStyle(b.dllOverrideConfigured ? .green : .secondary)
                                    }
                                }
                                Spacer()
                                if b.isReady {
                                    Button("Reinstall") {
                                        vm.installProxy(into: b)
                                    }
                                    .buttonStyle(.bordered)
                                    Button("Uninstall Proxy") {
                                        vm.uninstallProxy(from: b)
                                    }
                                    .buttonStyle(.bordered)
                                    .tint(.red)
                                } else {
                                    Button("Install MacTorqDI Proxy") {
                                        vm.installProxy(into: b)
                                    }
                                    .buttonStyle(.borderedProminent)
                                }
                            }
                            .padding(12)
                            .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.08)))
                        }
                    }
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))

                VStack(alignment: .leading, spacing: 6) {
                    Label("F1 25 In-Game Telemetry Setup", systemImage: "gamecontroller")
                        .font(.headline)
                    Text("1. Open F1 25 → Settings → Telemetry Settings.")
                    Text("2. Set UDP Telemetry = On, UDP IP Address = 127.0.0.1, UDP Port = 20777, UDP Send Rate = 60Hz, UDP Format = 2025.")
                    Text("3. Install the MacTorqDI Proxy into your Steam / EA App bottle above so DirectInput8 FFB effects stream to UDP port 41820.")
                }
                .font(.caption)
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
            }
            .padding(16)
        }
    }

    private func dllBadge(_ label: String, url: URL?) -> some View {
        HStack {
            Image(systemName: url != nil ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(url != nil ? .green : .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.caption.bold())
                Text(url?.path ?? "Not built — run 'make -C Windows/MacTorqDI'")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
    }
}
