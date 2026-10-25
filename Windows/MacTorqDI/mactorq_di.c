/*
 * MacTorqDI — DirectInput 8 Force-Feedback Proxy DLL for CrossOver / Wine
 *
 * Intercepts IDirectInput8A/W, IDirectInputDevice8A/W, and IDirectInputEffect
 * inside the Windows process (e.g. F1_25.exe) and streams force-feedback
 * effects over UDP (127.0.0.1:41820) to the native macOS MacTorq daemon using
 * the MacTorq Bridge Wire Protocol v1 (mactorq_bridge.h).
 *
 * All standard joystick/wheel input polling (GetDeviceState, GetDeviceData,
 * Acquire, EnumObjects, etc.) is forwarded transparently to Wine's underlying
 * dinput8.dll (or dinput8_orig.dll), while force-feedback capabilities and all
 * 12 DirectInput effect types are advertised and handled by MacTorqDI.
 */

#include <winsock2.h>
#include <windows.h>
#include <unknwn.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>

#include "mactorq_bridge.h"

#define MTQ_PROXY_VERSION ((1u << 16) | (0u << 8) | 0u)
#define MTQ_SIGNATURE_STR "MacTorqDI/1.0 MACTORQ_BRIDGE_PORT"

/* --------------------------------------------------------------------------
 * Minimal, self-contained DirectInput 8 definitions (ABI-exact for 32/64-bit)
 * -------------------------------------------------------------------------- */

#ifndef DI_OK
#define DI_OK                           S_OK
#define DI_NOTATTACHED                  S_FALSE
#define DI_BUFFEROVERFLOW               S_FALSE
#define DI_PROPNOEFFECT                 S_FALSE
#define DI_NOEFFECT                     S_FALSE
#define DI_DOWNLOADSKIPPED              ((HRESULT)0x00000003L)
#define DI_EFFECTRESTARTED              ((HRESULT)0x00000004L)
#define DI_TRUNCATED                    ((HRESULT)0x00000008L)
#define DI_TRUNCATEDANDRESTARTED        ((HRESULT)0x0000000CL)
#define DIERR_INVALIDPARAM              E_INVALIDARG
#define DIERR_NOTINITIALIZED            ((HRESULT)0x80070015L)
#define DIERR_UNSUPPORTED               E_NOTIMPL
#define DIERR_OUTOFMEMORY               E_OUTOFMEMORY
#endif

#define DIENUM_STOP                     0
#define DIENUM_CONTINUE                 1

#define DI8DEVCLASS_ALL                 0
#define DI8DEVCLASS_DEVICE              1
#define DI8DEVCLASS_POINTER             2
#define DI8DEVCLASS_KEYBOARD            3
#define DI8DEVCLASS_GAMECTRL            4

#define DI8DEVTYPE_DRIVING              0x16
#define DI8DEVTYPE_JOYSTICK             0x15
#define DI8DEVTYPE_GAMEPAD              0x14

#define DIEDFL_ATTACHEDONLY             0x00000001
#define DIEDFL_FORCEFEEDBACK            0x00000100

#define DIDC_ATTACHED                   0x00000001
#define DIDC_POLLEDDEVICE               0x00000002
#define DIDC_EMULATED                   0x00000004
#define DIDC_ALIAS                      0x00000008
#define DIDC_FORCEFEEDBACK              0x00000100
#define DIDC_FFATTACK                   0x00000200
#define DIDC_FFFADE                     0x00000400
#define DIDC_SATURATION                 0x00000800
#define DIDC_POSNEGCOEFFICIENTS         0x00001000
#define DIDC_POSNEGSATURATION           0x00002000
#define DIDC_DEADBAND                   0x00004000
#define DIDC_STARTDELAY                 0x00008000

#define DIDFT_AXIS                      0x00000003
#define DIDFT_FFACTUATOR                0x01000000
#define DIDOI_FFACTUATOR                0x00000001

#define DIEFT_ALL                       0x00000000
#define DIEFT_CONSTANTFORCE             0x00000001
#define DIEFT_RAMPFORCE                 0x00000002
#define DIEFT_PERIODIC                  0x00000003
#define DIEFT_CONDITION                 0x00000004
#define DIEFT_CUSTOMFORCE               0x00000005
#define DIEFT_FFATTACK                  0x00000200
#define DIEFT_FFFADE                    0x00000400
#define DIEFT_SATURATION                0x00000800
#define DIEFT_POSNEGCOEFFICIENTS        0x00001000
#define DIEFT_POSNEGSATURATION          0x00002000
#define DIEFT_DEADBAND                  0x00004000
#define DIEFT_STARTDELAY                0x00008000

#define DIEFF_OBJECTIDS                 0x00000001
#define DIEFF_OBJECTOFFSETS             0x00000002
#define DIEFF_CARTESIAN                 0x00000010
#define DIEFF_POLAR                     0x00000020
#define DIEFF_SPHERICAL                 0x00000040

#define DIEP_DURATION                   0x00000001
#define DIEP_SAMPLEPERIOD               0x00000002
#define DIEP_GAIN                       0x00000004
#define DIEP_TRIGGERBUTTON              0x00000008
#define DIEP_TRIGGERREPEATINTERVAL      0x00000010
#define DIEP_AXES                       0x00000020
#define DIEP_DIRECTION                  0x00000040
#define DIEP_ENVELOPE                   0x00000080
#define DIEP_TYPESPECIFICPARAMS         0x00000100
#define DIEP_STARTDELAY                 0x00000200
#define DIEP_START                      0x20000000
#define DIEP_NORESTART                  0x40000000
#define DIEP_NODOWNLOAD                 0x80000000

#define DIES_SOLO                       0x00000001
#define DIEGES_PLAYING                  0x00000001

#define DISFFC_RESET                    0x00000001
#define DISFFC_STOPALL                  0x00000002
#define DISFFC_PAUSE                    0x00000004
#define DISFFC_CONTINUE                 0x00000008
#define DISFFC_SETACTUATORSON           0x00000010
#define DISFFC_SETACTUATORSOFF          0x00000020

#define DIGFFS_EMPTY                    0x00000001
#define DIGFFS_STOPPED                  0x00000002
#define DIGFFS_PAUSED                   0x00000004
#define DIGFFS_ACTUATORSON              0x00000010
#define DIGFFS_ACTUATORSOFF             0x00000020

/* Property pseudo-GUIDs: &DIPROP_FFGAIN == 7, &DIPROP_AUTOCENTER == 9 in dinput.h */
#define MTQ_DIPROP_FFGAIN_ID            7
#define MTQ_DIPROP_AUTOCENTER_ID        9

/* DirectInput8 Interface & Effect GUIDs */
static const GUID MTQ_IID_IDirectInput8A =
    {0xBF798030, 0x483A, 0x4DA2, {0xAA, 0x99, 0x5D, 0x64, 0xED, 0x36, 0x97, 0x00}};
static const GUID MTQ_IID_IDirectInput8W =
    {0xBF798031, 0x483A, 0x4DA2, {0xAA, 0x99, 0x5D, 0x64, 0xED, 0x36, 0x97, 0x00}};
static const GUID MTQ_IID_IDirectInputDevice8A =
    {0x54D41080, 0xDC15, 0x4833, {0xA4, 0x1B, 0x74, 0x8F, 0x73, 0xA3, 0x81, 0x79}};
static const GUID MTQ_IID_IDirectInputDevice8W =
    {0x54D41081, 0xDC15, 0x4833, {0xA4, 0x1B, 0x74, 0x8F, 0x73, 0xA3, 0x81, 0x79}};
static const GUID MTQ_IID_IDirectInputEffect =
    {0xE7E1F7C0, 0x88D2, 0x11D0, {0x9A, 0xD0, 0x00, 0xA0, 0xC9, 0xA0, 0x6E, 0x35}};

static const GUID MTQ_GUID_ConstantForce =
    {0x13541C20, 0x8E33, 0x11D0, {0x9A, 0xD0, 0x00, 0xA0, 0xC9, 0xA0, 0x6E, 0x35}};
static const GUID MTQ_GUID_RampForce =
    {0x13541C21, 0x8E33, 0x11D0, {0x9A, 0xD0, 0x00, 0xA0, 0xC9, 0xA0, 0x6E, 0x35}};
static const GUID MTQ_GUID_Square =
    {0x13541C22, 0x8E33, 0x11D0, {0x9A, 0xD0, 0x00, 0xA0, 0xC9, 0xA0, 0x6E, 0x35}};
static const GUID MTQ_GUID_Sine =
    {0x13541C23, 0x8E33, 0x11D0, {0x9A, 0xD0, 0x00, 0xA0, 0xC9, 0xA0, 0x6E, 0x35}};
static const GUID MTQ_GUID_Triangle =
    {0x13541C24, 0x8E33, 0x11D0, {0x9A, 0xD0, 0x00, 0xA0, 0xC9, 0xA0, 0x6E, 0x35}};
static const GUID MTQ_GUID_SawtoothUp =
    {0x13541C25, 0x8E33, 0x11D0, {0x9A, 0xD0, 0x00, 0xA0, 0xC9, 0xA0, 0x6E, 0x35}};
static const GUID MTQ_GUID_SawtoothDown =
    {0x13541C26, 0x8E33, 0x11D0, {0x9A, 0xD0, 0x00, 0xA0, 0xC9, 0xA0, 0x6E, 0x35}};
static const GUID MTQ_GUID_Spring =
    {0x13541C27, 0x8E33, 0x11D0, {0x9A, 0xD0, 0x00, 0xA0, 0xC9, 0xA0, 0x6E, 0x35}};
static const GUID MTQ_GUID_Damper =
    {0x13541C28, 0x8E33, 0x11D0, {0x9A, 0xD0, 0x00, 0xA0, 0xC9, 0xA0, 0x6E, 0x35}};
static const GUID MTQ_GUID_Inertia =
    {0x13541C29, 0x8E33, 0x11D0, {0x9A, 0xD0, 0x00, 0xA0, 0xC9, 0xA0, 0x6E, 0x35}};
static const GUID MTQ_GUID_Friction =
    {0x13541C2A, 0x8E33, 0x11D0, {0x9A, 0xD0, 0x00, 0xA0, 0xC9, 0xA0, 0x6E, 0x35}};
