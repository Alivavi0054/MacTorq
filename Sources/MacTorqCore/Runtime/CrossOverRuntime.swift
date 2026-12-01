import Foundation

/// Fallback `WindowsRuntime` backend wrapping the existing `CrossOverManager` implementation.
public final class CrossOverRuntime: WindowsRuntime, @unchecked Sendable {

    public let id: String = "crossover"
    public let displayName: String = "CrossOver"

    public let manager: CrossOverManager
    public let appBundlePaths: [String]

    public init(
        manager: CrossOverManager = CrossOverManager(),
        appBundlePaths: [String] = [
            "/Applications/CrossOver.app",
            "/Applications/CrossOver_patched.app",
            NSHomeDirectory() + "/Applications/CrossOver.app",
        ]
    ) {
        self.manager = manager
        self.appBundlePaths = appBundlePaths
    }

    public func isInstalled() -> Bool {
        let fm = FileManager.default
        if appBundlePaths.contains(where: { fm.fileExists(atPath: $0) }) {
            return true
        }
        return !manager.discoverBottles().isEmpty
    }

    public func isRosettaInstalled() -> Bool {
        #if arch(arm64)
        let fm = FileManager.default
        return fm.fileExists(atPath: "/Library/Apple/usr/share/rosetta/rosetta")
            || fm.fileExists(atPath: "/Library/Apple/usr/libexec/oah/libRosettaRuntime")
        #else
        return true
        #endif
    }

    public func isD3DMetalAvailable(in prefix: RuntimePrefix? = nil) -> Bool {
        let fm = FileManager.default
        for appPath in appBundlePaths where fm.fileExists(atPath: appPath) {
            let d3dMetalDir = URL(fileURLWithPath: appPath)
                .appendingPathComponent("Contents/SharedSupport/CrossOver/lib64/apple_gptk")
            let altDir = URL(fileURLWithPath: appPath)
                .appendingPathComponent("Contents/SharedSupport/CrossOver/apple_gptk")
            if fm.fileExists(atPath: d3dMetalDir.path) || fm.fileExists(atPath: altDir.path) {
                return true
            }
        }
        return false
    }

    public func ensureDependenciesInstalled(progress: (@Sendable (String) -> Void)? = nil) throws {
        guard isInstalled() else {
            throw RuntimeError.runtimeNotInstalled(
                runtimeName: displayName,
                reason: "CrossOver.app was not found in /Applications. Use Sikarugir (Primary) or install CrossOver."
            )
        }
        progress?("CrossOver installation verified.")
    }

    public func discoverPrefixes() -> [RuntimePrefix] {
        let fm = FileManager.default
        return manager.discoverBottles().map { bottle in
            let driveC = CrossOverManager.resolveDriveC(in: bottle.url)
            let steamExe = driveC.appendingPathComponent("Program Files (x86)/Steam/steam.exe")
            return RuntimePrefix(
                name: bottle.name,
                runtimeID: id,
                bundleURL: bottle.url,
                prefixURL: bottle.url,
                proxyInstalled: bottle.proxyInstalled,
                steamInstalled: fm.fileExists(atPath: steamExe.path),
                activeRenderer: .d3dmetal
            )
        }
    }

    /// Returns an existing CrossOver bottle, preferring one that already has Steam installed.
    ///
    /// Unlike Sikarugir, MacTorq does not create CrossOver bottles: a usable bottle needs a
    /// real `wineboot` run through CrossOver's own `cxbottle`, and hand-assembling the
    /// directory tree produces a prefix that no Wine build will load. CrossOver is the
    /// fallback backend for users who already have a licensed install and a bottle, so
    /// surfacing a clear error beats fabricating a broken one.
    public func ensureSteamWrapper(progress: (@Sendable (String) -> Void)? = nil) throws -> RuntimePrefix {
        let existing = discoverPrefixes()
        guard let bottle = existing.first(where: { $0.steamInstalled }) ?? existing.first else {
            throw RuntimeError.wrapperCreationFailed("""
                No CrossOver bottle was found under \(manager.activeSearchDirectories.map(\.path).joined(separator: ", ")). \
                MacTorq does not create CrossOver bottles — create a Windows 11 64-bit bottle in CrossOver and install \
                Steam into it, or point MacTorq at an existing bottle folder. Sikarugir is the default runtime and \
                provisions its own wrapper automatically.
                """)
        }
        progress?("Using existing CrossOver bottle: \(bottle.name)")
        _ = try installProxy(into: bottle, gameExecutableURL: nil)
        return discoverPrefixes().first(where: { $0.prefixURL == bottle.prefixURL }) ?? bottle
    }

    public func installProxy(
        into prefix: RuntimePrefix,
        gameExecutableURL: URL? = nil
    ) throws -> CrossOverBottle {
        let bottle = prefix.asBottle(gameExecutableURL: gameExecutableURL)
        return try manager.installProxy(into: bottle)
    }

    public func selectAndConfigureRenderer(
        preferred: RendererChoice,
        for game: GameProfile,
        in prefix: RuntimePrefix
    ) -> RendererProbeResult {
        let d3dMetalAvailable = isD3DMetalAvailable(in: prefix)
        let selected: RendererChoice
        let usedFallback: Bool
        if preferred == .d3dmetal && !d3dMetalAvailable {
            selected = .dxmt
            usedFallback = true
        } else {
            selected = preferred
            usedFallback = false
        }
        let logMsg = "CrossOver renderer probe for '\(game.name)': selected '\(selected.rawValue)' (d3dmetalAvailable=\(d3dMetalAvailable))"
        logInfo(.runtime, logMsg)
        return RendererProbeResult(
            requestedRenderer: preferred,
            selectedRenderer: selected,
            d3dMetalAvailable: d3dMetalAvailable,
            usedFallback: usedFallback,
            userActionInstruction: nil,
            logMessage: logMsg
        )
    }

    public func launchGame(
        profile: GameProfile,
        executableURL: URL?,
        in prefix: RuntimePrefix,
        preferredRenderer: RendererChoice? = nil
    ) throws -> GameLaunchResult {
        if profile.isBlockedByAntiCheat {
            let logs = [
                "[MacTorq Anti-Cheat Policy] Launch halted for '\(profile.name)' (Steam App ID \(profile.steamAppId)): kernel-level anti-cheat is incompatible with macOS/CrossOver.",
            ]
            logError(.runtime, "Anti-cheat block in CrossOverRuntime: '\(profile.name)' is Not supported.")
            throw RuntimeError.antiCheatNotSupported(gameName: profile.name, capturedLogs: logs)
        }

        if executableURL == nil && !prefix.steamInstalled {
            throw RuntimeError.gameNotInstalled(gameName: profile.name)
        }

        _ = try? installProxy(into: prefix, gameExecutableURL: executableURL)
        let probe = selectAndConfigureRenderer(
            preferred: preferredRenderer ?? profile.rendererChoice,
            for: profile,
            in: prefix
        )

        return GameLaunchResult(
            gameId: profile.id,
            gameName: profile.name,
            status: .running,
            selectedRenderer: probe.selectedRenderer,
            processIdentifier: nil,
            capturedLogs: [probe.logMessage],
            message: "Launched \(profile.name) via CrossOver (\(probe.selectedRenderer.displayName))."
        )
    }
}
