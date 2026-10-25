import AppKit
import Combine
import Foundation
import MacTorqCore

@MainActor
public final class AppViewModel: ObservableObject {
    public let engine: FFBEngine
    public let crossOverManager: CrossOverManager

    @Published public var snapshot = FFBEngineSnapshot()
    @Published public var selectedGame: TelemetryGame = .f1_25
    @Published public var availableUpdate: ReleaseUpdateInfo?
    @Published public var presets: [Preset] = []
    @Published public var editingPreset: Preset = FactoryPresets.generic
    @Published public var bottles: [CrossOverBottle] = []
    @Published public var activeBottlesSearchPath: String = CrossOverManager.defaultBottlesDirectory.path
    @Published public var hasCustomBottlesPath: Bool = false
    @Published public var logs: [LogEntry] = []
    @Published public var selectedLogCategory: LogCategory?
    @Published public var minimumLogLevel: LogLevel = .info
    @Published public var statusBanner: String?
    @Published public var selectedTab: Int = 0

    private var refreshTimer: Timer?

    public init(
        engine: FFBEngine = FFBEngine(),
        crossOverManager: CrossOverManager = CrossOverManager()
    ) {
        self.engine = engine
        self.crossOverManager = crossOverManager
        self.presets = engine.presetStore.all
        self.editingPreset = engine.activePreset
        self.activeBottlesSearchPath = crossOverManager.bottlesDirectory.path
        self.hasCustomBottlesPath = crossOverManager.hasCustomBottlesDirectory
        self.bottles = crossOverManager.discoverBottles()
        self.logs = Log.shared.snapshot()

        _ = engine.autoSelectWheel(forceSimulated: false)
        try? engine.start(bindSockets: true)
        self.selectedGame = engine.activeGame
        refresh()
        checkForUpdates(silentIfCurrent: true)

        self.refreshTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
    }

    public func refresh() {
        snapshot = engine.snapshot()
        selectedGame = snapshot.selectedGame
        logs = Log.shared.snapshot()
    }

    public func selectTelemetryGame(_ game: TelemetryGame) {
        selectedGame = game
        engine.setTelemetryGame(game)
        statusBanner = "Switched telemetry source to \(game.displayName) (\(game.transportSummary))"
        refresh()
    }

    public func checkForUpdates(silentIfCurrent: Bool = false) {
        Task { @MainActor in
            do {
                let info = try await UpdateChecker.shared.checkForUpdates(currentVersion: MacTorqVersion.current)
                if info.isUpdateAvailable {
                    self.availableUpdate = info
                } else if !silentIfCurrent {
                    self.statusBanner = "MacTorq v\(MacTorqVersion.current) is up to date (latest: \(info.tagName))"
                }
            } catch {
                if !silentIfCurrent {
                    self.statusBanner = "Update check failed: \(error.localizedDescription)"
                }
            }
        }
    }

    public func openUpdateDownload(_ info: ReleaseUpdateInfo) {
        if let url = URL(string: info.htmlURL) {
            NSWorkspace.shared.open(url)
        }
    }

    public func toggleEngine() {
        if engine.isRunning {
            engine.stop()
        } else {
            try? engine.start(bindSockets: true)
        }
        refresh()
    }

    public func toggleDemoMode() {
        engine.isDemoModeActive.toggle()
        refresh()
    }

    public func emergencyStop() {
        engine.emergencyStop()
        refresh()
    }

    public func resetClipping() {
        engine.resetClippingStats()
        refresh()
    }

    public func rescanDevices() {
        _ = engine.deviceManager.scanConnectedDevices()
        refresh()
    }

    public func selectDiscoveredWheel(_ wheel: DiscoveredWheel) {
        do {
            let drv = try engine.deviceManager.openDriver(for: wheel)
            engine.setDriver(drv)
            statusBanner = "Activated \(wheel.model.displayName)"
        } catch {
            statusBanner = "Could not open \(wheel.model.displayName): \(error)"
        }
        refresh()
    }

    public func selectSimulatedWheel() {
        engine.setDriver(SimulatedWheelDriver())
        statusBanner = "Switched to Simulated Physics Wheel"
        refresh()
    }

    // MARK: - Presets

    public func selectPreset(_ preset: Preset) {
        editingPreset = preset
        engine.applyPreset(preset)
        refresh()
    }

    public func applyEditingPresetLive() {
        engine.applyPreset(editingPreset)
        if !editingPreset.isFactory {
            try? engine.presetStore.save(editingPreset)
            presets = engine.presetStore.all
        }
        refresh()
    }

    public func duplicateCurrentPreset() {
        do {
            let copy = try engine.presetStore.duplicate(id: editingPreset.id)
            presets = engine.presetStore.all
            selectPreset(copy)
            statusBanner = "Created editable preset '\(copy.name)'"
        } catch {
            statusBanner = "\(error)"
        }
    }

    public func deleteCurrentPreset() {
        guard !editingPreset.isFactory else { return }
        do {
            try engine.presetStore.delete(id: editingPreset.id)
            presets = engine.presetStore.all
            selectPreset(FactoryPresets.generic)
            statusBanner = "Deleted preset"
        } catch {
            statusBanner = "\(error)"
        }
    }

    // MARK: - CrossOver

    public func refreshBottles() {
        activeBottlesSearchPath = crossOverManager.bottlesDirectory.path
        hasCustomBottlesPath = crossOverManager.hasCustomBottlesDirectory
        bottles = crossOverManager.discoverBottles()
    }

    public func chooseCustomBottlesFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose Custom CrossOver Bottles Folder"
        panel.message = "Select your CrossOver Bottles folder or a specific Wine bottle directory."
        panel.prompt = "Choose Folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = true
        panel.directoryURL = crossOverManager.bottlesDirectory

        if panel.runModal() == .OK, let selectedURL = panel.url {
            setCustomBottlesFolder(selectedURL)
        }
    }

    public func setCustomBottlesFolder(_ url: URL) {
        crossOverManager.setCustomBottlesDirectory(url)
        refreshBottles()
        statusBanner = "Custom bottles folder set to \(url.path) (\(bottles.count) bottle(s) found)"
    }

    public func resetBottlesFolderToDefault() {
        crossOverManager.resetBottlesDirectoryToDefault()
        refreshBottles()
        statusBanner = "Reset CrossOver bottles folder to default (\(activeBottlesSearchPath))"
    }

    public func installProxy(into bottle: CrossOverBottle) {
        do {
            _ = try crossOverManager.installProxy(into: bottle)
            refreshBottles()
            statusBanner = "Installed MacTorqDI dinput8.dll into '\(bottle.name)'"
        } catch {
            statusBanner = "\(error)"
        }
    }

    public func uninstallProxy(from bottle: CrossOverBottle) {
        do {
            _ = try crossOverManager.uninstallProxy(from: bottle)
            refreshBottles()
            statusBanner = "Removed MacTorqDI proxy from '\(bottle.name)'"
        } catch {
            statusBanner = "\(error)"
        }
    }

    // MARK: - Logs

    public var filteredLogs: [LogEntry] {
        logs.filter { entry in
            guard entry.level >= minimumLogLevel else { return false }
            if let cat = selectedLogCategory, entry.category != cat { return false }
            return true
        }
    }

    public func clearLogs() {
        Log.shared.clear()
        logs = []
    }
}