static const GUID MTQ_GUID_CustomForce =
    {0x13541C2B, 0x8E33, 0x11D0, {0x9A, 0xD0, 0x00, 0xA0, 0xC9, 0xA0, 0x6E, 0x35}};

static const GUID MTQ_GUID_XAxis =
    {0xA36D02E0, 0xC9F3, 0x11CF, {0xBF, 0xC7, 0x44, 0x45, 0x53, 0x54, 0x00, 0x00}};

typedef struct MTQ_DIDEVCAPS {
    DWORD dwSize;
    DWORD dwFlags;
    DWORD dwDevType;
    DWORD dwAxes;
    DWORD dwButtons;
    DWORD dwPOVs;
    DWORD dwFFSamplePeriod;
    DWORD dwFFMinTimeResolution;
    DWORD dwFirmwareRevision;
    DWORD dwHardwareRevision;
    DWORD dwFFDriverVersion;
} MTQ_DIDEVCAPS;

typedef struct MTQ_DIDEVICEINSTANCEA {
    DWORD dwSize;
    GUID  guidInstance;
    GUID  guidProduct;
    DWORD dwDevType;
    CHAR  tszInstanceName[MAX_PATH];
    CHAR  tszProductName[MAX_PATH];
    GUID  guidFFDriver;
    WORD  wUsagePage;
    WORD  wUsage;
} MTQ_DIDEVICEINSTANCEA;

typedef struct MTQ_DIDEVICEINSTANCEW {
    DWORD dwSize;
    GUID  guidInstance;
    GUID  guidProduct;
    DWORD dwDevType;
    WCHAR tszInstanceName[MAX_PATH];
    WCHAR tszProductName[MAX_PATH];
    GUID  guidFFDriver;
    WORD  wUsagePage;
    WORD  wUsage;
} MTQ_DIDEVICEINSTANCEW;

typedef struct MTQ_DIDEVICEOBJECTINSTANCEA {
    DWORD dwSize;
    GUID  guidType;
    DWORD dwOfs;
    DWORD dwType;
    DWORD dwFlags;
    CHAR  tszName[MAX_PATH];
    DWORD dwFFMaxForce;
    DWORD dwFFForceResolution;
    WORD  wCollectionNumber;
    WORD  wDesignatorIndex;
    WORD  wUsagePage;
    WORD  wUsage;
    DWORD dwDimension;
    WORD  wExponent;
    WORD  wReportId;
} MTQ_DIDEVICEOBJECTINSTANCEA;

typedef struct MTQ_DIDEVICEOBJECTINSTANCEW {
    DWORD dwSize;
    GUID  guidType;
    DWORD dwOfs;
    DWORD dwType;
    DWORD dwFlags;
    WCHAR tszName[MAX_PATH];
    DWORD dwFFMaxForce;
    DWORD dwFFForceResolution;
    WORD  wCollectionNumber;
    WORD  wDesignatorIndex;
    WORD  wUsagePage;
    WORD  wUsage;
    DWORD dwDimension;
    WORD  wExponent;
    WORD  wReportId;
} MTQ_DIDEVICEOBJECTINSTANCEW;

typedef struct MTQ_DIEFFECTINFOA {
    DWORD dwSize;
    GUID  guid;
    DWORD dwEffType;
    DWORD dwStaticParams;
    DWORD dwDynamicParams;
    CHAR  tszName[MAX_PATH];
} MTQ_DIEFFECTINFOA;

typedef struct MTQ_DIEFFECTINFOW {
    DWORD dwSize;
    GUID  guid;
    DWORD dwEffType;
    DWORD dwStaticParams;
    DWORD dwDynamicParams;
    WCHAR tszName[MAX_PATH];
} MTQ_DIEFFECTINFOW;

typedef struct MTQ_DIENVELOPE {
    DWORD dwSize;
    DWORD dwAttackLevel;
    DWORD dwAttackTime;
    DWORD dwFadeLevel;
    DWORD dwFadeTime;
} MTQ_DIENVELOPE;

typedef struct MTQ_DICONSTANTFORCE {
    LONG lMagnitude;
} MTQ_DICONSTANTFORCE;

typedef struct MTQ_DIRAMPFORCE {
    LONG lStart;
    LONG lEnd;
} MTQ_DIRAMPFORCE;

typedef struct MTQ_DIPERIODIC {
    DWORD dwMagnitude;
    LONG  lOffset;
    DWORD dwPhase;
    DWORD dwPeriod;
} MTQ_DIPERIODIC;

typedef struct MTQ_DICONDITION {
    LONG  lOffset;
    LONG  lPositiveCoefficient;
    LONG  lNegativeCoefficient;
    DWORD dwPositiveSaturation;
    DWORD dwNegativeSaturation;
    LONG  lDeadBand;
} MTQ_DICONDITION;

typedef struct MTQ_DIEFFECT {
    DWORD           dwSize;
    DWORD           dwFlags;
    DWORD           dwDuration;
    DWORD           dwSamplePeriod;
    DWORD           dwGain;
    DWORD           dwTriggerButton;
    DWORD           dwTriggerRepeatInterval;
    DWORD           cAxes;
    LPDWORD         rgdwAxes;
    LPLONG          rglDirection;
    MTQ_DIENVELOPE *lpEnvelope;
    DWORD           cbTypeSpecificParams;
    LPVOID          lpvTypeSpecificParams;
    DWORD           dwStartDelay;
} MTQ_DIEFFECT;

typedef struct MTQ_DIPROPHEADER {
    DWORD dwSize;
    DWORD dwHeaderSize;
    DWORD dwObj;
    DWORD dwHow;
} MTQ_DIPROPHEADER;

typedef struct MTQ_DIPROPDWORD {
    MTQ_DIPROPHEADER diph;
    DWORD            dwData;
} MTQ_DIPROPDWORD;

typedef BOOL (CALLBACK *MTQ_LPDIENUMDEVICESCALLBACKA)(const MTQ_DIDEVICEINSTANCEA *, LPVOID);
typedef BOOL (CALLBACK *MTQ_LPDIENUMDEVICESCALLBACKW)(const MTQ_DIDEVICEINSTANCEW *, LPVOID);
typedef BOOL (CALLBACK *MTQ_LPDIENUMDEVICEOBJECTSCALLBACKA)(const MTQ_DIDEVICEOBJECTINSTANCEA *, LPVOID);
typedef BOOL (CALLBACK *MTQ_LPDIENUMDEVICEOBJECTSCALLBACKW)(const MTQ_DIDEVICEOBJECTINSTANCEW *, LPVOID);
typedef BOOL (CALLBACK *MTQ_LPDIENUMEFFECTSCALLBACKA)(const MTQ_DIEFFECTINFOA *, LPVOID);
typedef BOOL (CALLBACK *MTQ_LPDIENUMEFFECTSCALLBACKW)(const MTQ_DIEFFECTINFOW *, LPVOID);

/* --------------------------------------------------------------------------
 * Global state & UDP Bridge client
 * -------------------------------------------------------------------------- */

static const char * const g_mtq_signature = MTQ_SIGNATURE_STR;

static CRITICAL_SECTION g_lock;
static BOOL             g_lock_init = FALSE;
static HMODULE          g_self_module = NULL;
static HMODULE          g_real_dinput8 = NULL;
static SOCKET           g_udp_socket = INVALID_SOCKET;
static struct sockaddr_in g_dest_addr;
static uint32_t         g_sequence = 0;
static uint32_t         g_next_effect_id = 1;
static LARGE_INTEGER    g_qpc_freq;

typedef HRESULT (WINAPI *PFN_DirectInput8Create)(HINSTANCE, DWORD, REFIID, LPVOID *, LPUNKNOWN);
typedef HRESULT (WINAPI *PFN_DllCanUnloadNow)(void);
typedef HRESULT (WINAPI *PFN_DllGetClassObject)(REFCLSID, REFIID, LPVOID *);
typedef LPCVOID (WINAPI *PFN_GetdfDIJoystick)(void);

static PFN_DirectInput8Create g_pfn_DirectInput8Create = NULL;
static PFN_DllCanUnloadNow    g_pfn_DllCanUnloadNow    = NULL;
static PFN_DllGetClassObject  g_pfn_DllGetClassObject  = NULL;
static PFN_GetdfDIJoystick    g_pfn_GetdfDIJoystick    = NULL;

static uint64_t mtq_now_us(void) {
    LARGE_INTEGER now;
    if (g_qpc_freq.QuadPart == 0) {
        QueryPerformanceFrequency(&g_qpc_freq);
    }
    if (g_qpc_freq.QuadPart > 0 && QueryPerformanceCounter(&now)) {
        return (uint64_t)((now.QuadPart * 1000000ULL) / (uint64_t)g_qpc_freq.QuadPart);
    }
    return (uint64_t)GetTickCount() * 1000ULL;
}

static void mtq_ensure_socket_locked(void) {
    if (g_udp_socket != INVALID_SOCKET) {
        return;
    }
    WSADATA wsa;
    if (WSAStartup(MAKEWORD(2, 2), &wsa) != 0) {
        return;
    }
    SOCKET s = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    if (s == INVALID_SOCKET) {
        return;
    }
    u_long nonblock = 1;
    ioctlsocket(s, FIONBIO, &nonblock);

    uint16_t port = (uint16_t)MTQ_DEFAULT_PORT;
    char env_buf[32];
    DWORD len = GetEnvironmentVariableA(MTQ_PORT_ENV, env_buf, sizeof(env_buf));
    if (len > 0 && len < sizeof(env_buf)) {
        int parsed = atoi(env_buf);
        if (parsed > 0 && parsed <= 65535) {
            port = (uint16_t)parsed;
        }
    }

    memset(&g_dest_addr, 0, sizeof(g_dest_addr));
    g_dest_addr.sin_family = AF_INET;
    g_dest_addr.sin_port = htons(port);
    g_dest_addr.sin_addr.s_addr = htonl(0x7F000001UL); /* 127.0.0.1 */
    g_udp_socket = s;
}

