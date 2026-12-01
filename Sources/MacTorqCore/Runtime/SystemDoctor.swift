import Foundation

/// Diagnostic inspector (`mactorqctl doctor` & UI diagnostics) that evaluates system state,
/// runtime dependencies, proxy readiness, wheel hardware, and anti-cheat compatibility.
public struct SystemDoctor: Sendable {

    public enum CheckSeverity: String, Codable, Sendable {
        case ok = "OK"
        case warning = "WARN"
        case error = "FAIL"
        case unsupported = "NOT SUPPORTED"
    }

    public struct DiagnosticCheck: Identifiable, Equatable, Sendable {
        public var id: String
        public var name: String
        public var severity: CheckSeverity
        public var summary: String
        public var fixStep: String?
        public var capturedLogs: [String]

        public init(
            id: String,
            name: String,
            severity: CheckSeverity,
            summary: String,
            fixStep: String? = nil,
            capturedLogs: [String] = []
        ) {
            self.id = id
            self.name = name
            self.severity = severity
            self.summary = summary
            self.fixStep = fixStep
            self.capturedLogs = capturedLogs
        }
    }

    public struct Report: Equatable, Sendable {
        public var checks: [DiagnosticCheck]
        public var discoveredGames: [DiscoveredGame]

        public var hasCriticalFailures: Bool {
            checks.contains { $0.severity == .error }
        }

        public init(checks: [DiagnosticCheck], discoveredGames: [DiscoveredGame]) {
            self.checks = checks
            self.discoveredGames = discoveredGames
        }

        public func formattedText() -> String {
            var lines: [String] = []
            lines.append("=== MacTorq System Doctor ===")
            for check in checks {
                lines.append("[\(check.severity.rawValue)] \(check.name): \(check.summary)")
                if let fix = check.fixStep, !fix.isEmpty {
                    lines.append("       -> Fix: \(fix)")
                }
                for log in check.capturedLogs {
                    lines.append("       | Log: \(log)")
                }
            }
            lines.append("")
            lines.append("=== Game Library Status (\(discoveredGames.count) profiles) ===")
            for game in discoveredGames {
                lines.append("- \(game.profile.name) [AppID \(game.profile.steamAppId)]: \(game.status.rawValue) — \(game.statusDetail)")
            }
            return lines.joined(separator: "\n")
        }
    }

