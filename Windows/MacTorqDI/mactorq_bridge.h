/*
 * MacTorq bridge wire protocol (version 1).
 *
 * One UDP datagram per message, sent by the MacTorqDI dinput8 proxy running
 * inside a CrossOver/Wine bottle to the macOS MacTorq host on
 * 127.0.0.1:MTQ_DEFAULT_PORT. All fields little-endian, structs packed.
 * This header is the single source of truth; the Swift codec in
 * Sources/MacTorqCore/Bridge/BridgeProtocol.swift mirrors it byte for byte
 * and docs/bridge-protocol.md describes the semantics.
 */
#ifndef MACTORQ_BRIDGE_H
#define MACTORQ_BRIDGE_H

#include <stdint.h>

#define MTQ_MAGIC            0x4251544Du /* bytes 'M' 'T' 'Q' 'B' */
#define MTQ_VERSION          1u
#define MTQ_DEFAULT_PORT     41820u
#define MTQ_PORT_ENV         "MACTORQ_BRIDGE_PORT"

/* Message types */
#define MTQ_MSG_HELLO          0x01u
#define MTQ_MSG_GOODBYE        0x02u
#define MTQ_MSG_HEARTBEAT      0x03u
#define MTQ_MSG_EFFECT_SET     0x10u
#define MTQ_MSG_EFFECT_START   0x11u
#define MTQ_MSG_EFFECT_STOP    0x12u
#define MTQ_MSG_EFFECT_UNLOAD  0x13u
#define MTQ_MSG_DEVICE_COMMAND 0x20u
#define MTQ_MSG_DEVICE_GAIN    0x21u
#define MTQ_MSG_AUTOCENTER     0x22u

/* Effect types (MTQ_MSG_EFFECT_SET.effect_type) */
#define MTQ_EFFECT_CONSTANT      1u
#define MTQ_EFFECT_RAMP          2u
#define MTQ_EFFECT_SQUARE        3u
#define MTQ_EFFECT_SINE          4u
#define MTQ_EFFECT_TRIANGLE      5u
#define MTQ_EFFECT_SAWTOOTH_UP   6u
#define MTQ_EFFECT_SAWTOOTH_DOWN 7u
#define MTQ_EFFECT_SPRING        8u
#define MTQ_EFFECT_DAMPER        9u
#define MTQ_EFFECT_INERTIA       10u
#define MTQ_EFFECT_FRICTION      11u
#define MTQ_EFFECT_CUSTOM        12u

/* MTQ_MSG_EFFECT_SET.flags */
#define MTQ_EFFECT_FLAG_HAS_ENVELOPE 0x01u
#define MTQ_EFFECT_FLAG_START        0x02u /* DIEP_START was set: (re)start after update */
#define MTQ_EFFECT_FLAG_NORESTART    0x04u /* DIEP_NORESTART */

/* MTQ_MSG_EFFECT_START.flags */
#define MTQ_START_FLAG_SOLO 0x01u /* DIES_SOLO */

/* MTQ_MSG_DEVICE_COMMAND.command (mirrors DISFFC_*) */
#define MTQ_CMD_RESET          1u
#define MTQ_CMD_STOP_ALL       2u
#define MTQ_CMD_PAUSE          3u
#define MTQ_CMD_CONTINUE       4u
#define MTQ_CMD_ACTUATORS_ON   5u
#define MTQ_CMD_ACTUATORS_OFF  6u

#define MTQ_INFINITE 0xFFFFFFFFu

/* MTQ_MSG_HELLO.proxy_flags */
#define MTQ_HELLO_FLAG_64BIT       0x01u
#define MTQ_HELLO_FLAG_WIDE_API    0x02u /* game used the W (Unicode) interfaces */

#pragma pack(push, 1)

typedef struct mtq_header {
    uint32_t magic;        /* MTQ_MAGIC */
    uint16_t version;      /* MTQ_VERSION */
    uint16_t type;         /* MTQ_MSG_* */
    uint32_t sequence;     /* per-process, increments by 1 per datagram */
    uint32_t process_id;   /* Windows PID of the game */
    uint64_t timestamp_us; /* proxy monotonic clock (QueryPerformanceCounter) in microseconds */
} mtq_header;              /* 24 bytes */