static void mtq_send_packet(uint16_t type, const void *payload, size_t payload_len) {
    if (!g_lock_init) return;
    EnterCriticalSection(&g_lock);
    mtq_ensure_socket_locked();
    if (g_udp_socket != INVALID_SOCKET) {
        uint8_t buf[256];
        if (sizeof(mtq_header) + payload_len <= sizeof(buf)) {
            mtq_header hdr;
            hdr.magic = MTQ_MAGIC;
            hdr.version = MTQ_VERSION;
            hdr.type = type;
            hdr.sequence = ++g_sequence;
            hdr.process_id = (uint32_t)GetCurrentProcessId();
            hdr.timestamp_us = mtq_now_us();

            memcpy(buf, &hdr, sizeof(hdr));
            if (payload && payload_len > 0) {
                memcpy(buf + sizeof(hdr), payload, payload_len);
            }
            sendto(g_udp_socket, (const char *)buf, (int)(sizeof(hdr) + payload_len), 0,
                   (const struct sockaddr *)&g_dest_addr, sizeof(g_dest_addr));
        }
    }
    LeaveCriticalSection(&g_lock);
}

static void mtq_send_u32(uint16_t type, uint32_t value) {
    mtq_u32_payload p;
    p.value = value;
    mtq_send_packet(type, &p, sizeof(p));
}

static void mtq_load_real_dinput8(void) {
    if (g_real_dinput8 != NULL) return;

    char path[MAX_PATH];
    HMODULE mod = NULL;

    /* 1. Try dinput8_orig.dll next to this DLL */
    if (g_self_module && GetModuleFileNameA(g_self_module, path, MAX_PATH) > 0) {
        char *slash = strrchr(path, '\\');
        if (slash) {
            strcpy(slash + 1, "dinput8_orig.dll");
            mod = LoadLibraryA(path);
        }
    }

    /* 2. Try dinput8_orig.dll in system32 */
    if (!mod && GetSystemDirectoryA(path, MAX_PATH) > 0) {
        strncat(path, "\\dinput8_orig.dll", MAX_PATH - strlen(path) - 1);
        mod = LoadLibraryA(path);
    }

    /* 3. Try system32\dinput8.dll if it isn't our own module */
    if (!mod && GetSystemDirectoryA(path, MAX_PATH) > 0) {
        strncat(path, "\\dinput8.dll", MAX_PATH - strlen(path) - 1);
        HMODULE candidate = LoadLibraryA(path);
        if (candidate && candidate != g_self_module) {
            mod = candidate;
        } else if (candidate == g_self_module) {
            FreeLibrary(candidate);
        }
    }

    if (mod) {
        g_real_dinput8 = mod;
        g_pfn_DirectInput8Create = (PFN_DirectInput8Create)(void *)GetProcAddress(mod, "DirectInput8Create");
        g_pfn_DllCanUnloadNow    = (PFN_DllCanUnloadNow)(void *)GetProcAddress(mod, "DllCanUnloadNow");
        g_pfn_DllGetClassObject  = (PFN_DllGetClassObject)(void *)GetProcAddress(mod, "DllGetClassObject");
        g_pfn_GetdfDIJoystick    = (PFN_GetdfDIJoystick)(void *)GetProcAddress(mod, "GetdfDIJoystick");
    }
}

/* --------------------------------------------------------------------------
 * Supported DirectInput 8 effect catalog
 * -------------------------------------------------------------------------- */

typedef struct MtqEffectCatalogEntry {
    const GUID *guid;
    uint8_t     mtq_type;
    DWORD       di_eff_type;
    const char *name_a;
    const WCHAR *name_w;
} MtqEffectCatalogEntry;

static const MtqEffectCatalogEntry g_effect_catalog[] = {
    { &MTQ_GUID_ConstantForce, MTQ_EFFECT_CONSTANT,      DIEFT_CONSTANTFORCE | DIEFT_FFATTACK | DIEFT_FFFADE | DIEFT_STARTDELAY, "Constant Force", L"Constant Force" },
    { &MTQ_GUID_RampForce,     MTQ_EFFECT_RAMP,          DIEFT_RAMPFORCE     | DIEFT_FFATTACK | DIEFT_FFFADE | DIEFT_STARTDELAY, "Ramp Force",     L"Ramp Force"     },
    { &MTQ_GUID_Square,        MTQ_EFFECT_SQUARE,        DIEFT_PERIODIC      | DIEFT_FFATTACK | DIEFT_FFFADE | DIEFT_STARTDELAY, "Square",         L"Square"         },
    { &MTQ_GUID_Sine,          MTQ_EFFECT_SINE,          DIEFT_PERIODIC      | DIEFT_FFATTACK | DIEFT_FFFADE | DIEFT_STARTDELAY, "Sine",           L"Sine"           },
    { &MTQ_GUID_Triangle,      MTQ_EFFECT_TRIANGLE,      DIEFT_PERIODIC      | DIEFT_FFATTACK | DIEFT_FFFADE | DIEFT_STARTDELAY, "Triangle",       L"Triangle"       },
    { &MTQ_GUID_SawtoothUp,    MTQ_EFFECT_SAWTOOTH_UP,   DIEFT_PERIODIC      | DIEFT_FFATTACK | DIEFT_FFFADE | DIEFT_STARTDELAY, "Sawtooth Up",    L"Sawtooth Up"    },
    { &MTQ_GUID_SawtoothDown,  MTQ_EFFECT_SAWTOOTH_DOWN, DIEFT_PERIODIC      | DIEFT_FFATTACK | DIEFT_FFFADE | DIEFT_STARTDELAY, "Sawtooth Down",  L"Sawtooth Down"  },
    { &MTQ_GUID_Spring,        MTQ_EFFECT_SPRING,        DIEFT_CONDITION     | DIEFT_SATURATION | DIEFT_POSNEGCOEFFICIENTS | DIEFT_POSNEGSATURATION | DIEFT_DEADBAND, "Spring",   L"Spring"   },
    { &MTQ_GUID_Damper,        MTQ_EFFECT_DAMPER,        DIEFT_CONDITION     | DIEFT_SATURATION | DIEFT_POSNEGCOEFFICIENTS | DIEFT_POSNEGSATURATION | DIEFT_DEADBAND, "Damper",   L"Damper"   },
    { &MTQ_GUID_Inertia,       MTQ_EFFECT_INERTIA,       DIEFT_CONDITION     | DIEFT_SATURATION | DIEFT_POSNEGCOEFFICIENTS | DIEFT_POSNEGSATURATION | DIEFT_DEADBAND, "Inertia",  L"Inertia"  },
    { &MTQ_GUID_Friction,      MTQ_EFFECT_FRICTION,      DIEFT_CONDITION     | DIEFT_SATURATION | DIEFT_POSNEGCOEFFICIENTS | DIEFT_POSNEGSATURATION | DIEFT_DEADBAND, "Friction", L"Friction" },
    { &MTQ_GUID_CustomForce,   MTQ_EFFECT_CUSTOM,        DIEFT_CUSTOMFORCE   | DIEFT_FFATTACK | DIEFT_FFFADE | DIEFT_STARTDELAY, "Custom Force",   L"Custom Force"   },
};

static const MtqEffectCatalogEntry *mtq_lookup_effect(REFGUID rguid) {
    if (!rguid) return NULL;
    for (size_t i = 0; i < sizeof(g_effect_catalog) / sizeof(g_effect_catalog[0]); ++i) {
        if (IsEqualGUID(rguid, g_effect_catalog[i].guid)) {
            return &g_effect_catalog[i];
        }
    }
    return NULL;
}

/* --------------------------------------------------------------------------
 * IDirectInputEffect Implementation
 * -------------------------------------------------------------------------- */

typedef struct MtqEffect MtqEffect;

typedef struct MtqEffectVtbl {
    HRESULT (STDMETHODCALLTYPE *QueryInterface)(MtqEffect *This, REFIID riid, LPVOID *ppvObj);
    ULONG   (STDMETHODCALLTYPE *AddRef)(MtqEffect *This);
    ULONG   (STDMETHODCALLTYPE *Release)(MtqEffect *This);
    HRESULT (STDMETHODCALLTYPE *Initialize)(MtqEffect *This, HINSTANCE hinst, DWORD dwVersion, REFGUID rguid);
    HRESULT (STDMETHODCALLTYPE *GetEffectGuid)(MtqEffect *This, LPGUID pguid);
    HRESULT (STDMETHODCALLTYPE *GetParameters)(MtqEffect *This, MTQ_DIEFFECT *peff, DWORD dwFlags);
    HRESULT (STDMETHODCALLTYPE *SetParameters)(MtqEffect *This, const MTQ_DIEFFECT *peff, DWORD dwFlags);
    HRESULT (STDMETHODCALLTYPE *Start)(MtqEffect *This, DWORD dwIterations, DWORD dwFlags);
    HRESULT (STDMETHODCALLTYPE *Stop)(MtqEffect *This);
    HRESULT (STDMETHODCALLTYPE *GetEffectStatus)(MtqEffect *This, LPDWORD pdwFlags);
    HRESULT (STDMETHODCALLTYPE *Download)(MtqEffect *This);
    HRESULT (STDMETHODCALLTYPE *Unload)(MtqEffect *This);
    HRESULT (STDMETHODCALLTYPE *Escape)(MtqEffect *This, LPVOID pesc);
} MtqEffectVtbl;

struct MtqEffect {
    const MtqEffectVtbl *lpVtbl;
    LONG                 ref_count;
    GUID                 guid;
    mtq_effect_set       wire;
    BOOL                 playing;
};

static float mtq_compute_axis_projection(const MTQ_DIEFFECT *peff) {
    if (!peff || !peff->rglDirection || peff->cAxes == 0) {
        return 1.0f;
    }
    if (peff->dwFlags & DIEFF_CARTESIAN) {
        LONG x = peff->rglDirection[0];
        LONG y = (peff->cAxes > 1) ? peff->rglDirection[1] : 0;
        if (x == 0 && y == 0) return 1.0f;
        double len = hypot((double)x, (double)y);
        return len > 0.0 ? (float)((double)x / len) : 1.0f;
    }
    if ((peff->dwFlags & DIEFF_POLAR) || (peff->dwFlags & DIEFF_SPHERICAL)) {
        /* Polar: hundredths of a degree clockwise from (0, -1) north; 9000 = +X (east) */
        double deg = (double)peff->rglDirection[0] / 100.0;
        double rad = deg * (3.14159265358979323846 / 180.0);
        if (peff->dwFlags & DIEFF_POLAR) {
            return (float)sin(rad);
        } else {
            return (float)cos(rad);
        }
    }
    return (peff->rglDirection[0] < 0) ? -1.0f : 1.0f;
}