    public static func inspect(
        runtimeManager: RuntimeManager,
        connectedWheels: [DiscoveredWheel] = []
    ) -> Report {
        var checks: [DiagnosticCheck] = []

        // 1. Rosetta 2 check
        let rosettaOK = runtimeManager.sikarugirRuntime.isRosettaInstalled()
        checks.append(DiagnosticCheck(
            id: "rosetta2",
            name: "Rosetta 2 (x86_64 translation)",
            severity: rosettaOK ? .ok : .warning,
            summary: rosettaOK ? "Rosetta 2 is installed and active." : "Rosetta 2 is missing.",
            fixStep: rosettaOK ? nil : "Run `mactorqctl setup` or `/usr/sbin/softwareupdate --install-rosetta --agree-to-license`."
        ))

        // 2. Primary Runtime (Sikarugir)
        let sikarugirInstalled = runtimeManager.sikarugirRuntime.isInstalled()
        let crossoverInstalled = runtimeManager.crossOverRuntime.isInstalled()
        if sikarugirInstalled {
            checks.append(DiagnosticCheck(
                id: "sikarugir",
                name: "Sikarugir Runtime (Primary)",
                severity: .ok,
                summary: "Sikarugir is installed from official GitHub organization."
            ))
        } else if crossoverInstalled {
            checks.append(DiagnosticCheck(
                id: "sikarugir",
                name: "Sikarugir Runtime (Primary)",
                severity: .warning,
                summary: "Sikarugir is not installed; CrossOver fallback is available.",
                fixStep: "Run `mactorqctl setup` or `brew tap Sikarugir-App/sikarugir && brew install --cask --no-quarantine Sikarugir-App/sikarugir/sikarugir`."
            ))
        } else {
            checks.append(DiagnosticCheck(
                id: "sikarugir",
                name: "Windows Runtime (Sikarugir / CrossOver)",
                severity: .warning,
                summary: "Neither Sikarugir nor CrossOver is installed yet.",
                fixStep: "Run `mactorqctl setup` to automatically install Sikarugir and provision a Windows 11 64-bit Steam wrapper."
            ))
        }

        // 3. D3DMetal availability & policy check
        let prefixes = runtimeManager.discoverAllPrefixes()
        let d3dMetalAvailable = runtimeManager.sikarugirRuntime.isD3DMetalAvailable(in: prefixes.first)
            || runtimeManager.crossOverRuntime.isD3DMetalAvailable(in: prefixes.first)
        checks.append(DiagnosticCheck(
            id: "d3dmetal",
            name: "D3DMetal / DXMT Graphics Translation",
            severity: .ok,
            summary: d3dMetalAvailable
                ? "Apple D3DMetal libraries detected; DXMT and DXVK available as fallbacks."
                : "D3DMetal not enabled yet (DXMT automatic fallback active).",
            fixStep: d3dMetalAvailable
                ? nil
                : "MacTorq does not bundle Apple's D3DMetal binaries. To enable D3DMetal, accept Apple's license agreement yourself and enable the D3DMetal toggle in Sikarugir Creator."
        ))

        // 4. MacTorqDI proxy DLL artifacts.
        //
        // Only x64 is required: every title in the catalog ships a 64-bit executable, and the
        // Makefile deliberately skips the 32-bit DLL when i686-w64-mingw32-gcc is absent.
        // Treating a missing x86 build as fatal would fail the doctor on a perfectly usable
        // install, so it is reported separately as a warning.
        let (x64Proxy, x86Proxy) = runtimeManager.sikarugirRuntime.prefixInstaller.locateProxyDLLs()
        checks.append(DiagnosticCheck(
            id: "mactorqdi-dll",
            name: "MacTorqDI DirectInput 8 Proxy (64-bit)",
            severity: x64Proxy != nil ? .ok : .error,
            summary: x64Proxy.map { "64-bit dinput8.dll ready at \($0.path)." }
                ?? "Missing compiled 64-bit dinput8.dll — the proxy cannot be installed.",
            fixStep: x64Proxy != nil
                ? nil
                : "Run `make -C Windows/MacTorqDI x64` (requires mingw-w64: `brew install mingw-w64`)."
        ))
        checks.append(DiagnosticCheck(
            id: "mactorqdi-dll-x86",
            name: "MacTorqDI DirectInput 8 Proxy (32-bit)",
            severity: x86Proxy != nil ? .ok : .warning,
            summary: x86Proxy != nil
                ? "32-bit dinput8.dll ready for legacy WOW64 titles."
                : "No 32-bit dinput8.dll. All catalog titles are 64-bit, so this only affects legacy 32-bit games.",
            fixStep: x86Proxy != nil ? nil : "Optional: run `make -C Windows/MacTorqDI x86` to build it."
        ))

        // 5. Steam Wrapper / Prefix check
        if let primaryPrefix = prefixes.first {
            checks.append(DiagnosticCheck(
                id: "prefix",
                name: "Wine Prefix & Steam Wrapper",
                severity: primaryPrefix.proxyInstalled ? .ok : .warning,
                summary: "Wrapper '\(primaryPrefix.name)' at \(primaryPrefix.prefixURL.path) (Proxy: \(primaryPrefix.proxyInstalled ? "Installed" : "Needs setup")).",
                fixStep: primaryPrefix.proxyInstalled ? nil : "Run `mactorqctl setup` to inject MacTorqDI proxy and winebus EnableHidraw rules."
            ))
        } else {
            checks.append(DiagnosticCheck(
                id: "prefix",
                name: "Wine Prefix & Steam Wrapper",
                severity: .warning,
                summary: "No Sikarugir wrapper or CrossOver bottle provisioned yet.",
                fixStep: "Run `mactorqctl setup` to provision `MacTorqSteam.app` automatically."
            ))
        }

        // 6. USB HID Wheel check
        // A recognised wheel with no FFB output driver (e.g. G920/G923) still enumerates and
        // still feeds inputs, but cannot render torque — so it is reported as a warning with
        // the protocol named, not as a pass. Silently calling that "OK" is how a user ends up
        // chasing telemetry settings when the real problem is an unsupported output protocol.
        let ffbCapable = connectedWheels.filter(\.hasDriver)
        if let wheel = ffbCapable.first ?? connectedWheels.first {
            let driverOK = wheel.hasDriver
            checks.append(DiagnosticCheck(
                id: "wheel",
                name: "USB HID Racing Wheel",
                severity: driverOK ? .ok : .warning,
                summary: driverOK
                    ? "Detected \(wheel.model.displayName) [\(wheel.info.vidPid)] — \(wheel.model.protocolFamily.title), \(String(format: "%.1f", wheel.model.maxTorqueNm)) Nm."
                    : "Detected \(wheel.model.displayName) [\(wheel.info.vidPid)] but its force-feedback output protocol is not supported; inputs only.",
                fixStep: driverOK
                    ? nil
                    : "This model is input-only in MacTorq. Telemetry and pedals work; steering torque does not."
            ))
        } else {
            checks.append(DiagnosticCheck(
                id: "wheel",
                name: "USB HID Racing Wheel",
                severity: .warning,
                summary: "No physical USB racing wheel currently plugged in.",
                fixStep: "Connect a supported Logitech, Moza, Fanatec, Thrustmaster, Simagic, Cammus, or Simucube wheel via USB."
            ))
        }

        // 7. Discovered games & Anti-Cheat diagnostics
        let games = runtimeManager.scanLibrary()
        for game in games where game.status == .notSupported {
            let captured = runtimeManager.antiCheatLogs(for: game.id)
            let logs = captured.isEmpty ? game.profile.knownIssues : captured
            checks.append(DiagnosticCheck(
                id: "anticheat-\(game.id)",
                name: "Anti-Cheat Policy: \(game.profile.name)",
                severity: .unsupported,
                summary: "\(game.profile.name) is marked as 'Not supported' due to kernel-level anti-cheat restrictions. Execution halted.",
                fixStep: nil,
                capturedLogs: logs
            ))
        }

        return Report(checks: checks, discoveredGames: games)
    }
}