typedef struct mtq_hello {
    uint16_t vendor_id;
    uint16_t product_id;
    uint32_t proxy_flags;
    uint32_t proxy_version; /* (major << 16) | (minor << 8) | patch */
    char exe_name[64];      /* UTF-8, NUL padded */
    char device_name[64];   /* UTF-8, NUL padded (DIDEVICEINSTANCE tszProductName) */
} mtq_hello;                /* 140 bytes */

typedef struct mtq_heartbeat {
    uint32_t effect_count;
    uint32_t playing_count;
} mtq_heartbeat;            /* 8 bytes */

typedef struct mtq_effect_set {
    uint32_t effect_id;           /* proxy-assigned, unique per process, never 0 */
    uint8_t  effect_type;         /* MTQ_EFFECT_* */
    uint8_t  flags;               /* MTQ_EFFECT_FLAG_* */
    uint16_t reserved;
    uint32_t gain;                /* 0..10000 */
    uint32_t duration_us;         /* MTQ_INFINITE for INFINITE */
    uint32_t start_delay_us;
    uint32_t sample_period_us;
    float    axis_projection;     /* direction projected on the steering axis, -1..1, +1 = clockwise */
    int32_t  constant_magnitude;  /* -10000..10000 */
    int32_t  ramp_start;          /* -10000..10000 */
    int32_t  ramp_end;            /* -10000..10000 */
    uint32_t periodic_magnitude;  /* 0..10000 */
    int32_t  periodic_offset;     /* -10000..10000 */
    uint32_t periodic_phase;      /* 0..35999 hundredths of a degree */
    uint32_t periodic_period_us;
    int32_t  cond_offset;         /* -10000..10000 */
    int32_t  cond_positive_coefficient;
    int32_t  cond_negative_coefficient;
    uint32_t cond_positive_saturation; /* 0..10000 */
    uint32_t cond_negative_saturation; /* 0..10000 */
    int32_t  cond_dead_band;      /* 0..10000 */
    uint32_t env_attack_level;    /* 0..10000 */
    uint32_t env_attack_time_us;
    uint32_t env_fade_level;      /* 0..10000 */
    uint32_t env_fade_time_us;
    uint32_t iterations;          /* used with MTQ_EFFECT_FLAG_START; MTQ_INFINITE = loop forever */
} mtq_effect_set;                 /* 100 bytes */

typedef struct mtq_effect_start {
    uint32_t effect_id;
    uint32_t iterations; /* MTQ_INFINITE = loop forever */
    uint32_t flags;      /* MTQ_START_FLAG_* */
} mtq_effect_start;      /* 12 bytes */

typedef struct mtq_effect_ref {
    uint32_t effect_id;
} mtq_effect_ref;        /* 4 bytes, used by STOP and UNLOAD */

typedef struct mtq_u32_payload {
    uint32_t value;
} mtq_u32_payload;       /* 4 bytes, used by DEVICE_COMMAND, DEVICE_GAIN (0..10000), AUTOCENTER (0/1) */

#pragma pack(pop)

#if defined(__STDC_VERSION__) && __STDC_VERSION__ >= 201112L
_Static_assert(sizeof(mtq_header) == 24, "mtq_header size");
_Static_assert(sizeof(mtq_hello) == 140, "mtq_hello size");
_Static_assert(sizeof(mtq_heartbeat) == 8, "mtq_heartbeat size");
_Static_assert(sizeof(mtq_effect_set) == 100, "mtq_effect_set size");
_Static_assert(sizeof(mtq_effect_start) == 12, "mtq_effect_start size");
_Static_assert(sizeof(mtq_effect_ref) == 4, "mtq_effect_ref size");
_Static_assert(sizeof(mtq_u32_payload) == 4, "mtq_u32_payload size");
#endif

#endif /* MACTORQ_BRIDGE_H */
