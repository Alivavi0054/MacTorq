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
#include <ctype.h>
#include <math.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>

#include "mactorq_bridge.h"

#define MTQ_PROXY_VERSION ((1u << 16) | (1u << 8) | 0u)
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
#define DI8DEVTYPE_SUPPLEMENTAL         0x17
#define DI8DEVTYPE_KEYBOARD             0x03
#define DI8DEVTYPE_MOUSE                0x02

/* DI8DEVTYPEDRIVING_* subtypes (high byte of dwDevType) */
#define DI8DEVTYPEDRIVING_LIMITED       1
#define DI8DEVTYPEDRIVING_COMBINEDPEDALS 2
#define DI8DEVTYPEDRIVING_DUALPEDALS    3
#define DI8DEVTYPEDRIVING_THREEPEDALS   4

#define DIDEVTYPE_HID                   0x00010000

#define DIEDFL_ATTACHEDONLY             0x00000001
#define DIEDFL_FORCEFEEDBACK            0x00000100

/* Cooperative level flags (dinput.h) */
#define DISCL_EXCLUSIVE                 0x00000001
#define DISCL_NONEXCLUSIVE              0x00000002
#define DISCL_FOREGROUND                0x00000004
#define DISCL_BACKGROUND                0x00000008
#define DISCL_NOWINKEY                  0x00000010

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

/* COM class IDs served by dinput8.dll. F1_25.exe reaches DirectInput through
 * CoCreateInstance(CLSID_DirectInput8, ...) -> DllGetClassObject -> IClassFactory,
 * which never passes through DirectInput8Create, so both paths must be wrapped. */
static const GUID MTQ_CLSID_DirectInput8 =
    {0x25E609E4, 0xB259, 0x11CF, {0xBF, 0xC7, 0x44, 0x45, 0x53, 0x54, 0x00, 0x00}};
static const GUID MTQ_CLSID_DirectInputDevice8 =
    {0x25E609E5, 0xB259, 0x11CF, {0xBF, 0xC7, 0x44, 0x45, 0x53, 0x54, 0x00, 0x00}};
static const GUID MTQ_IID_IClassFactory =
    {0x00000001, 0x0000, 0x0000, {0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46}};

/* Known force-feedback wheel vendors. Wine's winebus.sys usually reports these as
 * DI8DEVTYPE_JOYSTICK / DI8DEVTYPE_GAMEPAD with no DIDC_FORCEFEEDBACK, which makes
 * F1 25 grey out its wheel presets, so the proxy re-types them as DI8DEVTYPE_DRIVING. */
#define MTQ_VID_LOGITECH     0x046Du
#define MTQ_PID_LOGITECH_G29 0xC24Fu

static const uint16_t g_wheel_vendor_ids[] = {
    MTQ_VID_LOGITECH, /* Logitech        */
    0x044F,           /* Thrustmaster    */
    0x0EB7,           /* Fanatec         */
    0x16D0,           /* Simucube / MCS  */
    0x346E,           /* Moza Racing     */
    0x0483,           /* Simagic / STM   */
    0x1FC9,           /* Asetek / NXP    */
    0x3416,           /* Cammus          */
};

static BOOL mtq_is_wheel_vendor(uint16_t vid) {
    for (size_t i = 0; i < sizeof(g_wheel_vendor_ids) / sizeof(g_wheel_vendor_ids[0]); ++i) {
        if (g_wheel_vendor_ids[i] == vid) return TRUE;
    }
    return FALSE;
}

/* Case-insensitive substring match over an ASCII product name. */
static BOOL mtq_name_has(const char *haystack, const char *needle) {
    if (!haystack || !needle) return FALSE;
    size_t nl = strlen(needle);
    if (nl == 0) return FALSE;
    for (const char *p = haystack; *p; ++p) {
        size_t i = 0;
        while (i < nl && p[i] &&
               (char)tolower((unsigned char)p[i]) == (char)tolower((unsigned char)needle[i])) {
            ++i;
        }
        if (i == nl) return TRUE;
    }
    return FALSE;
}

static BOOL mtq_name_looks_like_wheel(const char *name) {
    static const char * const keys[] = {
        "wheel", "g29", "g920", "g923", "g27", "g25", "driving force", "racing",
        "t300", "t150", "t248", "t500", "tmx", "csl", "clubsport", "podium",
        "fanatec", "moza", "simucube", "simagic", "thrustmaster", "logitech",
    };
    for (size_t i = 0; i < sizeof(keys) / sizeof(keys[0]); ++i) {
        if (mtq_name_has(name, keys[i])) return TRUE;
    }
    return FALSE;
}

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

/* --------------------------------------------------------------------------
 * Diagnostic trace log (C:\mactorq_di.log)
 *
 * Every DirectInput entry point the game can reach is traced here with its
 * HRESULT, so a bottle that still fails can be diagnosed from the host without
 * attaching a debugger to the Wine process. If the log file does not exist
 * after launching the game, dinput8.dll was never loaded at all.
 *
 * Override the path with MACTORQ_DI_LOG=<path>, or disable with MACTORQ_DI_LOG=0.
 * Per-frame effect traffic is rate-limited (see mtq_log_effect_throttled).
 * -------------------------------------------------------------------------- */

#define MTQ_LOG_ENV      "MACTORQ_DI_LOG"
#define MTQ_LOG_DEFAULT  "C:\\mactorq_di.log"

static HANDLE g_log_handle  = INVALID_HANDLE_VALUE;
static BOOL   g_log_tried   = FALSE;
static BOOL   g_log_enabled = TRUE;
static LONG   g_log_effect_calls = 0;

