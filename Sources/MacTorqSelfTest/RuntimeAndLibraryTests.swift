import CryptoKit
import Foundation
import MacTorqCore

private enum SHA256Probe {
    static func hex(_ url: URL) -> String {
        SHA256.hash(data: (try? Data(contentsOf: url)) ?? Data()).map { String(format: "%02x", $0) }.joined()
    }
}

// Tests for the Game Library, profile store, Windows-runtime abstraction, telemetry plugin
// registry, and AI driving coach.
//
// Everything here runs against temporary directories and synthetic fixtures: nothing touches
// the user's real prefixes, Steam libraries, or `~/Library/Application Support/MacTorq`.

private func makeTempDir(_ label: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("MacTorqTests-\(label)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Builds a minimal but structurally valid Wine prefix: `drive_c/windows/{system32,syswow64}`
/// plus both registry hives, which is what `CrossOverManager.isValidBottleDirectory` requires.
private func makeFakePrefix(at root: URL, steamInstalled: Bool = false) throws {
    let fm = FileManager.default
    let driveC = root.appendingPathComponent("drive_c", isDirectory: true)
    for sub in ["windows/system32", "windows/syswow64"] {
        try fm.createDirectory(at: driveC.appendingPathComponent(sub, isDirectory: true),
                               withIntermediateDirectories: true)
    }
    try "WINE REGISTRY Version 2\n#arch=win64\n"
        .write(to: root.appendingPathComponent("system.reg"), atomically: true, encoding: .utf8)
    try "WINE REGISTRY Version 2\n#arch=win64\n"
        .write(to: root.appendingPathComponent("user.reg"), atomically: true, encoding: .utf8)
    if steamInstalled {
        let steam = driveC.appendingPathComponent("Program Files (x86)/Steam", isDirectory: true)
        try fm.createDirectory(at: steam.appendingPathComponent("steamapps/common", isDirectory: true),
                               withIntermediateDirectories: true)
        try Data("MZ".utf8).write(to: steam.appendingPathComponent("steam.exe"))
    }
}

/// Writes a Valve `appmanifest_<id>.acf` and the matching `common/<installdir>/<exe>`.
private func installFakeGame(
    inSteamApps steamApps: URL,
    appID: Int,
    installDir: String,
    exeName: String,
    extraFiles: [String] = []
) throws {
    let fm = FileManager.default
    let gameDir = steamApps.appendingPathComponent("common/\(installDir)", isDirectory: true)
    try fm.createDirectory(at: gameDir, withIntermediateDirectories: true)
    try Data("MZ\u{0}\u{0}".utf8).write(to: gameDir.appendingPathComponent(exeName))
    for extra in extraFiles {
        try Data("MZ\u{0}\u{0}".utf8).write(to: gameDir.appendingPathComponent(extra))
    }
    let manifest = """
    "AppState"
    {
    \t"appid"\t\t"\(appID)"
    \t"name"\t\t"\(installDir)"
    \t"installdir"\t\t"\(installDir)"
    }
    """
    try manifest.write(to: steamApps.appendingPathComponent("appmanifest_\(appID).acf"),
                       atomically: true, encoding: .utf8)
}

let runtimeAndLibrarySuites: [TestSuite] = [

    TestSuite("Games.ProfileSchema", [

        test("decodes a minimal JSON profile and defaults every optional field") { t in
            let json = """
            { "name": "Test Racer", "executableName": "racer.exe" }
            """
            let p = try JSONDecoder().decode(GameProfile.self, from: Data(json.utf8))
            t.equal(p.name, "Test Racer")
            t.equal(p.executableName, "racer.exe")
            t.equal(p.steamAppId, 0)
            t.equal(p.launchMethod, .runtime)
            t.equal(p.telemetrySource, .none)
            t.equal(p.rendererChoice, .d3dmetal)
            t.expect(p.knownIssues.isEmpty)
            t.equal(p.antiCheatFlag, false)
            // id is derived from the name when absent
            t.equal(p.id, "test-racer")
        },

        test("tolerates knownIssues as a bare string and antiCheatFlag as text") { t in
            // Hand-written profiles dropped into ~/Library/Application Support/MacTorq/Games
            // are the documented extension point, so a single string where an array belongs
            // must not silently discard the whole profile.
            let json = """
            {
              "name": "Loose Types",
              "executableName": "lt.exe",
              "knownIssues": "just the one issue",
              "antiCheatFlag": "EasyAntiCheat"
            }
            """
            let p = try JSONDecoder().decode(GameProfile.self, from: Data(json.utf8))
            t.equal(p.knownIssues, ["just the one issue"])
            t.equal(p.antiCheatFlag, true)

            for benign in ["none", "false", "supported", ""] {
                let j = """
                { "name": "N", "executableName": "n.exe", "antiCheatFlag": "\(benign)" }
                """
                let q = try JSONDecoder().decode(GameProfile.self, from: Data(j.utf8))
                t.equal(q.antiCheatFlag, false, "'\(benign)' must not read as anti-cheat")
            }
        },

        test("round-trips every starter profile through JSON unchanged") { t in
            let enc = JSONEncoder()
            let dec = JSONDecoder()
            t.equal(StarterProfiles.all.count, 10)
            for profile in StarterProfiles.all {
                let back = try dec.decode(GameProfile.self, from: try enc.encode(profile))
                t.equal(back, profile, "profile '\(profile.id)' did not survive a round-trip")
            }
            // Profile ids must be unique: they are the on-disk filenames and the settings keys.
            t.equal(Set(StarterProfiles.all.map(\.id)).count, 10)
        },

        test("anti-cheat titles, F1 25 included, are blocked") { t in
            t.expect(StarterProfiles.f1_25.isBlockedByAntiCheat)
        },

    ]),

    TestSuite("Games.ProfileStore", [

        test("seeds the starter catalog, then lets a user JSON override a shipped profile") { t in
            let dir = try makeTempDir("store")
            defer { try? FileManager.default.removeItem(at: dir) }

            let store = GameProfileStore(directoryURL: dir, bundleDirectoryURL: nil)
            t.equal(store.allProfiles().count, 10)
            t.expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("f1-25.json").path))

            // Overriding by id replaces the built-in rather than adding a duplicate.
            let override = """
            {
              "id": "f1-25",
              "name": "F1 25",
              "steamAppId": 3059520,
              "executableName": "F1_25.exe",
              "rendererChoice": "dxvk"
            }
            """
            try override.write(to: dir.appendingPathComponent("f1-25.json"), atomically: true, encoding: .utf8)
            let reloaded = GameProfileStore(directoryURL: dir, bundleDirectoryURL: nil).allProfiles()
            t.equal(reloaded.count, 10, "override must not create a duplicate entry")
            t.equal(reloaded.first(where: { $0.id == "f1-25" })?.rendererChoice, .dxvk)
        },

        test("ignores the settings sidecar and malformed JSON when loading profiles") { t in
            let dir = try makeTempDir("store-bad")
            defer { try? FileManager.default.removeItem(at: dir) }
            _ = GameProfileStore(directoryURL: dir, bundleDirectoryURL: nil)

            try "{ not json at all".write(to: dir.appendingPathComponent("broken.json"),
                                         atomically: true, encoding: .utf8)
            // Files starting with "_" are MacTorq's own bookkeeping, not profiles.
            try #"{"name":"Ghost","executableName":"g.exe"}"#
                .write(to: dir.appendingPathComponent("_private.json"), atomically: true, encoding: .utf8)

            let profiles = GameProfileStore(directoryURL: dir, bundleDirectoryURL: nil).allProfiles()
            t.equal(profiles.count, 10, "a malformed file must not add or remove profiles")
            t.expect(!profiles.contains { $0.name == "Ghost" }, "underscore-prefixed files must be skipped")
        },

        test("matches profiles by id, name, Steam App ID, executable, and substring") { t in
            let dir = try makeTempDir("store-match")
            defer { try? FileManager.default.removeItem(at: dir) }
            let store = GameProfileStore(directoryURL: dir, bundleDirectoryURL: nil)

            t.equal(store.profile(matching: "f1-25")?.id, "f1-25")
            t.equal(store.profile(matching: "F1 25")?.id, "f1-25")
            t.equal(store.profile(matching: "3059520")?.id, "f1-25")
            t.equal(store.profile(matching: "acs.exe")?.id, "assetto-corsa")
            t.equal(store.profile(matching: "beamng")?.id, "beamng-drive")
            t.expect(store.profile(matching: "") == nil)
            t.expect(store.profile(matching: "no such game") == nil)

            // A numeric query is an App ID only: App ID 0 is the "unknown" sentinel on
            // generated profiles, and a numeric miss must not fall through to substring
            // matching ("0" would otherwise resolve to "DiRT Rally 2.0").
            t.expect(store.profile(matching: "0") == nil, "App ID 0 must not match a profile")
            t.expect(store.profile(matching: "999999") == nil, "an unknown App ID must not match")
            t.equal(store.profile(matching: "690790")?.id, "dirt-rally-2-0")
        },

        test("per-game preset and renderer survive a store restart") { t in
            let dir = try makeTempDir("store-settings")
            defer { try? FileManager.default.removeItem(at: dir) }

            let store = GameProfileStore(directoryURL: dir, bundleDirectoryURL: nil)
            store.updateSettings(for: "beamng-drive", activePreset: "My Rally Tune", preferredRenderer: .dxmt)

            let fresh = GameProfileStore(directoryURL: dir, bundleDirectoryURL: nil)
            let beamNG = try t.unwrap(fresh.profile(forID: "beamng-drive"))
            let settings = fresh.settings(for: beamNG)
            t.equal(settings.activePreset, "My Rally Tune")
            t.equal(settings.preferredRenderer, .dxmt)

            // An untouched game keeps its profile defaults.
            let ac = try t.unwrap(fresh.profile(forID: "assetto-corsa"))
            t.equal(fresh.settings(for: ac).preferredRenderer, ac.rendererChoice)
        },

        test("Add game generates a profile from an .exe and names it from the parent folder") { t in
            let dir = try makeTempDir("store-add")
            let gameRoot = try makeTempDir("Wreckfest 2/Binaries/Win64")
            defer {
                try? FileManager.default.removeItem(at: dir)
                try? FileManager.default.removeItem(at: gameRoot)
            }
            let store = GameProfileStore(directoryURL: dir, bundleDirectoryURL: nil)

            // A generic build folder must not become the display name.
            let exe = gameRoot.appendingPathComponent("Wreckfest2-Win64-Shipping.exe")
            try Data("MZ".utf8).write(to: exe)
            let generated = try store.addGameFromExecutable(executableURL: exe)
            t.equal(generated.executableName, "Wreckfest2-Win64-Shipping.exe")
            t.expect(!["win64", "binaries"].contains(generated.name.lowercased()),
                     "generic build folder '\(generated.name)' leaked into the display name")
            t.equal(generated.launchMethod, .runtime)
            t.equal(generated.antiCheatFlag, false)
            t.equal(store.allProfiles().count, 11)

            // An explicit name always wins.
            let named = try store.addGameFromExecutable(executableURL: exe, customName: "  Wreckfest 2  ")
            t.equal(named.name, "Wreckfest 2")
        },

        test("loads and validates all 10 starter JSON profiles from disk") { t in
            let resourcesURL = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Resources/Games")
            if FileManager.default.fileExists(atPath: resourcesURL.path) {
                let profiles = GameProfileStore.loadProfilesFromDirectory(resourcesURL)
                t.equal(profiles.count, 10)
                let ids = Set(profiles.map(\.id))
                t.expect(ids.contains("f1-25"))
                t.expect(ids.contains("assetto-corsa"))
                t.expect(ids.contains("beamng-drive"))
                t.expect(ids.contains("assetto-corsa-competizione"))
                t.expect(ids.contains("rfactor-2"))
                t.expect(ids.contains("automobilista-2"))
                t.expect(ids.contains("ea-sports-wrc"))
                t.expect(ids.contains("dirt-rally-2-0"))
                t.expect(ids.contains("iracing"))
                t.expect(ids.contains("le-mans-ultimate"))
                // The shipped JSON must match the built-in profile, d2d1 hash included.
                t.equal(profiles.first { $0.id == "le-mans-ultimate" }, StarterProfiles.leMansUltimate)
            }
        },
    ]),

    TestSuite("Games.LibraryScanner", [

        test("parses installdir out of a real appmanifest and expands libraryfolders.vdf") { t in
            let steamApps = try makeTempDir("steamapps")
            defer { try? FileManager.default.removeItem(at: steamApps) }

            try installFakeGame(inSteamApps: steamApps, appID: 3059520, installDir: "F1 25", exeName: "F1_25.exe")
            let manifest = steamApps.appendingPathComponent("appmanifest_3059520.acf")
            t.equal(LibraryScanner.parseInstallDir(fromManifest: manifest), "F1 25")
            t.expect(LibraryScanner.parseInstallDir(
                fromManifest: steamApps.appendingPathComponent("appmanifest_1.acf")) == nil)

            // A second library root is only returned when it actually exists on disk.
            let second = try makeTempDir("library2")
            defer { try? FileManager.default.removeItem(at: second) }
            try FileManager.default.createDirectory(
                at: second.appendingPathComponent("steamapps", isDirectory: true),
                withIntermediateDirectories: true)
            let vdf = """
            "libraryfolders"
            {
            \t"0"
            \t{
            \t\t"path"\t\t"\(steamApps.deletingLastPathComponent().path)"
            \t}
            \t"1"
            \t{
            \t\t"path"\t\t"\(second.path)"
            \t}
            \t"2"
            \t{
            \t\t"path"\t\t"/Volumes/Nope/Missing"
            \t}
            }
            """
            try vdf.write(to: steamApps.appendingPathComponent("libraryfolders.vdf"),
                          atomically: true, encoding: .utf8)
            let expanded = LibraryScanner.expandSteamLibraryFolders(rootSteamAppsURL: steamApps)
            t.expect(expanded.contains(steamApps), "the root steamapps dir must be included")
            t.expect(expanded.contains(second.appendingPathComponent("steamapps", isDirectory: true)),
                     "an existing extra library must be included")
            t.expect(!expanded.contains { $0.path.contains("/Volumes/Nope") },
                     "a non-existent library path must be dropped")
        },

        test("finds a game executable nested under the install directory, case-insensitively") { t in
            let root = try makeTempDir("exe-search")
            defer { try? FileManager.default.removeItem(at: root) }
            let deep = root.appendingPathComponent("Binaries/Win64", isDirectory: true)
            try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
            try Data("MZ".utf8).write(to: deep.appendingPathComponent("AC2-Win64-Shipping.exe"))

            t.expect(LibraryScanner.findExecutable(
                named: "AC2-Win64-Shipping.exe", under: root, maxDepth: 4) != nil)
            t.expect(LibraryScanner.findExecutable(
                named: "ac2-win64-shipping.EXE", under: root, maxDepth: 4) != nil,
                     "Windows executable names are case-insensitive")
            // Depth is bounded so a huge library cannot stall a scan.
            t.expect(LibraryScanner.findExecutable(
                named: "AC2-Win64-Shipping.exe", under: root, maxDepth: 1) == nil)
            t.expect(LibraryScanner.findExecutable(
                named: "nothing.exe", under: root, maxDepth: 4) == nil)
        },

        test("reports Not supported for anti-cheat titles without ever touching the disk") { t in
            let dir = try makeTempDir("scan-ac")
            let steamApps = try makeTempDir("scan-ac-steam")
            defer {
                try? FileManager.default.removeItem(at: dir)
                try? FileManager.default.removeItem(at: steamApps)
            }
            // iRacing *is* installed, and must still be reported Not supported: the policy is
            // a hard halt, not a fallback that depends on whether files are present.
            try installFakeGame(inSteamApps: steamApps, appID: 266410,
                                installDir: "iRacing", exeName: "iRacingSim64DX11.exe")

            let store = GameProfileStore(directoryURL: dir, bundleDirectoryURL: nil)
            let scanner = LibraryScanner(macSteamAppsDirectories: [steamApps])
            let games = scanner.scan(profileStore: store, prefixes: [])

            let iracing = try t.unwrap(games.first { $0.id == "iracing" })
            t.equal(iracing.status, .notSupported)
            t.expect(iracing.executableURL == nil, "a blocked title must not expose an executable path")
            t.expect(!iracing.statusDetail.isEmpty, "Not supported must carry a reason for the UI")

            let wrc = try t.unwrap(games.first { $0.id == "ea-sports-wrc" })
            t.equal(wrc.status, .notSupported)
        },

        test("classifies Not installed, Needs setup, Ready, and Running") { t in
            let dir = try makeTempDir("scan-status")
            let prefixRoot = try makeTempDir("scan-prefix")
            defer {
                try? FileManager.default.removeItem(at: dir)
                try? FileManager.default.removeItem(at: prefixRoot)
            }
            try makeFakePrefix(at: prefixRoot, steamInstalled: true)
            let steamApps = prefixRoot.appendingPathComponent(
                "drive_c/Program Files (x86)/Steam/steamapps", isDirectory: true)

            // Assetto Corsa installed; the prefix has no proxy yet -> Needs setup.
            try installFakeGame(inSteamApps: steamApps, appID: 244210,
                                installDir: "assettocorsa", exeName: "acs.exe")

            let store = GameProfileStore(directoryURL: dir, bundleDirectoryURL: nil)
            let scanner = LibraryScanner(macSteamAppsDirectories: [])
            let prefix = RuntimePrefix(
                name: "TestPrefix", runtimeID: "sikarugir",
                bundleURL: prefixRoot, prefixURL: prefixRoot, steamInstalled: true)

            var games = scanner.scan(profileStore: store, prefixes: [prefix])
            let ac = try t.unwrap(games.first { $0.id == "assetto-corsa" })
            t.equal(ac.status, .needsSetup)
            t.expect(ac.executableURL != nil, "an installed game must resolve its executable")
            t.equal(ac.installDirectoryURL?.lastPathComponent, "assettocorsa")

            // rFactor 2 is absent -> Not installed.
            t.equal(games.first { $0.id == "rfactor-2" }?.status, .notInstalled)

            // Marking it running wins over the on-disk readiness state.
            games = scanner.scan(profileStore: store, prefixes: [prefix],
                                 runningGameIDs: ["assetto-corsa"])
            t.equal(games.first { $0.id == "assetto-corsa" }?.status, .running)

            // Once the proxy DLL, the dinput8 override and the hidraw rules are all present,
            // the same game must read as Ready. Apply the three pieces the installer writes.
            try Data("MacTorqDI".utf8).write(
                to: prefixRoot.appendingPathComponent("drive_c/windows/system32/dinput8.dll"))
            let userReg = prefixRoot.appendingPathComponent("user.reg")
            try CrossOverManager.applyingDinput8Override(
                to: try String(contentsOf: userReg, encoding: .utf8)
            ).write(to: userReg, atomically: true, encoding: .utf8)
            let systemReg = prefixRoot.appendingPathComponent("system.reg")
            try CrossOverManager.applyingWinebusHidraw(
                to: try String(contentsOf: systemReg, encoding: .utf8),
                vidPids: CrossOverManager.wheelHidrawVIDPIDs
            ).write(to: systemReg, atomically: true, encoding: .utf8)

            games = scanner.scan(profileStore: store, prefixes: [prefix])
            let ready = try t.unwrap(games.first { $0.id == "assetto-corsa" })
            t.equal(ready.status, .ready)
            t.equal(ready.proxyInstalled, true)
            t.expect(ready.statusDetail.contains("Ready"))
        },

    ]),

    TestSuite("Runtime.WinebusControlSets", [

        test("EnableHidraw targets ControlSet001, which is what Sikarugir prefixes actually use") { t in
            // Regression: MacTorq matched only `CurrentControlSet`. A prefix created by
            // Sikarugir's WSS-wineprefixcreate names the section `ControlSet001`, so the merge
            // appended a brand-new CurrentControlSet section that Wine never reads — the wheel
            // stayed invisible to the game, which is the exact failure this mechanism prevents.
            let hive = """
            WINE REGISTRY Version 2
            #arch=win64

            [System\\\\ControlSet001\\\\Services\\\\winebus] 1792993075
            #time=1dd650c268c4cc4
            "Description"="Wine HID bus driver"
            "DisplayName"="Wine HID bus"
            "ErrorControl"=dword:00000001

            [System\\\\ControlSet001\\\\Services\\\\winehid] 1792993075
            "Description"="Wine HID driver"

            """
            let pairs = ["046D:C24F", "2433:F300"]
            t.equal(CrossOverManager.hasWinebusHidraw(in: hive, vidPids: pairs), false)

            let updated = CrossOverManager.applyingWinebusHidraw(to: hive, vidPids: pairs)
            t.equal(CrossOverManager.hasWinebusHidraw(in: updated, vidPids: pairs), true)

            // The entry must land inside the existing ControlSet001 section, and no second
            // winebus section may be invented.
            t.equal(updated.components(separatedBy: "Services\\\\winebus]").count - 1, 1,
                    "must not append a duplicate winebus section")
            t.expect(!updated.contains("CurrentControlSet"),
                     "must not invent a CurrentControlSet section when ControlSet001 exists")

            // And it must sit under winebus, not leak into the adjacent winehid section.
            let lines = updated.components(separatedBy: "\n")
            let busIndex = try t.unwrap(lines.firstIndex { $0.contains("Services\\\\winebus]") })
            let hidIndex = try t.unwrap(lines.firstIndex { $0.contains("Services\\\\winehid]") })
            let entryIndex = try t.unwrap(lines.firstIndex { $0.contains("EnableHidraw") })
            t.expect(entryIndex > busIndex && entryIndex < hidIndex,
                     "EnableHidraw landed outside the winebus section")
        },

        test("a CrossOver-style CurrentControlSet prefix still works, and both get updated") { t in
            let crossOverStyle = """
            WINE REGISTRY Version 2

            [System\\\\CurrentControlSet\\\\Services\\\\winebus] 1792974972
            "EnableHidraw"="044F:B669"

            """
            let pairs = ["046D:C24F"]
            let updated = CrossOverManager.applyingWinebusHidraw(to: crossOverStyle, vidPids: pairs)
            t.equal(CrossOverManager.hasWinebusHidraw(in: updated, vidPids: pairs), true)
            // A pre-existing entry the user or CrossOver added must survive the merge.
            t.expect(updated.contains("044F:B669"), "existing pairs must be preserved")

            // A hive carrying both control sets must have both updated: whichever one Wine
            // resolves at runtime has to contain the list.
            let both = """
            WINE REGISTRY Version 2

            [System\\\\ControlSet001\\\\Services\\\\winebus] 1
            "Description"="Wine HID bus driver"

            [System\\\\CurrentControlSet\\\\Services\\\\winebus] 1
            "Description"="Wine HID bus driver"

            """
            let bothUpdated = CrossOverManager.applyingWinebusHidraw(to: both, vidPids: pairs)
            t.equal(bothUpdated.components(separatedBy: "EnableHidraw").count - 1, 2,
                    "every winebus section must carry the list")
            t.equal(CrossOverManager.hasWinebusHidraw(in: bothUpdated, vidPids: pairs), true)
        },

        test("an empty hive gets a winebus section created, and removal is clean") { t in
            let bare = "WINE REGISTRY Version 2\n#arch=win64\n"
            let pairs = ["046D:C24F", "0EB7:0E04"]
            let created = CrossOverManager.applyingWinebusHidraw(to: bare, vidPids: pairs)
            t.equal(CrossOverManager.hasWinebusHidraw(in: created, vidPids: pairs), true)
            t.expect(created.contains("Services\\\\winebus]"))

            let removed = CrossOverManager.removingWinebusHidraw(from: created)
            t.equal(CrossOverManager.hasWinebusHidraw(in: removed, vidPids: pairs), false)
            t.expect(!removed.contains("EnableHidraw"))

            // Removal must also clear a ControlSet001-named section.
            let cs1 = CrossOverManager.applyingWinebusHidraw(
                to: "WINE REGISTRY Version 2\n\n[System\\\\ControlSet001\\\\Services\\\\winebus] 1\n\"Start\"=dword:00000003\n",
                vidPids: pairs)
            t.equal(CrossOverManager.hasWinebusHidraw(in: cs1, vidPids: pairs), true)
            let cs1Removed = CrossOverManager.removingWinebusHidraw(from: cs1)
            t.expect(!cs1Removed.contains("EnableHidraw"), "ControlSet001 entry must be removable")
            t.expect(cs1Removed.contains("\"Start\"=dword:00000003"), "sibling keys must survive")
        },
    ]),

    TestSuite("Runtime.PrefixAndPlist", [

        test("asBottle reads proxy, DLL override, and hidraw state off disk") { t in
            let root = try makeTempDir("as-bottle")
            defer { try? FileManager.default.removeItem(at: root) }
            try makeFakePrefix(at: root)

            let prefix = RuntimePrefix(name: "P", runtimeID: "sikarugir", bundleURL: root, prefixURL: root)
            var bottle = prefix.asBottle()
            t.equal(bottle.has64BitSystem32, true)
            t.equal(bottle.has32BitSyswow64, true)
            t.equal(bottle.proxyInstalled, false)
            t.equal(bottle.dllOverrideConfigured, false)
            t.equal(bottle.wheelHidrawConfigured, false)
            t.equal(bottle.isReady, false)

            // Apply all three pieces the way the installer does, then re-read.
            try Data("MacTorqDI".utf8).write(
                to: root.appendingPathComponent("drive_c/windows/system32/dinput8.dll"))
            let userReg = root.appendingPathComponent("user.reg")
            try CrossOverManager.applyingDinput8Override(
                to: try String(contentsOf: userReg, encoding: .utf8)
            ).write(to: userReg, atomically: true, encoding: .utf8)
            let systemReg = root.appendingPathComponent("system.reg")
            try CrossOverManager.applyingWinebusHidraw(
                to: try String(contentsOf: systemReg, encoding: .utf8),
                vidPids: CrossOverManager.wheelHidrawVIDPIDs
            ).write(to: systemReg, atomically: true, encoding: .utf8)

            bottle = prefix.asBottle()
            t.equal(bottle.proxyInstalled, true)
            t.equal(bottle.dllOverrideConfigured, true)
            t.equal(bottle.wheelHidrawConfigured, true)
            t.equal(bottle.isReady, true, "all three pieces present must read as ready")
        },

        test("custom-game search covers C: but skips Wine's system tree and user symlinks") { t in
            let driveC = FileManager.default.temporaryDirectory
                .appendingPathComponent("mtq-c-\(UUID().uuidString)", isDirectory: true)
            let fm = FileManager.default
            defer { try? fm.removeItem(at: driveC) }
            for dir in ["windows/system32", "users/me", "Racing/Sim", "Program Files"] {
                try fm.createDirectory(at: driveC.appendingPathComponent(dir), withIntermediateDirectories: true)
            }
            try Data().write(to: driveC.appendingPathComponent("Racing/Sim/mysim.exe"))
            let roots = LibraryScanner.customGameRoots(in: driveC).map(\.lastPathComponent).sorted()
            t.equal(roots, ["Program Files", "Racing"])
            let found = roots.compactMap {
                LibraryScanner.findExecutable(named: "mysim.exe", under: driveC.appendingPathComponent($0), maxDepth: 3)
            }
            t.equal(found.first?.lastPathComponent, "mysim.exe")

            // A symlinked folder (like Wine's Documents -> ~/Documents) is never followed.
            let outside = driveC.appendingPathComponent("outside", isDirectory: true)
            try fm.createDirectory(at: outside, withIntermediateDirectories: true)
            try Data().write(to: outside.appendingPathComponent("hidden.exe"))
            try fm.createSymbolicLink(at: driveC.appendingPathComponent("Racing/link"), withDestinationURL: outside)
            t.expect(LibraryScanner.findExecutable(
                named: "hidden.exe", under: driveC.appendingPathComponent("Racing"), maxDepth: 3) == nil)
        },

        test("running games are cleared once their process is gone, after a launch grace period") { t in
            let manager = RuntimeManager()
            let id = manager.profileStore.allProfiles().first { $0.executableName == "F1_25.exe" }?.id
            guard let id else { t.expect(false, "F1 25 profile missing"); return }
            manager.markGameRunningForTesting(id: id, launchedAt: Date(timeIntervalSinceNow: -10))
            t.equal(manager.reconcileRunningGames(processCommandLines: []), false, "still inside the grace period")
            manager.markGameRunningForTesting(id: id, launchedAt: Date(timeIntervalSinceNow: -300))
            t.equal(manager.reconcileRunningGames(processCommandLines: [#"C:\Program Files (x86)\Steam\steamapps\common\F1 25\F1_25.exe"#]), false)
            t.equal(manager.reconcileRunningGames(processCommandLines: ["/usr/bin/other"]), true, "process gone")
            t.equal(manager.reconcileRunningGames(processCommandLines: []), false, "nothing left to clear")
        },

        test("F1 25 settings tuner applies the performance profile once and always enforces UDP") { t in
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("mtq-hw-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let url = dir.appendingPathComponent(F1HardwareSettings.fileName)
            try """
                <hardware_settings_config applyOOTB="false">
                \t<udp enabled="false" broadcast="false" ip="127.0.0.1" port="20777" format="2026" />
                \t<dynamicresolution_enabled value="false" />
                \t<lighting quality="0" volumetricFog="true" />
                </hardware_settings_config>
                """.write(to: url, atomically: true, encoding: .utf8)

            let first = try F1HardwareSettings.apply(inDirectory: dir)
            var xml = try String(contentsOf: url, encoding: .utf8)
            t.expect(xml.contains(#"<udp enabled="true""#), "UDP telemetry must be switched on")
            t.expect(xml.contains(#"<dynamicresolution_enabled value="true""#))
            t.expect(xml.contains(#"volumetricFog="false""#))
            t.expect(xml.contains(#"format="2026""#), "unrelated attributes are preserved")
            t.expect(!first.isEmpty)

            // The driver re-enables fog in the game's menu, and the game turns UDP off again.
            xml = xml.replacingOccurrences(of: #"volumetricFog="false""#, with: #"volumetricFog="true""#)
                .replacingOccurrences(of: #"<udp enabled="true""#, with: #"<udp enabled="false""#)
            try xml.write(to: url, atomically: true, encoding: .utf8)
            _ = try F1HardwareSettings.apply(inDirectory: dir)
            xml = try String(contentsOf: url, encoding: .utf8)
            t.expect(xml.contains(#"volumetricFog="true""#), "the user's later choice is respected")
            t.expect(xml.contains(#"<udp enabled="true""#), "telemetry is enforced every launch")
        },


        test("Steam download state comes from the manifest and ignores finished installs") { t in
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("mtq-dl-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            func manifest(_ id: Int, flags: Int, staged: Int, total: Int) throws {
                try """
                    "AppState"
                    {
                    \t"appid"\t\t"\(id)"
                    \t"StateFlags"\t\t"\(flags)"
                    \t"BytesToStage"\t\t"\(total)"
                    \t"BytesStaged"\t\t"\(staged)"
                    }
                    """.write(to: dir.appendingPathComponent("appmanifest_\(id).acf"), atomically: true, encoding: .utf8)
            }
            try manifest(1, flags: 1026, staged: 25, total: 100)
            try manifest(2, flags: 4, staged: 100, total: 100)
            let downloading = SteamClient.download(appID: 1, in: dir, measureStaging: false)
            t.equal(downloading?.fraction, 0.25)
            t.expect(SteamClient.download(appID: 2, in: dir, measureStaging: false) == nil,
                     "StateFlags 4 is a finished install, not a download")
            t.expect(SteamClient.download(appID: 3, in: dir, measureStaging: false) == nil)
        },

        test("wrapper renderer toggles use Sikarugir's real plist keys and preserve the template") { t in
            // Key names and the integer encoding are taken from the official master wrapper
            // (Sikarugir-App/Template, Template-1.0.24). There is no DXMT key: DXMT is the
            // default, expressed by clearing every other toggle.
            let wrapper = try makeTempDir("wrapper.app")
            defer { try? FileManager.default.removeItem(at: wrapper) }
            let contents = wrapper.appendingPathComponent("Contents", isDirectory: true)
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            let plistURL = contents.appendingPathComponent("Info.plist")

            // Keys the launcher depends on; all must survive our edits.
            let template: [String: Any] = [
                "CFBundleExecutable": "launcher",
                "CFBundleIdentifier": "com.SikarugirNavyWrapper.Sikarugir",
                "LSMinimumSystemVersion": "14.6",
                "NSBGOnly": "1",
                "Symlink My Documents": "$HOME/Documents",
                "WINEDEBUG": "-plugplay,+loaddll",
                "Program Name and Path": "/nothing.exe",
                "Program Flags": "",
                "D3DMETAL": 0, "DXVK": 0, "D9VK": 1, "CNC_DDRAW": 1,
                "WINEESYNC": 1, "WINEMSYNC": 1,
            ]
            try PropertyListSerialization
                .data(fromPropertyList: template, format: .xml, options: 0)
                .write(to: plistURL)

            // Default template state (no toggle set that we honour) reads as DXMT.
            try SikarugirRuntime.applyWrapperConfiguration(at: wrapper, renderer: .dxmt)
            t.equal(SikarugirRuntime.readConfiguredRenderer(fromWrapper: wrapper), .dxmt)

            try SikarugirRuntime.applyWrapperConfiguration(
                at: wrapper,
                programPath: "/Program Files (x86)/Steam/steam.exe",
                programFlags: "-applaunch 3059520",
                renderer: .d3dmetal,
                mSync: false)
            t.equal(SikarugirRuntime.readConfiguredRenderer(fromWrapper: wrapper), .d3dmetal)

            let written = try t.unwrap(PropertyListSerialization.propertyList(
                from: try Data(contentsOf: plistURL), options: [], format: nil) as? [String: Any])
            t.equal(written["D3DMETAL"] as? Int, 1)
            t.equal(written["DXVK"] as? Int, 0)
            t.equal(written["D9VK"] as? Int, 0, "competing renderers must be cleared")
            t.equal(written["CNC_DDRAW"] as? Int, 0)
            t.equal(written["Program Flags"] as? String, "-applaunch 3059520")
            // F1 25 hangs on some D3DMetal builds with MSync on; ESync-only is the boot config.
            t.equal(written["WINEMSYNC"] as? Int, 0)
            t.equal(written["WINEESYNC"] as? Int, 1)
            // The template keys the launcher needs are untouched.
            t.equal(written["CFBundleExecutable"] as? String, "launcher")
            t.equal(written["LSMinimumSystemVersion"] as? String, "14.6")
            t.equal(written["Symlink My Documents"] as? String, "$HOME/Documents")
            t.equal(written["WINEDEBUG"] as? String, "-plugplay,+loaddll")

            // A renderer-only write (the launch itself) leaves the sync flags as the probe set them.
            try SikarugirRuntime.applyWrapperConfiguration(at: wrapper, renderer: .d3dmetal)
            let relaunched = try t.unwrap(PropertyListSerialization.propertyList(
                from: try Data(contentsOf: plistURL), options: [], format: nil) as? [String: Any])
            t.equal(relaunched["WINEMSYNC"] as? Int, 0)

            // Every other game turns MSync back on.
            try SikarugirRuntime.applyWrapperConfiguration(at: wrapper, renderer: .d3dmetal, mSync: true)
            let other = try t.unwrap(PropertyListSerialization.propertyList(
                from: try Data(contentsOf: plistURL), options: [], format: nil) as? [String: Any])
            t.equal(other["WINEMSYNC"] as? Int, 1)
            t.equal(other["WINEESYNC"] as? Int, 1)

            try SikarugirRuntime.applyWrapperConfiguration(at: wrapper, renderer: .dxvk)
            t.equal(SikarugirRuntime.readConfiguredRenderer(fromWrapper: wrapper), .dxvk)

            // A wrapper with no plist at all must error rather than invent one.
            let empty = try makeTempDir("empty.app")
            defer { try? FileManager.default.removeItem(at: empty) }
            t.throwsError({ try SikarugirRuntime.applyWrapperConfiguration(at: empty, renderer: .dxmt) })
        },

        test("Sikarugir prefix discovery accepts the real wrapper layout and skips non-wrappers") { t in
            let wrapperDir = try makeTempDir("wrappers")
            defer { try? FileManager.default.removeItem(at: wrapperDir) }

            // Verified layout: the prefix lives at Contents/SharedSupport/prefix.
            let good = wrapperDir.appendingPathComponent("MacTorqSteam.app", isDirectory: true)
            let goodPrefix = good.appendingPathComponent("Contents/SharedSupport/prefix", isDirectory: true)
            try FileManager.default.createDirectory(at: goodPrefix, withIntermediateDirectories: true)
            try makeFakePrefix(at: goodPrefix, steamInstalled: true)

            // A plain .app with no prefix inside is not a wrapper.
            let notAWrapper = wrapperDir.appendingPathComponent("TextEdit.app", isDirectory: true)
            try FileManager.default.createDirectory(
                at: notAWrapper.appendingPathComponent("Contents/MacOS", isDirectory: true),
                withIntermediateDirectories: true)

            t.equal(SikarugirRuntime.resolvePrefixURL(insideWrapper: good)?.standardizedFileURL,
                    goodPrefix.standardizedFileURL)
            t.expect(SikarugirRuntime.resolvePrefixURL(insideWrapper: notAWrapper) == nil)

            let runtime = SikarugirRuntime(primaryWrapperDirectory: wrapperDir)
            let found = runtime.discoverPrefixes()
            t.equal(found.count, 1)
            t.equal(found.first?.name, "MacTorqSteam")
            t.equal(found.first?.steamInstalled, true)
            t.equal(found.first?.runtimeID, "sikarugir")
        },

        test("ensureSteamWrapper reuses an existing wrapper and errors clearly with none") { t in
            let wrapperDir = try makeTempDir("wrappers-ensure")
            let appSupport = try makeTempDir("sik-appsupport")
            defer {
                try? FileManager.default.removeItem(at: wrapperDir)
                try? FileManager.default.removeItem(at: appSupport)
            }
            let runtime = SikarugirRuntime(primaryWrapperDirectory: wrapperDir,
                                           appSupportDirectory: appSupport)
            // Tests never touch the network: provisioning would otherwise fetch ~260 MB from
            // GitHub and Valve, and fail offline.
            runtime.allowsNetworkDownloads = false

            // No wrapper and no master template: must fail loudly, naming what is missing,
            // rather than hand-assembling a prefix no Wine build can load.
            do {
                _ = try runtime.ensureSteamWrapper(progress: nil)
                t.fail("expected wrapperCreationFailed when nothing is installed")
            } catch let error as RuntimeError {
                // Either shape is acceptable; both must name the missing piece.
                let detail: String
                switch error {
                case .wrapperCreationFailed(let d): detail = d
                case .dependencyInstallationFailed(let step, let d): detail = "\(step): \(d)"
                default:
                    t.fail("expected a provisioning failure, got \(error)")
                    return
                }
                t.expect(detail.contains("Template") || detail.contains("Sikarugir"),
                         "error must name the missing piece: \(detail)")
            }
            // Nothing was created as a side effect of failing.
            let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: wrapperDir.path)) ?? []
            t.expect(leftovers.isEmpty, "a failed provision must not leave a partial wrapper: \(leftovers)")
        },
    ]),

    TestSuite("Runtime.SteamClient", [

        test("parses loginusers.vdf and prefers the MostRecent account") { t in
            // Shape Steam actually writes. MacTorq reads only the names and the MostRecent
            // flag — there is no credential path in the app at all, because the Steam client
            // has no login CLI and a password prompt in a third-party app is a phishing shape.
            let vdf = """
            "users"
            {
            \t"76561198000000001"
            \t{
            \t\t"AccountName"\t\t"olderaccount"
            \t\t"PersonaName"\t\t"Older"
            \t\t"RememberPassword"\t\t"1"
            \t\t"MostRecent"\t\t"0"
            \t}
            \t"76561198000000002"
            \t{
            \t\t"AccountName"\t\t"currentaccount"
            \t\t"PersonaName"\t\t"Current Driver"
            \t\t"RememberPassword"\t\t"1"
            \t\t"MostRecent"\t\t"1"
            \t\t"Timestamp"\t\t"1761400000"
            \t}
            }
            """
            let state = SteamClient.parseLoginUsers(vdf)
            t.equal(state.isSignedIn, true)
            t.equal(state.accountName, "currentaccount")
            t.equal(state.personaName, "Current Driver")
            t.expect(state.summary.contains("Current Driver"))
        },

        test("falls back to the only account when no MostRecent flag is set") { t in
            let vdf = """
            "users"
            {
            \t"76561198000000003"
            \t{
            \t\t"AccountName"\t\t"solo"
            \t\t"PersonaName"\t\t"Solo"
            \t}
            }
            """
            let state = SteamClient.parseLoginUsers(vdf)
            t.equal(state.isSignedIn, true)
            t.equal(state.accountName, "solo")
        },

        test("reports not-signed-in for an empty, malformed, or account-less file") { t in
            t.equal(SteamClient.parseLoginUsers("").isSignedIn, false)
            t.equal(SteamClient.parseLoginUsers("\"users\"\n{\n}\n").isSignedIn, false)
            t.equal(SteamClient.parseLoginUsers("not a vdf at all {{{").isSignedIn, false)
            // A key that is not a 17-digit SteamID64 must not be read as an account.
            t.equal(SteamClient.parseLoginUsers("""
                "users"
                {
                \t"notanid"
                \t{
                \t\t"AccountName"\t\t"nope"
                \t}
                }
                """).isSignedIn, false)
            t.equal(SteamLoginState.notSignedIn.summary, "Not signed in")
        },

        test("missing loginusers.vdf reads as not signed in rather than throwing") { t in
            let root = try makeTempDir("steam-state")
            defer { try? FileManager.default.removeItem(at: root) }
            try makeFakePrefix(at: root, steamInstalled: true)
            let prefix = RuntimePrefix(name: "P", runtimeID: "sikarugir",
                                       bundleURL: root, prefixURL: root, steamInstalled: true)
            t.equal(SteamClient.loginState(in: prefix).isSignedIn, false)

            // And once Steam writes the file, it is picked up.
            let configDir = prefix.steamDirectoryURL.appendingPathComponent("config", isDirectory: true)
            try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
            try """
            "users"
            {
            \t"76561198000000004"
            \t{
            \t\t"PersonaName"\t\t"Racer"
            \t\t"MostRecent"\t\t"1"
            \t}
            }
            """.write(to: configDir.appendingPathComponent("loginusers.vdf"),
                      atomically: true, encoding: .utf8)
            t.equal(SteamClient.loginState(in: prefix).personaName, "Racer")
        },

        test("the installer's bootstrapper alone does not count as a ready Steam client") { t in
            let root = try makeTempDir("steam-bootstrap")
            defer { try? FileManager.default.removeItem(at: root) }
            try makeFakePrefix(at: root, steamInstalled: true)
            let prefix = RuntimePrefix(name: "P", runtimeID: "sikarugir",
                                       bundleURL: root, prefixURL: root, steamInstalled: true)
            t.equal(SteamClient.isBootstrapped(in: prefix), false)

            let fm = FileManager.default
            try Data().write(to: prefix.steamDirectoryURL.appendingPathComponent("steamclient64.dll"))
            t.equal(SteamClient.isBootstrapped(in: prefix), false, "still updating until config.vdf exists")
            let configDir = prefix.steamDirectoryURL.appendingPathComponent("config", isDirectory: true)
            try fm.createDirectory(at: configDir, withIntermediateDirectories: true)
            try Data().write(to: configDir.appendingPathComponent("config.vdf"))
            t.equal(SteamClient.isBootstrapped(in: prefix), true)
        },

        test("Steamworks games are recognised by steam_api(64).dll at any common depth") { t in
            let root = try makeTempDir("steamworks")
            defer { try? FileManager.default.removeItem(at: root) }
            let fm = FileManager.default
            let drmFree = root.appendingPathComponent("Indie/bin", isDirectory: true)
            try fm.createDirectory(at: drmFree, withIntermediateDirectories: true)
            try Data().write(to: drmFree.appendingPathComponent("indie.exe"))
            t.equal(RuntimeManager.usesSteamworks(root.appendingPathComponent("Indie")), false)

            // CS2 keeps it at game/bin/win64; Unreal titles nest it far deeper.
            for path in ["CS/game/bin/win64/steam_api64.dll",
                         "UE/Engine/Binaries/ThirdParty/Steamworks/Steamv157/Win64/Steam_API64.dll"] {
                let dll = root.appendingPathComponent(path)
                try fm.createDirectory(at: dll.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data().write(to: dll)
                t.equal(RuntimeManager.usesSteamworks(root.appendingPathComponent(String(path.prefix(2)))), true, path)
            }
        },

        test("installed App IDs come from appmanifest files") { t in
            let root = try makeTempDir("steam-apps")
            defer { try? FileManager.default.removeItem(at: root) }
            try makeFakePrefix(at: root, steamInstalled: true)
            let prefix = RuntimePrefix(name: "P", runtimeID: "sikarugir",
                                       bundleURL: root, prefixURL: root, steamInstalled: true)
            try installFakeGame(inSteamApps: prefix.steamAppsURL, appID: 3059520,
                                installDir: "F1 25", exeName: "F1_25.exe")
            try installFakeGame(inSteamApps: prefix.steamAppsURL, appID: 244210,
                                installDir: "assettocorsa", exeName: "acs.exe")
            // A stray file must not be read as an App ID.
            try Data().write(to: prefix.steamAppsURL.appendingPathComponent("appmanifest_notanid.acf"))

            t.equal(SteamClient.installedAppIDs(in: prefix), Set([3059520, 244210]))
        },

    ]),

    TestSuite("Runtime.DLLPatch", [

        test("installs a verified DLL for one executable, keeps Wine's copy, and is idempotent") { t in
            let root = try makeTempDir("dllpatch")
            defer { try? FileManager.default.removeItem(at: root) }
            let prefix = root.appendingPathComponent("prefix")
            try makeFakePrefix(at: prefix)
            let sys32 = prefix.appendingPathComponent("drive_c/windows/system32")
            try Data("MZ wine builtin".utf8).write(to: sys32.appendingPathComponent("d2d1.dll"))

            // Pre-seed the cache so no network is touched; the hash check still runs.
            let payload = Data("MZ patched d2d1".utf8)
            let source = root.appendingPathComponent("src.dll")
            try payload.write(to: source)
            let sha = SHA256Probe.hex(source)
            let patch = NativeDLLPatch(dllName: "d2d1", downloadURL: "https://invalid.example/d2d1.dll", sha256: sha)
            let cache = root.appendingPathComponent("cache")
            try FileManager.default.createDirectory(at: cache.appendingPathComponent(sha), withIntermediateDirectories: true)
            try payload.write(to: cache.appendingPathComponent("\(sha)/d2d1.dll"))

            let dll = try patch.cachedDLL(in: cache)
            try patch.install(dll, intoPrefix: prefix, forExecutable: "Le Mans Ultimate.exe")
            try patch.install(dll, intoPrefix: prefix, forExecutable: "Le Mans Ultimate.exe")

            t.equal(try Data(contentsOf: sys32.appendingPathComponent("d2d1.dll")), payload)
            t.equal(try Data(contentsOf: sys32.appendingPathComponent("d2d1_orig.dll")), Data("MZ wine builtin".utf8))
            let reg = try String(contentsOf: prefix.appendingPathComponent("user.reg"), encoding: .utf8)
            t.expect(reg.contains("[Software\\\\Wine\\\\AppDefaults\\\\Le Mans Ultimate.exe\\\\DllOverrides]"))
            t.equal(reg.components(separatedBy: "\"d2d1\"=\"native,builtin\"").count, 2, "override written exactly once")
            t.expect(!reg.contains("[Software\\\\Wine\\\\DllOverrides]"), "must not override d2d1 prefix-wide")
        },

        test("replaces a stale per-app d2d1 value instead of duplicating it") { t in
            let reg = "WINE REGISTRY Version 2\n\n[Software\\\\Wine\\\\AppDefaults\\\\Game.exe\\\\DllOverrides] 1\n\"d2d1\"=\"builtin\"\n"
            let out = NativeDLLPatch.applyingAppOverride(to: reg, executable: "Game.exe", dll: "d2d1")
            t.expect(out.contains("\"d2d1\"=\"native,builtin\""))
            t.expect(!out.contains("\"d2d1\"=\"builtin\""))
        },

        test("direct launch script starts Steam hidden before the executable") { t in
            let script = SikarugirRuntime.directLaunchWithSteamScript(
                executableWindowsPath: "C:\\Games\\LMU\\Le Mans Ultimate.exe",
                workingDirectoryWindowsPath: "C:\\Games\\LMU")
            let lines = script.components(separatedBy: "\r\n")
            t.expect(lines[1].contains("steam.exe\" -silent"))
            t.expect(!script.contains("-applaunch"), "Steam's launch option is the anti-cheat bootstrapper")
            t.equal(lines.last { !$0.isEmpty }, "start \"\" \"C:\\Games\\LMU\\Le Mans Ultimate.exe\"")
        },

        test("Le Mans Ultimate refuses to launch until exe, d2d1 fix and Steam sign-in are all in place") { t in
            let root = try makeTempDir("lmu-gate")
            defer { try? FileManager.default.removeItem(at: root) }
            let prefixURL = root.appendingPathComponent("prefix")
            try makeFakePrefix(at: prefixURL, steamInstalled: true)
            let prefix = RuntimePrefix(name: "Steam", runtimeID: "sikarugir", bundleURL: prefixURL,
                                       prefixURL: prefixURL, steamInstalled: true)
            let src = root.appendingPathComponent("d2d1.dll")
            try Data("MZ patched d2d1".utf8).write(to: src)
            var lmu = StarterProfiles.leMansUltimate
            lmu.dllPatches[0].sha256 = SHA256Probe.hex(src)
            let exe = prefixURL.appendingPathComponent("drive_c/LMU/Le Mans Ultimate.exe")
            func failure() -> String? {
                RuntimeManager.launchRequirementFailure(for: lmu, executableURL: exe, in: prefix)
            }

            t.expect(RuntimeManager.launchRequirementFailure(for: lmu, executableURL: nil, in: prefix)?
                .contains("not found") == true, "no executable: never fall back to Steam's EAC launcher")
            t.expect(failure()?.contains("d2d1.dll fix") == true)

            try lmu.dllPatches[0].install(src, intoPrefix: prefixURL, forExecutable: lmu.executableName)
            t.expect(failure()?.contains("Steam running") == true)

            let configDir = prefix.steamDirectoryURL.appendingPathComponent("config", isDirectory: true)
            try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
            try """
            "users"
            {
            \t"76561198000000004"
            \t{
            \t\t"PersonaName"\t\t"Racer"
            \t\t"MostRecent"\t\t"1"
            \t}
            }
            """.write(to: configDir.appendingPathComponent("loginusers.vdf"), atomically: true, encoding: .utf8)
            t.equal(failure(), nil)

            // Wine's builtin swapped back in (e.g. by an engine update) blocks the launch again.
            try Data("MZ wine builtin".utf8)
                .write(to: prefixURL.appendingPathComponent("drive_c/windows/system32/d2d1.dll"))
            t.expect(failure()?.contains("d2d1.dll fix") == true)
            t.equal(RuntimeManager.launchRequirementFailure(
                for: StarterProfiles.rFactor2, executableURL: nil, in: prefix), nil, "other games are unaffected")
        },
    ]),

    TestSuite("Telemetry.PluginRegistry", [

        test("registers the four built-ins and resolves every source without a nil hole") { t in
            let registry = TelemetryPluginRegistry()
            t.equal(registry.allPlugins().count, 4)
            for source in TelemetrySourceType.allCases {
                t.equal(registry.plugin(for: source).sourceType, source)
            }
            t.equal(registry.plugin(for: .f1).defaultUDPPort, 20777)
            t.equal(registry.plugin(for: .beamng).defaultUDPPort, 4444)
            // Assetto Corsa is shared memory, not a datagram socket.
            t.expect(registry.plugin(for: .ac).defaultUDPPort == nil)
            t.equal(registry.plugin(for: .none).supportsTelemetryHaptics, false)
            t.expect(registry.plugin(withID: "f1-udp") != nil)
            t.expect(registry.plugin(withID: "nope") == nil)
        },

        test("a custom plugin can be registered and replaces the built-in for its source") { t in
            struct StubPlugin: TelemetryParserPlugin {
                let id = "f1-udp"   // same id as the built-in -> replacement, not duplicate
                let displayName = "Stub"
                let sourceType: TelemetrySourceType = .f1
                let supportsTelemetryHaptics = true
                let defaultUDPPort: UInt16? = 29999
                func ingest(payload: UnsafeRawBufferPointer, into state: TelemetryState, nowNs: UInt64) throws -> Bool {
                    false
                }
            }
            let registry = TelemetryPluginRegistry()
            registry.register(StubPlugin())
            t.equal(registry.allPlugins().count, 4, "re-registering an id must not duplicate it")
            t.equal(registry.plugin(for: .f1).defaultUDPPort, 29999)
        },

        test("routes an F1 datagram to the F1 parser and updates the shared state") { t in
            let registry = TelemetryPluginRegistry()
            let state = TelemetryState()
            let nowNs: UInt64 = 5_000_000_000
            var consumed = 0
            for packet in TelemetrySimulator.makeDemoPackets(
                timeSeconds: 3.0, sessionUID: 0xABCD, frameIdentifier: 7
            ) {
                let bytes = TelemetrySimulator.encodeDatagram(packet)
                let plugin = bytes.withUnsafeBytes {
                    registry.ingest(payload: $0, preferredSource: .f1, into: state, nowNs: nowNs)
                }
                if plugin != nil { consumed += 1 }
            }
            t.expect(consumed > 0, "no F1 packet was consumed")
            let snap = state.snapshot()
            t.expect(snap.isFresh(nowNs: nowNs + 10_000_000))
            t.equal(snap.header?.sessionUID, 0xABCD)
        },

        test("a BeamNG datagram is never consumed by the F1 parser, and vice versa") { t in
            // This is the whole reason routing is pinned to the active game instead of
            // probing every plugin: a foreign (or truncated) datagram decoded by the wrong
            // parser yields plausible-looking garbage steering force rather than an error.
            let registry = TelemetryPluginRegistry()
            let state = TelemetryState()

            // encodeMotion writes the BNG1 magic itself.
            var motion = BeamNGMotionPacket()
            motion.velocity = SIMD3<Float>(0, 42, 0)
            let beamBytes = BeamNGTelemetryParser.encodeMotion(motion)
            let asF1 = beamBytes.withUnsafeBytes {
                registry.ingest(payload: $0, preferredSource: .f1, into: state, nowNs: 1_000)
            }
            t.expect(asF1 == nil, "the F1 parser must reject a BeamNG packet")
            t.equal(state.snapshot().packetCount, 0, "a rejected packet must not mutate state")

            let asBeam = beamBytes.withUnsafeBytes {
                registry.ingest(payload: $0, preferredSource: .beamng, into: state, nowNs: 1_000)
            }
            t.expect(asBeam != nil, "the BeamNG parser must accept its own packet")

            // And the converse direction.
            let f1Bytes = TelemetrySimulator.encodeDatagram(
                TelemetrySimulator.makeDemoPackets(timeSeconds: 1, sessionUID: 1, frameIdentifier: 1)[0])
            let f1AsBeam = f1Bytes.withUnsafeBytes {
                registry.ingest(payload: $0, preferredSource: .beamng, into: TelemetryState(), nowNs: 1)
            }
            t.expect(f1AsBeam == nil, "the BeamNG parser must reject an F1 packet")
        },

        test("the DirectInput-only source consumes nothing and routing it is a no-op") { t in
            // rFactor 2 / AMS2 / DiRT Rally 2.0 get native FFB through the proxy; there is no
            // telemetry to decode, and asking the registry to route must not fall through to
            // some other sim's parser.
            let registry = TelemetryPluginRegistry()
            let state = TelemetryState()
            let bytes = TelemetrySimulator.encodeDatagram(
                TelemetrySimulator.makeDemoPackets(timeSeconds: 1, sessionUID: 1, frameIdentifier: 1)[0])
            let plugin = bytes.withUnsafeBytes {
                registry.ingest(payload: $0, preferredSource: .none, into: state, nowNs: 1)
            }
            t.expect(plugin == nil)
            t.equal(state.snapshot().packetCount, 0)
        },

        test("the Assetto Corsa plugin decodes a physics page and rejects a short one") { t in
            let registry = TelemetryPluginRegistry()
            let state = TelemetryState()
            var physics = ACPhysicsPage()
            physics.speedKmh = 182
            physics.gas = 0.75
            physics.steerAngle = -0.4
            let page = AssettoCorsaTelemetryParser.encodePhysics(physics)

            let plugin = page.withUnsafeBytes {
                registry.ingest(payload: $0, preferredSource: .ac, into: state, nowNs: 2_000)
            }
            t.expect(plugin != nil, "a valid acpmf_physics page must be consumed")
            t.expect(state.snapshot().carTelemetry.speedKph > 150)

            // A truncated page must be declined, not partially decoded.
            let short = Array(page.prefix(32))
            let rejected = short.withUnsafeBytes {
                registry.ingest(payload: $0, preferredSource: .ac, into: TelemetryState(), nowNs: 1)
            }
            t.expect(rejected == nil)
        },
    ]),

    TestSuite("Coach.LapComparison", [

        test("samples a live snapshot using F1Wheel order, not positional indices") { t in
            // MotionEx wheel order is [RL, RR, FL, FR]. Reading it positionally attributes
            // rear wheelspin to the front axle and coaches the wrong corner entirely.
            var motionEx = F1MotionEx()
            motionEx.wheelSlipRatio = SIMD4<Float>(repeating: 0)
            motionEx.wheelSlipRatio[F1Wheel.rearLeft] = 0.30
            motionEx.wheelSlipRatio[F1Wheel.rearRight] = 0.20
            motionEx.wheelSlipAngle = SIMD4<Float>(repeating: 0)
            motionEx.wheelSlipAngle[F1Wheel.frontLeft] = 0.10
            motionEx.wheelSlipAngle[F1Wheel.frontRight] = 0.06

            var carTelemetry = F1CarTelemetry()
            carTelemetry.speedKph = 210
            carTelemetry.throttle = 0.9
            carTelemetry.brake = 0.1
            carTelemetry.steer = -0.25
            carTelemetry.gear = 6

            var motion = F1CarMotion()
            motion.gForceLateral = 2.4
            motion.gForceLongitudinal = -0.8

            var snap = TelemetrySnapshot()
            snap.motionEx = motionEx
            snap.carTelemetry = carTelemetry
            snap.motion = motion

            let sample = CoachTelemetrySample(snapshot: snap, lapDistanceMeters: 1234, elapsedSeconds: 42)
            t.near(Double(sample.rearSlipRatio), 0.25, tolerance: 1e-5, "mean of RL/RR slip ratio")
            t.near(Double(sample.frontSlipAngle), 0.08, tolerance: 1e-5, "mean of FL/FR slip angle")
            t.equal(sample.speedKph, 210)
            t.equal(sample.gear, 6)
            t.near(Double(sample.lateralG), 2.4, tolerance: 1e-5)
            t.near(Double(sample.longitudinalG), -0.8, tolerance: 1e-5)
        },

        test("comparing a lap against itself reports no time loss and optimal scores") { t in
            let lap = makeSyntheticLap(gameId: "f1-25", lapNumber: 1, brakePointMeters: 400,
                                       throttlePickupMeters: 520, lapTimeSeconds: 92.5)
            let report = DrivingCoachSession.compare(currentLap: lap, personalBestLap: lap)
            t.near(report.lapDeltaSeconds, 0, tolerance: 1e-6)
            t.expect(!report.corners.isEmpty, "no corner zones were detected in the synthetic lap")
            for corner in report.corners {
                t.near(Double(corner.brakingPointDeltaMeters), 0, tolerance: 0.5)
                t.near(Double(corner.throttlePickupDeltaMeters), 0, tolerance: 0.5)
                t.near(corner.cornerTimeDeltaSeconds, 0, tolerance: 1e-6)
            }
        },

        test("braking 20 m early and picking up throttle late produce actionable insights") { t in
            let pb = makeSyntheticLap(gameId: "f1-25", lapNumber: 4, brakePointMeters: 400,
                                      throttlePickupMeters: 520, lapTimeSeconds: 90.0)
            let slow = makeSyntheticLap(gameId: "f1-25", lapNumber: 5, brakePointMeters: 380,
                                        throttlePickupMeters: 560, lapTimeSeconds: 91.4)

            let report = DrivingCoachSession.compare(currentLap: slow, personalBestLap: pb)
            t.near(report.lapDeltaSeconds, 1.4, tolerance: 1e-6)
            let corner = try t.unwrap(report.corners.first)
            t.expect(corner.brakingPointDeltaMeters < -10,
                     "expected an early brake point, got \(corner.brakingPointDeltaMeters) m")
            t.expect(corner.throttlePickupDeltaMeters > 10,
                     "expected a late throttle pickup, got \(corner.throttlePickupDeltaMeters) m")

            let briefing = RuleBasedCoachAdvisor().generateBriefing(from: report)
            t.expect(!briefing.insights.isEmpty, "the advisor produced no insights")
            t.expect(briefing.insights.contains { $0.category == .brakingPoint },
                     "no braking-point insight was raised")
            t.expect(briefing.insights.contains { $0.category == .throttleExit },
                     "no throttle-exit insight was raised")
            for insight in briefing.insights {
                t.expect(!insight.recommendation.isEmpty, "insight '\(insight.id)' has no recommendation")
            }
            t.expect(!briefing.engineerNarrative.isEmpty)
        },

        test("a faster lap becomes the personal best, and a slower one does not") { t in
            let session = DrivingCoachSession()
            let first = makeSyntheticLap(gameId: "ac", lapNumber: 1, brakePointMeters: 400,
                                         throttlePickupMeters: 520, lapTimeSeconds: 100)
            _ = session.submitCompletedLap(first)
            t.equal(session.personalBestLap(for: "ac")?.lapTimeSeconds, 100)

            let faster = makeSyntheticLap(gameId: "ac", lapNumber: 2, brakePointMeters: 410,
                                          throttlePickupMeters: 515, lapTimeSeconds: 97)
            _ = session.submitCompletedLap(faster)
            t.equal(session.personalBestLap(for: "ac")?.lapTimeSeconds, 97)
            t.equal(session.lastCompletedLap(for: "ac")?.lapNumber, 2)

            let slower = makeSyntheticLap(gameId: "ac", lapNumber: 3, brakePointMeters: 390,
                                          throttlePickupMeters: 540, lapTimeSeconds: 99)
            let (report, _) = session.submitCompletedLap(slower)
            t.equal(session.personalBestLap(for: "ac")?.lapTimeSeconds, 97,
                    "a slower lap must not overwrite the personal best")
            t.equal(session.lastCompletedLap(for: "ac")?.lapNumber, 3)
            t.near(report.lapDeltaSeconds, 2.0, tolerance: 1e-6)

            // Per-game isolation: a different title has its own PB.
            t.expect(session.personalBestLap(for: "f1-25") == nil)
        },

        test("the LLM advisor falls back to rule-based output when the handler declines") { t in
            // The LLM layer is optional by design; a nil or empty completion must leave the
            // deterministic coaching intact rather than yielding an empty briefing.
            let pb = makeSyntheticLap(gameId: "f1-25", lapNumber: 1, brakePointMeters: 400,
                                      throttlePickupMeters: 520, lapTimeSeconds: 90)
            let cur = makeSyntheticLap(gameId: "f1-25", lapNumber: 2, brakePointMeters: 375,
                                       throttlePickupMeters: 555, lapTimeSeconds: 91)
            let report = DrivingCoachSession.compare(currentLap: cur, personalBestLap: pb)
            let ruleBased = RuleBasedCoachAdvisor().generateBriefing(from: report)

            let declining = PluggableLLMCoachAdvisor { _, _ in nil }
            t.equal(declining.generateBriefing(from: report).insights.count, ruleBased.insights.count)

            let blank = PluggableLLMCoachAdvisor { _, _ in "   " }
            t.equal(blank.generateBriefing(from: report).engineerNarrative, ruleBased.engineerNarrative)

            // The completion handler is @Sendable, so observations go through a lock rather
            // than a captured var.
            let seen = Locked<(system: String, user: String)>(("", ""))
            let answering = PluggableLLMCoachAdvisor { system, user in
                seen.set((system, user))
                return "Brake 25 m later into Turn 1."
            }
            let briefing = answering.generateBriefing(from: report)
            t.equal(briefing.engineerNarrative, "Brake 25 m later into Turn 1.")
            t.expect(seen.value.system.contains("Braking"),
                     "the system prompt must scope the three focus areas")
            t.expect(seen.value.user.contains("Turn 1"),
                     "the prompt must carry per-corner telemetry")
            t.expect(!briefing.insights.isEmpty, "rule-based insights must survive an LLM narrative")
        },
    ]),
]

/// Builds a lap trace with one braking zone and one corner: a straight, a braking phase to a
/// slow apex, then throttle pickup on exit. `brakePointMeters` and `throttlePickupMeters`
/// move those events so two laps can be compared against each other.
private func makeSyntheticLap(
    gameId: String,
    lapNumber: Int,
    brakePointMeters: Float,
    throttlePickupMeters: Float,
    lapTimeSeconds: Double
) -> RecordedLap {
    let trackLength: Float = 1000
    let step: Float = 5
    var samples: [CoachTelemetrySample] = []
    var distance: Float = 0
    while distance < trackLength {
        let braking = distance >= brakePointMeters && distance < 500
        let cornering = distance >= 500 && distance < throttlePickupMeters
        let onPower = distance >= throttlePickupMeters

        let speed: Float
        if braking {
            speed = max(90, 300 - (distance - brakePointMeters) * 2.0)
        } else if cornering {
            speed = 90
        } else if onPower {
            speed = min(300, 90 + (distance - throttlePickupMeters) * 1.2)
        } else {
            speed = 300
        }

        samples.append(CoachTelemetrySample(
            lapDistanceMeters: distance,
            // Elapsed time is scaled so the trace's total matches lapTimeSeconds.
            elapsedSeconds: Float(lapTimeSeconds) * (distance / trackLength),
            speedKph: speed,
            throttle: (braking || cornering) ? 0 : 1,
            brake: braking ? 0.9 : 0,
            steer: cornering ? -0.6 : 0,
            gear: braking ? 3 : 6,
            rearSlipRatio: onPower && distance < throttlePickupMeters + 40 ? 0.12 : 0,
            frontSlipAngle: cornering ? 0.08 : 0,
            lateralG: cornering ? 2.2 : 0,
            longitudinalG: braking ? -3.0 : 0.5
        ))
        distance += step
    }
    return RecordedLap(
        lapNumber: lapNumber,
        gameId: gameId,
        lapTimeSeconds: lapTimeSeconds,
        trackLengthMeters: trackLength,
        samples: samples
    )
}