static void mtq_apply_dieffect(MtqEffect *eff, const MTQ_DIEFFECT *peff, DWORD dwFlags) {
    if (!peff) return;

    if ((dwFlags & DIEP_DURATION) || dwFlags == 0) {
        eff->wire.duration_us = peff->dwDuration;
    }
    if ((dwFlags & DIEP_SAMPLEPERIOD) || dwFlags == 0) {
        eff->wire.sample_period_us = peff->dwSamplePeriod;
    }
    if ((dwFlags & DIEP_GAIN) || dwFlags == 0) {
        eff->wire.gain = peff->dwGain <= 10000 ? peff->dwGain : 10000;
    }
    if ((dwFlags & DIEP_STARTDELAY) || dwFlags == 0) {
        eff->wire.start_delay_us = peff->dwStartDelay;
    }
    if ((dwFlags & DIEP_DIRECTION) || dwFlags == 0) {
        eff->wire.axis_projection = mtq_compute_axis_projection(peff);
    }
    if ((dwFlags & DIEP_ENVELOPE) || dwFlags == 0) {
        if (peff->lpEnvelope) {
            eff->wire.flags |= MTQ_EFFECT_FLAG_HAS_ENVELOPE;
            eff->wire.env_attack_level   = peff->lpEnvelope->dwAttackLevel;
            eff->wire.env_attack_time_us = peff->lpEnvelope->dwAttackTime;
            eff->wire.env_fade_level     = peff->lpEnvelope->dwFadeLevel;
            eff->wire.env_fade_time_us   = peff->lpEnvelope->dwFadeTime;
        } else {
            eff->wire.flags &= (uint8_t)~MTQ_EFFECT_FLAG_HAS_ENVELOPE;
        }
    }
    if (((dwFlags & DIEP_TYPESPECIFICPARAMS) || dwFlags == 0) && peff->lpvTypeSpecificParams) {
        switch (eff->wire.effect_type) {
        case MTQ_EFFECT_CONSTANT:
            if (peff->cbTypeSpecificParams >= sizeof(MTQ_DICONSTANTFORCE)) {
                const MTQ_DICONSTANTFORCE *cf = (const MTQ_DICONSTANTFORCE *)peff->lpvTypeSpecificParams;
                eff->wire.constant_magnitude = cf->lMagnitude;
            }
            break;
        case MTQ_EFFECT_RAMP:
            if (peff->cbTypeSpecificParams >= sizeof(MTQ_DIRAMPFORCE)) {
                const MTQ_DIRAMPFORCE *rf = (const MTQ_DIRAMPFORCE *)peff->lpvTypeSpecificParams;
                eff->wire.ramp_start = rf->lStart;
                eff->wire.ramp_end   = rf->lEnd;
            }
            break;
        case MTQ_EFFECT_SQUARE:
        case MTQ_EFFECT_SINE:
        case MTQ_EFFECT_TRIANGLE:
        case MTQ_EFFECT_SAWTOOTH_UP:
        case MTQ_EFFECT_SAWTOOTH_DOWN:
            if (peff->cbTypeSpecificParams >= sizeof(MTQ_DIPERIODIC)) {
                const MTQ_DIPERIODIC *pf = (const MTQ_DIPERIODIC *)peff->lpvTypeSpecificParams;
                eff->wire.periodic_magnitude = pf->dwMagnitude;
                eff->wire.periodic_offset    = pf->lOffset;
                eff->wire.periodic_phase     = pf->dwPhase;
                eff->wire.periodic_period_us = pf->dwPeriod;
            }
            break;
        case MTQ_EFFECT_SPRING:
        case MTQ_EFFECT_DAMPER:
        case MTQ_EFFECT_INERTIA:
        case MTQ_EFFECT_FRICTION:
            if (peff->cbTypeSpecificParams >= sizeof(MTQ_DICONDITION)) {
                const MTQ_DICONDITION *cond = (const MTQ_DICONDITION *)peff->lpvTypeSpecificParams;
                eff->wire.cond_offset                = cond->lOffset;
                eff->wire.cond_positive_coefficient  = cond->lPositiveCoefficient;
                eff->wire.cond_negative_coefficient  = cond->lNegativeCoefficient;
                eff->wire.cond_positive_saturation   = cond->dwPositiveSaturation;
                eff->wire.cond_negative_saturation   = cond->dwNegativeSaturation;
                eff->wire.cond_dead_band             = cond->lDeadBand;
            }
            break;
        default:
            break;
        }
    }

    eff->wire.flags &= (uint8_t)~(MTQ_EFFECT_FLAG_START | MTQ_EFFECT_FLAG_NORESTART);
    if (dwFlags & DIEP_START) {
        eff->wire.flags |= MTQ_EFFECT_FLAG_START;
        eff->playing = TRUE;
    }
    if (dwFlags & DIEP_NORESTART) {
        eff->wire.flags |= MTQ_EFFECT_FLAG_NORESTART;
    }
}

static HRESULT STDMETHODCALLTYPE MtqEffect_QueryInterface(MtqEffect *This, REFIID riid, LPVOID *ppvObj) {
    if (!ppvObj) return E_POINTER;
    if (IsEqualIID(riid, &IID_IUnknown) || IsEqualIID(riid, &MTQ_IID_IDirectInputEffect)) {
        *ppvObj = This;
        InterlockedIncrement(&This->ref_count);
        return S_OK;
    }
    *ppvObj = NULL;
    return E_NOINTERFACE;
}

static ULONG STDMETHODCALLTYPE MtqEffect_AddRef(MtqEffect *This) {
    return (ULONG)InterlockedIncrement(&This->ref_count);
}

static ULONG STDMETHODCALLTYPE MtqEffect_Release(MtqEffect *This) {
    LONG ref = InterlockedDecrement(&This->ref_count);
    if (ref == 0) {
        mtq_effect_ref msg;
        msg.effect_id = This->wire.effect_id;
        mtq_send_packet(MTQ_MSG_EFFECT_UNLOAD, &msg, sizeof(msg));
        HeapFree(GetProcessHeap(), 0, This);
    }
    return (ULONG)ref;
}

