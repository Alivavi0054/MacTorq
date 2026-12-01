# Sikarugir Wrapper Layout & Runtime Architecture

On-disk structure, registry layout, renderer mechanism, and launch interface of **Sikarugir**
(`github.com/Sikarugir-App/Sikarugir`) — the primary Windows runtime backend for MacTorq.

> **How this was established.** Everything below was read off the official master wrapper,
> downloaded from `Sikarugir-App/Template` (release `v1.0`, asset `Template-1.0.24.tar.xz`,
> 96 MB, the version named in `NewestVersion.txt`), extracted, and inspected — plus the
> Homebrew cask at `Sikarugir-App/homebrew-sikarugir/Casks/sikarugir.rb` and the `strings`
> output of the wrapper launcher binary. Nothing here is inferred from Wineskin or CrossOver
> by analogy. Where an earlier revision of this document guessed, the guesses were wrong in
> ways that mattered; those are called out inline as **Correction** notes so the mistakes are
> not repeated.
>
> **Policy.** MacTorq uses only official `Sikarugir-App` GitHub releases and the official
> Homebrew tap. It never downloads from `sikarugir.com` — the project's own README flags that
> domain as malware-serving and unaffiliated — never uses Whisky (discontinued), and never
> bundles Apple's `D3DMetal.framework`.

---

## 1. Installation & global paths

Sikarugir is **Wineskin's successor**, written from the ground up by VitorMM, with Wine
engines maintained by Gcenx. It requires **macOS 14.6+** (`LSMinimumSystemVersion` in the
template, `depends_on macos: :sonoma` in the cask).

### 1.1 Installing via Homebrew

```bash
brew trust --tap Sikarugir-App/sikarugir
brew install --cask Sikarugir-App/sikarugir/sikarugir
```

> **Correction.** This is **not** `brew tap … && brew install --cask --no-quarantine …`.
> The cask uses a `postflight_steps do … run … end` block (it strips the quarantine xattr and
> ad-hoc re-signs the app), and **Homebrew 7 refuses to load a cask with executable steps from
> an untrusted tap**. `brew trust --tap` is the required first step; without it the install
> fails outright. `brew trust` is non-interactive — it records the decision in
> `~/.homebrew/trust.json` (or `$XDG_CONFIG_HOME/homebrew/trust.json`) — so the whole sequence
> remains unattended. `--no-quarantine` is redundant because the postflight already handles it.

The cask installs `Sikarugir Creator.app` (from `Sikarugir-App/Creator` releases) and creates
`~/Applications/Sikarugir`.

