import Foundation

/// Represents a Wine prefix (Sikarugir wrapper prefix or CrossOver bottle) managed by a `WindowsRuntime`.
public struct RuntimePrefix: Identifiable, Hashable, Sendable {
    public var id: String { prefixURL.path }
    public var name: String
    public var runtimeID: String
    /// For `.app` wrappers (Sikarugir), points to `<Wrapper>.app`. For CrossOver bottles, equals `prefixURL`.
    public var bundleURL: URL
    /// The actual Wine prefix root containing `drive_c`, `system.reg`, and `user.reg`.
    public var prefixURL: URL
    public var proxyInstalled: Bool
    public var steamInstalled: Bool
    public var activeRenderer: RendererChoice

    public init(
        name: String,
        runtimeID: String,
        bundleURL: URL,
        prefixURL: URL,
        proxyInstalled: Bool = false,
        steamInstalled: Bool = false,
        activeRenderer: RendererChoice = .d3dmetal
    ) {
        self.name = name
        self.runtimeID = runtimeID
        self.bundleURL = bundleURL
        self.prefixURL = prefixURL
        self.proxyInstalled = proxyInstalled
        self.steamInstalled = steamInstalled
        self.activeRenderer = activeRenderer
    }

    public var driveCURL: URL {
        let driveC = prefixURL.appendingPathComponent("drive_c")
        if FileManager.default.fileExists(atPath: driveC.path) {
            return driveC
        }
        return prefixURL.appendingPathComponent("c_drive")
    }

    public var system32URL: URL {
        driveCURL.appendingPathComponent("windows/system32")
    }

    public var syswow64URL: URL {
        driveCURL.appendingPathComponent("windows/syswow64")
    }

    public var userRegURL: URL {
        prefixURL.appendingPathComponent("user.reg")
    }

    public var systemRegURL: URL {
        prefixURL.appendingPathComponent("system.reg")
    }

    public var steamDirectoryURL: URL {
        driveCURL.appendingPathComponent("Program Files (x86)/Steam")
    }

    public var steamExecutableURL: URL {
        steamDirectoryURL.appendingPathComponent("steam.exe")
    }

    public var steamAppsURL: URL {
        steamDirectoryURL.appendingPathComponent("steamapps")
    }

    /// Converts this `RuntimePrefix` into a `CrossOverBottle` so the existing, tested
    /// `CrossOverManager` proxy installer (DLL backup dance + `user.reg` / `system.reg`
    /// mutation) can be reused verbatim for Sikarugir prefixes.
    ///
    /// The capability flags are read off disk rather than assumed: `installProxy` validates
    /// the prefix itself, and a stale `proxyInstalled` would make the Library report a
    /// game as `Ready` when its `dinput8.dll` had been replaced behind our back.
    public func asBottle(gameExecutableURL: URL? = nil) -> CrossOverBottle {
        let fm = FileManager.default
        let driveC = CrossOverManager.resolveDriveC(in: prefixURL)
        let sys32 = driveC.appendingPathComponent("windows/system32", isDirectory: true)
        let syswow64 = driveC.appendingPathComponent("windows/syswow64", isDirectory: true)
        let userRegText = (try? String(contentsOf: userRegURL, encoding: .utf8)) ?? ""
        let systemRegText = (try? String(contentsOf: systemRegURL, encoding: .utf8)) ?? ""

        return CrossOverBottle(
            name: name,
            url: prefixURL,
            has64BitSystem32: fm.fileExists(atPath: sys32.path),
            has32BitSyswow64: fm.fileExists(atPath: syswow64.path),
            proxyInstalled: CrossOverManager.isMacTorqDLL(at: sys32.appendingPathComponent("dinput8.dll")),
            dllOverrideConfigured: CrossOverManager.hasDinput8Override(in: userRegText),
            wheelHidrawConfigured: CrossOverManager.hasWinebusHidraw(
                in: systemRegText,
                vidPids: CrossOverManager.wheelHidrawVIDPIDs
            ),
            f1ExecutableURL: gameExecutableURL
        )
    }
}

/// Result of probing and configuring the optimal renderer (`d3dmetal` -> `dxmt` fallback) for a prefix/game.
public struct RendererProbeResult: Equatable, Sendable {
    public var requestedRenderer: RendererChoice
    public var selectedRenderer: RendererChoice
    public var d3dMetalAvailable: Bool
    public var usedFallback: Bool
    public var userActionInstruction: String?
    public var logMessage: String

