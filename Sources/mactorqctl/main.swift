import Darwin
import Foundation
import MacTorqCore

enum CLI {
    static let version = "1.0.0"

    static func main() -> Int32 {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let sub = args.first else {
            printUsage()
            return 0
        }
        let rest = Array(args.dropFirst())

        switch sub {
        case "help", "-h", "--help":
            printUsage()
            return 0
        case "version", "-v", "--version":
            print("mactorqctl \(version)")
            return 0
        case "devices":
            return cmdDevices(rest)
        case "presets":
            return cmdPresets(rest)
        case "crossover":
            return cmdCrossOver(rest)
        case "run":
            return cmdRun(rest)
        case "simulate-telemetry":
            return cmdSimulateTelemetry(rest)
        case "simulate-bridge":
            return cmdSimulateBridge(rest)
        case "status":
            return cmdStatus(rest)
        case "setup":
            return cmdSetup(rest)
        case "doctor":
            return cmdDoctor(rest)
        case "games":
            return cmdGames(rest)
        case "steam":
            return cmdSteam(rest)
        case "launch":
            return cmdLaunch(rest)
        default:
            fputs("Unknown subcommand '\(sub)'. Run 'mactorqctl --help' for usage.\n", stderr)
            return 1
        }
    }

    static func printUsage() {
        print("""
        mactorqctl \(version) — MacTorq F1 25 Force-Feedback & Telemetry CLI

        USAGE:
          mactorqctl <subcommand> [options]

        SUBCOMMANDS:
          setup [--skip-deps] [--runtime <id>] Full automated runtime & bottle provisioning
          doctor                              Inspect system dependencies, proxy, and anti-cheat status
          games [list]                        List discovered games and installation/support status
          launch <game> [--renderer <choice>] Trigger automated game setup and launch pipeline
          steam status                        Steam account, SteamCMD and background-service state
          steam login <account>               Sign in to Steam (password + Steam Guard prompts)
          steam logout                        Sign out and delete the saved Steam sign-in
          steam library [--refresh]           List your Steam games (installed first)
          steam install <appid|game>          Download a game's Windows build — no Steam window
          steam play <appid|game>             Launch a library game
          steam connect                       Sign the hidden Steam client in once (Steam DRM games)
          status                              Summary of wheels, presets, and CrossOver bottles
          devices [--catalog]                 Scan connected USB HID wheels (or list supported catalog)
          presets [list|show|duplicate|delete|import|export]
                                              Manage factory and user FFB presets
          crossover [list|install|uninstall]  Manage MacTorqDI dinput8.dll in CrossOver bottles
          run [--simulate] [--demo] [--preset <id>] [--rate <hz>] [--duration <sec>]
                                              Run the real-time FFB engine daemon
          simulate-telemetry [--port <20777>] [--rate <60>] [--duration <sec>]
                                              Stream synthetic F1 25 UDP telemetry packets
          simulate-bridge [--port <41820>] [--duration <sec>]
                                              Stream synthetic DirectInput8 bridge FFB packets
        """)
    }

    static func pad(_ s: String, _ width: Int) -> String {
        if s.count >= width { return s }
        return s + String(repeating: " ", count: width - s.count)
    }

    // MARK: - devices