| Component | Path |
| :--- | :--- |
| Creator app | `/Applications/Sikarugir Creator.app` |
| App-support root | `~/Library/Application Support/Sikarugir/` (the cask's `zap trash` target) |
| User wrappers | `~/Applications/Sikarugir/` |
| Wine engines | `Sikarugir-App/Engines` releases, e.g. `WS12WineSikarugir11.0.tar.xz` |
| Master wrapper template | `Sikarugir-App/Template` releases, e.g. `Template-1.0.24.tar.xz` |

### 1.2 Rosetta 2

Wine's x86_64 PE loader needs Rosetta 2 on Apple Silicon. Installed unattended with:

```bash
/usr/sbin/softwareupdate --install-rosetta --agree-to-license
```

---

## 2. Wrapper bundle structure

A wrapper is a self-contained `.app`. This is the master template exactly as shipped:

```text
<WrapperName>.app/
└── Contents/
    ├── Info.plist                      # program target + renderer toggles (§4)
    ├── PkgInfo
    ├── drive_c   -> SharedSupport/prefix/drive_c      # symlink
    ├── Logs      -> SharedSupport/Logs                # symlink
    ├── MacOS/
    │   ├── Sikarugir                   # launcher: universal Mach-O (x86_64 + arm64), ~650 KB
    │   ├── launcher         -> Sikarugir
    │   └── wineskinlauncher -> launcher               # Wineskin compatibility alias
    ├── Configure.app/                  # embedded config GUI (modified Wineskin.app, LGPL-2.1)
    ├── Frameworks/                     # ~100 dylibs: libMoltenVK, libvulkan, GStreamer,
    │                                   # SikarugirSdk.framework, gnutls, freetype, icu, …
    ├── Resources/
    │   ├── Configure.icns
    │   ├── Scripts/
    │   │   ├── StartupScript           # user hook: runs BEFORE Wine starts
    │   │   ├── ShutdownScript          # user hook: runs during shutdown
    │   │   ├── QuitScript
    │   │   └── Quit.exe
    │   └── vulkan/icd.d/{MoltenVK_icd.json, kosmickrisp_mesa_icd.json}
    └── SharedSupport/
        ├── Logs/
        │   ├── LastRunWine.log         # stdout/stderr of the most recent launch
        │   └── Winetricks.log
        ├── renderer/                   # graphics translation overlays (§3)
        ├── wine/                       # Wine engine — ABSENT from the template; added per wrapper
        └── prefix/                     # WINEPREFIX — created on first run, not shipped
            ├── system.reg              # HKEY_LOCAL_MACHINE
            ├── user.reg                # HKEY_CURRENT_USER
            ├── userdef.reg             # HKEY_USERS\.DEFAULT
            ├── .update-timestamp
            ├── dosdevices/             # c: -> ../drive_c, z: -> /
            └── drive_c/
                ├── Program Files (x86)/Steam/steamapps/{libraryfolders.vdf,
                │                                        appmanifest_<AppID>.acf, common/…}
                ├── users/Sikarugir/    # default profile name; also handles Wineskin/CrossOver
                └── windows/
                    ├── system32/       # dinput8.dll <- MacTorqDI x64; dinput8_orig.dll backup
                    └── syswow64/       # dinput8.dll <- MacTorqDI x86; dinput8_orig.dll backup
```

Two consequences that drive the implementation:

1. **The template ships no prefix and no Wine engine.** `SharedSupport/prefix` and
   `SharedSupport/wine` do not exist until a wrapper is provisioned. A wrapper is therefore
   created by *copying the template and running its launcher*, never by assembling
   directories.
2. **`Contents/MacOS/Sikarugir` is a compiled binary, not a script.** Writing a shell script
   there yields a bundle that cannot start Wine. `CFBundleExecutable` is `launcher`, the
   symlink — not `Sikarugir` directly.

> **Correction.** The prefix is at `Contents/SharedSupport/prefix` and only there.
> `SikarugirRuntime.resolvePrefixURL` still probes `Contents/SharedSupport` and
> `Contents/Resources` afterwards, because very old Wineskin/Kegworks wrappers a user may
> have migrated did place hives under `Contents/Resources` — the stale `QuitScript` in the
> template still exports `WINEPREFIX="$CONTENTSFOLD/Resources"`, a fossil of that layout.
> Current Sikarugir never uses it.

---

## 3. Renderers

Renderers live under `Contents/SharedSupport/renderer/`, one directory per backend:

| Directory | Covers | Shipped version (Template-1.0.24) |
| :--- | :--- | :--- |
| `d3dmetal` | Direct3D 11 & 12 via Metal (Apple GPTK) | D3DMetal 4.0 |
| `apple_gptk` | symlink → `d3dmetal` | — |
| `dxmt` | Direct3D 10 & 11 via Metal | `v0.80-244-g7c8dee1` |
| `dxvk` | Direct3D 9/10/11 via Vulkan | `DXVK-Sikarugir-async-v1.10.3` |
| `dxvk3` | newer DXVK | `DXVK-Sikarugir-v3.1.1-async` |
| `d9vk` | Direct3D 8 & 9 via Vulkan | `DXVK-Sikarugir-v3.1.1-async` |
| `cnc_ddraw` | DirectDraw | `cnc-ddraw-v7.1.0.0` |

Each contains a `wine/` tree that is **overlaid onto the Wine engine's own library
directories**, not loaded via environment variables:

```text
renderer/d3dmetal/
├── wine/x86_64-windows/{d3d11,d3d12,d3d12core,dxgi,nvapi64,nvngx}.dll
├── wine/x86_64-unix/{d3d11,d3d12,d3d12core,dxgi,nvapi64,nvngx}.so
├── external/D3DMetal.framework        # Apple's closed-source framework
├── external/libd3dshared.dylib
└── License.rtf, Acknowledgements.rtf, Read Me.rtf

renderer/dxmt/wine/{x86_64-windows,i386-windows,x86_64-unix}/   # + winemetal.{dll,so}
renderer/dxvk/wine/{x86_64-windows,i386-windows}/{d3d9,d3d10core,d3d11,dxgi}.dll
```

Vulkan-backed renderers reach Metal through `Contents/Frameworks/libMoltenVK.dylib`, selected
by the ICD manifests in `Contents/Resources/vulkan/icd.d/`.

> **Correction.** Renderers are **not** at `Contents/Frameworks/{d3dmetal,dxmt,dxvk}`, and
> selection is **not** done with `WINEDLLOVERRIDES=d3d11,dxgi=n,b` plus a
> `DYLD_FALLBACK_LIBRARY_PATH`. The launcher installs the chosen overlay into the engine.
> MacTorq sets the toggle in `Info.plist` and lets the launcher do the work.

### 3.1 D3DMetal licensing

`D3DMetal.framework` ships **inside the Sikarugir template**, under Apple's restrictive
licence (`/D3DMetal/4.0/License.pdf` in the Sikarugir repo; `License.rtf` in the renderer
directory). MacTorq does not bundle or redistribute it and never accepts the licence on the
user's behalf — the user enables the D3DMetal toggle in Sikarugir Creator themselves.

Because the framework is always present in a stock wrapper, **a file-existence check cannot
tell you whether D3DMetal works.** Real verification requires launching and reading
`SharedSupport/Logs/LastRunWine.log` for Direct3D initialisation failure.

---

## 4. `Info.plist` keys

Verified key names and types. Renderer toggles are **bare uppercase names holding integers**:

| Key | Type | Template default | Meaning |
| :--- | :--- | :--- | :--- |
| `Program Name and Path` | String | `/nothing.exe` | target exe, as a path inside `drive_c` |
| `Program Flags` | String | `""` | arguments, e.g. `-applaunch 3059520` |
| `D3DMETAL` | Integer | `0` | Direct3D 11/12 via Metal |
| `DXVK` | Integer | `0` | Direct3D 9/10/11 via Vulkan |
| `D9VK` | Integer | `1` | Direct3D 8/9 via Vulkan |
| `CNC_DDRAW` | Integer | `1` | DirectDraw |
| `WINEESYNC` | Integer | `1` | eventfd-style synchronisation |
| `WINEMSYNC` | Integer | `1` | Mach-port synchronisation |
| `WINEDEBUG` | String | `-plugplay,+loaddll` | Wine channel mask |
| `METAL_HUD` | Integer | `0` | Metal performance HUD |
| `FASTMATH` | Integer | `0` | relaxed FP math |
| `Debug Mode` | Integer | `0` | keep logs after a run |
| `CFBundleExecutable` | String | `launcher` | **must stay** `launcher` |
| `LSMinimumSystemVersion` | String | `14.6` | — |
| `Symlink My Documents` etc. | String | `$HOME/Documents` | user-folder bridging |

> **Correction, and the important one: there is no `DXMT` key.** DXMT is Sikarugir's *default*
> Direct3D 10/11 path (`CNC-DDRAW`, `D9VK`, `DXMT` and `WineD3D` are defaults; `D3DMetal` and
> `DXVK` are toggles). Selecting DXMT means **clearing every other toggle**, not setting one.
> `SikarugirRuntime.readConfiguredRenderer` therefore returns `.dxmt` when nothing is set —
> defaulting to `.d3dmetal` there would misreport a stock wrapper.
>
> The sync keys are `WINEESYNC` / `WINEMSYNC`, not `ESYNC` / `MSYNC`. The program keys are
> the only ones an earlier guess got right.

The template carries ~45 keys, including the `NS*UsageDescription` strings macOS needs for
TCC prompts and `NSBGOnly`. `SikarugirRuntime.applyWrapperConfiguration` therefore reads,
mutates, and writes the plist back — **replacing** it with a handful of MacTorq keys produces
a bundle macOS will not launch.

---

## 5. Registry access

Wine hives are plain text (`WINE REGISTRY Version 2`) in the prefix root. MacTorq mutates two,
reusing `CrossOverManager` — a Sikarugir prefix is an ordinary Wine prefix, so one tested
implementation covers both backends.

### 5.1 `user.reg` — DLL override

```ini
[Software\\Wine\\DllOverrides]
"dinput8"="native,builtin"
```

Loads MacTorqDI's `dinput8.dll` ahead of Wine's builtin (preserved as `dinput8_orig.dll`).

### 5.2 `system.reg` — `winebus` hidraw

Wine's macOS IOHID backend classifies a wheel as *hidraw*, and `winebus.sys` **drops** hidraw
devices whose `VID:PID` is not listed. The wheel then never reaches DirectInput:
`IDirectInput8::EnumDevices` returns `S_OK` with only *Wine Mouse* and *Wine Keyboard*, and
the game shows no controller. Wine's trace for the unconfigured case:

```
warn:hid:bus_main_thread ignoring hidraw device 046d:c24f with usages 0001:0004
```

MacTorq merges every `VID:PID` from `WheelCatalog` into `EnableHidraw`:

```ini
[System\\ControlSet001\\Services\\winebus] 1792993075
"EnableHidraw"="044F:B669,046D:C24F,046D:C266,2433:F300,..."
```

> **Correction — the control set name is not fixed.** A CrossOver bottle materialises
> `[System\\CurrentControlSet\\Services\\winebus]`, but a prefix created by
> `WSS-wineprefixcreate` writes **`[System\\ControlSet001\\Services\\winebus]`** —
> `CurrentControlSet` is a registry link that need not appear as literal text in the hive.
> Matching only `CurrentControlSet` made MacTorq append a *new* section that Wine never
> reads, so `EnableHidraw` had no effect and the wheel stayed invisible to the game.
> `CrossOverManager.isWinebusSectionHeader` therefore matches any
> `System\\{CurrentControlSet,ControlSetNNN}\\Services\\winebus`, updates **every** one
> present, and only creates a section when none exists. Section headers also carry a trailing
> timestamp, so the key name is parsed from between the brackets.

> **Correction.** The separator is a **comma**, not a semicolon — confirmed against a live
> configured prefix. `CrossOverManager.applyingWinebusHidraw` has always used commas; only an
> earlier draft of this document said otherwise.

Existing entries written by the user or by CrossOver are preserved by the merge. The prefix
must be restarted (`wineserver -k`, or quitting the runtime) for `winebus` to re-read it.

### 5.3 Windows version

A Windows 11 64-bit prefix carries, in `system.reg`:

```ini
[Software\\Microsoft\\Windows NT\\CurrentVersion]
"CurrentBuild"="22000"
"CurrentBuildNumber"="22000"
"CurrentMajorVersionNumber"=dword:0000000a
"CurrentVersion"="6.3"
"ProductName"="Microsoft Windows 11 Pro"
```

These are written by `wineboot` under the launcher's `create-prefix`; MacTorq sets the version
through the runtime rather than hand-writing a hive.

---

## 6. Launching: the wrapper launcher

`Contents/MacOS/Sikarugir` **always runs in Wineskin compatibility mode.** It announces this
itself and its usage banner is `wineskinlauncher [options]`:

```
$ <Wrapper>.app/Contents/MacOS/Sikarugir --help
Starting Sikarugir
Sikarugir
Run Windows apps on macOS using Wine.
<Running in Wineskin compatibility mode>

Usage: wineskinlauncher [options]
  WSS-installer {path/file}  - Installer is calling the program
  WSS-winecfg / WSS-cmd / WSS-control / WSS-explorer / WSS-regedit / WSS-taskmgr
  WSS-uninstaller
  WSS-wineprefixcreate       - run wineboot, refresh wrapper
  WSS-wineprefixcreatenoregs - same as above, doesn't load default regs
  WSS-wineboot               - simple wineboot, no deletions or loading regs
  WSS-winetricks {command}   - winetricks is being run
  WSS-wineserverkill         - tell wineserver to kill all wine processes
  config                     - run configuration app
  debug                      - run in debug mode, keep logs
  CustomEXE {appname}        - running a custom EXE with appname
  starts with a "/"          - will be 1+ path/filename to open
  no command line args       - normal run
```

> **Correction — this is the big one.** The binary *also* contains a modern
> `Usage: sikarugir [options] ...` CLI with `create-prefix`, `run [--start-exe] <file> [flags]`,
> `boot`, `winetricks`, `config` and `quit`. Those strings are present, which is why an
> earlier revision of this document documented them as the automation surface. **They are
> unreachable through `Contents/MacOS/Sikarugir`**: the mode is selected by `argv[0]`, and
> both shipped symlinks (`launcher`, `wineskinlauncher`) resolve to compatibility mode too.
> Passing `create-prefix` falls into the open-a-file branch and dies:
>
> ```
> Starting without start.exe "create-prefix"
> ERROR: The operation couldn't be completed. (SikarugirSdk.WineAppInitializationError error 0.)
> ```

### 6.1 Creating the prefix

```bash
"<Wrapper>.app/Contents/MacOS/Sikarugir" WSS-wineprefixcreate
```

Verified: produces a complete prefix — a 3.4 MB `system.reg`, a 71 KB `user.reg`,
`dosdevices/`, and a populated `drive_c` with `Program Files`, `Program Files (x86)`,
`ProgramData`, `users/{<you>,Public,Sikarugir}` and `windows/` including Wine's builtin
`system32/dinput8.dll`. It logs `Wine prefix: <user> user folder moved to Sikarugir`.

### 6.2 Running an executable — via `Info.plist`, not arguments

**Arguments cannot be passed on the command line.** In compatibility mode every argument is
treated as a *file to open*, so `… SteamSetup.exe /S` turns `/S` into a second path, the flag
is dropped, and a silent install becomes an invisible interactive one that hangs forever.

The working mechanism is to write the target and its flags into `Contents/Info.plist` and then
invoke the launcher with **no arguments**:

```swift
// Program Name and Path is drive_c-relative with a leading slash.
plist["Program Name and Path"] = "/SteamSetup.exe"
plist["Program Flags"]         = "/S"
```
```bash
"<Wrapper>.app/Contents/MacOS/Sikarugir"      # no arguments
```

which the launcher confirms:

```
Starting Sikarugir
Starting Wine application
Starting with start.exe "C:\SteamSetup.exe" /S
Secondary run
Closing Sikarugir
```

Verified end-to-end: Steam installed silently to
`drive_c/Program Files (x86)/Steam/steam.exe`. The executable must live inside the wrapper's
own `drive_c` — `SikarugirRuntime.driveCRelativePath(for:in:)` performs the conversion and
rejects paths outside it.

The launcher blocks for the lifetime of the launched application, so MacTorq waits on
installers (`wait: true`) and does not wait on games.

### 6.3 `StartupScript` — the pre-launch hook

`Contents/Resources/Scripts/StartupScript` is an officially supported shell hook that runs
before the X server or Wine starts, with `$CONTENTSFOLD` set to the wrapper's `Contents`.

## 7. What MacTorq relies on

| Need | Mechanism |
| :--- | :--- |
| Detect install | `/Applications/Sikarugir Creator.app`, `~/Library/Application Support/Sikarugir/{Engines,Template}` |
| Install unattended | `brew trust --tap` → `brew install --cask` |
| Install engine | fetch `WS12WineSikarugir*` → move `wswine.bundle` to `SharedSupport/wine` → strip quarantine |
| Discover wrappers | `.app` bundles in `~/Applications/Sikarugir`, `~/Applications`, `/Applications/Sikarugir` with a resolvable prefix |
| Resolve prefix | `Contents/SharedSupport/prefix` (legacy fallbacks §2) |
| Provision wrapper | copy template → install engine → `Contents/MacOS/Sikarugir WSS-wineprefixcreate` |
| Install FFB proxy | `CrossOverManager.installProxy` on the prefix |
| Select renderer | `Info.plist` toggles (§4) |
| Launch | write `Program Name and Path` + `Program Flags`, then run the launcher with no arguments |
| Read failures | `Contents/SharedSupport/Logs/LastRunWine.log` |
| Pre-launch hook | `Contents/Resources/Scripts/StartupScript` |

