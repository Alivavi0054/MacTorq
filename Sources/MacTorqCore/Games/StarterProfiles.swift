import Foundation

/// Pre-configured starter profiles for the 10 catalog racing games.
public enum StarterProfiles {

    public static let f1_25 = GameProfile(
        id: "f1-25",
        name: "F1 25",
        steamAppId: 3059520,
        executableName: "F1_25.exe",
        launchMethod: .runtime,
        telemetrySource: .f1,
        defaultPreset: "F1 25 — Direct Drive (8 Nm)",
        rendererChoice: .d3dmetal,
        knownIssues: [
            "Requires D3DMetal (or DXMT fallback) on Apple Silicon with MSync disabled if startup hangs occur.",
            "Not supported on macOS/Wine due to EA Javelin Anti-Cheat."
        ],
        antiCheatFlag: true
    )

    public static let assettoCorsa = GameProfile(
        id: "assetto-corsa",
        name: "Assetto Corsa",
        steamAppId: 244210,
        executableName: "acs.exe",
        launchMethod: .runtime,
        telemetrySource: .ac,
        defaultPreset: "Assetto Corsa — GT3 / Road",
        rendererChoice: .dxvk,
        knownIssues: [
            "Direct3D 11 race engine (acs.exe) runs cleanly under DXVK or D3DMetal.",
            "Original WPF launcher requires .NET 4.8; launching via Content Manager or acs.exe directly is recommended."
        ],
        antiCheatFlag: false
    )

    public static let beamNGDrive = GameProfile(
        id: "beamng-drive",
        name: "BeamNG.drive",
        steamAppId: 284160,
        executableName: "BeamNG.drive.x64.exe",
        launchMethod: .runtime,
        telemetrySource: .beamng,
        defaultPreset: "BeamNG.drive — Rally / Off-Road",
        rendererChoice: .d3dmetal,
        knownIssues: [
            "Enable OutGauge (:4445) and MotionSim (:4444) in Options > Other for full telemetry-driven haptics.",
            "Supports both D3DMetal and DXMT renderers."
        ],
        antiCheatFlag: false
    )

    public static let assettoCorsaCompetizione = GameProfile(
        id: "assetto-corsa-competizione",
        name: "Assetto Corsa Competizione",
        steamAppId: 805550,
        executableName: "AC2-Win64-Shipping.exe",
        launchMethod: .runtime,
        telemetrySource: .ac,
        defaultPreset: "Assetto Corsa — GT3 / Road",
        rendererChoice: .d3dmetal,
        knownIssues: [
            "Unreal Engine 4 Direct3D 11 title; runs with highest frame pacing under D3DMetal (DXMT fallback supported)."
        ],
        antiCheatFlag: false
    )

    public static let rFactor2 = GameProfile(
        id: "rfactor-2",
        name: "rFactor 2",
        steamAppId: 365960,
        executableName: "rFactor2.exe",
        launchMethod: .runtime,
        telemetrySource: .none,
        defaultPreset: "Assetto Corsa — GT3 / Road",
        rendererChoice: .d3dmetal,
        knownIssues: [
            "Receives native 500 Hz DirectInput force feedback through the MacTorqDI proxy.",
            "Telemetry-driven haptics require a compatible rFactor 2 shared-memory parser plugin."
        ],
        antiCheatFlag: false
    )

    /// Steam's launch option is `start_protected_game.exe` (Easy Anti-Cheat), which cannot run
    /// under Wine, so the game executable is started directly: offline sessions only.
    /// The d2d1 patch is Ybernz/lmu-d2d1-crossover v1.0 (a port of JacKeTUs' Proton fix):
    /// Wine 11's `CreateSpriteBatch` is a stub, and LMU crashes loading a session with
    /// "Failed to allocate ID2D1SpriteBatch" without it.
    public static let leMansUltimate = GameProfile(
        id: "le-mans-ultimate",
        name: "Le Mans Ultimate",
        steamAppId: 2399420,
        executableName: "Le Mans Ultimate.exe",
        launchMethod: .runtime,
        telemetrySource: .none,
        defaultPreset: FactoryPresets.leMansUltimateName,
        rendererChoice: .dxmt,
        knownIssues: [
            "Offline only: online races require Easy Anti-Cheat, which does not run under Wine on macOS. MacTorq starts Le Mans Ultimate.exe directly, skipping the anti-cheat launcher.",
            "Receives native DirectInput force feedback through the MacTorqDI proxy.",
            "Uses a community d2d1.dll (sprite-batch fix) for this game only; translucent HUD sprites can look too faint."
        ],
        antiCheatFlag: false,
        dllPatches: [
            NativeDLLPatch(
                dllName: "d2d1",
                downloadURL: "https://github.com/Ybernz/lmu-d2d1-crossover/releases/download/v1.0/d2d1.dll",
                sha256: "b55b75d6f9b1c50ff0d302e3dff9c9f22b47f3107890ac321b9de875054bf06c")
        ],
        needsSteamInBackground: true
    )

    public static let automobilista2 = GameProfile(
        id: "automobilista-2",
        name: "Automobilista 2",
        steamAppId: 1066890,
        executableName: "AMS2AVX.exe",
        launchMethod: .runtime,
        telemetrySource: .none,
        defaultPreset: "Assetto Corsa — GT3 / Road",
        rendererChoice: .d3dmetal,
        knownIssues: [
            "Madness Engine Direct3D 11 title; receives native 500 Hz DirectInput force feedback via MacTorqDI."
        ],
        antiCheatFlag: false
    )

    public static let eaSportsWRC = GameProfile(
        id: "ea-sports-wrc",
        name: "EA SPORTS WRC",
        steamAppId: 1849250,
        executableName: "WRC.exe",
        launchMethod: .runtime,
        telemetrySource: .none,
        defaultPreset: "BeamNG.drive — Rally / Off-Road",
        rendererChoice: .d3dmetal,
        knownIssues: [
            "Not supported on macOS/Wine due to mandatory kernel-level EA Javelin Anti-Cheat enforcement."
        ],
        antiCheatFlag: true
    )

    public static let dirtRally2 = GameProfile(
        id: "dirt-rally-2-0",
        name: "DiRT Rally 2.0",
        steamAppId: 690790,
        executableName: "dirtrally2.exe",
        launchMethod: .runtime,
        telemetrySource: .none,
        defaultPreset: "BeamNG.drive — Rally / Off-Road",
        rendererChoice: .d3dmetal,
        knownIssues: [
            "EGO Engine Direct3D 11 title; receives native 500 Hz DirectInput force feedback via MacTorqDI."
        ],
        antiCheatFlag: false
    )

    public static let iRacing = GameProfile(
        id: "iracing",
        name: "iRacing",
        steamAppId: 266410,
        executableName: "iRacingSim64DX11.exe",
        launchMethod: .runtime,
        telemetrySource: .none,
        defaultPreset: "Assetto Corsa — GT3 / Road",
        rendererChoice: .d3dmetal,
        knownIssues: [
            "Not supported on macOS/Wine due to mandatory kernel-level Easy Anti-Cheat (EAC) / EOS enforcement."
        ],
        antiCheatFlag: true
    )

    /// Complete starter catalog in display order.
    public static let all: [GameProfile] = [
        f1_25,
        assettoCorsa,
        beamNGDrive,
        assettoCorsaCompetizione,
        rFactor2,
        leMansUltimate,
        automobilista2,
        dirtRally2,
        eaSportsWRC,
        iRacing,
    ]
}
