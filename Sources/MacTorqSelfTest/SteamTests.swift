import Foundation
import MacTorqCore

// Tests for the standalone Steam layer: KeyValues parsing, SteamCMD output parsing (login
// prompts, licences, app info, download progress), the merged library, and install
// bookkeeping. All fixtures are synthetic transcripts in SteamCMD's format; nothing here
// starts SteamCMD, touches the network, or needs a Steam account.

private func makeTempDir(_ label: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("MacTorqSteamTests-\(label)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// `app_info_print` output for one app, including the status lines SteamCMD interleaves.
private let appInfoTranscript = #"""
app_info_print 1234560
AppID : 1234560, change number : 27654321/0, last change : Mon Oct 27 10:00:00 2026
"1234560"
{
	"common"
	{
		"name"		"Skyline \"Racer\" Deluxe"
		"type"		"Game"
		"oslist"		"windows,macos"
	}
	"config"
	{
		"installdir"		"Skyline Racer"
		"launch"
		{
			"0"
			{
				"executable"		"Tools\SkylineEditor.exe"
				"type"		"editor"
			}
			"1"
			{
				"executable"		"bin\win32\Skyline.exe"
				"type"		"default"
				"config"
				{
					"oslist"		"windows"
					"osarch"		"32"
				}
			}
			"2"
			{
				"executable"		"bin\win64\Skyline.exe"
				"arguments"		"-dx12"
				"type"		"default"
				"config"
				{
					"oslist"		"windows"
					"osarch"		"64"
				}
			}
			"3"
			{
				"executable"		"Skyline.app"
				"config"
				{
					"oslist"		"macos"
				}
			}
			"4"
			{
				"executable"		"bin\win64\Skyline_beta.exe"
				"config"
				{
					"oslist"		"windows"
					"betakey"		"public_test"
				}
			}
		}
	}
	"depots"
	{
		"1234561"
		{
			"config"
			{
				"oslist"		"windows"
			}
			"maxsize"		"40000000000"
		}
		"1234562"
		{
			"config"
			{
				"oslist"		"macos"
			}
			"maxsize"		"39000000000"
		}
		"1234563"
		{
			"maxsize"		"5000000000"
			"dlcappid"		"1234570"
		}
		"1234564"
		{
			"maxsize"		"2000000000"
		}
		"branches"
		{
			"public"
			{
				"buildid"		"123"
			}
		}
	}
}
Steam>
"""#

private let licencesTranscript = """
licenses_print
License packageID 0:
 - State   : Active( flags 0 ) - Purchased : Thu Jan  1 00:00:00 2015 in "US", Complimentary
 - Apps    : 7, (1 in total)
 - Depots  : 228980, (1 in total)
License packageID 54029:
 - State   : Active( flags 0 ) - Purchased : Fri Mar 13 10:11:12 2020 in "GB", Steam Store
 - Apps    : 244210, 244211, (2 in total)
 - Depots  : 244211, (1 in total)
License packageID 99999:
 - State   : Expired( flags 4 ) - Purchased : Sat Jun  1 00:00:00 2019 in "GB", Free Weekend
 - Apps    : 805550, (1 in total)
 - Depots  : 805551, (1 in total)
License packageID 777:
 - State   : Active( flags 0 ) - Purchased : Sun Jul  4 00:00:00 2021 in "GB", Steam Store
 - Apps    : 3059520, (1 in total)
 - Depots  : 3059521, (1 in total)
Steam>
"""

/// A stand-in `steamcmd.sh` speaking SteamCMD's console protocol: the first `login` asks for
/// a password and a two-factor code (accepting only ABCDE), later logins reuse a saved token,
/// and `app_update` prints progress and success. It echoes the password back, so the test can
/// prove it is masked.
private let fakeSteamCMD = #"""
#!/bin/bash
cd "$(dirname "$0")"
printf "Steam Console Client (c) Valve Corporation\nSteam>"
while IFS= read -r line; do
  case "$line" in
    login*)
      echo "Logging in user 'racer' [U:1:12345] to Steam Public..."
      if [ -f token ]; then echo "Waiting for user info...OK"; printf "Steam>"; continue; fi
      printf "password: "; read -r pw; echo "debug: got $pw"
      printf "Two-factor code:"; read -r code
      if [ "$code" = "ABCDE" ]; then touch token; echo "Waiting for user info...OK"
      else echo "Logging in user 'racer' to Steam Public...FAILED (Two-factor code mismatch)"; fi
      printf "Steam>" ;;
    app_update*)
      echo " Update state (0x61) downloading, progress: 50.00 (5 / 10)"
      echo " Update state (0x61) downloading, progress: 100.00 (10 / 10)"
      echo "Success! App '570' fully installed."
      printf "Steam>" ;;
    quit) exit 0 ;;
    *) printf "Steam>" ;;
  esac