    static func cmdDevices(_ args: [String]) -> Int32 {
        if args.contains("--catalog") {
            print("Supported Wheel Catalog (\(WheelCatalog.all.count) models):")
            for m in WheelCatalog.all {
                let pids = m.productIDs.isEmpty
                    ? "any"
                    : m.productIDs.map { String(format: "0x%04X", $0) }.joined(separator: ",")
                let drv = WheelCatalog.hasDriver(m.protocolFamily) ? "FFB Driver" : "Input-Only"
                let vidStr = String(format: "0x%04X", m.vendorID)
                let torqueStr = String(format: "%5.1f Nm %4.0f°", m.maxTorqueNm, m.maxRotationDegrees)
                print("  \(pad(m.id, 24)) \(pad(m.displayName, 28)) VID:\(vidStr) PID:\(pad(pids, 14)) \(torqueStr) [\(drv)]")
            }
            return 0
        }

        let mgr = HIDDeviceManager()
        let found = mgr.scanConnectedDevices()
        if found.isEmpty {
            print("No physical racing wheels currently attached over USB HID.")
            print("Tip: Run 'mactorqctl devices --catalog' to list supported models, or 'mactorqctl run --simulate' to use the virtual physics wheel.")
            return 0
        }
        print("Connected Racing Wheels (\(found.count)):")
        for w in found {
            let status = w.hasDriver ? "FFB Ready (\(w.model.protocolFamily.title))" : "Input Only"
            print("  • \(w.model.displayName) [\(w.info.vidPid)] — \(w.model.maxTorqueNm) Nm, \(Int(w.model.maxRotationDegrees))° — \(status)")
        }
        return 0
    }

    // MARK: - steam

