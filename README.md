# MacTorq — Native macOS Force Feedback & Telemetry for F1 25 (CrossOver / Wine)

**MacTorq** is a 100% free, open-source, native macOS Force Feedback (FFB) and Telemetry engine for **F1 25** (and F1 23/24) running under **CrossOver / Wine** on Apple Silicon.

Because Wine's macOS `IOHID` backend exposes racing wheels as standard joystick axes without USB HID Physical Interface Device (PID) force-feedback translation, games running in CrossOver normally have no force feedback. **MacTorq** bridges that gap end-to-end:

1. **CrossOver DirectInput 8 Proxy (`MacTorqDI` / `dinput8.dll`)**: Injected into your F1 25 CrossOver bottle (`drive_c/windows/system32/dinput8.dll` + `"dinput8"="native,builtin"` in `user.reg`). Advertises full DirectInput 8 FFB capabilities and all 12 standard effect types to the game, streaming effect commands over loopback UDP (`127.0.0.1:41820`).
2. **F1 25 UDP Telemetry & 9-Layer Haptics Synthesizer (`HapticsEngine`)**: Listens on UDP port `20777` (packet formats 2023–2025), synthesizing front-axle self-aligning torque (SAT), understeer drop-off past peak slip angle, speed-dependent centering, and 9 real-time haptic layers:
   - Rumble strips & kerbs
   - Road texture (band-pass filtered front suspension velocity)
   - Off-track grass, gravel & sand rumble
   - ABS braking pulse
   - Rear traction slip / wheelspin
   - Front wheel lock-up
   - Gear shift thumps (`ImpulseGenerator`)
   - Collision & G-force impacts (`COLL` events)
   - Engine RPM vibration + 5-LED Rev Light bar
3. **Real-Time Mach Time-Constraint Loop (`500–1000 Hz`) & Hardware Protection (`TorqueLimiter`)**: Soft-knee saturation, hard torque ceiling, slew-rate limiting, deadband compensation (`minimumForce`), and automatic stale-source fade-out.
4. **Native macOS `IOKit.hid` Drivers**:
   - **Logitech Classic (`LogitechClassicDriver`)**: G29, G27, G25, DFGT, DFP (7-byte slot protocol, automatic `0xC294` compatibility-to-native mode switch, hardware lock-to-lock rotation range, 5-LED RPM shift bar).
   - **USB HID PID (`HIDPIDDriver`)**: Direct Drive bases speaking USB HID Physical Interface Device (`0x0F`) reports (Moza R3/R5/R9/R12/R16/R21, Simucube 2, Cammus C5/C12, Asetek, VRS DirectForce Pro, OpenFFBoard, and generic PID wheels).
   - **Simulated Physics Wheel (`SimulatedWheelDriver`)**: 1-DOF virtual wheel with inertia, damping, and demo lap telemetry for testing without hardware attached.

---

## Quick Start

### 1. Build & Run Self-Tests

```bash
# Build the Windows DirectInput8 proxy DLLs (requires mingw-w64)
make -C Windows/MacTorqDI

# Build all macOS targets (MacTorqCore, MacTorqApp, mactorqctl, mactorq-selftest)
./scripts/check.sh

# Run the self-contained test suite
swift run mactorq-selftest
```

### 2. Install into Your CrossOver Bottle

Using the native SwiftUI app (`swift run MacTorq` → **CrossOver Installer** tab) or the CLI:

```bash
# List discovered CrossOver bottles
swift run mactorqctl crossover list

# Install dinput8.dll proxy and configure Wine DLL override
swift run mactorqctl crossover install "Steam"
```

### 3. Enable F1 25 UDP Telemetry

In **F1 25 → Settings → Telemetry Settings**:
- **UDP Telemetry**: `On`
- **UDP IP Address**: `127.0.0.1`
- **UDP Port**: `20777`
- **UDP Send Rate**: `60Hz`
- **UDP Format**: `2025`

### 4. CLI Usage (`mactorqctl`)

```bash
swift run mactorqctl status
swift run mactorqctl devices --catalog
swift run mactorqctl presets list
swift run mactorqctl run --simulate --demo --duration 5
swift run mactorqctl simulate-telemetry --port 20777 --duration 5
swift run mactorqctl simulate-bridge --port 41820 --duration 3
```

---

## Architecture

```
Sources/
├── MacTorqCore/
│   ├── Bridge/        BridgeProtocol.swift (mirrors Windows/MacTorqDI/mactorq_bridge.h)
│   ├── CrossOver/     CrossOverManager.swift (bottle discovery, dinput8.dll & user.reg installer)
│   ├── Devices/       IOHIDTransport, HIDDeviceManager, HIDReportDescriptorParser,
│   │                  LogitechClassicDriver, HIDPIDDriver, SimulatedWheelDriver, WheelCatalog
│   ├── Engine/        FFBEngine.swift, Simulators.swift
│   ├── FFB/           HapticsEngine.swift, DirectInputEffects.swift, TorqueLimiter.swift,
│   │                  Signal.swift, WheelState.swift
│   ├── Net/           UDPSocket.swift
│   ├── Presets/       Preset.swift, PresetStore.swift, FactoryPresets.swift
│   ├── Realtime/      RealtimeLoop.swift (Mach THREAD_TIME_CONSTRAINT_POLICY), LatencyStats.swift
│   ├── Telemetry/     F1Telemetry.swift (F1 23/24/25 UDP parser)
│   └── Util/          ByteReader.swift, Lock.swift, Log.swift, MonotonicClock.swift
├── MacTorqApp/        Native macOS SwiftUI application (Dashboard, Clipping Meter, Presets, CrossOver, Logs)
├── mactorqctl/        Command-line controller, daemon runner, and UDP simulators
└── MacTorqSelfTest/   Zero-dependency test runner (CoreTests + EngineAndDriverTests)
Windows/
└── MacTorqDI/         mactorq_di.c, mactorq_bridge.h, dinput8.def, Makefile (MinGW-w64 x64 & x86)
```

## License

100% Free & Open Source (MIT License).
