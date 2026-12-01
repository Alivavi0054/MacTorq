# MacTorq — Play Your Windows Games on Your Mac

![MacTorq](Resources/MacTorq-Preview.png)

**MacTorq** is a free, open-source, standalone way to play Windows games on Apple Silicon Macs — with a native force-feedback engine for racing wheels built in.

Open MacTorq, sign in to Steam **inside the app**, and your whole Steam library appears — racing games or not. Press **Install** and the game downloads straight into MacTorq's Windows environment; press **Play** and it starts. The Steam window never opens, and there are no bottles to manage: MacTorq installs and configures its own Windows runtime on first launch.

> **F1 25:** MacTorq does not launch it. Its EA anti-cheat does not run under Wine, and MacTorq does not bypass it.

---

## How it works

| You do | MacTorq does |
| :--- | :--- |
| Open MacTorq the first time | A welcome guide installs Rosetta 2, the Sikarugir Wine runtime (official GitHub releases), a Windows 11 environment, the Steam client and Valve's **SteamCMD** — unattended. |
| Sign in to Steam in MacTorq | Your account name, password and Steam Guard code (email, authenticator, or approval in the Steam Mobile app) go to Valve's official SteamCMD over a private terminal. MacTorq never saves the password; SteamCMD keeps its own sign-in token. |
| Open the Library | Every game licensed to your account that has a Windows build, plus anything already installed and any `.exe` you add. Search, filter (All / Installed / Racing). |
| Press **Install** | SteamCMD downloads the Windows build into the environment (queued, with progress and cancel). The install is registered so Steam itself also sees it. |
| Press **Play** | MacTorq picks the right executable from Steam's own launch options, applies the graphics backend (D3DMetal / DXMT / DXVK), and starts it. Games that use Steam DRM are started through the Steam client running **hidden** (`-silent`). |

**Games with Steam DRM.** Those games need Steam running in the background. MacTorq starts it hidden, but Valve's client has to be signed in once, in its own window — Setup → *Steam Background Service* → **Connect**. DRM-free games and most others never need this. Per game, the ⋯ menu can force *Direct (no Steam)* or *Through Steam (hidden)*.

**Advanced.** Setup → *Advanced* opens the Windows environment's own tools: Sikarugir Configure, Wine Configuration, Registry Editor, Command Prompt, Task Manager, Control Panel, Stop All Windows Programs, Run Windows Program… (any installer or `.exe`), the C: drive in Finder, and the Wine log.

**Anti-cheat.** Games with kernel-level anti-cheat cannot run under Wine on macOS; MacTorq says so rather than trying.

---

## Key Capabilities

1. **One-Click Game Library & Profile System**:
   - Modular JSON schema (`GameProfile`) with starter profiles for **F1 25**, **Assetto Corsa**, **BeamNG.drive**, **Assetto Corsa Competizione**, **rFactor 2**, **Le Mans Ultimate** (offline, with the d2d1 sprite-batch fix), **Automobilista 2**, and **DiRT Rally 2.0**.
   - Automatic Steam library discovery across both macOS native and Wine runtime paths.
   - Per-game graphics renderer selection (`d3dmetal` with automatic fallback to `dxmt` / `dxvk`) and custom FFB preset assignments.
   - Custom profiles via JSON drop-in (`~/Library/Application Support/MacTorq/Games/`) or GUI **"Add game"** executable picker.

2. **Dual-Backend Windows Runtime Architecture (`WindowsRuntime`)**:
   - **Sikarugir (`SikarugirRuntime`)** — Primary default runtime, built from the official Sikarugir-App Template and Engines GitHub releases (no Homebrew required).
   - **CrossOver (`CrossOverRuntime`)** — Full compatibility backend leveraging existing CrossOver installations and paid user licenses.
   - Automated unattended setup (`mactorqctl setup`): provisions Windows 11 64-bit Steam wrappers, sets Wine prefix overrides, and configures device mappings without manual steps.

3. **DirectInput 8 Force Feedback Proxy (`MacTorqDI`)**:
   - 64-bit and 32-bit `dinput8.dll` proxies intercepting DirectInput calls inside Wine.
   - Low-latency UDP bridge loop (`127.0.0.1:41820`) streaming all 12 DirectInput effect types to the host macOS engine at 500–1000 Hz.
   - Automated `winebus` `EnableHidraw` registry population ensuring USB racing wheels are exposed to Wine.

4. **Multi-Source Real-Time Telemetry & Haptics Engine**:
   - Plug-and-play parser plugins: F1 25 (UDP :20777), Assetto Corsa (Shared Memory / UDP), BeamNG.drive (OutGauge :4445 / MotionSim :4444), and DirectInput-only passthrough.
   - 9-layer haptic synthesis: Self-Aligning Torque (SAT), understeer drop-off, ABS pulse, traction slip, wheel lock, road texture, kerbs, gear-shift thumps, and engine RPM.

5. **AI Driving Coach**:
   - Compares real-time telemetry against the driver's Personal Best lap across three foundational pillars: **Braking Points**, **Throttle Application on Exit**, and **Steering Smoothness**.
   - Corner-by-corner delta analytics with actionable engineering insights.
   - Pluggable LLM integration layer ready for local (Ollama / CoreML) or remote race engineers.

6. **Strict Anti-Cheat Policy**:
   - **Zero Anti-Cheat Tampering**: Titles requiring incompatible kernel-level anti-cheat (e.g., EA SPORTS WRC, iRacing) are automatically diagnosed, logged, marked as **"Not supported"**, and halted.

---

## Quick Start

### 1. Build & Run Self-Tests