static void mtq_log_open_once(void) {
    if (g_log_tried) return;
    g_log_tried = TRUE;

    char path[MAX_PATH];
    DWORD len = GetEnvironmentVariableA(MTQ_LOG_ENV, path, sizeof(path));
    if (len == 0 || len >= sizeof(path)) {
        strcpy(path, MTQ_LOG_DEFAULT);
    } else if (strcmp(path, "0") == 0 || _stricmp(path, "off") == 0) {
        g_log_enabled = FALSE;
        return;
    }

    HANDLE h = CreateFileA(path, FILE_APPEND_DATA,
                           FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                           NULL, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    if (h == INVALID_HANDLE_VALUE) {
        g_log_enabled = FALSE;
        return;
    }
    g_log_handle = h;
}

/* Appends one line. No shared buffer and an append-mode handle, so this needs no
 * lock and is safe to call from any DirectInput thread. */
static void mtq_log(const char *fmt, ...) {
    if (!g_log_enabled) return;
    mtq_log_open_once();
    if (g_log_handle == INVALID_HANDLE_VALUE) return;

    char line[1024];
    SYSTEMTIME st;
    GetLocalTime(&st);
    int n = snprintf(line, sizeof(line), "%02u:%02u:%02u.%03u [pid %lu tid %lu] ",
                     st.wHour, st.wMinute, st.wSecond, st.wMilliseconds,
                     (unsigned long)GetCurrentProcessId(), (unsigned long)GetCurrentThreadId());
    if (n < 0 || (size_t)n >= sizeof(line)) return;

    va_list ap;
    va_start(ap, fmt);
    int m = vsnprintf(line + n, sizeof(line) - (size_t)n - 2, fmt, ap);
    va_end(ap);
    if (m < 0) return;
    size_t total = (size_t)n + (size_t)m;
    if (total > sizeof(line) - 2) total = sizeof(line) - 2;
    line[total++] = '\r';
    line[total++] = '\n';

    DWORD written = 0;
    WriteFile(g_log_handle, line, (DWORD)total, &written, NULL);
}

/* Effect SetParameters/Start arrive at frame rate; log the first 20 then every 500th. */
static BOOL mtq_log_effect_throttled(void) {
    LONG n = InterlockedIncrement(&g_log_effect_calls);
    return n <= 20 || (n % 500) == 0;
}

static void mtq_log_guid(const char *label, const GUID *g) {
    if (!g_log_enabled) return;
    if (!g) {
        mtq_log("%s = (null)", label);
        return;
    }
    mtq_log("%s = {%08lX-%04X-%04X-%02X%02X%02X%02X%02X%02X%02X%02X}", label,
            (unsigned long)g->Data1, g->Data2, g->Data3,
            g->Data4[0], g->Data4[1], g->Data4[2], g->Data4[3],
            g->Data4[4], g->Data4[5], g->Data4[6], g->Data4[7]);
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

/* Loads a candidate dinput8 and rejects it if it is another copy of MacTorqDI.
 *
 * Comparing against g_self_module is not enough: system32\dinput8.dll and the
 * game-directory dinput8.dll are *different* paths, so loading one from the other
 * yields a distinct HMODULE and would chain two proxies together (every call then
 * recurses through a second MacTorqDI instead of reaching Wine's builtin). The
 * exported MacTorqDIVersion marker is what actually identifies our own build. */
static HMODULE mtq_try_load_candidate(const char *path) {
    HMODULE candidate = LoadLibraryA(path);
    if (!candidate) {
        mtq_log("mtq_load_real_dinput8: LoadLibrary(\"%s\") failed, GetLastError=%lu",
                path, (unsigned long)GetLastError());
        return NULL;
    }
    if (candidate == g_self_module || GetProcAddress(candidate, "MacTorqDIVersion") != NULL) {
        mtq_log("mtq_load_real_dinput8: rejecting \"%s\" (it is MacTorqDI, not Wine's builtin)", path);
        FreeLibrary(candidate);
        return NULL;
    }
    if (GetProcAddress(candidate, "DirectInput8Create") == NULL) {
        mtq_log("mtq_load_real_dinput8: rejecting \"%s\" (no DirectInput8Create export)", path);
        FreeLibrary(candidate);
        return NULL;
    }
    mtq_log("mtq_load_real_dinput8: loaded real dinput8 from \"%s\"", path);
    return candidate;
}

static void mtq_load_real_dinput8(void) {
    if (g_real_dinput8 != NULL) return;

    char path[MAX_PATH];
    HMODULE mod = NULL;

    /* 1. dinput8_orig.dll next to this DLL */
    if (g_self_module && GetModuleFileNameA(g_self_module, path, MAX_PATH) > 0) {
        char *slash = strrchr(path, '\\');
        if (slash) {
            strcpy(slash + 1, "dinput8_orig.dll");
            mod = mtq_try_load_candidate(path);
        }
    }

    /* 2. dinput8_orig.dll in system32 (where CrossOverManager stages Wine's builtin) */
    if (!mod && GetSystemDirectoryA(path, MAX_PATH) > 0) {
        strncat(path, "\\dinput8_orig.dll", MAX_PATH - strlen(path) - 1);
        mod = mtq_try_load_candidate(path);
    }

    /* 3. dinput8_orig.dll anywhere on the loader search path */
    if (!mod) {
        mod = mtq_try_load_candidate("dinput8_orig.dll");
    }

    /* 4. system32\dinput8.dll, in case this copy of MacTorqDI is the game-local one
     *    and system32 still holds Wine's builtin. Rejected if it is MacTorqDI too. */
    if (!mod && GetSystemDirectoryA(path, MAX_PATH) > 0) {
        strncat(path, "\\dinput8.dll", MAX_PATH - strlen(path) - 1);
        mod = mtq_try_load_candidate(path);
    }

    if (mod) {
        g_real_dinput8 = mod;
        g_pfn_DirectInput8Create = (PFN_DirectInput8Create)(void *)GetProcAddress(mod, "DirectInput8Create");
        g_pfn_DllCanUnloadNow    = (PFN_DllCanUnloadNow)(void *)GetProcAddress(mod, "DllCanUnloadNow");
        g_pfn_DllGetClassObject  = (PFN_DllGetClassObject)(void *)GetProcAddress(mod, "DllGetClassObject");
        g_pfn_GetdfDIJoystick    = (PFN_GetdfDIJoystick)(void *)GetProcAddress(mod, "GetdfDIJoystick");
        mtq_log("mtq_load_real_dinput8: DirectInput8Create=%p DllGetClassObject=%p GetdfDIJoystick=%p",
                (void *)g_pfn_DirectInput8Create, (void *)g_pfn_DllGetClassObject,
                (void *)g_pfn_GetdfDIJoystick);
    } else {
        mtq_log("mtq_load_real_dinput8: FAILED — no real dinput8 found. Input forwarding is dead; "
                "stage Wine's builtin dinput8.dll as dinput8_orig.dll in system32.");
    }
}

/* --------------------------------------------------------------------------
 * Wheel identification & DI8DEVTYPE upgrade
 * -------------------------------------------------------------------------- */

static LONG g_hello_sent = 0;

/* HEARTBEAT every 500 ms is MacTorq's only proof the game is alive. Without it a game that
 * crashes with an infinite-duration effect playing leaves that torque on the wheel forever. */
static DWORD WINAPI mtq_heartbeat_thread(LPVOID unused) {
    (void)unused;
    for (;;) {
        Sleep(500);
        mtq_heartbeat hb; /* counts are informational; MacTorq reads them from its own store */
        memset(&hb, 0, sizeof(hb));
        mtq_send_packet(MTQ_MSG_HEARTBEAT, &hb, sizeof(hb));
    }
    return 0;
}

static void mtq_start_heartbeat(void) {
    /* Pin this DLL so a FreeLibrary can never unload code the thread is running. */
    HMODULE pinned = NULL;
    GetModuleHandleExA(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_PIN,
                       (LPCSTR)&mtq_heartbeat_thread, &pinned);
    HANDLE thread = CreateThread(NULL, 0, mtq_heartbeat_thread, NULL, 0, NULL);
    if (thread) CloseHandle(thread);
}

/* Emits MTQ_MSG_HELLO at most once per game process, so MacTorq's bridge pill
 * flips to CONNECTED as soon as F1 25 enumerates or opens the wheel — long
 * before the first force-feedback effect is created. */
static void mtq_emit_hello_once(uint16_t vid, uint16_t pid, const char *name, BOOL wide) {
    if (InterlockedCompareExchange(&g_hello_sent, 1, 0) != 0) return;

    mtq_hello hello;
    memset(&hello, 0, sizeof(hello));
    hello.proxy_version = MTQ_PROXY_VERSION;
    hello.proxy_flags   = (sizeof(void *) == 8 ? MTQ_HELLO_FLAG_64BIT : 0)
                        | (wide ? MTQ_HELLO_FLAG_WIDE_API : 0);
    hello.vendor_id     = vid;
    hello.product_id    = pid;

    char exe_path[MAX_PATH];
    if (GetModuleFileNameA(NULL, exe_path, MAX_PATH) > 0) {
        const char *base = strrchr(exe_path, '\\');
        snprintf(hello.exe_name, sizeof(hello.exe_name), "%.63s", base ? base + 1 : exe_path);
    } else {
        snprintf(hello.exe_name, sizeof(hello.exe_name), "unknown.exe");
    }

    if (name && name[0]) {
        snprintf(hello.device_name, sizeof(hello.device_name), "%.63s", name);
    } else {
        strncpy(hello.device_name, "MacTorq DirectInput Wheel", sizeof(hello.device_name) - 1);
    }

    mtq_send_packet(MTQ_MSG_HELLO, &hello, sizeof(hello));
    mtq_log("HELLO sent: exe=%s device=\"%s\" vid=%04X pid=%04X wide=%d",
            hello.exe_name, hello.device_name, vid, pid, wide ? 1 : 0);
    mtq_start_heartbeat();
}

/* Is this DirectInput device instance a force-feedback racing wheel?
 * Wine reports the G29 as DI8DEVTYPE_JOYSTICK, so the VID/PID and the product
 * name both get a vote alongside whatever type Wine already assigned. */
static BOOL mtq_instance_is_wheel(DWORD dwDevType, const GUID *guidProduct, const char *name) {
    DWORD base = dwDevType & 0xFFu;
    if (base == DI8DEVTYPE_KEYBOARD || base == DI8DEVTYPE_MOUSE) return FALSE;
    if (base == DI8DEVTYPE_DRIVING) return TRUE;

    if (guidProduct) {
        uint16_t vid = (uint16_t)(guidProduct->Data1 & 0xFFFFu);
        if (mtq_is_wheel_vendor(vid)) return TRUE;
    }
    return mtq_name_looks_like_wheel(name);
}

/* Re-types a device as a three-pedal driving controller, preserving the HID flag. */
static DWORD mtq_upgrade_devtype(DWORD dwDevType) {
    if ((dwDevType & 0xFFu) == DI8DEVTYPE_DRIVING && (dwDevType & 0xFF00u) != 0) {
        return dwDevType; /* already a typed driving device */
    }
    return (dwDevType & ~(DWORD)0xFFFFu)
         | ((DWORD)DI8DEVTYPEDRIVING_THREEPEDALS << 8)
         | (DWORD)DI8DEVTYPE_DRIVING;
}

/* Repairs guidProduct only when Wine left it without a usable VID/PID.
 * A correct value is never clobbered: F1 25 matches its "YES G29" controller
 * preset on this GUID, and guidInstance (used by CreateDevice) is left alone. */
static void mtq_fix_product_guid(GUID *guidProduct, const char *name) {
    if (!guidProduct) return;
    uint16_t vid = (uint16_t)(guidProduct->Data1 & 0xFFFFu);
    uint16_t pid = (uint16_t)((guidProduct->Data1 >> 16) & 0xFFFFu);
    if (vid != 0 && pid != 0) return; /* Wine already reported VID/PID correctly */

    if (mtq_name_has(name, "g29") || mtq_name_has(name, "driving force gt")) {
        guidProduct->Data1 = ((DWORD)MTQ_PID_LOGITECH_G29 << 16) | (DWORD)MTQ_VID_LOGITECH;
        mtq_log("guidProduct had no VID/PID; set to %04X:%04X for \"%s\"",
                MTQ_VID_LOGITECH, MTQ_PID_LOGITECH_G29, name ? name : "");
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
    /* Called at frame rate; rate-limited so the trace log stays readable. */
    if (mtq_log_effect_throttled()) {
        mtq_log("SetParameters: effect_id=%u type=%u constant=%d periodic=%u gain=%u proj=%.3f flags=0x%08lX",
                (unsigned)This->wire.effect_id, (unsigned)This->wire.effect_type,
                (int)This->wire.constant_magnitude, (unsigned)This->wire.periodic_magnitude,
                (unsigned)This->wire.gain, (double)This->wire.axis_projection,
                (unsigned long)dwFlags);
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
    if (mtq_log_effect_throttled()) {
        mtq_log("Start: effect_id=%u iterations=%u flags=0x%08lX",
                (unsigned)msg.effect_id, (unsigned)msg.iterations, (unsigned long)dwFlags);
    }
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
    /* Resolved once in CreateDevice from the real device's instance info, so
     * GetCapabilities can re-type the device without re-querying every call. */
    BOOL                 is_wheel;
};

/* Reads VID/PID and product name off the wrapped real device, then emits HELLO. */
static void mtq_send_hello_once(MtqDevice *This) {
    if (This->hello_sent) return;
    This->hello_sent = TRUE;

    uint16_t vid = 0, pid = 0;
    char name[64];
    name[0] = '\0';

    if (This->real_dev) {
        if (!This->is_wide) {
            MTQ_DIDEVICEINSTANCEA inst;
            memset(&inst, 0, sizeof(inst));
            inst.dwSize = sizeof(inst);
            if (SUCCEEDED(This->real_dev->lpVtbl->GetDeviceInfo(This->real_dev, &inst))) {
                vid = (uint16_t)(inst.guidProduct.Data1 & 0xFFFF);
                pid = (uint16_t)((inst.guidProduct.Data1 >> 16) & 0xFFFF);
                snprintf(name, sizeof(name), "%.63s", inst.tszProductName);
            }
        } else {
            MTQ_DIDEVICEINSTANCEW instw;
            memset(&instw, 0, sizeof(instw));
            instw.dwSize = sizeof(instw);
            if (SUCCEEDED(This->real_dev->lpVtbl->GetDeviceInfo(This->real_dev, &instw))) {
                vid = (uint16_t)(instw.guidProduct.Data1 & 0xFFFF);
                pid = (uint16_t)((instw.guidProduct.Data1 >> 16) & 0xFFFF);
                WideCharToMultiByte(CP_UTF8, 0, instw.tszProductName, -1,
                                    name, (int)sizeof(name) - 1, NULL, NULL);
            }
        }
    }

    mtq_emit_hello_once(vid, pid, name, This->is_wide);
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
        /* No GOODBYE here. F1 25 releases and recreates its device objects on every
         * menu transition; sending GOODBYE per device dropped MacTorq's bridge pill
         * back to IDLE mid-session. GOODBYE is emitted once at DLL_PROCESS_DETACH. */
        mtq_log("IDirectInputDevice8::Release -> device object destroyed");
        if (This->real_dev) {
            This->real_dev->lpVtbl->Release(This->real_dev);
        }
        HeapFree(GetProcessHeap(), 0, This);
    }
    return (ULONG)ref;
}

static HRESULT STDMETHODCALLTYPE MtqDevice_GetCapabilities(MtqDevice *This, MTQ_DIDEVCAPS *lpDIDevCaps) {
    HRESULT hr = This->real_dev ? This->real_dev->lpVtbl->GetCapabilities(This->real_dev, lpDIDevCaps) : DI_OK;
    /* Only advertise force feedback for actual wheels. Claiming it for the Wine
     * Mouse/Keyboard would make them appear as FFB devices to a game enumerating
     * with DIEDFL_FORCEFEEDBACK. */
    if (SUCCEEDED(hr) && lpDIDevCaps && This->is_wheel) {
        lpDIDevCaps->dwFlags |= DIDC_ATTACHED | DIDC_FORCEFEEDBACK | DIDC_FFATTACK | DIDC_FFFADE
                              | DIDC_SATURATION | DIDC_POSNEGCOEFFICIENTS | DIDC_POSNEGSATURATION
                              | DIDC_DEADBAND | DIDC_STARTDELAY;
        if (lpDIDevCaps->dwFFSamplePeriod == 0)      lpDIDevCaps->dwFFSamplePeriod = 1000;
        if (lpDIDevCaps->dwFFMinTimeResolution == 0) lpDIDevCaps->dwFFMinTimeResolution = 1000;
        if (lpDIDevCaps->dwFFDriverVersion == 0)     lpDIDevCaps->dwFFDriverVersion = 0x0100;
        /* Match the DI8DEVTYPE_DRIVING identity reported by EnumDevices/GetDeviceInfo. */
        lpDIDevCaps->dwDevType = mtq_upgrade_devtype(lpDIDevCaps->dwDevType);
        mtq_log("GetCapabilities -> devType=0x%08lX flags=0x%08lX axes=%lu buttons=%lu",
                (unsigned long)lpDIDevCaps->dwDevType, (unsigned long)lpDIDevCaps->dwFlags,
                (unsigned long)lpDIDevCaps->dwAxes, (unsigned long)lpDIDevCaps->dwButtons);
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
    if (!This->real_dev) {
        mtq_log("Acquire: no real device, returning DI_OK");
        return DI_OK;
    }
    HRESULT hr = This->real_dev->lpVtbl->Acquire(This->real_dev);
    mtq_log("Acquire -> hr=0x%08lX%s", (unsigned long)hr,
            FAILED(hr) ? " (input will not be read — check cooperative level)" : "");
    return hr;
}

static HRESULT STDMETHODCALLTYPE MtqDevice_Unacquire(MtqDevice *This) {
    mtq_log("Unacquire");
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

/* F1 25 asks for DISCL_EXCLUSIVE | DISCL_FOREGROUND. Under CrossOver that makes
 * Wine's winebus.sys/IOHID backend take the macOS IOHIDDevice for itself — MacTorq
 * then loses the wheel — and Acquire() fails with DIERR_OTHERAPPHASPRIO whenever the
 * game window is not focused, which is exactly how the controls screen ends up
 * showing the G29 as disconnected. MacTorqDI serves force feedback itself and only
 * needs Wine for input, so exclusive access is downgraded to non-exclusive. */
static HRESULT STDMETHODCALLTYPE MtqDevice_SetCooperativeLevel(MtqDevice *This, HWND hwnd, DWORD dwFlags) {
    DWORD safeFlags = (dwFlags & ~(DWORD)DISCL_EXCLUSIVE) | DISCL_NONEXCLUSIVE;

    if (!This->real_dev) {
        mtq_log("SetCooperativeLevel(hwnd=%p, 0x%08lX -> 0x%08lX): no real device, returning DI_OK",
                (void *)hwnd, (unsigned long)dwFlags, (unsigned long)safeFlags);
        return DI_OK;
    }

    HRESULT hr = This->real_dev->lpVtbl->SetCooperativeLevel(This->real_dev, hwnd, safeFlags);
    mtq_log("SetCooperativeLevel(hwnd=%p, 0x%08lX -> 0x%08lX) hr=0x%08lX",
            (void *)hwnd, (unsigned long)dwFlags, (unsigned long)safeFlags, (unsigned long)hr);

    /* Retry fully permissive (non-exclusive + background) before giving up. */
    if (FAILED(hr)) {
        DWORD bg = DISCL_NONEXCLUSIVE | DISCL_BACKGROUND;
        HRESULT hr2 = This->real_dev->lpVtbl->SetCooperativeLevel(This->real_dev, hwnd, bg);
        mtq_log("SetCooperativeLevel retry with NONEXCLUSIVE|BACKGROUND hr=0x%08lX", (unsigned long)hr2);
        if (SUCCEEDED(hr2)) return hr2;
        /* Report success anyway: the game refuses to use a wheel whose cooperative
         * level was rejected, and every call we actually depend on still works. */
        mtq_log("SetCooperativeLevel still failing; reporting DI_OK so the game keeps the device");
        return DI_OK;
    }
    return hr;
}

static HRESULT STDMETHODCALLTYPE MtqDevice_GetObjectInfo(MtqDevice *This, LPVOID pdidoi, DWORD dwObj, DWORD dwHow) {
    return This->real_dev ? This->real_dev->lpVtbl->GetObjectInfo(This->real_dev, pdidoi, dwObj, dwHow) : DI_OK;
}

/* Keeps the created device's reported identity consistent with what EnumDevices
 * advertised: a three-pedal DI8DEVTYPE_DRIVING wheel. Without this the game
 * re-reads DI8DEVTYPE_JOYSTICK here and falls back to its gamepad bindings. */
static HRESULT STDMETHODCALLTYPE MtqDevice_GetDeviceInfo(MtqDevice *This, LPVOID pdidi) {
    if (!This->real_dev) return DI_OK;
    HRESULT hr = This->real_dev->lpVtbl->GetDeviceInfo(This->real_dev, pdidi);
    if (FAILED(hr) || !pdidi) return hr;

    if (!This->is_wide) {
        MTQ_DIDEVICEINSTANCEA *inst = (MTQ_DIDEVICEINSTANCEA *)pdidi;
        if (inst->dwSize >= sizeof(MTQ_DIDEVICEINSTANCEA) &&
            mtq_instance_is_wheel(inst->dwDevType, &inst->guidProduct, inst->tszProductName)) {
            mtq_fix_product_guid(&inst->guidProduct, inst->tszProductName);
            inst->dwDevType = mtq_upgrade_devtype(inst->dwDevType);
        }
    } else {
        MTQ_DIDEVICEINSTANCEW *inst = (MTQ_DIDEVICEINSTANCEW *)pdidi;
        if (inst->dwSize >= sizeof(MTQ_DIDEVICEINSTANCEW)) {
            char name[MAX_PATH];
            name[0] = '\0';
            WideCharToMultiByte(CP_UTF8, 0, inst->tszProductName, -1, name, (int)sizeof(name) - 1, NULL, NULL);
            if (mtq_instance_is_wheel(inst->dwDevType, &inst->guidProduct, name)) {
                mtq_fix_product_guid(&inst->guidProduct, name);
                inst->dwDevType = mtq_upgrade_devtype(inst->dwDevType);
            }
        }
    }
    return hr;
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
        mtq_log_guid("CreateEffect: unsupported effect guid", rguid);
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
    mtq_log("CreateEffect: %s -> effect_id=%u (streaming to MacTorq)", cat->name_a, (unsigned)id);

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

    mtq_log_guid("IDirectInput8::CreateDevice guidInstance", rguid);

    LPVOID real_dev_ptr = NULL;
    if (This->real_di) {
        HRESULT hr = This->real_di->lpVtbl->CreateDevice(This->real_di, rguid, &real_dev_ptr, pUnkOuter);
        if (FAILED(hr)) {
            mtq_log("IDirectInput8::CreateDevice failed in Wine, hr=0x%08lX", (unsigned long)hr);
            return hr;
        }
    } else {
        mtq_log("IDirectInput8::CreateDevice with no real dinput8 — device will have no input");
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
    wrap->is_wheel   = FALSE;

    /* Classify the device once, and announce the bridge as soon as the wheel is
     * opened rather than waiting for the first CreateEffect. */
    if (wrap->real_dev) {
        MTQ_DIDEVICEINSTANCEA inst;
        memset(&inst, 0, sizeof(inst));
        inst.dwSize = sizeof(inst);
        if (!wrap->is_wide &&
            SUCCEEDED(wrap->real_dev->lpVtbl->GetDeviceInfo(wrap->real_dev, &inst))) {
            wrap->is_wheel = mtq_instance_is_wheel(inst.dwDevType, &inst.guidProduct, inst.tszProductName);
            mtq_log("CreateDevice -> \"%s\" devType=0x%08lX isWheel=%d",
                    inst.tszProductName, (unsigned long)inst.dwDevType, wrap->is_wheel ? 1 : 0);
        } else if (wrap->is_wide) {
            MTQ_DIDEVICEINSTANCEW instw;
            memset(&instw, 0, sizeof(instw));
            instw.dwSize = sizeof(instw);
            if (SUCCEEDED(wrap->real_dev->lpVtbl->GetDeviceInfo(wrap->real_dev, &instw))) {
                char name[MAX_PATH];
                name[0] = '\0';
                WideCharToMultiByte(CP_UTF8, 0, instw.tszProductName, -1, name, (int)sizeof(name) - 1, NULL, NULL);
                wrap->is_wheel = mtq_instance_is_wheel(instw.dwDevType, &instw.guidProduct, name);
                mtq_log("CreateDevice -> \"%s\" devType=0x%08lX isWheel=%d",
                        name, (unsigned long)instw.dwDevType, wrap->is_wheel ? 1 : 0);
            }
        }
        if (wrap->is_wheel) {
            mtq_send_hello_once(wrap);
        }
    }

    *lplpDirectInputDevice = wrap;
    return DI_OK;
}

/* EnumDevices thunk context: the game's real callback plus the device type it
 * originally asked for, so driving-only enumerations stay driving-only. */
typedef struct MtqEnumDevicesCtx {
    LPVOID cb;
    LPVOID pvRef;
    DWORD  requestedDevType;
    BOOL   drivingOnly;
} MtqEnumDevicesCtx;

static BOOL CALLBACK mtq_enum_devices_thunk_a(const MTQ_DIDEVICEINSTANCEA *inst, LPVOID ref) {
    MtqEnumDevicesCtx *ctx = (MtqEnumDevicesCtx *)ref;
    MTQ_DIDEVICEINSTANCEA copy = *inst;
    BOOL wheel = mtq_instance_is_wheel(copy.dwDevType, &copy.guidProduct, copy.tszProductName);

    mtq_log("EnumDevices(A): \"%s\" devType=0x%08lX usage=%u/%u isWheel=%d",
            copy.tszProductName, (unsigned long)copy.dwDevType,
            copy.wUsagePage, copy.wUsage, wheel ? 1 : 0);

    if (wheel) {
        mtq_fix_product_guid(&copy.guidProduct, copy.tszProductName);
        copy.dwDevType = mtq_upgrade_devtype(copy.dwDevType);
        mtq_emit_hello_once((uint16_t)(copy.guidProduct.Data1 & 0xFFFF),
                            (uint16_t)((copy.guidProduct.Data1 >> 16) & 0xFFFF),
                            copy.tszProductName, FALSE);
    } else if (ctx->drivingOnly) {
        /* The game asked for driving devices only; don't hand it the gamepads and
         * joysticks that widening the filter to DI8DEVCLASS_GAMECTRL pulled in. */
        return DIENUM_CONTINUE;
    }
    return ((MTQ_LPDIENUMDEVICESCALLBACKA)ctx->cb)(&copy, ctx->pvRef);
}

static BOOL CALLBACK mtq_enum_devices_thunk_w(const MTQ_DIDEVICEINSTANCEW *inst, LPVOID ref) {
    MtqEnumDevicesCtx *ctx = (MtqEnumDevicesCtx *)ref;
    MTQ_DIDEVICEINSTANCEW copy = *inst;
    char name[MAX_PATH];
    name[0] = '\0';
    WideCharToMultiByte(CP_UTF8, 0, copy.tszProductName, -1, name, (int)sizeof(name) - 1, NULL, NULL);
    BOOL wheel = mtq_instance_is_wheel(copy.dwDevType, &copy.guidProduct, name);

    mtq_log("EnumDevices(W): \"%s\" devType=0x%08lX usage=%u/%u isWheel=%d",
            name, (unsigned long)copy.dwDevType, copy.wUsagePage, copy.wUsage, wheel ? 1 : 0);

    if (wheel) {
        mtq_fix_product_guid(&copy.guidProduct, name);
        copy.dwDevType = mtq_upgrade_devtype(copy.dwDevType);
        mtq_emit_hello_once((uint16_t)(copy.guidProduct.Data1 & 0xFFFF),
                            (uint16_t)((copy.guidProduct.Data1 >> 16) & 0xFFFF),
                            name, TRUE);
    } else if (ctx->drivingOnly) {
        return DIENUM_CONTINUE;
    }
    return ((MTQ_LPDIENUMDEVICESCALLBACKW)ctx->cb)(&copy, ctx->pvRef);
}

/* Wine filters on the device type it assigned, so asking it for DI8DEVTYPE_DRIVING
 * drops the G29 before our callback can re-type it. The request is widened to
 * DI8DEVCLASS_GAMECTRL and narrowed again inside the thunk. DIEDFL_FORCEFEEDBACK is
 * likewise stripped because Wine reports no DIDC_FORCEFEEDBACK for the G29. */
static HRESULT STDMETHODCALLTYPE MtqInput8_EnumDevices(
    MtqInput8 *This, DWORD dwDevType, LPVOID lpCallback, LPVOID pvRef, DWORD dwFlags
) {
    if (!lpCallback) return DIERR_INVALIDPARAM;
    if (!This->real_di) {
        mtq_log("EnumDevices: no real dinput8 loaded, cannot enumerate");
        return DIERR_NOTINITIALIZED;
    }

    DWORD realFlags   = dwFlags & ~(DWORD)DIEDFL_FORCEFEEDBACK;
    DWORD realDevType = dwDevType;
    BOOL  drivingOnly = (dwDevType == DI8DEVTYPE_DRIVING);
    if (drivingOnly) {
        realDevType = DI8DEVCLASS_GAMECTRL;
    }

    mtq_log("EnumDevices(devType=0x%08lX -> 0x%08lX, flags=0x%08lX -> 0x%08lX, wide=%d)",
            (unsigned long)dwDevType, (unsigned long)realDevType,
            (unsigned long)dwFlags, (unsigned long)realFlags, This->is_wide ? 1 : 0);

    MtqEnumDevicesCtx ctx = { lpCallback, pvRef, dwDevType, drivingOnly };
    HRESULT hr = This->real_di->lpVtbl->EnumDevices(
        This->real_di, realDevType,
        This->is_wide ? (LPVOID)mtq_enum_devices_thunk_w : (LPVOID)mtq_enum_devices_thunk_a,
        &ctx, realFlags);
    mtq_log("EnumDevices -> hr=0x%08lX", (unsigned long)hr);
    return hr;
}

static HRESULT STDMETHODCALLTYPE MtqInput8_GetDeviceStatus(MtqInput8 *This, REFGUID rguidInstance) {
    return This->real_di ? This->real_di->lpVtbl->GetDeviceStatus(This->real_di, rguidInstance) : DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqInput8_RunControlPanel(MtqInput8 *This, HWND hwndOwner, DWORD dwFlags) {
    return This->real_di ? This->real_di->lpVtbl->RunControlPanel(This->real_di, hwndOwner, dwFlags) : DI_OK;
}

static HRESULT STDMETHODCALLTYPE MtqInput8_Initialize(MtqInput8 *This, HINSTANCE hinst, DWORD dwVersion) {
    /* The COM path (CoCreateInstance) always lands here: the object is created
     * uninitialized and the game calls Initialize with DIRECTINPUT_VERSION. */
    HRESULT hr = This->real_di ? This->real_di->lpVtbl->Initialize(This->real_di, hinst, dwVersion) : DI_OK;
    mtq_log("IDirectInput8::Initialize(version=0x%04lX) -> hr=0x%08lX",
            (unsigned long)dwVersion, (unsigned long)hr);
    return hr;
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
 * Object construction helpers shared by DirectInput8Create and the class factory
 * -------------------------------------------------------------------------- */

/* Wraps a raw Wine IDirectInput8A/W in MtqInput8. Takes ownership of real_di_ptr. */
static HRESULT mtq_wrap_input8(LPVOID real_di_ptr, BOOL is_wide, LPVOID *out) {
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
    wrap->is_wide   = is_wide;
    *out = wrap;
    return DI_OK;
}

/* Wraps a raw Wine IDirectInputDevice8A/W in MtqDevice. Takes ownership of real_dev_ptr. */
static HRESULT mtq_wrap_device(LPVOID real_dev_ptr, BOOL is_wide, LPVOID *out) {
    MtqDevice *wrap = (MtqDevice *)HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY, sizeof(MtqDevice));
    if (!wrap) {
        if (real_dev_ptr) {
            ((IUnknown *)real_dev_ptr)->lpVtbl->Release((IUnknown *)real_dev_ptr);
        }
        return DIERR_OUTOFMEMORY;
    }
    wrap->lpVtbl     = &g_mtq_device_vtbl;
    wrap->ref_count  = 1;
    wrap->real_dev   = (MtqDevice *)real_dev_ptr;
    wrap->is_wide    = is_wide;
    wrap->ff_state   = DIGFFS_STOPPED | DIGFFS_EMPTY | DIGFFS_ACTUATORSON;
    wrap->hello_sent = FALSE;
    wrap->is_wheel   = FALSE;
    *out = wrap;
    return DI_OK;
}

/* --------------------------------------------------------------------------
 * IClassFactory Proxy Wrapper
 *
 * F1_25.exe does not call DirectInput8Create. It calls
 *   CoCreateInstance(CLSID_DirectInput8, NULL, CLSCTX_INPROC_SERVER, IID_IDirectInput8W, &pDI)
 * which COM resolves through this DLL's DllGetClassObject -> IClassFactory::CreateInstance
 * -> IDirectInput8W::Initialize(). Forwarding DllGetClassObject straight to Wine handed
 * the game a raw Wine IDirectInput8W, so MacTorqDI was never in the call path at all:
 * no MTQ_MSG_HELLO, no effect interception, and the wheel never re-typed as a driving
 * device. Wrapping the factory puts MtqInput8 back in front of every COM-created object.
 * -------------------------------------------------------------------------- */

typedef struct MtqClassFactory MtqClassFactory;

typedef struct MtqClassFactoryVtbl {
    HRESULT (STDMETHODCALLTYPE *QueryInterface)(MtqClassFactory *This, REFIID riid, LPVOID *ppvObj);
    ULONG   (STDMETHODCALLTYPE *AddRef)(MtqClassFactory *This);
    ULONG   (STDMETHODCALLTYPE *Release)(MtqClassFactory *This);
    HRESULT (STDMETHODCALLTYPE *CreateInstance)(MtqClassFactory *This, LPUNKNOWN pUnkOuter, REFIID riid, LPVOID *ppvObj);
    HRESULT (STDMETHODCALLTYPE *LockServer)(MtqClassFactory *This, BOOL fLock);
} MtqClassFactoryVtbl;

struct MtqClassFactory {
    const MtqClassFactoryVtbl *lpVtbl;
    LONG                       ref_count;
    IClassFactory             *real_factory;
    /* TRUE for CLSID_DirectInput8, FALSE for CLSID_DirectInputDevice8. */
    BOOL                       is_input8;
};

static HRESULT STDMETHODCALLTYPE MtqClassFactory_QueryInterface(
    MtqClassFactory *This, REFIID riid, LPVOID *ppvObj
) {
    if (!ppvObj) return E_POINTER;
    if (IsEqualIID(riid, &IID_IUnknown) || IsEqualIID(riid, &MTQ_IID_IClassFactory)) {
        *ppvObj = This;
        InterlockedIncrement(&This->ref_count);
        return S_OK;
    }
    *ppvObj = NULL;
    return E_NOINTERFACE;
}

static ULONG STDMETHODCALLTYPE MtqClassFactory_AddRef(MtqClassFactory *This) {
    return (ULONG)InterlockedIncrement(&This->ref_count);
}

static ULONG STDMETHODCALLTYPE MtqClassFactory_Release(MtqClassFactory *This) {
    LONG ref = InterlockedDecrement(&This->ref_count);
    if (ref == 0) {
        if (This->real_factory) {
            This->real_factory->lpVtbl->Release(This->real_factory);
        }
        HeapFree(GetProcessHeap(), 0, This);
    }
    return (ULONG)ref;
}

static HRESULT STDMETHODCALLTYPE MtqClassFactory_CreateInstance(
    MtqClassFactory *This, LPUNKNOWN pUnkOuter, REFIID riid, LPVOID *ppvObj
) {
    if (!ppvObj) return E_POINTER;
    *ppvObj = NULL;
    if (!This->real_factory) return CLASS_E_CLASSNOTAVAILABLE;

    mtq_log_guid("IClassFactory::CreateInstance riid", riid);

    LPVOID real_obj = NULL;
    HRESULT hr = This->real_factory->lpVtbl->CreateInstance(This->real_factory, pUnkOuter, riid, &real_obj);
    if (FAILED(hr) || !real_obj) {
        mtq_log("IClassFactory::CreateInstance failed in Wine, hr=0x%08lX", (unsigned long)hr);
        return hr;
    }

    if (This->is_input8) {
        if (IsEqualIID(riid, &MTQ_IID_IDirectInput8W) || IsEqualIID(riid, &MTQ_IID_IDirectInput8A)) {
            BOOL wide = IsEqualIID(riid, &MTQ_IID_IDirectInput8W) ? TRUE : FALSE;
            hr = mtq_wrap_input8(real_obj, wide, ppvObj);
            mtq_log("IClassFactory::CreateInstance -> wrapped IDirectInput8%s in MtqInput8 (hr=0x%08lX)",
                    wide ? "W" : "A", (unsigned long)hr);
            return hr;
        }
    } else {
        if (IsEqualIID(riid, &MTQ_IID_IDirectInputDevice8W) || IsEqualIID(riid, &MTQ_IID_IDirectInputDevice8A)) {
            BOOL wide = IsEqualIID(riid, &MTQ_IID_IDirectInputDevice8W) ? TRUE : FALSE;
            hr = mtq_wrap_device(real_obj, wide, ppvObj);
            mtq_log("IClassFactory::CreateInstance -> wrapped IDirectInputDevice8%s in MtqDevice (hr=0x%08lX)",
                    wide ? "W" : "A", (unsigned long)hr);
            return hr;
        }
    }

    /* Some other interface on the same class — hand back Wine's object untouched. */
    mtq_log("IClassFactory::CreateInstance -> unwrapped passthrough");
    *ppvObj = real_obj;
    return hr;
}

static HRESULT STDMETHODCALLTYPE MtqClassFactory_LockServer(MtqClassFactory *This, BOOL fLock) {
    return This->real_factory ? This->real_factory->lpVtbl->LockServer(This->real_factory, fLock) : S_OK;
}

static const MtqClassFactoryVtbl g_mtq_class_factory_vtbl = {
    MtqClassFactory_QueryInterface,
    MtqClassFactory_AddRef,
    MtqClassFactory_Release,
    MtqClassFactory_CreateInstance,
    MtqClassFactory_LockServer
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
    mtq_log_guid("DirectInput8Create riid", riidltf);

    LPVOID real_di_ptr = NULL;
    if (g_pfn_DirectInput8Create) {
        HRESULT hr = g_pfn_DirectInput8Create(hinst, dwVersion, riidltf, &real_di_ptr, punkOuter);
        if (FAILED(hr)) {
            mtq_log("DirectInput8Create: Wine returned hr=0x%08lX", (unsigned long)hr);
            return hr;
        }
    }

    BOOL wide = IsEqualIID(riidltf, &MTQ_IID_IDirectInput8W) ? TRUE : FALSE;
    HRESULT hr = mtq_wrap_input8(real_di_ptr, wide, ppvOut);
    mtq_log("DirectInput8Create(version=0x%04lX, %s) -> MtqInput8 hr=0x%08lX",
            (unsigned long)dwVersion, wide ? "W" : "A", (unsigned long)hr);
    return hr;
}

HRESULT WINAPI DllCanUnloadNow(void) {
    mtq_load_real_dinput8();
    return g_pfn_DllCanUnloadNow ? g_pfn_DllCanUnloadNow() : S_FALSE;
}

HRESULT WINAPI DllGetClassObject(REFCLSID rclsid, REFIID riid, LPVOID *ppv) {
    if (!ppv) return E_POINTER;
    *ppv = NULL;

    mtq_load_real_dinput8();
    mtq_log_guid("DllGetClassObject rclsid", rclsid);
    mtq_log_guid("DllGetClassObject riid", riid);

    if (!g_pfn_DllGetClassObject) {
        mtq_log("DllGetClassObject: real dinput8 has no DllGetClassObject export");
        return CLASS_E_CLASSNOTAVAILABLE;
    }

    HRESULT hr = g_pfn_DllGetClassObject(rclsid, riid, ppv);
    if (FAILED(hr) || !*ppv) {
        mtq_log("DllGetClassObject: Wine returned hr=0x%08lX", (unsigned long)hr);
        return hr;
    }

    BOOL isInput8 = IsEqualCLSID(rclsid, &MTQ_CLSID_DirectInput8) ? TRUE : FALSE;
    BOOL isDevice8 = IsEqualCLSID(rclsid, &MTQ_CLSID_DirectInputDevice8) ? TRUE : FALSE;
    if ((!isInput8 && !isDevice8) || !IsEqualIID(riid, &MTQ_IID_IClassFactory)) {
        mtq_log("DllGetClassObject: passing through unwrapped (not a DirectInput8 class factory)");
        return hr;
    }

    MtqClassFactory *wrap = (MtqClassFactory *)HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY,
                                                        sizeof(MtqClassFactory));
    if (!wrap) {
        ((IUnknown *)*ppv)->lpVtbl->Release((IUnknown *)*ppv);
        *ppv = NULL;
        return E_OUTOFMEMORY;
    }
    wrap->lpVtbl       = &g_mtq_class_factory_vtbl;
    wrap->ref_count    = 1;
    wrap->real_factory = (IClassFactory *)*ppv;
    wrap->is_input8    = isInput8;
    *ppv = wrap;

    mtq_log("DllGetClassObject: returning MacTorqDI class factory for %s",
            isInput8 ? "CLSID_DirectInput8" : "CLSID_DirectInputDevice8");
    return S_OK;
}

/* Marker export: lets mtq_try_load_candidate recognise another copy of MacTorqDI
 * and refuse to chain two proxies together. Also handy for verifying an install. */
DWORD WINAPI MacTorqDIVersion(void) {
    return (DWORD)MTQ_PROXY_VERSION;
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
    case DLL_PROCESS_ATTACH: {
        g_self_module = hinstDLL;
        DisableThreadLibraryCalls(hinstDLL);
        InitializeCriticalSection(&g_lock);
        g_lock_init = TRUE;
        QueryPerformanceFrequency(&g_qpc_freq);

        char exe[MAX_PATH], self[MAX_PATH];
        exe[0] = self[0] = '\0';
        GetModuleFileNameA(NULL, exe, MAX_PATH);
        GetModuleFileNameA(hinstDLL, self, MAX_PATH);
        mtq_log("==== MacTorqDI %u.%u.%u attached (%u-bit) ====",
                (unsigned)(MTQ_PROXY_VERSION >> 16), (unsigned)((MTQ_PROXY_VERSION >> 8) & 0xFF),
                (unsigned)(MTQ_PROXY_VERSION & 0xFF), (unsigned)(sizeof(void *) * 8));
        mtq_log("host exe  : %s", exe);
        mtq_log("proxy dll : %s", self);
        break;
    }
    case DLL_PROCESS_DETACH:
        mtq_log("==== MacTorqDI detaching ====");
        if (g_log_handle != INVALID_HANDLE_VALUE) {
            CloseHandle(g_log_handle);
            g_log_handle = INVALID_HANDLE_VALUE;
            g_log_enabled = FALSE;
        }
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