    static func cmdSteam(_ args: [String]) -> Int32 {
        let manager = RuntimeManager()
        let steamCMD = manager.steamCMD
        let action = args.first ?? "status"
        let rest = Array(args.dropFirst())

        func ownedGames(refresh: Bool) throws -> [SteamAppInfo]? {
            guard let account = steamCMD.savedAccount else { return nil }
            if !refresh, let cached = manager.libraryCache.load(account: account.username) {
                return cached.games
            }
            let games = try steamCMD.fetchOwnedGames(account: account) { print("  \($0)") }
            manager.libraryCache.save(games, account: account.username)
            return games
        }

        func findEntry(_ query: String) -> LibraryEntry? {
            let owned = (try? ownedGames(refresh: false)) ?? nil
            let library = manager.buildLibrary(owned: owned)
            if let id = Int(query) { return library.first { $0.appID == id } }
            return library.first { $0.name.caseInsensitiveCompare(query) == .orderedSame }
                ?? library.first { $0.name.localizedCaseInsensitiveContains(query) }
        }

        switch action {
        case "status":
            print("SteamCMD          : \(steamCMD.isInstalled ? "installed (\(steamCMD.rootDirectory.path))" : "not installed — run `mactorqctl setup`")")
            if let account = steamCMD.savedAccount {
                let cached = manager.libraryCache.load(account: account.username)
                print("Steam account     : \(account.username)\(account.steamID64.map { " (\($0))" } ?? "")")
                print("Library           : \(cached.map { "\($0.games.count) games, synced \($0.updatedAt)" } ?? "not synced yet")")
            } else {
                print("Steam account     : not signed in — run `mactorqctl steam login <account>`")
            }
            if let prefix = manager.steamPrefix() {
                print("Windows env       : \(prefix.name) (\(prefix.bundleURL.path))")
                print("Background service: \(manager.steamLoginState().isSignedIn ? "connected" : "not connected (only needed for Steam DRM games)")")
                print("Installed games   : \(manager.installedSteamApps().filter(\.isFullyInstalled).count)")
            } else {
                print("Windows env       : not set up — run `mactorqctl setup`")
            }
            return 0

        case "login":
            guard let username = rest.first else {
                fputs("Usage: mactorqctl steam login <account>\n", stderr)
                return 1
            }
            guard let raw = getpass("Steam password for \(username): ") else { return 1 }
            let password = String(cString: raw)
            let done = DispatchSemaphore(value: 0)
            let outcome = Locked<Int32>(1)
            let session = Locked<SteamSignIn?>(nil)
            let signIn = SteamSignIn(steamCMD: steamCMD, username: username, password: password) { event in
                switch event {
                case .status(let text):
                    print(text)
                case .needsGuardCode(let kind):
                    print(kind == .email ? "Steam Guard code (from your email): " : "Steam Guard code (Steam Mobile app): ", terminator: "")
                    fflush(stdout)
                    session.value?.submitCode(readLine() ?? "")
                case .awaitingMobileConfirmation:
                    print("Approve the sign-in in the Steam Mobile app…")
                case .succeeded(let account):
                    print("Signed in as \(account.username).")
                    outcome.set(0)
                    done.signal()
                case .failed(let message):
                    fputs("\(message)\n", stderr)
                    done.signal()
                }
            }
            session.set(signIn)
            signIn.start()
            done.wait()
            return outcome.value

        case "logout":
            steamCMD.signOut()
            manager.libraryCache.clear()
            print("Signed out. MacTorq's saved Steam sign-in was deleted.")
            return 0

        case "library":
            do {
                guard let owned = try ownedGames(refresh: rest.contains("--refresh")) else {
                    fputs("Not signed in. Run `mactorqctl steam login <account>` first.\n", stderr)
                    return 1
                }
                let library = manager.buildLibrary(owned: owned)
                    .sorted { ($0.isInstalled ? 0 : 1, $0.name) < ($1.isInstalled ? 0 : 1, $1.name) }
                print("\(library.filter(\.isOwned).count) games · \(library.filter(\.isInstalled).count) installed")
                for entry in library {
                    let state = entry.isInstalled ? "installed" : (entry.isOwned ? "available" : "not owned")
                    let tag = entry.isRacing ? " [FFB]" : ""
                    print("  \(pad(String(entry.appID), 9)) \(pad(state, 10)) \(entry.name)\(tag)")
                }
                return 0
            } catch {
                fputs("Could not load your library: \(error.localizedDescription)\n", stderr)
                return 1
            }

        case "install":
            let query = rest.joined(separator: " ")
            guard !query.isEmpty, let account = steamCMD.savedAccount else {
                fputs(steamCMD.savedAccount == nil
                      ? "Not signed in. Run `mactorqctl steam login <account>` first.\n"
                      : "Usage: mactorqctl steam install <appid|game>\n", stderr)
                return 1
            }
            let entry = findEntry(query)
            guard let appID = entry?.appID ?? Int(query), appID > 0 else {
                fputs("No Steam game matches '\(query)'.\n", stderr)
                return 1
            }
            let name = entry?.name ?? "App \(appID)"
            print("Installing \(name) (\(appID))…")
            do {
                try manager.installSteamGame(
                    appID: appID, name: name, account: account, cancellation: SteamCMDCancellation(),
                    progress: { update in
                        print(String(format: "\r  %@ %5.1f%%", update.phase, update.fraction * 100), terminator: "")
                        fflush(stdout)
                    },
                    status: { print("  \($0)") })
                print("\n\(name) installed.")
                return 0
            } catch {
                fputs("\nInstall failed: \(error.localizedDescription)\n", stderr)
                return 1
            }

        case "play":
            let query = rest.joined(separator: " ")
            guard !query.isEmpty, let entry = findEntry(query) else {
                fputs("No installed game matches '\(query)'.\n", stderr)
                return 1
            }
            do {
                let result = try manager.launchLibraryEntry(entry, mode: .automatic)
                print(result.message)
                return 0
            } catch {
                fputs("Launch failed: \(error.localizedDescription)\n", stderr)
                return 1
            }

        case "connect", "open":
            do {
                try manager.openSteamForSignIn()
                print("Steam's sign-in window is open. Sign in once and close it; MacTorq keeps Steam hidden afterwards.")
                return 0
            } catch {
                fputs("Could not open Steam: \(error.localizedDescription)\n", stderr)
                return 1
            }

        default:
            fputs("Unknown steam action '\(action)'. Use status, login, logout, library, install, play or connect.\n", stderr)
            return 1
        }
    }

    // MARK: - presets

