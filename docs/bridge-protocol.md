# MacTorq Bridge Wire Protocol (Version 1)

`MacTorqDI` (`dinput8.dll`) runs inside the Windows game process (e.g., `F1_25.exe`) under CrossOver/Wine and forwards DirectInput 8 force-feedback state changes to the native macOS `MacTorq` daemon over loopback UDP (`127.0.0.1:41820`, overridable via `MACTORQ_BRIDGE_PORT`).

## Design Principles

1. **Zero-Allocation Hot Path**: Each DirectInput 8 call (`CreateEffect`, `SetParameters`, `Start`, `Stop`, `Unload`, `SendForceFeedbackCommand`, `SetProperty`) maps to a single fixed-layout, packed little-endian UDP datagram (`<= 164 bytes`).
2. **Host-Side High-Rate Rendering**: Instead of relying on Wine's incomplete HID PID translation, `MacTorq` evaluates the full DirectInput 8 effect math (`Constant`, `Ramp`, `Square`, `Sine`, `Triangle`, `SawtoothUp`, `SawtoothDown`, `Spring`, `Damper`, `Inertia`, `Friction`) on macOS at 500–1000 Hz against live physical wheel position, velocity, and acceleration.
3. **Single Source of Truth**:
   - C header: `Windows/MacTorqDI/mactorq_bridge.h`
   - Swift codec: `Sources/MacTorqCore/Bridge/BridgeProtocol.swift`

---

## Datagram Header (`mtq_header`, 24 bytes)

Every UDP datagram begins with a 24-byte `mtq_header`:

| Offset | Type       | Field          | Description                                               |
|-------:|------------|----------------|-----------------------------------------------------------|
|      0 | `uint32_t` | `magic`        | `0x4251544D` (`"MTQB"` in ASCII)                          |
|      4 | `uint16_t` | `version`      | `1`                                                       |
|      6 | `uint16_t` | `type`         | Message type (`MTQ_MSG_*`)                                |
|      8 | `uint32_t` | `sequence`     | Monotonically increasing per-process packet counter       |
|     12 | `uint32_t` | `process_id`   | Windows PID (`GetCurrentProcessId()`)                     |
|     16 | `uint64_t` | `timestamp_us` | Monotonic timestamp (`QueryPerformanceCounter`) in µs     |

---

## Message Types & Payloads

| Code     | Name                     | Payload Struct     | Payload Size |
|---------:|--------------------------|--------------------|-------------:|
| `0x0001` | `MTQ_MSG_HELLO`          | `mtq_hello`        | 140 bytes    |
| `0x0002` | `MTQ_MSG_GOODBYE`        | *(none)*           | 0 bytes      |
| `0x0003` | `MTQ_MSG_HEARTBEAT`      | `mtq_heartbeat`    | 8 bytes      |
| `0x0010` | `MTQ_MSG_EFFECT_SET`     | `mtq_effect_set`   | 100 bytes    |
| `0x0011` | `MTQ_MSG_EFFECT_START`   | `mtq_effect_start` | 12 bytes     |
| `0x0012` | `MTQ_MSG_EFFECT_STOP`    | `mtq_effect_ref`   | 4 bytes      |
| `0x0013` | `MTQ_MSG_EFFECT_UNLOAD`  | `mtq_effect_ref`   | 4 bytes      |
| `0x0020` | `MTQ_MSG_DEVICE_COMMAND` | `mtq_u32_payload`  | 4 bytes      |
| `0x0021` | `MTQ_MSG_DEVICE_GAIN`    | `mtq_u32_payload`  | 4 bytes      |
| `0x0022` | `MTQ_MSG_AUTOCENTER`     | `mtq_u32_payload`  | 4 bytes      |

### `mtq_effect_set` (100 bytes)

Carries the complete state of an `IDirectInputEffect` slot:

- `effect_id` (`uint32_t`): Non-zero identifier assigned by `MacTorqDI`.
- `effect_type` (`uint8_t`): `1` = Constant, `2` = Ramp, `3` = Square, `4` = Sine, `5` = Triangle, `6` = SawtoothUp, `7` = SawtoothDown, `8` = Spring, `9` = Damper, `10` = Inertia, `11` = Friction, `12` = Custom.
- `flags` (`uint8_t`): Bit `0x01` = `HAS_ENVELOPE`, Bit `0x02` = `START` (`DIEP_START`), Bit `0x04` = `NORESTART` (`DIEP_NORESTART`).
- `gain` (`0...10000`), `duration_us` (`0xFFFFFFFF` for infinite), `start_delay_us`, `sample_period_us`.
- `axis_projection` (`float`): Steering axis direction projection in `-1.0 ... +1.0` (`+1.0` = clockwise torque).
- Type-specific parameters for Constant (`constant_magnitude`), Ramp (`ramp_start`, `ramp_end`), Periodic (`periodic_magnitude`, `periodic_offset`, `periodic_phase`, `periodic_period_us`), Condition (`cond_offset`, `cond_positive_coefficient`, `cond_negative_coefficient`, `cond_positive_saturation`, `cond_negative_saturation`, `cond_dead_band`), and Envelope (`env_attack_level`, `env_attack_time_us`, `env_fade_level`, `env_fade_time_us`).