static HRESULT STDMETHODCALLTYPE MtqEffect_Initialize(MtqEffect *This, HINSTANCE hinst, DWORD dwVersion, REFGUID rguid) {
    return DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqEffect_GetEffectGuid(MtqEffect *This, LPGUID pguid) {
    if (!pguid) return DIERR_INVALIDPARAM;
    *pguid = This->guid;
    return DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqEffect_GetParameters(MtqEffect *This, MTQ_DIEFFECT *peff, DWORD dwFlags) {
    if (!peff) return DIERR_INVALIDPARAM;
    if (dwFlags & DIEP_DURATION)     peff->dwDuration     = This->wire.duration_us;
    if (dwFlags & DIEP_SAMPLEPERIOD) peff->dwSamplePeriod = This->wire.sample_period_us;
    if (dwFlags & DIEP_GAIN)         peff->dwGain         = This->wire.gain;
    if (dwFlags & DIEP_STARTDELAY)   peff->dwStartDelay   = This->wire.start_delay_us;
    return DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqEffect_SetParameters(MtqEffect *This, const MTQ_DIEFFECT *peff, DWORD dwFlags) {
    if (!peff) return DIERR_INVALIDPARAM;
    mtq_apply_dieffect(This, peff, dwFlags);
    if (!(dwFlags & DIEP_NODOWNLOAD)) {
        mtq_send_packet(MTQ_MSG_EFFECT_SET, &This->wire, sizeof(This->wire));
    }
    return DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqEffect_Start(MtqEffect *This, DWORD dwIterations, DWORD dwFlags) {
    This->playing = TRUE;
    This->wire.iterations = dwIterations == 0 ? 1 : dwIterations;
    mtq_effect_start msg;
    msg.effect_id  = This->wire.effect_id;
    msg.iterations = This->wire.iterations;
    msg.flags      = (dwFlags & DIES_SOLO) ? MTQ_START_FLAG_SOLO : 0;
    mtq_send_packet(MTQ_MSG_EFFECT_START, &msg, sizeof(msg));
    return DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqEffect_Stop(MtqEffect *This) {
    This->playing = FALSE;
    mtq_effect_ref msg;
    msg.effect_id = This->wire.effect_id;
    mtq_send_packet(MTQ_MSG_EFFECT_STOP, &msg, sizeof(msg));
    return DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqEffect_GetEffectStatus(MtqEffect *This, LPDWORD pdwFlags) {
    if (!pdwFlags) return DIERR_INVALIDPARAM;
    *pdwFlags = This->playing ? DIEGES_PLAYING : 0;
    return DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqEffect_Download(MtqEffect *This) {
    mtq_send_packet(MTQ_MSG_EFFECT_SET, &This->wire, sizeof(This->wire));
    return DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqEffect_Unload(MtqEffect *This) {
    This->playing = FALSE;
    mtq_effect_ref msg;
    msg.effect_id = This->wire.effect_id;
    mtq_send_packet(MTQ_MSG_EFFECT_UNLOAD, &msg, sizeof(msg));
    return DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqEffect_Escape(MtqEffect *This, LPVOID pesc) {
    return DIERR_UNSUPPORTED;
}

static const MtqEffectVtbl g_mtq_effect_vtbl = {
    MtqEffect_QueryInterface,
    MtqEffect_AddRef,
    MtqEffect_Release,
    MtqEffect_Initialize,
    MtqEffect_GetEffectGuid,
    MtqEffect_GetParameters,
    MtqEffect_SetParameters,
    MtqEffect_Start,
    MtqEffect_Stop,
    MtqEffect_GetEffectStatus,
    MtqEffect_Download,
    MtqEffect_Unload,
    MtqEffect_Escape
};

/* --------------------------------------------------------------------------
 * IDirectInputDevice8A / IDirectInputDevice8W Proxy Wrapper
 * -------------------------------------------------------------------------- */

typedef struct MtqDevice MtqDevice;

typedef struct MtqDeviceVtbl {
    /* IUnknown */
    HRESULT (STDMETHODCALLTYPE *QueryInterface)(MtqDevice *This, REFIID riid, LPVOID *ppvObj);
    ULONG   (STDMETHODCALLTYPE *AddRef)(MtqDevice *This);
    ULONG   (STDMETHODCALLTYPE *Release)(MtqDevice *This);
    /* IDirectInputDevice8 (32 methods total including IUnknown) */
    HRESULT (STDMETHODCALLTYPE *GetCapabilities)(MtqDevice *This, MTQ_DIDEVCAPS *lpDIDevCaps);
    HRESULT (STDMETHODCALLTYPE *EnumObjects)(MtqDevice *This, LPVOID lpCallback, LPVOID pvRef, DWORD dwFlags);
    HRESULT (STDMETHODCALLTYPE *GetProperty)(MtqDevice *This, REFGUID rguidProp, MTQ_DIPROPHEADER *pdiph);
    HRESULT (STDMETHODCALLTYPE *SetProperty)(MtqDevice *This, REFGUID rguidProp, const MTQ_DIPROPHEADER *pdiph);
    HRESULT (STDMETHODCALLTYPE *Acquire)(MtqDevice *This);
    HRESULT (STDMETHODCALLTYPE *Unacquire)(MtqDevice *This);
    HRESULT (STDMETHODCALLTYPE *GetDeviceState)(MtqDevice *This, DWORD cbData, LPVOID lpvData);
    HRESULT (STDMETHODCALLTYPE *GetDeviceData)(MtqDevice *This, DWORD cbObjectData, LPVOID rgdod, LPDWORD pdwInOut, DWORD dwFlags);
    HRESULT (STDMETHODCALLTYPE *SetDataFormat)(MtqDevice *This, LPCVOID lpdf);
    HRESULT (STDMETHODCALLTYPE *SetEventNotification)(MtqDevice *This, HANDLE hEvent);
    HRESULT (STDMETHODCALLTYPE *SetCooperativeLevel)(MtqDevice *This, HWND hwnd, DWORD dwFlags);
    HRESULT (STDMETHODCALLTYPE *GetObjectInfo)(MtqDevice *This, LPVOID pdidoi, DWORD dwObj, DWORD dwHow);
    HRESULT (STDMETHODCALLTYPE *GetDeviceInfo)(MtqDevice *This, LPVOID pdidi);
    HRESULT (STDMETHODCALLTYPE *RunControlPanel)(MtqDevice *This, HWND hwndOwner, DWORD dwFlags);
    HRESULT (STDMETHODCALLTYPE *Initialize)(MtqDevice *This, HINSTANCE hinst, DWORD dwVersion, REFGUID rguid);
    HRESULT (STDMETHODCALLTYPE *CreateEffect)(MtqDevice *This, REFGUID rguid, const MTQ_DIEFFECT *lpeff, LPVOID *ppdeff, LPUNKNOWN punkOuter);
    HRESULT (STDMETHODCALLTYPE *EnumEffects)(MtqDevice *This, LPVOID lpCallback, LPVOID pvRef, DWORD dwEffType);
    HRESULT (STDMETHODCALLTYPE *GetEffectInfo)(MtqDevice *This, LPVOID pdei, REFGUID rguid);
    HRESULT (STDMETHODCALLTYPE *GetForceFeedbackState)(MtqDevice *This, LPDWORD pdwOut);
    HRESULT (STDMETHODCALLTYPE *SendForceFeedbackCommand)(MtqDevice *This, DWORD dwFlags);
    HRESULT (STDMETHODCALLTYPE *EnumCreatedEffectObjects)(MtqDevice *This, LPVOID lpCallback, LPVOID pvRef, DWORD fl);
    HRESULT (STDMETHODCALLTYPE *Escape)(MtqDevice *This, LPVOID pesc);
    HRESULT (STDMETHODCALLTYPE *Poll)(MtqDevice *This);
    HRESULT (STDMETHODCALLTYPE *SendDeviceData)(MtqDevice *This, DWORD cbObjectData, LPCVOID rgdod, LPDWORD pdwInOut, DWORD fl);
    HRESULT (STDMETHODCALLTYPE *EnumEffectsInFile)(MtqDevice *This, LPCVOID lpszFileName, LPVOID pec, LPVOID pvRef, DWORD dwFlags);
    HRESULT (STDMETHODCALLTYPE *WriteEffectToFile)(MtqDevice *This, LPCVOID lpszFileName, DWORD dwEntries, LPVOID rgDiFileEft, DWORD dwFlags);
    HRESULT (STDMETHODCALLTYPE *BuildActionMap)(MtqDevice *This, LPVOID lpdiaf, LPCVOID lpszUserName, DWORD dwFlags);
    HRESULT (STDMETHODCALLTYPE *SetActionMap)(MtqDevice *This, LPVOID lpdiActionFormat, LPCVOID lptszUserName, DWORD dwFlags);
    HRESULT (STDMETHODCALLTYPE *GetImageInfo)(MtqDevice *This, LPVOID lpdiDevImageInfoHeader);
} MtqDeviceVtbl;

struct MtqDevice {
    const MtqDeviceVtbl *lpVtbl;
    LONG                 ref_count;
    MtqDevice           *real_dev;
    BOOL                 is_wide;
    DWORD                ff_state;
    BOOL                 hello_sent;
};

static void mtq_send_hello_once(MtqDevice *This) {
    if (This->hello_sent) return;
    This->hello_sent = TRUE;

    mtq_hello hello;
    memset(&hello, 0, sizeof(hello));
    hello.proxy_version = MTQ_PROXY_VERSION;
    hello.proxy_flags   = (sizeof(void *) == 8 ? MTQ_HELLO_FLAG_64BIT : 0)
                        | (This->is_wide ? MTQ_HELLO_FLAG_WIDE_API : 0);

    char exe_path[MAX_PATH];
    if (GetModuleFileNameA(NULL, exe_path, MAX_PATH) > 0) {
        const char *base = strrchr(exe_path, '\\');
        snprintf(hello.exe_name, sizeof(hello.exe_name), "%.63s", base ? base + 1 : exe_path);
    } else {
        snprintf(hello.exe_name, sizeof(hello.exe_name), "F1_25.exe");
    }

    if (This->real_dev) {
        if (!This->is_wide) {
            MTQ_DIDEVICEINSTANCEA inst;
            memset(&inst, 0, sizeof(inst));
            inst.dwSize = sizeof(inst);
            if (SUCCEEDED(This->real_dev->lpVtbl->GetDeviceInfo(This->real_dev, &inst))) {
                hello.vendor_id  = (uint16_t)(inst.guidProduct.Data1 & 0xFFFF);
                hello.product_id = (uint16_t)((inst.guidProduct.Data1 >> 16) & 0xFFFF);
                snprintf(hello.device_name, sizeof(hello.device_name), "%.63s", inst.tszProductName);
            }
        } else {
            MTQ_DIDEVICEINSTANCEW instw;
            memset(&instw, 0, sizeof(instw));
            instw.dwSize = sizeof(instw);
            if (SUCCEEDED(This->real_dev->lpVtbl->GetDeviceInfo(This->real_dev, &instw))) {
                hello.vendor_id  = (uint16_t)(instw.guidProduct.Data1 & 0xFFFF);
                hello.product_id = (uint16_t)((instw.guidProduct.Data1 >> 16) & 0xFFFF);
                WideCharToMultiByte(CP_UTF8, 0, instw.tszProductName, -1,
                                    hello.device_name, (int)sizeof(hello.device_name) - 1, NULL, NULL);
            }
        }
    }
    if (hello.device_name[0] == '\0') {
        strncpy(hello.device_name, "MacTorq DirectInput Wheel", sizeof(hello.device_name) - 1);
    }

    mtq_send_packet(MTQ_MSG_HELLO, &hello, sizeof(hello));
}

static HRESULT STDMETHODCALLTYPE MtqDevice_QueryInterface(MtqDevice *This, REFIID riid, LPVOID *ppvObj) {
    if (!ppvObj) return E_POINTER;
    if (IsEqualIID(riid, &IID_IUnknown) ||
        IsEqualIID(riid, &MTQ_IID_IDirectInputDevice8A) ||
        IsEqualIID(riid, &MTQ_IID_IDirectInputDevice8W)) {
        *ppvObj = This;
        InterlockedIncrement(&This->ref_count);
        return S_OK;
    }
    return This->real_dev ? This->real_dev->lpVtbl->QueryInterface(This->real_dev, riid, ppvObj) : E_NOINTERFACE;
}

static ULONG STDMETHODCALLTYPE MtqDevice_AddRef(MtqDevice *This) {
    return (ULONG)InterlockedIncrement(&This->ref_count);
}

static ULONG STDMETHODCALLTYPE MtqDevice_Release(MtqDevice *This) {
    LONG ref = InterlockedDecrement(&This->ref_count);
    if (ref == 0) {
        if (This->hello_sent) {
            mtq_send_packet(MTQ_MSG_GOODBYE, NULL, 0);
        }
        if (This->real_dev) {
            This->real_dev->lpVtbl->Release(This->real_dev);
        }
        HeapFree(GetProcessHeap(), 0, This);
    }
    return (ULONG)ref;
}

static HRESULT STDMETHODCALLTYPE MtqDevice_GetCapabilities(MtqDevice *This, MTQ_DIDEVCAPS *lpDIDevCaps) {
    HRESULT hr = This->real_dev ? This->real_dev->lpVtbl->GetCapabilities(This->real_dev, lpDIDevCaps) : DI_OK;
    if (SUCCEEDED(hr) && lpDIDevCaps) {
        lpDIDevCaps->dwFlags |= DIDC_ATTACHED | DIDC_FORCEFEEDBACK | DIDC_FFATTACK | DIDC_FFFADE
                              | DIDC_SATURATION | DIDC_POSNEGCOEFFICIENTS | DIDC_POSNEGSATURATION
                              | DIDC_DEADBAND | DIDC_STARTDELAY;
        if (lpDIDevCaps->dwFFSamplePeriod == 0)      lpDIDevCaps->dwFFSamplePeriod = 1000;
        if (lpDIDevCaps->dwFFMinTimeResolution == 0) lpDIDevCaps->dwFFMinTimeResolution = 1000;
        if (lpDIDevCaps->dwFFDriverVersion == 0)     lpDIDevCaps->dwFFDriverVersion = 0x0100;
    }
    return hr;
}

typedef struct MtqEnumObjectsCtxA {
    MTQ_LPDIENUMDEVICEOBJECTSCALLBACKA cb;
    LPVOID pvRef;
} MtqEnumObjectsCtxA;

typedef struct MtqEnumObjectsCtxW {
    MTQ_LPDIENUMDEVICEOBJECTSCALLBACKW cb;
    LPVOID pvRef;
} MtqEnumObjectsCtxW;

static BOOL CALLBACK mtq_enum_objects_thunk_a(const MTQ_DIDEVICEOBJECTINSTANCEA *inst, LPVOID ref) {
    MtqEnumObjectsCtxA *ctx = (MtqEnumObjectsCtxA *)ref;
    MTQ_DIDEVICEOBJECTINSTANCEA copy = *inst;
    if ((copy.dwType & DIDFT_AXIS) || IsEqualGUID(&copy.guidType, &MTQ_GUID_XAxis)) {
        copy.dwFlags |= DIDOI_FFACTUATOR;
        copy.dwType  |= DIDFT_FFACTUATOR;
        if (copy.dwFFMaxForce == 0)        copy.dwFFMaxForce = 10000;
        if (copy.dwFFForceResolution == 0) copy.dwFFForceResolution = 10000;
    }
    return ctx->cb(&copy, ctx->pvRef);
}

static BOOL CALLBACK mtq_enum_objects_thunk_w(const MTQ_DIDEVICEOBJECTINSTANCEW *inst, LPVOID ref) {
    MtqEnumObjectsCtxW *ctx = (MtqEnumObjectsCtxW *)ref;
    MTQ_DIDEVICEOBJECTINSTANCEW copy = *inst;
    if ((copy.dwType & DIDFT_AXIS) || IsEqualGUID(&copy.guidType, &MTQ_GUID_XAxis)) {
        copy.dwFlags |= DIDOI_FFACTUATOR;
        copy.dwType  |= DIDFT_FFACTUATOR;
        if (copy.dwFFMaxForce == 0)        copy.dwFFMaxForce = 10000;
        if (copy.dwFFForceResolution == 0) copy.dwFFForceResolution = 10000;
    }
    return ctx->cb(&copy, ctx->pvRef);
}

static HRESULT STDMETHODCALLTYPE MtqDevice_EnumObjects(MtqDevice *This, LPVOID lpCallback, LPVOID pvRef, DWORD dwFlags) {
    if (!This->real_dev || !lpCallback) return DIERR_INVALIDPARAM;
    /* Strip DIDFT_FFACTUATOR filter so Wine's non-FFB axes are still returned and upgraded */
    DWORD realFlags = dwFlags & ~(DWORD)DIDFT_FFACTUATOR;
    if (!This->is_wide) {
        MtqEnumObjectsCtxA ctx = { (MTQ_LPDIENUMDEVICEOBJECTSCALLBACKA)lpCallback, pvRef };
        return This->real_dev->lpVtbl->EnumObjects(This->real_dev, (LPVOID)mtq_enum_objects_thunk_a, &ctx, realFlags);
    } else {
        MtqEnumObjectsCtxW ctx = { (MTQ_LPDIENUMDEVICEOBJECTSCALLBACKW)lpCallback, pvRef };
        return This->real_dev->lpVtbl->EnumObjects(This->real_dev, (LPVOID)mtq_enum_objects_thunk_w, &ctx, realFlags);
    }
}

static HRESULT STDMETHODCALLTYPE MtqDevice_GetProperty(MtqDevice *This, REFGUID rguidProp, MTQ_DIPROPHEADER *pdiph) {
    return This->real_dev ? This->real_dev->lpVtbl->GetProperty(This->real_dev, rguidProp, pdiph) : DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqDevice_SetProperty(MtqDevice *This, REFGUID rguidProp, const MTQ_DIPROPHEADER *pdiph) {
    uintptr_t prop_id = (uintptr_t)rguidProp;
    if (pdiph && pdiph->dwSize >= sizeof(MTQ_DIPROPDWORD)) {
        const MTQ_DIPROPDWORD *pdw = (const MTQ_DIPROPDWORD *)pdiph;
        if (prop_id == MTQ_DIPROP_FFGAIN_ID) {
            mtq_send_hello_once(This);
            mtq_send_u32(MTQ_MSG_DEVICE_GAIN, pdw->dwData <= 10000 ? pdw->dwData : 10000);
            return DI_OK;
        }
        if (prop_id == MTQ_DIPROP_AUTOCENTER_ID) {
            mtq_send_hello_once(This);
            mtq_send_u32(MTQ_MSG_AUTOCENTER, pdw->dwData ? 1u : 0u);
            return DI_OK;
        }
    }
    return This->real_dev ? This->real_dev->lpVtbl->SetProperty(This->real_dev, rguidProp, pdiph) : DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqDevice_Acquire(MtqDevice *This) {
    mtq_send_hello_once(This);
    return This->real_dev ? This->real_dev->lpVtbl->Acquire(This->real_dev) : DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqDevice_Unacquire(MtqDevice *This) {
    return This->real_dev ? This->real_dev->lpVtbl->Unacquire(This->real_dev) : DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqDevice_GetDeviceState(MtqDevice *This, DWORD cbData, LPVOID lpvData) {
    return This->real_dev ? This->real_dev->lpVtbl->GetDeviceState(This->real_dev, cbData, lpvData) : DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqDevice_GetDeviceData(MtqDevice *This, DWORD cbObjectData, LPVOID rgdod, LPDWORD pdwInOut, DWORD dwFlags) {
    return This->real_dev ? This->real_dev->lpVtbl->GetDeviceData(This->real_dev, cbObjectData, rgdod, pdwInOut, dwFlags) : DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqDevice_SetDataFormat(MtqDevice *This, LPCVOID lpdf) {
    return This->real_dev ? This->real_dev->lpVtbl->SetDataFormat(This->real_dev, lpdf) : DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqDevice_SetEventNotification(MtqDevice *This, HANDLE hEvent) {
    return This->real_dev ? This->real_dev->lpVtbl->SetEventNotification(This->real_dev, hEvent) : DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqDevice_SetCooperativeLevel(MtqDevice *This, HWND hwnd, DWORD dwFlags) {
    return This->real_dev ? This->real_dev->lpVtbl->SetCooperativeLevel(This->real_dev, hwnd, dwFlags) : DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqDevice_GetObjectInfo(MtqDevice *This, LPVOID pdidoi, DWORD dwObj, DWORD dwHow) {
    return This->real_dev ? This->real_dev->lpVtbl->GetObjectInfo(This->real_dev, pdidoi, dwObj, dwHow) : DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqDevice_GetDeviceInfo(MtqDevice *This, LPVOID pdidi) {
    return This->real_dev ? This->real_dev->lpVtbl->GetDeviceInfo(This->real_dev, pdidi) : DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqDevice_RunControlPanel(MtqDevice *This, HWND hwndOwner, DWORD dwFlags) {
    return This->real_dev ? This->real_dev->lpVtbl->RunControlPanel(This->real_dev, hwndOwner, dwFlags) : DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqDevice_Initialize(MtqDevice *This, HINSTANCE hinst, DWORD dwVersion, REFGUID rguid) {
    return This->real_dev ? This->real_dev->lpVtbl->Initialize(This->real_dev, hinst, dwVersion, rguid) : DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqDevice_CreateEffect(
    MtqDevice *This, REFGUID rguid, const MTQ_DIEFFECT *lpeff, LPVOID *ppdeff, LPUNKNOWN punkOuter
) {
    if (!ppdeff) return E_POINTER;
    *ppdeff = NULL;
    const MtqEffectCatalogEntry *cat = mtq_lookup_effect(rguid);
    if (!cat) {
        return DIERR_UNSUPPORTED;
    }

    MtqEffect *eff = (MtqEffect *)HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY, sizeof(MtqEffect));
    if (!eff) return DIERR_OUTOFMEMORY;

    eff->lpVtbl    = &g_mtq_effect_vtbl;
    eff->ref_count = 1;
    eff->guid      = *cat->guid;

    EnterCriticalSection(&g_lock);
    uint32_t id = g_next_effect_id++;
    if (g_next_effect_id == 0) g_next_effect_id = 1;
    LeaveCriticalSection(&g_lock);

    eff->wire.effect_id                = id;
    eff->wire.effect_type              = cat->mtq_type;
    eff->wire.gain                     = 10000;
    eff->wire.duration_us              = MTQ_INFINITE;
    eff->wire.axis_projection          = 1.0f;
    eff->wire.cond_positive_saturation = 10000;
    eff->wire.cond_negative_saturation = 10000;
    eff->wire.iterations               = 1;

    if (lpeff) {
        mtq_apply_dieffect(eff, lpeff, 0);
    }

    mtq_send_hello_once(This);
    mtq_send_packet(MTQ_MSG_EFFECT_SET, &eff->wire, sizeof(eff->wire));

    *ppdeff = eff;
    return DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqDevice_EnumEffects(MtqDevice *This, LPVOID lpCallback, LPVOID pvRef, DWORD dwEffType) {
    if (!lpCallback) return DIERR_INVALIDPARAM;
    DWORD typeMask = dwEffType & 0xFF;
    for (size_t i = 0; i < sizeof(g_effect_catalog) / sizeof(g_effect_catalog[0]); ++i) {
        const MtqEffectCatalogEntry *e = &g_effect_catalog[i];
        if (typeMask != DIEFT_ALL && (e->di_eff_type & 0xFF) != typeMask) {
            continue;
        }
        if (!This->is_wide) {
            MTQ_DIEFFECTINFOA info;
            memset(&info, 0, sizeof(info));
            info.dwSize          = sizeof(info);
            info.guid            = *e->guid;
            info.dwEffType       = e->di_eff_type;
            info.dwStaticParams  = DIEP_DURATION | DIEP_SAMPLEPERIOD | DIEP_GAIN | DIEP_DIRECTION | DIEP_ENVELOPE | DIEP_TYPESPECIFICPARAMS | DIEP_STARTDELAY;
            info.dwDynamicParams = info.dwStaticParams;
            strncpy(info.tszName, e->name_a, MAX_PATH - 1);
            MTQ_LPDIENUMEFFECTSCALLBACKA cb = (MTQ_LPDIENUMEFFECTSCALLBACKA)lpCallback;
            if (cb(&info, pvRef) == DIENUM_STOP) break;
        } else {
            MTQ_DIEFFECTINFOW infow;
            memset(&infow, 0, sizeof(infow));
            infow.dwSize          = sizeof(infow);
            infow.guid            = *e->guid;
            infow.dwEffType       = e->di_eff_type;
            infow.dwStaticParams  = DIEP_DURATION | DIEP_SAMPLEPERIOD | DIEP_GAIN | DIEP_DIRECTION | DIEP_ENVELOPE | DIEP_TYPESPECIFICPARAMS | DIEP_STARTDELAY;
            infow.dwDynamicParams = infow.dwStaticParams;
            wcsncpy(infow.tszName, e->name_w, MAX_PATH - 1);
            MTQ_LPDIENUMEFFECTSCALLBACKW cbw = (MTQ_LPDIENUMEFFECTSCALLBACKW)lpCallback;
            if (cbw(&infow, pvRef) == DIENUM_STOP) break;
        }
    }
    return DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqDevice_GetEffectInfo(MtqDevice *This, LPVOID pdei, REFGUID rguid) {
    if (!pdei || !rguid) return DIERR_INVALIDPARAM;
    const MtqEffectCatalogEntry *e = mtq_lookup_effect(rguid);
    if (!e) return DIERR_INVALIDPARAM;

    if (!This->is_wide) {
        MTQ_DIEFFECTINFOA *info = (MTQ_DIEFFECTINFOA *)pdei;
        info->guid            = *e->guid;
        info->dwEffType       = e->di_eff_type;
        info->dwStaticParams  = DIEP_DURATION | DIEP_SAMPLEPERIOD | DIEP_GAIN | DIEP_DIRECTION | DIEP_ENVELOPE | DIEP_TYPESPECIFICPARAMS | DIEP_STARTDELAY;
        info->dwDynamicParams = info->dwStaticParams;
        strncpy(info->tszName, e->name_a, MAX_PATH - 1);
    } else {
        MTQ_DIEFFECTINFOW *infow = (MTQ_DIEFFECTINFOW *)pdei;
        infow->guid            = *e->guid;
        infow->dwEffType       = e->di_eff_type;
        infow->dwStaticParams  = DIEP_DURATION | DIEP_SAMPLEPERIOD | DIEP_GAIN | DIEP_DIRECTION | DIEP_ENVELOPE | DIEP_TYPESPECIFICPARAMS | DIEP_STARTDELAY;
        infow->dwDynamicParams = infow->dwStaticParams;
        wcsncpy(infow->tszName, e->name_w, MAX_PATH - 1);
    }
    return DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqDevice_GetForceFeedbackState(MtqDevice *This, LPDWORD pdwOut) {
    if (!pdwOut) return DIERR_INVALIDPARAM;
    *pdwOut = This->ff_state;
    return DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqDevice_SendForceFeedbackCommand(MtqDevice *This, DWORD dwFlags) {
    mtq_send_hello_once(This);
    if (dwFlags & DISFFC_RESET) {
        This->ff_state = DIGFFS_STOPPED | DIGFFS_EMPTY | DIGFFS_ACTUATORSON;
        mtq_send_u32(MTQ_MSG_DEVICE_COMMAND, MTQ_CMD_RESET);
    }
    if (dwFlags & DISFFC_STOPALL) {
        This->ff_state |= DIGFFS_STOPPED;
        mtq_send_u32(MTQ_MSG_DEVICE_COMMAND, MTQ_CMD_STOP_ALL);
    }
    if (dwFlags & DISFFC_PAUSE) {
        This->ff_state |= DIGFFS_PAUSED;
        mtq_send_u32(MTQ_MSG_DEVICE_COMMAND, MTQ_CMD_PAUSE);
    }
    if (dwFlags & DISFFC_CONTINUE) {
        This->ff_state &= ~(DWORD)DIGFFS_PAUSED;
        mtq_send_u32(MTQ_MSG_DEVICE_COMMAND, MTQ_CMD_CONTINUE);
    }
    if (dwFlags & DISFFC_SETACTUATORSON) {
        This->ff_state = (This->ff_state & ~(DWORD)DIGFFS_ACTUATORSOFF) | DIGFFS_ACTUATORSON;
        mtq_send_u32(MTQ_MSG_DEVICE_COMMAND, MTQ_CMD_ACTUATORS_ON);
    }
    if (dwFlags & DISFFC_SETACTUATORSOFF) {
        This->ff_state = (This->ff_state & ~(DWORD)DIGFFS_ACTUATORSON) | DIGFFS_ACTUATORSOFF;
        mtq_send_u32(MTQ_MSG_DEVICE_COMMAND, MTQ_CMD_ACTUATORS_OFF);
    }
    return DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqDevice_EnumCreatedEffectObjects(MtqDevice *This, LPVOID lpCallback, LPVOID pvRef, DWORD fl) {
    return DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqDevice_Escape(MtqDevice *This, LPVOID pesc) {
    return DIERR_UNSUPPORTED;
}

static HRESULT STDMETHODCALLTYPE MtqDevice_Poll(MtqDevice *This) {
    return This->real_dev ? This->real_dev->lpVtbl->Poll(This->real_dev) : DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqDevice_SendDeviceData(MtqDevice *This, DWORD cbObjectData, LPCVOID rgdod, LPDWORD pdwInOut, DWORD fl) {
    return This->real_dev ? This->real_dev->lpVtbl->SendDeviceData(This->real_dev, cbObjectData, rgdod, pdwInOut, fl) : DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqDevice_EnumEffectsInFile(MtqDevice *This, LPCVOID lpszFileName, LPVOID pec, LPVOID pvRef, DWORD dwFlags) {
    return This->real_dev ? This->real_dev->lpVtbl->EnumEffectsInFile(This->real_dev, lpszFileName, pec, pvRef, dwFlags) : DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqDevice_WriteEffectToFile(MtqDevice *This, LPCVOID lpszFileName, DWORD dwEntries, LPVOID rgDiFileEft, DWORD dwFlags) {
    return This->real_dev ? This->real_dev->lpVtbl->WriteEffectToFile(This->real_dev, lpszFileName, dwEntries, rgDiFileEft, dwFlags) : DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqDevice_BuildActionMap(MtqDevice *This, LPVOID lpdiaf, LPCVOID lpszUserName, DWORD dwFlags) {
    return This->real_dev ? This->real_dev->lpVtbl->BuildActionMap(This->real_dev, lpdiaf, lpszUserName, dwFlags) : DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqDevice_SetActionMap(MtqDevice *This, LPVOID lpdiActionFormat, LPCVOID lptszUserName, DWORD dwFlags) {
    return This->real_dev ? This->real_dev->lpVtbl->SetActionMap(This->real_dev, lpdiActionFormat, lptszUserName, dwFlags) : DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqDevice_GetImageInfo(MtqDevice *This, LPVOID lpdiDevImageInfoHeader) {
    return This->real_dev ? This->real_dev->lpVtbl->GetImageInfo(This->real_dev, lpdiDevImageInfoHeader) : DI_OK;
}

static const MtqDeviceVtbl g_mtq_device_vtbl = {
    MtqDevice_QueryInterface,
    MtqDevice_AddRef,
    MtqDevice_Release,
    MtqDevice_GetCapabilities,
    MtqDevice_EnumObjects,
    MtqDevice_GetProperty,
    MtqDevice_SetProperty,
    MtqDevice_Acquire,
    MtqDevice_Unacquire,
    MtqDevice_GetDeviceState,
    MtqDevice_GetDeviceData,
    MtqDevice_SetDataFormat,
    MtqDevice_SetEventNotification,
    MtqDevice_SetCooperativeLevel,
    MtqDevice_GetObjectInfo,
    MtqDevice_GetDeviceInfo,
    MtqDevice_RunControlPanel,
    MtqDevice_Initialize,
    MtqDevice_CreateEffect,
    MtqDevice_EnumEffects,
    MtqDevice_GetEffectInfo,
    MtqDevice_GetForceFeedbackState,
    MtqDevice_SendForceFeedbackCommand,
    MtqDevice_EnumCreatedEffectObjects,
    MtqDevice_Escape,
    MtqDevice_Poll,
    MtqDevice_SendDeviceData,
    MtqDevice_EnumEffectsInFile,
    MtqDevice_WriteEffectToFile,
    MtqDevice_BuildActionMap,
    MtqDevice_SetActionMap,
    MtqDevice_GetImageInfo
};

/* --------------------------------------------------------------------------
 * IDirectInput8A / IDirectInput8W Proxy Wrapper
 * -------------------------------------------------------------------------- */

typedef struct MtqInput8 MtqInput8;

typedef struct MtqInput8Vtbl {
    HRESULT (STDMETHODCALLTYPE *QueryInterface)(MtqInput8 *This, REFIID riid, LPVOID *ppvObj);
    ULONG   (STDMETHODCALLTYPE *AddRef)(MtqInput8 *This);
    ULONG   (STDMETHODCALLTYPE *Release)(MtqInput8 *This);
    HRESULT (STDMETHODCALLTYPE *CreateDevice)(MtqInput8 *This, REFGUID rguid, LPVOID *lplpDirectInputDevice, LPUNKNOWN pUnkOuter);
    HRESULT (STDMETHODCALLTYPE *EnumDevices)(MtqInput8 *This, DWORD dwDevType, LPVOID lpCallback, LPVOID pvRef, DWORD dwFlags);
    HRESULT (STDMETHODCALLTYPE *GetDeviceStatus)(MtqInput8 *This, REFGUID rguidInstance);
    HRESULT (STDMETHODCALLTYPE *RunControlPanel)(MtqInput8 *This, HWND hwndOwner, DWORD dwFlags);
    HRESULT (STDMETHODCALLTYPE *Initialize)(MtqInput8 *This, HINSTANCE hinst, DWORD dwVersion);
    HRESULT (STDMETHODCALLTYPE *FindDevice)(MtqInput8 *This, REFGUID rguidClass, LPCVOID ptszName, LPGUID pguidInstance);
    HRESULT (STDMETHODCALLTYPE *EnumDevicesBySemantics)(MtqInput8 *This, LPCVOID ptszUserName, LPVOID lpdiActionFormat, LPVOID lpCallback, LPVOID pvRef, DWORD dwFlags);
    HRESULT (STDMETHODCALLTYPE *ConfigureDevices)(MtqInput8 *This, LPVOID lpdiCallback, LPVOID lpdiCDParams, DWORD dwFlags, LPVOID pvRefData);
} MtqInput8Vtbl;

struct MtqInput8 {
    const MtqInput8Vtbl *lpVtbl;
    LONG                 ref_count;
    MtqInput8           *real_di;
    BOOL                 is_wide;
};

static HRESULT STDMETHODCALLTYPE MtqInput8_QueryInterface(MtqInput8 *This, REFIID riid, LPVOID *ppvObj) {
    if (!ppvObj) return E_POINTER;
    if (IsEqualIID(riid, &IID_IUnknown) ||
        IsEqualIID(riid, &MTQ_IID_IDirectInput8A) ||
        IsEqualIID(riid, &MTQ_IID_IDirectInput8W)) {
        *ppvObj = This;
        InterlockedIncrement(&This->ref_count);
        return S_OK;
    }
    return This->real_di ? This->real_di->lpVtbl->QueryInterface(This->real_di, riid, ppvObj) : E_NOINTERFACE;
}

static ULONG STDMETHODCALLTYPE MtqInput8_AddRef(MtqInput8 *This) {
    return (ULONG)InterlockedIncrement(&This->ref_count);
}

static ULONG STDMETHODCALLTYPE MtqInput8_Release(MtqInput8 *This) {
    LONG ref = InterlockedDecrement(&This->ref_count);
    if (ref == 0) {
        if (This->real_di) {
            This->real_di->lpVtbl->Release(This->real_di);
        }
        HeapFree(GetProcessHeap(), 0, This);
    }
    return (ULONG)ref;
}

static HRESULT STDMETHODCALLTYPE MtqInput8_CreateDevice(
    MtqInput8 *This, REFGUID rguid, LPVOID *lplpDirectInputDevice, LPUNKNOWN pUnkOuter
) {
    if (!lplpDirectInputDevice) return E_POINTER;
    *lplpDirectInputDevice = NULL;

    LPVOID real_dev_ptr = NULL;
    if (This->real_di) {
        HRESULT hr = This->real_di->lpVtbl->CreateDevice(This->real_di, rguid, &real_dev_ptr, pUnkOuter);
        if (FAILED(hr)) {
            return hr;
        }
    }

    MtqDevice *wrap = (MtqDevice *)HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY, sizeof(MtqDevice));
    if (!wrap) {
        if (real_dev_ptr) {
            ((IUnknown *)real_dev_ptr)->lpVtbl->Release((IUnknown *)real_dev_ptr);
        }
        return DIERR_OUTOFMEMORY;
    }

    wrap->lpVtbl    = &g_mtq_device_vtbl;
    wrap->ref_count = 1;
    wrap->real_dev  = (MtqDevice *)real_dev_ptr;
    wrap->is_wide   = This->is_wide;
    wrap->ff_state  = DIGFFS_STOPPED | DIGFFS_EMPTY | DIGFFS_ACTUATORSON;
    wrap->hello_sent = FALSE;

    *lplpDirectInputDevice = wrap;
    return DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqInput8_EnumDevices(
    MtqInput8 *This, DWORD dwDevType, LPVOID lpCallback, LPVOID pvRef, DWORD dwFlags
) {
    if (!This->real_di || !lpCallback) return DIERR_INVALIDPARAM;
    /* Strip DIEDFL_FORCEFEEDBACK so Wine's HID devices are enumerated even when Wine reports no FFB */
    DWORD realFlags = dwFlags & ~(DWORD)DIEDFL_FORCEFEEDBACK;
    return This->real_di->lpVtbl->EnumDevices(This->real_di, dwDevType, lpCallback, pvRef, realFlags);
}

static HRESULT STDMETHODCALLTYPE MtqInput8_GetDeviceStatus(MtqInput8 *This, REFGUID rguidInstance) {
    return This->real_di ? This->real_di->lpVtbl->GetDeviceStatus(This->real_di, rguidInstance) : DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqInput8_RunControlPanel(MtqInput8 *This, HWND hwndOwner, DWORD dwFlags) {
    return This->real_di ? This->real_di->lpVtbl->RunControlPanel(This->real_di, hwndOwner, dwFlags) : DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqInput8_Initialize(MtqInput8 *This, HINSTANCE hinst, DWORD dwVersion) {
    return This->real_di ? This->real_di->lpVtbl->Initialize(This->real_di, hinst, dwVersion) : DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqInput8_FindDevice(MtqInput8 *This, REFGUID rguidClass, LPCVOID ptszName, LPGUID pguidInstance) {
    return This->real_di ? This->real_di->lpVtbl->FindDevice(This->real_di, rguidClass, ptszName, pguidInstance) : DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqInput8_EnumDevicesBySemantics(
    MtqInput8 *This, LPCVOID ptszUserName, LPVOID lpdiActionFormat, LPVOID lpCallback, LPVOID pvRef, DWORD dwFlags
) {
    if (!This->real_di) return DI_OK;
    DWORD realFlags = dwFlags & ~(DWORD)DIEDFL_FORCEFEEDBACK;
    return This->real_di->lpVtbl->EnumDevicesBySemantics(This->real_di, ptszUserName, lpdiActionFormat, lpCallback, pvRef, realFlags);
}

static HRESULT STDMETHODCALLTYPE MtqInput8_ConfigureDevices(
    MtqInput8 *This, LPVOID lpdiCallback, LPVOID lpdiCDParams, DWORD dwFlags, LPVOID pvRefData
) {
    return This->real_di ? This->real_di->lpVtbl->ConfigureDevices(This->real_di, lpdiCallback, lpdiCDParams, dwFlags, pvRefData) : DI_OK;
}

static const MtqInput8Vtbl g_mtq_input8_vtbl = {
    MtqInput8_QueryInterface,
    MtqInput8_AddRef,
    MtqInput8_Release,
    MtqInput8_CreateDevice,
    MtqInput8_EnumDevices,
    MtqInput8_GetDeviceStatus,
    MtqInput8_RunControlPanel,
    MtqInput8_Initialize,
    MtqInput8_FindDevice,
    MtqInput8_EnumDevicesBySemantics,
    MtqInput8_ConfigureDevices
};

/* --------------------------------------------------------------------------
 * Exported dinput8.dll Entry Points
 * -------------------------------------------------------------------------- */

HRESULT WINAPI DirectInput8Create(
    HINSTANCE hinst, DWORD dwVersion, REFIID riidltf, LPVOID *ppvOut, LPUNKNOWN punkOuter
) {
    if (!ppvOut) return E_POINTER;
    *ppvOut = NULL;

    /* Keep signature referenced so the linker never strips it */
    (void)g_mtq_signature;

    mtq_load_real_dinput8();

    LPVOID real_di_ptr = NULL;
    if (g_pfn_DirectInput8Create) {
        HRESULT hr = g_pfn_DirectInput8Create(hinst, dwVersion, riidltf, &real_di_ptr, punkOuter);
        if (FAILED(hr)) {
            return hr;
        }
    }

    MtqInput8 *wrap = (MtqInput8 *)HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY, sizeof(MtqInput8));
    if (!wrap) {
        if (real_di_ptr) {
            ((IUnknown *)real_di_ptr)->lpVtbl->Release((IUnknown *)real_di_ptr);
        }
        return DIERR_OUTOFMEMORY;
    }

    wrap->lpVtbl    = &g_mtq_input8_vtbl;
    wrap->ref_count = 1;
    wrap->real_di   = (MtqInput8 *)real_di_ptr;
    wrap->is_wide   = IsEqualIID(riidltf, &MTQ_IID_IDirectInput8W) ? TRUE : FALSE;

    *ppvOut = wrap;
    return DI_OK;
}

HRESULT WINAPI DllCanUnloadNow(void) {
    mtq_load_real_dinput8();
    return g_pfn_DllCanUnloadNow ? g_pfn_DllCanUnloadNow() : S_FALSE;
}

HRESULT WINAPI DllGetClassObject(REFCLSID rclsid, REFIID riid, LPVOID *ppv) {
    mtq_load_real_dinput8();
    return g_pfn_DllGetClassObject ? g_pfn_DllGetClassObject(rclsid, riid, ppv) : CLASS_E_CLASSNOTAVAILABLE;
}

HRESULT WINAPI DllRegisterServer(void) {
    return S_OK;
}

HRESULT WINAPI DllUnregisterServer(void) {
    return S_OK;
}

LPCVOID WINAPI GetdfDIJoystick(void) {
    mtq_load_real_dinput8();
    return g_pfn_GetdfDIJoystick ? g_pfn_GetdfDIJoystick() : NULL;
}

BOOL WINAPI DllMain(HINSTANCE hinstDLL, DWORD fdwReason, LPVOID lpvReserved) {
    switch (fdwReason) {
    case DLL_PROCESS_ATTACH:
        g_self_module = hinstDLL;
        DisableThreadLibraryCalls(hinstDLL);
        InitializeCriticalSection(&g_lock);
        g_lock_init = TRUE;
        QueryPerformanceFrequency(&g_qpc_freq);
        break;
    case DLL_PROCESS_DETACH:
        if (g_lock_init) {
            if (g_udp_socket != INVALID_SOCKET) {
                mtq_send_packet(MTQ_MSG_GOODBYE, NULL, 0);
                closesocket(g_udp_socket);
                g_udp_socket = INVALID_SOCKET;
                WSACleanup();
            }
            DeleteCriticalSection(&g_lock);
            g_lock_init = FALSE;
        }
        if (g_real_dinput8) {
            FreeLibrary(g_real_dinput8);
            g_real_dinput8 = NULL;
        }
        break;
    }
    return TRUE;
}