    static func cmdPresets(_ args: [String]) -> Int32 {
        let store = PresetStore()
        let action = args.first ?? "list"
        switch action {
        case "list":
            print("Presets (\(store.all.count) total — user directory: \(store.directory.path)):")
            for p in store.all {
                let tag = p.isFactory ? "factory" : "user"
                let metrics = String(format: "rot=%4.0f° gain=%3.0f%%", p.steering.rotationDegrees, p.output.masterGain * 100)
                print("  \(pad(p.id, 26)) \(pad(p.name, 28)) [\(pad(tag, 7))] mode=\(pad(p.mode.rawValue, 9)) \(metrics)")
            }
            return 0

        case "show":
            guard args.count >= 2 else {
                fputs("Usage: mactorqctl presets show <preset-id>\n", stderr)
                return 1
            }
            guard let p = store.preset(id: args[1]) else {
                fputs("Preset '\(args[1])' not found.\n", stderr)
                return 1
            }
            if let data = try? PresetCodec.encode(p), let text = String(data: data, encoding: .utf8) {
                print(text)
            }
            return 0

        case "duplicate":
            guard args.count >= 2 else {
                fputs("Usage: mactorqctl presets duplicate <preset-id> [new-name]\n", stderr)
                return 1
            }
            let newName = args.count >= 3 ? args.dropFirst(2).joined(separator: " ") : nil
            do {
                let copy = try store.duplicate(id: args[1], newName: newName)
                print("Created user preset '\(copy.id)' (\(copy.name))")
                return 0
            } catch {
                fputs("Error: \(error)\n", stderr)
                return 1
            }

        case "delete":
            guard args.count >= 2 else {
                fputs("Usage: mactorqctl presets delete <preset-id>\n", stderr)
                return 1
            }
            do {
                try store.delete(id: args[1])
                print("Deleted preset '\(args[1])'")
                return 0
            } catch {
                fputs("Error: \(error)\n", stderr)
                return 1
            }

        case "import":
            guard args.count >= 2 else {
                fputs("Usage: mactorqctl presets import <file.json>\n", stderr)
                return 1
            }
            do {
                let imported = try store.importPreset(from: URL(fileURLWithPath: args[1]))
                print("Imported preset '\(imported.id)' (\(imported.name))")
                return 0
            } catch {
                fputs("Error: \(error)\n", stderr)
                return 1
            }

        case "export":
            guard args.count >= 3 else {
                fputs("Usage: mactorqctl presets export <preset-id> <output.json>\n", stderr)
                return 1
            }
            do {
                try store.export(id: args[1], to: URL(fileURLWithPath: args[2]))
                print("Exported '\(args[1])' to \(args[2])")
                return 0
            } catch {
                fputs("Error: \(error)\n", stderr)
                return 1
            }

        default:
            fputs("Unknown presets action '\(action)'. Use list, show, duplicate, delete, import, or export.\n", stderr)
            return 1
        }
    }

    // MARK: - crossover