```bash
# Build the Windows DirectInput8 proxy DLLs (requires mingw-w64)
make -C Windows/MacTorqDI

# Build all macOS targets (MacTorqCore, MacTorqApp, mactorqctl, mactorq-selftest)
./scripts/check.sh

# Regenerate the app icon, .icns and README banner
swift scripts/generate-icon.swift

# Open the UI alongside a running MacTorq without touching its wheel or telemetry port
MACTORQ_UI_PREVIEW=1 swift run MacTorq

# Run the self-test suite (127 tests, no network or Steam account needed)
swift run mactorq-selftest
```

### 2. Automated Unattended Provisioning

Run the CLI setup command to configure the runtime, provision the Steam wrapper, and inject proxies:

```bash
swift run mactorqctl setup
```

### 3. Diagnose System State

Run the system doctor to verify dependencies, proxies, wheel connectivity, and anti-cheat policies:

```bash
swift run mactorqctl doctor
```

### 4. Steam from the terminal

```bash
mactorqctl steam login <account>      # password + Steam Guard prompts; nothing is saved by MacTorq
mactorqctl steam library --refresh    # every game on the account
mactorqctl steam install "Geometry Dash"
mactorqctl steam play "Geometry Dash"
```

### 5. Manage Games via CLI

```bash
# List all catalog and discovered games
swift run mactorqctl games list

# Launch a game through the automated pipeline
swift run mactorqctl launch f1-25 --renderer d3dmetal
```

---

## CLI Reference (`mactorqctl`)

```
USAGE:
  mactorqctl <subcommand> [options]

SUBCOMMANDS:
  setup [--skip-deps] [--runtime <id>] Full automated runtime & bottle provisioning
  doctor                              Inspect system dependencies, proxy, and anti-cheat status
  games [list]                        List discovered games and installation/support status
  launch <game> [--renderer <choice>] Trigger automated game setup and launch pipeline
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
```

---

## Architecture Overview

```
Sources/
├── MacTorqCore/
│   ├── Bridge/        BridgeProtocol.swift (mirrors Windows/MacTorqDI/mactorq_bridge.h)
│   ├── Coach/         DrivingCoach.swift (Braking, Throttle, Smoothness, LLM preview)
│   ├── CrossOver/     CrossOverManager.swift (bottle discovery, dinput8.dll & user.reg installer)
│   ├── Devices/       IOHIDTransport, HIDDeviceManager, HIDReportDescriptorParser,
│   │                  LogitechClassicDriver, HIDPIDDriver, SimulatedWheelDriver, WheelCatalog
│   ├── Engine/        FFBEngine.swift, Simulators.swift
│   ├── FFB/           HapticsEngine.swift, DirectInputEffects.swift, TorqueLimiter.swift,
│   │                  Signal.swift, WheelState.swift
│   ├── Games/         GameProfile.swift, StarterProfiles.swift, GameProfileStore.swift,
│   │                  LibraryScanner.swift
│   ├── Net/           UDPSocket.swift
│   ├── Presets/       Preset.swift, PresetStore.swift, FactoryPresets.swift
│   ├── Realtime/      RealtimeLoop.swift (Mach THREAD_TIME_CONSTRAINT_POLICY), LatencyStats.swift
│   ├── Runtime/       WindowsRuntime.swift, SikarugirRuntime.swift, CrossOverRuntime.swift,
│   │                  RuntimeManager.swift, FirstRunChecklist.swift, SystemDoctor.swift
│   ├── Telemetry/     TelemetryPlugin.swift, F1Telemetry.swift, AssettoCorsaTelemetry.swift,
│   │                  BeamNGTelemetry.swift
│   └── Util/          ByteReader.swift, Lock.swift, Log.swift, MonotonicClock.swift
├── MacTorqApp/        Native SwiftUI UI (Game Library, Coach, Dashboard, Presets, CrossOver, Logs)
├── mactorqctl/        Command-line control, unattended setup, doctor diagnostics, and launchers
└── MacTorqSelfTest/   Zero-dependency test suite (65 test cases, 842 checks)
Windows/
└── MacTorqDI/         mactorq_di.c, mactorq_bridge.h, dinput8.def, Makefile (MinGW-w64 x64 & x86)
```

100% Free & Open Source (MIT License).

## CrossOver / Wine wheel visibility (winebus hidraw)

Wine's macOS IOHID backend classifies a racing wheel as a *hidraw* device, and
`winebus.sys` discards hidraw devices unless their `VID:PID` is listed in
`HKLM\System\CurrentControlSet\Services\winebus` → `EnableHidraw`. When it is
missing the wheel never reaches DirectInput at all: `IDirectInput8::EnumDevices`
returns `S_OK` with only *Wine Mouse* and *Wine Keyboard*, and the game shows no
controller. CrossOver's own trace for that case reads:

```
warn:hid:bus_main_thread ignoring hidraw device 046d:c24f with usages 0001:0004
```

Installing the proxy from the **CrossOver Installer** tab (or
`mactorqctl crossover install <bottle>`) writes the entry for every wheel in
`WheelCatalog`. Quit CrossOver completely afterwards so the bottle reloads it.
`mactorqctl status` reports `winebus-hidraw=on` once it is configured.

### MacTorqDI diagnostic log

The proxy traces every DirectInput entry point to `C:\mactorq_di.log` inside the
bottle (`drive_c/mactorq_di.log`). If that file does not appear after launching the
game, `dinput8.dll` was never loaded. Set `MACTORQ_DI_LOG=0` to disable it, or
`MACTORQ_DI_LOG=<path>` to relocate it.