    public init(
        requestedRenderer: RendererChoice,
        selectedRenderer: RendererChoice,
        d3dMetalAvailable: Bool,
        usedFallback: Bool,
        userActionInstruction: String? = nil,
        logMessage: String
    ) {
        self.requestedRenderer = requestedRenderer
        self.selectedRenderer = selectedRenderer
        self.d3dMetalAvailable = d3dMetalAvailable
        self.usedFallback = usedFallback
        self.userActionInstruction = userActionInstruction
        self.logMessage = logMessage
    }
}

/// Result of launching or attempting to launch a racing game.
public struct GameLaunchResult: Equatable, Sendable {
    public var gameId: String
    public var gameName: String
    public var status: GameStatus
    public var selectedRenderer: RendererChoice
    public var processIdentifier: Int32?
    public var capturedLogs: [String]
    public var message: String

    public init(
        gameId: String,
        gameName: String,
        status: GameStatus,
        selectedRenderer: RendererChoice,
        processIdentifier: Int32? = nil,
        capturedLogs: [String] = [],
        message: String
    ) {
        self.gameId = gameId
        self.gameName = gameName
        self.status = status
        self.selectedRenderer = selectedRenderer
        self.processIdentifier = processIdentifier
        self.capturedLogs = capturedLogs
        self.message = message
    }
}

public enum RuntimeError: Error, LocalizedError, Equatable {
    case antiCheatNotSupported(gameName: String, capturedLogs: [String])
    case gameNotInstalled(gameName: String)
    case runtimeNotInstalled(runtimeName: String, reason: String)
    case dependencyInstallationFailed(step: String, detail: String)
    case wrapperCreationFailed(String)
    case launchFailed(String)

    public var errorDescription: String? {
        switch self {
        case .antiCheatNotSupported(let gameName, let logs):
            let logText = logs.isEmpty ? "" : " Captured logs: \(logs.joined(separator: " | "))"
            return "\(gameName) is Not supported on macOS/Wine due to kernel-level anti-cheat enforcement.\(logText)"
        case .gameNotInstalled(let gameName):
            return "\(gameName) is not installed. Please log into Steam inside the runtime and download the game."
        case .runtimeNotInstalled(let name, let reason):
            return "Windows runtime '\(name)' is not installed: \(reason)"
        case .dependencyInstallationFailed(let step, let detail):
            return "Automated dependency installation failed during '\(step)': \(detail)"
        case .wrapperCreationFailed(let detail):
            return "Failed to provision Windows 11 64-bit Steam wrapper: \(detail)"
        case .launchFailed(let detail):
            return "Failed to launch game: \(detail)"
        }
    }
}

/// Protocol abstraction encapsulating Windows compatibility runtimes on macOS (`SikarugirRuntime` and `CrossOverRuntime`).
public protocol WindowsRuntime: Sendable {
    var id: String { get }
    var displayName: String { get }

    /// Checks whether the runtime application/engine is installed on this Mac.
    func isInstalled() -> Bool

    /// Checks whether Apple's Rosetta 2 x86_64 translation service is installed.
    func isRosettaInstalled() -> Bool

    /// Checks whether Apple's D3DMetal translation libraries have been enabled by the user in this runtime.
    func isD3DMetalAvailable(in prefix: RuntimePrefix?) -> Bool

    /// Automatically installs missing host dependencies (Rosetta 2 and the runtime itself) without prompting the user.
    func ensureDependenciesInstalled(progress: (@Sendable (String) -> Void)?) throws

    /// Discovers all existing wrappers / bottles belonging to this runtime.
    func discoverPrefixes() -> [RuntimePrefix]

    /// Provisions or returns a Windows 11 64-bit Steam wrapper/bottle and sets up the Steam client environment.
    func ensureSteamWrapper(progress: (@Sendable (String) -> Void)?) throws -> RuntimePrefix

    /// Installs the `MacTorqDI` 64-bit and 32-bit `dinput8.dll` proxy, sets the `dinput8` `"native,builtin"` override,
    /// and populates `winebus` `EnableHidraw` for all supported racing wheels in `WheelCatalog`.
    func installProxy(into prefix: RuntimePrefix, gameExecutableURL: URL?) throws -> CrossOverBottle

    /// Tests `d3dmetal` first when requested, falls back to `dxmt` if `d3dmetal` is unavailable,
    /// configures the prefix (`Info.plist` / registry), and logs the optimal renderer.
    func selectAndConfigureRenderer(
        preferred: RendererChoice,
        for game: GameProfile,
        in prefix: RuntimePrefix
    ) -> RendererProbeResult

    /// Executes the full game launch pipeline: anti-cheat policy enforcement, proxy verification,
    /// renderer selection (`d3dmetal` -> `dxmt` fallback), and process execution.
    func launchGame(
        profile: GameProfile,
        executableURL: URL?,
        in prefix: RuntimePrefix,
        preferredRenderer: RendererChoice?
    ) throws -> GameLaunchResult
}