    static func cmdCrossOver(_ args: [String]) -> Int32 {
        let mgr = CrossOverManager()
        let action = args.first ?? "list"
        let (x64, x86) = mgr.locateProxyDLLs()

        switch action {
        case "list":
            print("MacTorqDI Proxy DLLs:")
            print("  64-bit (x64): \(x64?.path ?? "not built (run 'make -C Windows/MacTorqDI')")")
            print("  32-bit (x86): \(x86?.path ?? "not built")")
            let bottles = mgr.discoverBottles()
            if bottles.isEmpty {
                print("No CrossOver bottles found in \(mgr.bottlesDirectory.path).")
                return 0
            }
            print("\nDiscovered CrossOver Bottles (\(bottles.count)):")
            for b in bottles {
                let dllState = b.proxyInstalled ? "DLL Installed" : "DLL Not Installed"
                let regState = b.dllOverrideConfigured ? "Override Set" : "No Override"
                let f1 = b.f1ExecutableURL != nil ? "F1 25 Found" : "No F1_25.exe"
                print("  • \(b.name) [\(dllState), \(regState), \(f1)] — \(b.url.path)")
            }
            return 0

        case "install", "uninstall":
            guard args.count >= 2 else {
                fputs("Usage: mactorqctl crossover \(action) <bottle-name-or-path>\n", stderr)
                return 1
            }
            let target = args.dropFirst().joined(separator: " ")
            let bottles = mgr.discoverBottles()
            let bottle: CrossOverBottle
            if let matched = bottles.first(where: { $0.name.caseInsensitiveCompare(target) == .orderedSame }) {
                bottle = matched
            } else {
                bottle = mgr.inspectBottle(at: URL(fileURLWithPath: (target as NSString).expandingTildeInPath))
            }

            do {
                if action == "install" {
                    let updated = try mgr.installProxy(into: bottle)
                    print("Installed MacTorqDI into '\(updated.name)' (ready=\(updated.isReady))")
                } else {
                    let updated = try mgr.uninstallProxy(from: bottle)
                    print("Uninstalled MacTorqDI from '\(updated.name)' (proxyInstalled=\(updated.proxyInstalled))")
                }
                return 0
            } catch {
                fputs("Error: \(error)\n", stderr)
                return 1
            }

        default:
            fputs("Unknown crossover action '\(action)'. Use list, install, or uninstall.\n", stderr)
            return 1
        }
    }

    // MARK: - run