done
"""#

private func makeFakeSteamCMD() throws -> SteamCMD {
    let root = try makeTempDir("steamcmd")
    let script = root.appendingPathComponent("steamcmd.sh")
    try fakeSteamCMD.write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    return SteamCMD(rootDirectory: root)
}

/// Runs a sign-in to completion, answering Steam Guard with `code`.
private func signIn(_ steamCMD: SteamCMD, password: String, code: String) -> [SteamSignIn.Event] {
    let events = Locked<[SteamSignIn.Event]>([])
    let done = DispatchSemaphore(value: 0)
    let session = Locked<SteamSignIn?>(nil)
    let signIn = SteamSignIn(steamCMD: steamCMD, username: "racer", password: password) { event in
        events.withLock { $0.append(event) }
        switch event {
        case .needsGuardCode: session.value?.submitCode(code)
        case .succeeded, .failed: done.signal()
        default: break
        }
    }
    session.set(signIn)
    signIn.start()
    _ = done.wait(timeout: .now() + 20)
    return events.value
}

let steamSuites: [TestSuite] = [
    TestSuite("Steam.SteamCMDSession", [
        test("signs in through password and Steam Guard, masking the password") { t in
            let steamCMD = try makeFakeSteamCMD()
            let previousLevel = Log.shared.minimumLevel
            Log.shared.minimumLevel = .debug
            defer { Log.shared.minimumLevel = previousLevel }

            let events = signIn(steamCMD, password: "hunter2-secret", code: "abcde")
            t.expect(events.contains(.needsGuardCode(.mobileAuthenticator)))
            guard case .succeeded(let account)? = events.last else {
                t.fail("sign-in did not succeed: \(events)")
                return
            }
            t.equal(account.steamID64, "76561197960278073")
            t.equal(steamCMD.savedAccount, account, "account is remembered")
            let logged = Log.shared.snapshot().map(\.message).joined(separator: "\n")
            t.expect(logged.contains("debug: got"), "SteamCMD output reached the log")
            t.expect(!logged.contains("hunter2-secret"), "password leaked into the log")
        },
        test("a rejected Steam Guard code fails with a plain explanation") { t in
            let events = signIn(try makeFakeSteamCMD(), password: "pw", code: "WRONG")
            guard case .failed(let message)? = events.last else {
                t.fail("expected failure, got \(events)")
                return
            }
            t.expect(message.contains("Steam Guard"), message)
        },
        test("installs with the saved token and reports progress") { t in
            let steamCMD = try makeFakeSteamCMD()
            _ = signIn(steamCMD, password: "pw", code: "ABCDE")
            let account = try t.unwrap(steamCMD.savedAccount)
            let progress = Locked<[Double]>([])
            try steamCMD.installApp(
                appID: 570, into: steamCMD.rootDirectory.appendingPathComponent("game dir"), account: account,
                cancellation: SteamCMDCancellation(),
                progress: { update in progress.withLock { $0.append(update.fraction) } })
            t.equal(progress.value, [0.5, 1.0])
        },
    ]),
    TestSuite("Steam.KeyValues", [
        test("parses nested objects, escapes, comments and conditionals") { t in
            let kv = try KeyValues.parse("""
                // leading comment
                "Root"
                {
                    "Name"   "A \\"quoted\\" name"
                    "Path"   "C:\\\\Games\\\\x"
                    "Raw"    "bin\\tools\\game.exe"
                    "Flag"   "1" [$WIN32]
                    "Child"
                    {
                        "inner"  "value"
                    }
                    unquoted  token
                }
                """)
            t.equal(kv[path: "root", "name"]?.string, "A \"quoted\" name")
            t.equal(kv[path: "Root", "path"]?.string, "C:\\Games\\x")
            t.equal(kv[path: "Root", "raw"]?.string, "bin\\tools\\game.exe", "single backslashes stay literal")
            t.equal(kv[path: "Root", "Flag"]?.int, 1)
            t.equal(kv[path: "ROOT", "CHILD", "Inner"]?.string, "value", "keys are case-insensitive")
            t.equal(kv[path: "Root", "unquoted"]?.string, "token")
        },
        test("preserves child order") { t in
            let kv = try KeyValues.parse(#""l" { "2" "b" "0" "a" "1" "c" }"#)
            t.equal(kv["l"]?.children.map(\.key) ?? [], ["2", "0", "1"])
        },
        test("rejects truncated input") { t in
            t.throwsError({ _ = try KeyValues.parse(#""a" { "b" "c""#) })
            t.throwsError({ _ = try KeyValues.parse(#""a" "unterminated"#) })
        },
    ]),

    TestSuite("Steam.SteamCMDOutput", [
        test("sanitize strips ANSI colour and carriage returns") { t in
            t.equal(SteamCMDOutput.sanitize("\u{1B}[0mSteam>\u{1B}[1;32m ok\r\n"), "Steam> ok\n")
            t.expect(SteamCMDOutput.endsAtPrompt("loading...\n\u{1B}[1mSteam>\u{1B}[0m "))
            t.expect(!SteamCMDOutput.endsAtPrompt("Steam> app_update 570\nUpdate state (0x61)"))
        },
        test("detects each login prompt and result") { t in
            t.equal(SteamCMDOutput.loginSignal(in: "Logging in user 'racer' to Steam Public...\npassword: "), .needsPassword)
            t.equal(SteamCMDOutput.loginSignal(in: """
                This computer has not been authenticated for your account using Steam Guard.
                Please check your email for the message from Steam, and enter the Steam Guard
                 code from that message.
                Steam Guard code:
                """), .needsGuardCode(.email))
            t.equal(SteamCMDOutput.loginSignal(in: "password: \nTwo-factor code:"), .needsGuardCode(.mobileAuthenticator))
            t.equal(SteamCMDOutput.loginSignal(in: "Please confirm the login in the Steam Mobile app on your phone."),
                    .awaitingMobileConfirmation)
            t.equal(SteamCMDOutput.loginSignal(in: """
                Logging in user 'racer' [U:1:12345] to Steam Public...OK
                Waiting for client config...OK
                Waiting for user info...OK
                """), .succeeded)
            t.equal(SteamCMDOutput.loginSignal(in: "Logging in user 'racer' to Steam Public...FAILED (Invalid Password)"),
                    .failed("Invalid Password"))
            t.equal(SteamCMDOutput.loginSignal(in: "Loading Steam API...OK"), nil)
        },
        test("the newest signal wins over an earlier prompt") { t in
            let transcript = "password: \nTwo-factor code:\nWaiting for user info...OK"
            t.equal(SteamCMDOutput.loginSignal(in: transcript), .succeeded)
        },
        test("derives the 64-bit SteamID from the account ID") { t in
            t.equal(SteamCMDOutput.steamID64(in: "Logging in user 'racer' [U:1:12345] to Steam Public..."),
                    "76561197960278073")
            t.equal(SteamCMDOutput.steamID64(in: "no id here"), nil)
        },
        test("explains common login failures in plain English") { t in
            t.expect(SteamCMDOutput.explainLoginFailure("Invalid Password").contains("username or password"))
            t.expect(SteamCMDOutput.explainLoginFailure("Rate Limit Exceeded").contains("rate-limiting"))
            t.expect(SteamCMDOutput.explainLoginFailure("Two-factor code mismatch").contains("Steam Guard"))
        },
        test("collects app IDs from active licences only") { t in
            let ids = SteamCMDOutput.licensedAppIDs(in: licencesTranscript)
            t.equal(ids, [7, 244210, 244211, 3059520], "expired free-weekend licence is skipped")
        },
        test("parses download progress lines") { t in
            let p = try t.unwrap(SteamCMDOutput.installProgress(
                in: " Update state (0x61) downloading, progress: 45.12 (1234567 / 2736000)\r"))
            t.equal(p.stateCode, 0x61)
            t.equal(p.phase, "downloading")
            t.near(p.fraction, 0.4512)
            t.equal(p.bytesDone, 1_234_567)
            t.equal(p.bytesTotal, 2_736_000)
            let verifying = try t.unwrap(SteamCMDOutput.installProgress(
                in: "Update state (0x5) verifying install, progress: 100.00 (10 / 10)"))
            t.equal(verifying.phase, "verifying install")
            t.equal(SteamCMDOutput.installProgress(in: "Success! App '570' fully installed."), nil)
        },
        test("reads install results and explains failures") { t in
            t.equal(SteamCMDOutput.installResult(in: "...\nSuccess! App '570' fully installed.\nSteam>", appID: 570), .succeeded)
            t.equal(SteamCMDOutput.installResult(in: "ERROR! Failed to install app '570' (No subscription)", appID: 570),
                    .failed("This Steam account does not own the game."))
            if case .failed(let reason) = SteamCMDOutput.installResult(
                in: "Error! App '570' state is 0x202 after update job.", appID: 570) {
                t.expect(reason.contains("disk space"))
            } else {
                t.fail("0x202 should be a failure")
            }
            t.equal(SteamCMDOutput.installResult(in: "Update state (0x61) downloading", appID: 570), nil)
        },
    ]),

    TestSuite("Steam.AppInfo", [
        test("extracts app info blocks from a SteamCMD transcript") { t in
            let blocks = SteamCMDOutput.appInfoBlocks(in: appInfoTranscript)
            t.equal(Array(blocks.keys), [1234560])
            let info = try t.unwrap(SteamCMDOutput.appInfos(in: appInfoTranscript).first)
            t.equal(info.name, "Skyline \"Racer\" Deluxe")
            t.equal(info.type, "game")
            t.expect(info.isGame && info.hasWindowsBuild)
            t.equal(info.installDir, "Skyline Racer")
            t.equal(info.launchOptions.count, 5)
            t.equal(info.launchOptions[2].executable, "bin/win64/Skyline.exe", "backslashes become slashes")
        },
        test("prefers the 64-bit default Windows option on the default branch") { t in
            let info = try t.unwrap(SteamCMDOutput.appInfos(in: appInfoTranscript).first)
            let option = try t.unwrap(info.preferredLaunchOption)
            t.equal(option.executable, "bin/win64/Skyline.exe")
            t.equal(option.arguments, "-dx12")
        },
        test("falls back to an editor-only option rather than nothing") { t in
            let info = SteamAppInfo(appID: 1, name: "Tool", launchOptions: [
                SteamLaunchOption(executable: "Editor.exe", type: "editor"),
            ])
            t.equal(info.preferredLaunchOption?.executable, "Editor.exe")
        },
        test("approximates size from base-game Windows depots") { t in
            let info = try t.unwrap(SteamCMDOutput.appInfos(in: appInfoTranscript).first)
            t.equal(info.approximateSizeBytes, 42_000_000_000, "Windows + platform-neutral depots; no macOS, no DLC")
        },
        test("non-games and Mac-only titles are filtered") { t in
            t.expect(!SteamAppInfo(appID: 2, name: "Soundtrack", type: "music").isGame)
            t.expect(!SteamAppInfo(appID: 3, name: "Mac Only", osList: ["macos"]).hasWindowsBuild)
            t.expect(SteamAppInfo(appID: 4, name: "Old Game", osList: []).hasWindowsBuild, "empty oslist means Windows")
        },
        test("header art URLs point at Steam's public CDN") { t in
            let urls = SteamAppInfo.headerImageURLs(appID: 570)
            t.equal(urls.count, 2)
            t.expect(urls.allSatisfy { $0.absoluteString.contains("/570/header.jpg") })
            t.equal(SteamAppInfo.headerImageURLs(appID: 0), [])
        },
    ]),

    TestSuite("Steam.Library", [
        test("scans app manifests, including partial installs") { t in
            let steamApps = try makeTempDir("manifests")
            try RuntimeManager.minimalManifest(appID: 570, name: "Dota 2", installDir: "dota 2 beta")
                .write(to: steamApps.appendingPathComponent("appmanifest_570.acf"), atomically: true, encoding: .utf8)
            let partial = RuntimeManager.settingManifestValue(
                RuntimeManager.minimalManifest(appID: 620, name: "Portal 2", installDir: "Portal 2"),
                key: "StateFlags", value: "1026")
            try partial.write(to: steamApps.appendingPathComponent("appmanifest_620.acf"), atomically: true, encoding: .utf8)
            try "junk".write(to: steamApps.appendingPathComponent("appmanifest_1.acf"), atomically: true, encoding: .utf8)

            let apps = InstalledSteamApp.scan(steamAppsURL: steamApps).sorted { $0.appID < $1.appID }
            t.equal(apps.map(\.appID), [570, 620])
            t.expect(apps[0].isFullyInstalled)
            t.expect(!apps[1].isFullyInstalled)
            t.equal(apps[0].installDirectoryURL.lastPathComponent, "dota 2 beta")
        },
        test("manifest values are replaced in place or inserted") { t in
            let base = RuntimeManager.minimalManifest(appID: 9, name: "Nine", installDir: "old")
            let replaced = RuntimeManager.settingManifestValue(base, key: "installdir", value: "new")
            t.expect(replaced.contains("\"installdir\"\t\t\"new\""))
            t.expect(!replaced.contains("\"old\""))
            let inserted = RuntimeManager.settingManifestValue("\"AppState\"\n{\n}\n", key: "StateFlags", value: "4")
            let kv = try KeyValues.parse(inserted)
            t.equal(kv[path: "AppState", "StateFlags"]?.int, 4)
        },
        test("folder names are filesystem-safe") { t in
            t.equal(RuntimeManager.folderName(for: "Half-Life: Alyx™", appID: 546560), "Half-Life Alyx")
            t.equal(RuntimeManager.folderName(for: "™", appID: 5), "app_5")
        },
        test("merges owned, installed and racing games into one library") { t in
            let owned = [
                SteamAppInfo(appID: 570, name: "Dota 2"),
                SteamAppInfo(appID: 3059520, name: "F1® 25"),
            ]
            let installed = [
                InstalledSteamApp(appID: 570, name: "Dota 2", installDirectoryURL: URL(fileURLWithPath: "/x/dota"),
                                  isFullyInstalled: true, sizeOnDisk: 40),
                InstalledSteamApp(appID: 220, name: "Half-Life 2", installDirectoryURL: URL(fileURLWithPath: "/x/hl2"),
                                  isFullyInstalled: true),
            ]
            let f1 = GameProfile(id: "f1-25", name: "F1 25", steamAppId: 3059520, executableName: "F1_25.exe")
            let ac = GameProfile(id: "assetto-corsa", name: "Assetto Corsa", steamAppId: 244210, executableName: "acs.exe")
            let custom = GameProfile(id: "custom-sim", name: "Custom Sim", steamAppId: 0, executableName: "sim.exe")
            let racing = [
                DiscoveredGame(profile: f1, status: .notInstalled),
                DiscoveredGame(profile: ac, status: .notInstalled),
                DiscoveredGame(profile: custom, status: .ready, executableURL: URL(fileURLWithPath: "/c/sim.exe")),
            ]
            let library = LibraryEntry.build(owned: owned, installed: installed, racing: racing)
            let byName = Dictionary(uniqueKeysWithValues: library.map { ($0.name, $0) })

            t.equal(library.count, 5)
            t.equal(byName["Dota 2"]?.id, "steam-570")
            t.expect(byName["Dota 2"]?.isInstalled == true)
            t.equal(byName["Dota 2"]?.sizeBytes, 40, "size on disk wins once installed")
            t.expect(byName["Half-Life 2"]?.isOwned == false, "installed but not in the owned list")
            t.equal(byName["F1® 25"]?.id, "f1-25", "a racing profile takes over the Steam entry's id")
            t.expect(byName["F1® 25"]?.isRacing == true && byName["F1® 25"]?.isOwned == true)
            t.expect(byName["Assetto Corsa"]?.isOwned == false, "racing profile not on the account")
            t.equal(byName["Custom Sim"]?.source, .custom)
            t.expect(byName["Custom Sim"]?.isInstalled == true)
        },
        test("Steam's redistributables are not listed as games") { t in
            let redist = InstalledSteamApp(appID: 228980, name: "Steamworks Common Redistributables",
                                           installDirectoryURL: URL(fileURLWithPath: "/x/redist"), isFullyInstalled: true)
            t.equal(LibraryEntry.build(owned: nil, installed: [redist], racing: []).count, 0)
            let ownedRedist = SteamAppInfo(appID: 228980, name: "Steamworks Common Redistributables")
            t.equal(LibraryEntry.build(owned: [ownedRedist], installed: [redist], racing: []).count, 0)
        },
        test("signed out, racing titles are not claimed as owned") { t in
            let ac = GameProfile(id: "assetto-corsa", name: "Assetto Corsa", steamAppId: 244210, executableName: "acs.exe")
            let library = LibraryEntry.build(owned: nil, installed: [], racing: [DiscoveredGame(profile: ac, status: .notInstalled)])
            t.equal(library.count, 1)
            t.expect(library[0].isOwned == false)
        },
        test("library cache round-trips and is scoped to the account") { t in
            let dir = try makeTempDir("cache")
            let cache = SteamLibraryCache(fileURL: dir.appendingPathComponent("owned.json"))
            let games = [SteamAppInfo(appID: 570, name: "Dota 2", installDir: "dota 2 beta",
                                      launchOptions: [SteamLaunchOption(executable: "game/bin/win64/dota2.exe")])]
            cache.save(games, account: "Racer")
            t.equal(cache.load(account: "racer")?.games, games, "account match ignores case")
            t.equal(cache.load(account: "someone-else")?.games, nil)
            t.equal(cache.info(appID: 570)?.installDir, "dota 2 beta")
            cache.clear()
            t.equal(cache.load(account: "Racer")?.games, nil)
        },
        test("guesses the game executable, skipping installers and helpers") { t in
            let dir = try makeTempDir("exe")
            let fm = FileManager.default
            try fm.createDirectory(at: dir.appendingPathComponent("bin"), withIntermediateDirectories: true)
            try Data(count: 5_000).write(to: dir.appendingPathComponent("Game.exe"))
            try Data(count: 90_000).write(to: dir.appendingPathComponent("unins000.exe"))
            try Data(count: 80_000).write(to: dir.appendingPathComponent("UnityCrashHandler64.exe"))
            try Data(count: 1_000).write(to: dir.appendingPathComponent("bin/tool.exe"))
            t.equal(RuntimeManager.guessExecutable(in: dir)?.lastPathComponent, "Game.exe")
        },
    ]),

    TestSuite("Steam.LaunchScripts", [
        test("Steam launches keep the client hidden") { t in
            let script = SikarugirRuntime.steamLaunchScript(appID: 570)
            t.expect(script.contains("-silent"))
            t.expect(script.contains("-nofriendsui"))
            t.expect(script.contains("-applaunch 570"))
            t.expect(script.contains("\r\n"), "cmd.exe expects CRLF")
        },
        test("direct launches start from the working directory") { t in
            let script = SikarugirRuntime.directLaunchScript(
                executableWindowsPath: "C:\\Games\\Skyline\\bin\\Skyline.exe",
                workingDirectoryWindowsPath: "C:\\Games\\Skyline",
                arguments: "-dx12")
            t.expect(script.contains("cd /d \"C:\\Games\\Skyline\""))
            t.expect(script.contains("start \"\" \"C:\\Games\\Skyline\\bin\\Skyline.exe\" -dx12"))
        },
        test("Windows paths are derived from drive_c") { t in
            let root = try makeTempDir("prefix")
            let driveC = root.appendingPathComponent("drive_c", isDirectory: true)
            try FileManager.default.createDirectory(at: driveC, withIntermediateDirectories: true)
            let prefix = RuntimePrefix(name: "P", runtimeID: "sikarugir", bundleURL: root, prefixURL: root)
            let exe = driveC.appendingPathComponent("Program Files (x86)/Steam/steamapps/common/Game/game.exe")
            t.equal(SikarugirRuntime.windowsPath(for: exe, in: prefix),
                    "C:\\Program Files (x86)\\Steam\\steamapps\\common\\Game\\game.exe")
            t.equal(SikarugirRuntime.windowsPath(for: URL(fileURLWithPath: "/tmp/x.exe"), in: prefix), nil)
        },
    ]),
]