    static func cmdRun(_ args: [String]) -> Int32 {
        var config = FFBEngineConfiguration()
        var simulateWheel = false
        var demoTelemetry = false
        var presetID: String?
        var durationSec: Double?

        var i = 0
        while i < args.count {
            switch args[i] {
            case "--simulate":
                simulateWheel = true
            case "--demo":
                demoTelemetry = true
            case "--preset" where i + 1 < args.count:
                i += 1; presetID = args[i]
            case "--rate" where i + 1 < args.count:
                i += 1; config.targetRateHz = Double(args[i]) ?? 500
            case "--telemetry-port" where i + 1 < args.count:
                i += 1; config.telemetryPort = UInt16(args[i]) ?? F1TelemetryParser.defaultPort
            case "--bridge-port" where i + 1 < args.count:
                i += 1; config.bridgePort = UInt16(args[i]) ?? BridgeProtocol.defaultPort
            case "--duration" where i + 1 < args.count:
                i += 1; durationSec = Double(args[i])
            default:
                break
            }
            i += 1
        }

        let engine = FFBEngine(configuration: config)
        let drv = engine.autoSelectWheel(forceSimulated: simulateWheel)
        if let id = presetID, let p = engine.presetStore.preset(id: id) {
            engine.applyPreset(p)
        }
        engine.isDemoModeActive = demoTelemetry

        do {
            try engine.start(bindSockets: true)
        } catch {
            fputs("Failed to start FFBEngine: \(error)\n", stderr)
            return 1
        }

        print("MacTorq FFBEngine running — wheel=\(drv.model.displayName), preset='\(engine.activePreset.name)', mode=\(engine.activePreset.mode.rawValue)")
        print("Listening on UDP telemetry=\(config.telemetryPort), bridge=\(config.bridgePort). Press Ctrl-C to stop.")

        let stopFlag = Locked(false)
        signal(SIGINT, SIG_IGN)
        signal(SIGTERM, SIG_IGN)
        let sigIntSrc = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        let sigTermSrc = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        sigIntSrc.setEventHandler { stopFlag.set(true) }
        sigTermSrc.setEventHandler { stopFlag.set(true) }
        sigIntSrc.resume()
        sigTermSrc.resume()

        let startNs = MonotonicClock.nanoseconds()
        while !stopFlag.value {
            RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.25))
            let s = engine.snapshot()
            let elapsed = Double(MonotonicClock.nanoseconds() &- startNs) / 1_000_000_000
            if let maxDur = durationSec, elapsed >= maxDur {
                break
            }
            let bridgeText = s.bridgeStatus.connected ? "connected" : "idle"
            let line = String(
                format: "[%5.1fs] steer=%+6.1f° out=%+6.2f (%+5.2f Nm) clip=%4.1f%% speed=%3d kph gear=%2d",
                elapsed,
                s.wheelState.angleDegrees,
                s.outputTorque,
                s.outputTorqueNm,
                s.clipRatio * 100.0,
                Int(s.telemetry.carTelemetry.speedKph),
                Int(s.telemetry.carTelemetry.gear)
            )
            print("\(line) bridge=\(bridgeText)")
        }

        engine.stop()
        sigIntSrc.cancel()
        sigTermSrc.cancel()
        print("MacTorq FFBEngine stopped cleanly.")
        return 0
    }

    // MARK: - simulate-telemetry

    static func cmdSimulateTelemetry(_ args: [String]) -> Int32 {
        var host = "127.0.0.1"
        var port: UInt16 = F1TelemetryParser.defaultPort
        var rateHz: Double = 60
        var durationSec: Double = 5.0

        var i = 0
        while i < args.count {
            switch args[i] {
            case "--host" where i + 1 < args.count: i += 1; host = args[i]
            case "--port" where i + 1 < args.count: i += 1; port = UInt16(args[i]) ?? port
            case "--rate" where i + 1 < args.count: i += 1; rateHz = clamp(Double(args[i]) ?? 60, 10, 240)
            case "--duration" where i + 1 < args.count: i += 1; durationSec = max(0.1, Double(args[i]) ?? 5.0)
            default: break
            }
            i += 1
        }

        guard let sender = try? UDPSender(host: host, port: port) else {
            fputs("Failed to create UDP socket for \(host):\(port)\n", stderr)
            return 1
        }

        print("Streaming synthetic F1 25 UDP telemetry to \(host):\(port) at \(Int(rateHz)) Hz for \(String(format: "%.1f", durationSec))s...")
        let dt = 1.0 / rateHz
        let totalFrames = max(1, Int((durationSec * rateHz).rounded()))
        var sentDatagrams = 0

        for frame in 0..<totalFrames {
            let t = Double(frame) * dt
            let packets = TelemetrySimulator.makeDemoPackets(timeSeconds: t, frameIdentifier: UInt32(frame))
            for pkt in packets {
                let bytes = TelemetrySimulator.encodeDatagram(pkt)
                if sender.send(bytes) {
                    sentDatagrams += 1
                }
            }
            usleep(useconds_t(dt * 1_000_000))
        }
        print("Finished: sent \(sentDatagrams) F1 25 UDP datagrams across \(totalFrames) frames.")
        return 0
    }

    // MARK: - simulate-bridge

    static func cmdSimulateBridge(_ args: [String]) -> Int32 {
        var host = "127.0.0.1"
        var port: UInt16 = BridgeProtocol.defaultPort
        var durationSec: Double = 3.0

        var i = 0
        while i < args.count {
            switch args[i] {
            case "--host" where i + 1 < args.count: i += 1; host = args[i]
            case "--port" where i + 1 < args.count: i += 1; port = UInt16(args[i]) ?? port
            case "--duration" where i + 1 < args.count: i += 1; durationSec = max(0.1, Double(args[i]) ?? 3.0)
            default: break
            }
            i += 1
        }

        guard let sender = try? UDPSender(host: host, port: port) else {
            fputs("Failed to create UDP socket for \(host):\(port)\n", stderr)
            return 1
        }

        let pid = UInt32(ProcessInfo.processInfo.processIdentifier)
        var seq: UInt32 = 1
        func send(_ msg: BridgeProtocol.Message) {
            let nowUs = MonotonicClock.nanoseconds() / 1_000
            let bytes = BridgeProtocol.encode(msg, sequence: seq, processID: pid, timestampUs: nowUs)
            seq &+= 1
            _ = sender.send(bytes)
        }

        print("Streaming synthetic MacTorqDI bridge traffic to \(host):\(port) for \(String(format: "%.1f", durationSec))s...")
        send(.hello(.init(
            vendorID: WheelCatalog.logitechVID,
            productID: 0xC24F,
            is64Bit: true,
            wideAPI: true,
            proxyVersion: 0x010000,
            exeName: "F1_25.exe",
            deviceName: "Logitech G29 Driving Force Racing Wheel"
        )))
        send(.deviceGain(10_000))
        send(.autocenter(false))

        let rateHz = 120.0
        let steps = max(1, Int((durationSec * rateHz).rounded()))
        for step in 0..<steps {
            let t = Double(step) / rateHz
            var cf = DIEffectParameters(type: .constantForce)
            cf.constantMagnitude = Int32((sin(t * 2.5) * 6500.0).rounded())
            send(.effectSet(.init(effectID: 1, flags: [.start], iterations: BridgeProtocol.infinite, params: cf)))
            if step % 30 == 0 {
                send(.heartbeat(effects: 1, playing: 1))
            }
            usleep(useconds_t(1_000_000 / rateHz))
        }

        send(.effectStop(id: 1))
        send(.goodbye)
        print("Finished: sent \(seq - 1) bridge UDP datagrams.")
        return 0
    }

    // MARK: - setup

    static func cmdSetup(_ args: [String]) -> Int32 {
        var installDeps = true
        var runtimeID: String?

        var i = 0
        while i < args.count {
            switch args[i] {
            case "--skip-deps", "--skip-dependencies":
                installDeps = false
            case "--runtime" where i + 1 < args.count:
                i += 1; runtimeID = args[i]
            default:
                break
            }
            i += 1
        }

        let mgr = RuntimeManager()
        if let runtimeID {
            mgr.setPreferredRuntime(id: runtimeID)
        }

        print("=== MacTorq Unattended Automated Setup ===")
        print("Runtime target: \(mgr.activeRuntime.displayName)")
        print("Starting pipeline in background...\n")

        do {
            let summary = try mgr.runUnattendedSetup(
                installMissingHostDependencies: installDeps,
                progress: { msg in
                    print("  ➜ \(msg)")
                }
            )
            print("\nSetup Completed Successfully:")
            print("  • Runtime : \(summary.runtimeName)")
            print("  • Prefix  : \(summary.steamPrefix.name) (\(summary.steamPrefix.prefixURL.path))")
            print("  • Configured Games (\(summary.configuredGames.count)): \(summary.configuredGames.joined(separator: ", "))")
            for (game, renderer) in summary.optimalRenderers {
                print("    - \(game): \(renderer.rawValue)")
            }
            return 0
        } catch {
            fputs("\nSetup Failed: \(error.localizedDescription)\n", stderr)
            return 1
        }
    }

    // MARK: - doctor

    static func cmdDoctor(_ args: [String]) -> Int32 {
        let mgr = RuntimeManager()
        let devMgr = HIDDeviceManager()
        let wheels = devMgr.scanConnectedDevices()

        let report = SystemDoctor.inspect(runtimeManager: mgr, connectedWheels: wheels)
        print(report.formattedText())
        return report.hasCriticalFailures ? 1 : 0
    }

    // MARK: - games

    static func cmdGames(_ args: [String]) -> Int32 {
        let action = args.first ?? "list"
        guard action == "list" else {
            fputs("Usage: mactorqctl games [list]\n", stderr)
            return 1
        }

        let mgr = RuntimeManager()
        let games = mgr.scanLibrary()

        print("MacTorq Game Library (\(games.count) games):")
        for g in games {
            let appIDStr = g.profile.steamAppId > 0 ? "AppID: \(g.profile.steamAppId)" : "Native/Custom"
            let statusBadge = "[\(g.status.rawValue)]"
            let renderer = g.activeRenderer.rawValue
            let telemetry = g.profile.telemetrySource.displayName
            let path = g.executableURL?.path ?? "—"
            print("  \(pad(g.profile.name, 28)) \(pad(statusBadge, 16)) \(pad(appIDStr, 16)) renderer=\(pad(renderer, 9)) [\(telemetry)]")
            if g.status != .notInstalled {
                print("    Location: \(path)")
            }
            if !g.statusDetail.isEmpty && (g.status == .notSupported || g.status == .needsSetup) {
                print("    Note: \(g.statusDetail)")
            }
        }
        return 0
    }

    // MARK: - launch

    static func cmdLaunch(_ args: [String]) -> Int32 {
        guard let query = args.first, !query.hasPrefix("-") else {
            fputs("Usage: mactorqctl launch <game-name-or-id> [--renderer <choice>]\n", stderr)
            return 1
        }

        var rendererOverride: RendererChoice?
        var i = 1
        while i < args.count {
            if args[i] == "--renderer" && i + 1 < args.count {
                i += 1
                rendererOverride = RendererChoice(rawValue: args[i].lowercased())
            }
            i += 1
        }

        let mgr = RuntimeManager()
        guard let profile = mgr.profileStore.profile(matching: query) else {
            fputs("No game profile found matching '\(query)'. Run 'mactorqctl games list' to see available titles.\n", stderr)
            return 1
        }

        if let rendererOverride {
            mgr.profileStore.updateSettings(for: profile.id, preferredRenderer: rendererOverride)
        }

        print("Launching \(profile.name)...")
        do {
            let result = try mgr.launchGame(profile: profile)
            print("Status   : \(result.status.rawValue)")
            print("Renderer : \(result.selectedRenderer.displayName)")
            print("Message  : \(result.message)")
            for log in result.capturedLogs {
                print("  | \(log)")
            }
            return 0
        } catch let RuntimeError.antiCheatNotSupported(gameName, logs) {
            fputs("\nLaunch Blocked by Anti-Cheat Policy: \(gameName) is Not supported on macOS/Wine.\n", stderr)
            for log in logs {
                fputs("  | \(log)\n", stderr)
            }
            return 1
        } catch {
            fputs("\nLaunch Failed: \(error.localizedDescription)\n", stderr)
            return 1
        }
    }

    // MARK: - status

    static func cmdStatus(_ args: [String]) -> Int32 {
        let devMgr = HIDDeviceManager()
        let wheels = devMgr.scanConnectedDevices()
        let presetStore = PresetStore()
        let cxMgr = CrossOverManager()
        let bottles = cxMgr.discoverBottles()
        let (x64, x86) = cxMgr.locateProxyDLLs()

        print("=== MacTorq Status ===")
        print("Connected USB Wheels : \(wheels.count)")
        for w in wheels {
            print("  • \(w.model.displayName) [\(w.info.vidPid)] (\(w.hasDriver ? "FFB Driver" : "Input-Only"))")
        }
        print("Catalog Models       : \(WheelCatalog.all.count)")
        print("Loaded Presets       : \(presetStore.all.count) (\(presetStore.all.filter(\.isFactory).count) factory, \(presetStore.all.filter { !$0.isFactory }.count) user)")
        print("MacTorqDI x64 DLL    : \(x64 != nil ? "Ready (\(x64!.path))" : "Missing")")
        print("MacTorqDI x86 DLL    : \(x86 != nil ? "Ready (\(x86!.path))" : "Missing")")
        print("CrossOver Bottles    : \(bottles.count)")
        for b in bottles {
            print("""
                  • \(b.name): proxy=\(b.proxyInstalled ? "installed" : "no"), \
                override=\(b.dllOverrideConfigured ? "yes" : "no"), \
                winebus-hidraw=\(b.wheelHidrawConfigured ? "on" : "OFF")
                """)
        }
        return 0
    }
}

exit(CLI.main())
