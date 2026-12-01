import Foundation

/// Live connection state of the CrossOver `MacTorqDI` DirectInput8 proxy bridge.
public struct BridgeClientStatus: Sendable, Equatable {
    public var connected: Bool = false
    public var hello: BridgeProtocol.Hello?
    public var lastMessageNs: UInt64 = 0
    public var lastSequence: UInt32 = 0
    public var messageCount: UInt64 = 0
    public var activeEffects: Int = 0
    public var playingEffects: Int = 0

    public init() {}

    public func isFresh(nowNs: UInt64, timeoutMs: Double = 2500) -> Bool {
        guard connected, lastMessageNs > 0, nowNs >= lastMessageNs else { return false }
        return Double(nowNs &- lastMessageNs) / 1_000_000 <= timeoutMs
    }
}

/// One sample in the rolling force/clipping history buffer (used by the SwiftUI live meter & oscilloscope).
public struct ForceTelemetrySample: Sendable, Equatable, Identifiable {
    public var id: UInt64
    public var timestampNs: UInt64
    public var requestedTorque: Double
    public var outputTorque: Double
    public var nativeForce: Double
    public var aligningForce: Double
    public var hapticsForce: Double
    public var conditioningForce: Double
    public var steeringAngleDeg: Double
    public var clipped: Bool

    public init(
        id: UInt64,
        timestampNs: UInt64,
        requestedTorque: Double,
        outputTorque: Double,
        nativeForce: Double,
        aligningForce: Double,
        hapticsForce: Double,
        conditioningForce: Double,
        steeringAngleDeg: Double,
        clipped: Bool
    ) {
        self.id = id
        self.timestampNs = timestampNs
        self.requestedTorque = requestedTorque
        self.outputTorque = outputTorque
        self.nativeForce = nativeForce
        self.aligningForce = aligningForce
        self.hapticsForce = hapticsForce
        self.conditioningForce = conditioningForce
        self.steeringAngleDeg = steeringAngleDeg
        self.clipped = clipped
    }
}

/// Complete point-in-time status of `FFBEngine` for UI rendering and CLI reporting.
public struct FFBEngineSnapshot: Sendable, Equatable {
    public var isRunning: Bool = false
    public var demoModeActive: Bool = false
    public var selectedGame: TelemetryGame = .f1_25
    public var updateRateHz: Double = 500
    public var activeWheelModel: WheelModel = WheelCatalog.simulated
    public var activeWheelCapabilities: WheelCapabilities = WheelCapabilities()
    public var discoveredWheels: [DiscoveredWheel] = []
    public var activePreset: Preset = FactoryPresets.generic
    public var wheelState: WheelState = WheelState()
    public var telemetry: TelemetrySnapshot = TelemetrySnapshot()
    public var telemetryFresh: Bool = false
    public var bridgeStatus: BridgeClientStatus = BridgeClientStatus()
    public var haptics: HapticsBreakdown = HapticsBreakdown()
    public var nativeForce: Double = 0
    public var requestedTorque: Double = 0
    public var outputTorque: Double = 0
    public var clipped: Bool = false
    public var clipLevel: Double = 0
    public var peakTorque: Double = 0
    public var clipRatio: Double = 0
    public var clipCount: UInt64 = 0
    public var sampleCount: UInt64 = 0
    public var loopStats: RealtimeLoopStats = RealtimeLoopStats()
    public var telemetryUDPStats: UDPReceiverStats = UDPReceiverStats()
    public var bridgeUDPStats: UDPReceiverStats = UDPReceiverStats()
    public var history: [ForceTelemetrySample] = []

    public init() {}

    /// Estimated physical output torque in Newton-metres based on the active wheel's rated torque.
    public var outputTorqueNm: Double {
        outputTorque * activeWheelModel.maxTorqueNm
    }
}

/// Configuration for `FFBEngine`.
public struct FFBEngineConfiguration: Sendable, Equatable, Codable {
    public var selectedGame: TelemetryGame = .f1_25
    public var telemetryPort: UInt16 = F1TelemetryParser.defaultPort
    public var telemetryBindAddress: String = "0.0.0.0"
    public var beamNGPort: UInt16 = BeamNGTelemetryParser.defaultPort
    public var bridgePort: UInt16 = BridgeProtocol.defaultPort
    public var bridgeBindAddress: String = "127.0.0.1"
    public var telemetryForwardHost: String?
    public var telemetryForwardPort: UInt16 = 20778
    public var targetRateHz: Double = 500
    public var preferSimulatedWheelWhenNoHardware: Bool = true

    public init() {}
}

/// Real-time Force Feedback coordinator joining F1 25 / Assetto Corsa / BeamNG.drive telemetry,
/// CrossOver DirectInput 8 bridge UDP, `HapticsEngine`, `TorqueLimiter`, `PresetStore`, and USB HID `WheelDriver`s.
public final class FFBEngine: @unchecked Sendable {
    public static let historyCapacity = 240

    public let deviceManager: HIDDeviceManager
    public let presetStore: PresetStore
    public let telemetryState = TelemetryState()
    public let effectStore = DIEffectStore()
    public let assettoCorsaReader: AssettoCorsaSharedMemoryReader

    private struct RenderContext: Sendable {
        var config: FFBEngineConfiguration
        var preset: Preset
        var conditionScaling = ConditionScaling()
        var wheelEstimator = WheelStateEstimator()
        var hapticsEngine: HapticsEngine
        var limiter: TorqueLimiter
        var bridgeStatus = BridgeClientStatus()
        var lastNativeForce: Double = 0
        var lastHaptics = HapticsBreakdown()
        var lastLimiterOut = LimiterOutput(command: 0, requested: 0, clipped: false)
        var lastLEDUpdateNs: UInt64 = 0
        var lastHistoryRecordNs: UInt64 = 0
        var lastACPollNs: UInt64 = 0
        var nextSampleID: UInt64 = 1
        var history: [ForceTelemetrySample] = []
        var demoModeActive: Bool = false
        var demoPhaseSec: Double = 0
    }

    private let renderLock: Locked<RenderContext>
    private let driverLock = Locked<WheelDriver>(SimulatedWheelDriver())
    private let runningLock = Locked(false)
    /// Last hardware wheel bound by `setDriver`, used to recover after a USB re-enumeration.
    private let lastHardwareWheelLock = Locked<DiscoveredWheel?>(nil)
    /// Rate limiter for the undecodable-datagram warning.
    private let lastUndecodableLogNsLock = Locked<UInt64>(0)

    private var realtimeLoop: RealtimeLoop?
    private var telemetryReceiver: UDPReceiver?
    private var beamNGReceiver: UDPReceiver?
    private var bridgeReceiver: UDPReceiver?
    private var telemetryForwarder: UDPSender?

    public init(
        configuration: FFBEngineConfiguration = FFBEngineConfiguration(),
        deviceManager: HIDDeviceManager = HIDDeviceManager(),
        presetStore: PresetStore = PresetStore(),
        assettoCorsaReader: AssettoCorsaSharedMemoryReader = AssettoCorsaSharedMemoryReader(),
        initialDriver: WheelDriver? = nil
    ) {
        self.deviceManager = deviceManager
        self.presetStore = presetStore
        self.assettoCorsaReader = assettoCorsaReader
        let defaultPreset = presetStore.defaultPreset(forWheel: initialDriver?.model.id ?? "generic")
        let ctx = RenderContext(
            config: configuration,
            preset: defaultPreset,
            hapticsEngine: HapticsEngine(sampleRateHz: configuration.targetRateHz),
            limiter: TorqueLimiter(settings: defaultPreset.limiterSettings)
        )
        self.renderLock = Locked(ctx)

        let driver = initialDriver ?? SimulatedWheelDriver()
        driver.setPedalSettings(defaultPreset.pedals)
        self.driverLock.set(driver)
        bindDriverInput(driver)
    }

    deinit {
        stop()
    }

    public var isRunning: Bool { runningLock.value }

    public var activeDriver: WheelDriver { driverLock.value }

    public var activePreset: Preset {
        get { renderLock.withLock { $0.preset } }
        set { applyPreset(newValue) }
    }

    public var configuration: FFBEngineConfiguration {
        renderLock.withLock { $0.config }
    }

    public var activeGame: TelemetryGame {
        get { renderLock.withLock { $0.config.selectedGame } }
        set { setTelemetryGame(newValue) }
    }

    /// Switches the active telemetry game source (*F1 25*, *Assetto Corsa*, or *BeamNG.drive*).
    public func setTelemetryGame(_ game: TelemetryGame) {
        renderLock.withLock { ctx in
            ctx.config.selectedGame = game
            ctx.lastACPollNs = 0
        }
        telemetryState.reset()
        assettoCorsaReader.reset()
        logNotice(.telemetry, "Switched active telemetry source to \(game.displayName) (\(game.transportSummary))")
    }

    public var isDemoModeActive: Bool {
        get { renderLock.withLock { $0.demoModeActive } }
        set {
            renderLock.withLock {
                $0.demoModeActive = newValue
                $0.demoPhaseSec = 0
            }
            logInfo(.engine, "Demo telemetry synthesizer \(newValue ? "enabled" : "disabled")")
        }
    }

    /// Applies a new preset, clamping to the active wheel's rotation limits and updating hardware range & limiter.
    public func applyPreset(_ preset: Preset) {
        let driver = driverLock.value
        let validated = preset.validated(maxRotation: driver.capabilities.maxRotationDegrees)
        renderLock.withLock { ctx in
            ctx.preset = validated
            ctx.limiter.settings = validated.limiterSettings
        }
        driver.setPedalSettings(validated.pedals)
        if driver.capabilities.canSetRange {
            try? driver.setRotationRange(validated.steering.rotationDegrees)
        }
        logInfo(.presets, "Applied preset '\(validated.name)' (mode=\(validated.mode.rawValue), rotation=\(Int(validated.steering.rotationDegrees))°)")
    }

    /// Switches the active `WheelDriver`, initializing it and binding its input report callback.
    public func setDriver(_ newDriver: WheelDriver) {
        let oldDriver = driverLock.withLock { d -> WheelDriver in
            let prev = d
            d = newDriver
            return prev
        }
        if oldDriver !== newDriver {
            oldDriver.transport.setInputReportHandler(nil)
            oldDriver.shutdown()
            // Release the old IOHIDDevice before the new transport opens, so re-selecting
            // the same wheel cannot leave two open handles on one device.
            oldDriver.transport.close()
        }

        do {
            try newDriver.initialize()
        } catch {
            logWarning(.hid, "Failed to initialize \(newDriver.model.displayName): \(error)")
        }

        let (rotation, pedals) = renderLock.withLock { ctx -> (Double, PedalSettings) in
            ctx.wheelEstimator.reset()
            ctx.preset = ctx.preset.validated(maxRotation: newDriver.capabilities.maxRotationDegrees)
            return (ctx.preset.steering.rotationDegrees, ctx.preset.pedals)
        }
        newDriver.setPedalSettings(pedals)
        if newDriver.capabilities.canSetRange {
            try? newDriver.setRotationRange(rotation)
        }
        bindDriverInput(newDriver)
        rememberHardwareBinding(newDriver)
        logNotice(.hid, "Active wheel driver set to \(newDriver.model.displayName) [\(newDriver.transport.info.vidPid)]")
    }

    // MARK: - Hot-plug recovery

    /// Records the hardware wheel currently bound, so it can be recovered after a USB reset.
    /// Selecting the simulated wheel clears it, which is what keeps hot-plug recovery from
    /// overriding a deliberate choice of simulated physics.
    private func rememberHardwareBinding(_ driver: WheelDriver) {
        if driver.transport is IOHIDTransport {
            lastHardwareWheelLock.set(DiscoveredWheel(
                info: driver.transport.info,
                model: driver.model,
                hasDriver: true
            ))
        } else {
            lastHardwareWheelLock.set(nil)
        }
    }

    /// Reacts to `HIDDeviceManager` hot-plug events.
    ///
    /// CrossOver's `winebus.sys` re-probes the G29 on USB when F1 25 launches, which makes
    /// macOS tear down the old `IOHIDDevice` and publish a new one under a fresh registry ID.
    /// Without this the engine kept a dead handle: input stopped and re-opening failed with
    /// `kIOReturnBadArgument`. Here the re-enumerated wheel is re-bound within one callback.
    private func handleDeviceListChange(_ wheels: [DiscoveredWheel]) {
        guard let remembered = lastHardwareWheelLock.value else { return }
        let driver = driverLock.value

        let stillAttached = wheels.contains { $0.info.registryID == remembered.info.registryID }
        let replacement = wheels.first {
            $0.info.vendorID == remembered.info.vendorID && $0.info.productID == remembered.info.productID
        }

        if stillAttached, driver.transport is IOHIDTransport {
            return // nothing changed for the active wheel
        }

        guard let replacement else {
            if driver.transport is IOHIDTransport {
                logWarning(.hid, "\(remembered.model.displayName) disconnected — falling back to simulated wheel")
                let sim = SimulatedWheelDriver()
                setDriver(sim)
                // setDriver clears the remembered binding; restore it so a replug recovers.
                lastHardwareWheelLock.set(remembered)
            }
            return
        }

        if driver.transport is IOHIDTransport,
           driver.transport.info.registryID == replacement.info.registryID {
            return // already bound to this exact device
        }

        do {
            let rebound = try deviceManager.openDriver(for: replacement)
            setDriver(rebound)
            logNotice(.hid, "Re-bound \(rebound.model.displayName) after USB re-enumeration")
        } catch {
            logWarning(.hid, "Could not re-bind \(replacement.model.displayName): \(error)")
            lastHardwareWheelLock.set(remembered)
        }
    }

    /// Scans USB HID devices and attaches the first supported wheel, or falls back to `SimulatedWheelDriver`.
    @discardableResult
    public func autoSelectWheel(forceSimulated: Bool = false) -> WheelDriver {
        if forceSimulated {
            let sim = SimulatedWheelDriver()
            setDriver(sim)
            return sim
        }
        let found = deviceManager.scanConnectedDevices()
        if let firstSupported = found.first(where: \.hasDriver) ?? found.first {
            do {
                let drv = try deviceManager.openDriver(for: firstSupported)
                setDriver(drv)
                let matchingPreset = presetStore.defaultPreset(forWheel: drv.model.id)
                applyPreset(matchingPreset)
                return drv
            } catch {
                logWarning(.hid, "Could not open \(firstSupported.model.displayName): \(error)")
            }
        }
        let sim = SimulatedWheelDriver()
        setDriver(sim)
        return sim
    }

    /// Starts the UDP receivers (telemetry + DirectInput bridge), hot-plug monitor, and real-time FFB loop.
    public func start(bindSockets: Bool = true) throws {
        guard !runningLock.withLock({ r -> Bool in
            if r { return true }
            r = true
            return false
        }) else { return }

        let cfg = renderLock.withLock { $0.config }
        let driver = driverLock.value
        try? driver.initialize()
        let rot = renderLock.withLock { $0.preset.steering.rotationDegrees }
        if driver.capabilities.canSetRange {
            try? driver.setRotationRange(rot)
        }

        if let fwdHost = cfg.telemetryForwardHost, !fwdHost.isEmpty {
            telemetryForwarder = try? UDPSender(host: fwdHost, port: cfg.telemetryForwardPort)
        }

        if bindSockets {
            let telReceiver = UDPReceiver(
                port: cfg.telemetryPort,
                bindAddress: cfg.telemetryBindAddress,
                name: "app.mactorq.udp.telemetry"
            ) { [weak self] datagram, nowNs in
                self?.handleTelemetryDatagram(datagram, nowNs: nowNs)
            }
            do {
                try telReceiver.start()
                telemetryReceiver = telReceiver
                logInfo(.telemetry, "Listening for F1 25 UDP telemetry on \(cfg.telemetryBindAddress):\(cfg.telemetryPort)")
            } catch {
                logWarning(.telemetry, "Telemetry UDP bind warning: \(error)")
            }

            let beamReceiver = UDPReceiver(
                port: cfg.beamNGPort,
                bindAddress: cfg.telemetryBindAddress,
                name: "app.mactorq.udp.beamng"
            ) { [weak self] datagram, nowNs in
                self?.handleBeamNGDatagram(datagram, nowNs: nowNs)
            }
            do {
                try beamReceiver.start()
                beamNGReceiver = beamReceiver
                logInfo(.telemetry, "Listening for BeamNG.drive UDP telemetry on \(cfg.telemetryBindAddress):\(cfg.beamNGPort)")
            } catch {
                logWarning(.telemetry, "BeamNG UDP bind warning: \(error)")
            }

            let brReceiver = UDPReceiver(
                port: cfg.bridgePort,
                bindAddress: cfg.bridgeBindAddress,
                name: "app.mactorq.udp.bridge"
            ) { [weak self] datagram, nowNs in
                self?.handleBridgeDatagram(datagram, nowNs: nowNs)
            }
            do {
                try brReceiver.start()
                bridgeReceiver = brReceiver
                logInfo(.bridge, "Listening for MacTorqDI bridge on \(cfg.bridgeBindAddress):\(cfg.bridgePort)")
            } catch {
                logWarning(.bridge, "Bridge UDP bind warning: \(error)")
            }
        }

        // Hot-plug monitoring. Without this the engine never noticed the G29 being
        // re-enumerated when CrossOver launched the game, and silently kept a dead handle.
        deviceManager.startMonitoring { [weak self] wheels in
            // Hop off the IOHIDManager callback before opening/closing devices, so IOKit is
            // never re-entered while it is still delivering a matching/removal notification.
            DispatchQueue.main.async {
                self?.handleDeviceListChange(wheels)
            }
        }

        let rate = clamp(min(cfg.targetRateHz, driver.preferredUpdateRateHz), 50, 1000)
        renderLock.withLock {
            $0.hapticsEngine = HapticsEngine(sampleRateHz: rate)
        }

        let loop = RealtimeLoop(name: "app.mactorq.ffb.render", rateHz: rate) { [weak self] nowNs, dt in
            self?.renderTick(nowNs: nowNs, dt: dt)
        }
        realtimeLoop = loop
        loop.start()
        logNotice(.engine, "FFBEngine started at \(Int(rate)) Hz with \(driver.model.displayName)")
    }

    /// Stops the real-time loop, closes UDP sockets, and zeroes hardware forces safely.
    public func stop() {
        let wasRunning = runningLock.withLock { r -> Bool in
            let prev = r
            r = false
            return prev
        }
        realtimeLoop?.stop()
        realtimeLoop = nil
        telemetryReceiver?.stop()
        telemetryReceiver = nil
        beamNGReceiver?.stop()
        beamNGReceiver = nil
        bridgeReceiver?.stop()
        bridgeReceiver = nil
        telemetryForwarder = nil
        deviceManager.stopMonitoring()

        driverLock.value.shutdown()
        if wasRunning {
            logNotice(.engine, "FFBEngine stopped and wheel torque zeroed")
        }
    }

    /// Resets clipping counters and peak hold indicators.
    public func resetClippingStats() {
        renderLock.withLock {
            $0.limiter.resetCounters()
            $0.limiter.reset()
        }
    }

    /// Emergency zero-torque stop ("Panic / Safe Stop").
    public func emergencyStop() {
        effectStore.stopAll(nowNs: MonotonicClock.nanoseconds())
        renderLock.withLock {
            $0.limiter.reset()
            $0.hapticsEngine.reset()
        }
        try? driverLock.value.setTorque(0)
        logWarning(.ffb, "Emergency stop triggered — all forces zeroed")
    }

    // MARK: - Packet Ingestion

    public func handleTelemetryDatagram(_ datagram: UnsafeRawBufferPointer, nowNs: UInt64 = MonotonicClock.nanoseconds()) {
        if let fwd = telemetryForwarder {
            _ = fwd.send(datagram)
        }
        if let packet = try? F1TelemetryParser.parse(datagram) {
            telemetryState.ingest(packet, nowNs: nowNs)
            return
        }
        // An F1-format datagram that still failed to decode must not be retried as BeamNG:
        // the OutGauge parser accepts anything over 92 bytes, so it would reinterpret the
        // F1 payload as floats and push garbage telemetry into the FFB pipeline.
        if F1TelemetryParser.looksLikeF1Datagram(datagram) {
            reportUndecodableF1Datagram(datagram, nowNs: nowNs)
            return
        }
        if let beamPacket = try? BeamNGTelemetryParser.parse(datagram) {
            telemetryState.ingestBeamNG(beamPacket, nowNs: nowNs)
        }
    }

    /// Logs an undecodable F1 datagram at most once every 5 seconds.
    /// Without this the engine would silently sit on `WAITING` with no explanation, and
    /// logging per datagram would emit at the game's send rate.
    private func reportUndecodableF1Datagram(_ datagram: UnsafeRawBufferPointer, nowNs: UInt64) {
        let shouldLog = lastUndecodableLogNsLock.withLock { last -> Bool in
            if last != 0 && nowNs &- last < 5_000_000_000 { return false }
            last = nowNs
            return true
        }
        guard shouldLog else { return }
        let reason: String
        do {
            _ = try F1TelemetryParser.parse(datagram)
            reason = "decoded on retry"
        } catch let e as F1ParseError {
            reason = e.description
        } catch {
            reason = "\(error)"
        }
        logWarning(.telemetry, "Ignoring undecodable F1 datagram (\(datagram.count) bytes): \(reason)")
    }

    public func handleBeamNGDatagram(_ datagram: UnsafeRawBufferPointer, nowNs: UInt64 = MonotonicClock.nanoseconds()) {
        guard let packet = try? BeamNGTelemetryParser.parse(datagram) else { return }
        telemetryState.ingestBeamNG(packet, nowNs: nowNs)
    }

    public func handleBridgeDatagram(_ datagram: UnsafeRawBufferPointer, nowNs: UInt64 = MonotonicClock.nanoseconds()) {
        guard let (header, message) = try? BridgeProtocol.decode(datagram) else { return }
        ingestBridgeMessage(header: header, message: message, nowNs: nowNs)
    }

    public func ingestBridgeMessage(
        header: BridgeProtocol.Header,
        message: BridgeProtocol.Message,
        nowNs: UInt64 = MonotonicClock.nanoseconds()
    ) {
        switch message {
        case let .hello(hello):
            effectStore.reset(nowNs: nowNs)
            renderLock.withLock { ctx in
                ctx.bridgeStatus.connected = true
                ctx.bridgeStatus.hello = hello
                ctx.bridgeStatus.lastMessageNs = nowNs
                ctx.bridgeStatus.lastSequence = header.sequence
                ctx.bridgeStatus.messageCount &+= 1
            }
            logNotice(.bridge, "Bridge client connected: \(hello.exeName) (\(hello.deviceName), v\(hello.proxyVersionString))")

        case .goodbye:
            effectStore.stopAll(nowNs: nowNs)
            renderLock.withLock { ctx in
                ctx.bridgeStatus.connected = false
                ctx.bridgeStatus.lastMessageNs = nowNs
                ctx.bridgeStatus.lastSequence = header.sequence
                ctx.bridgeStatus.messageCount &+= 1
            }
            logNotice(.bridge, "Bridge client disconnected")

        case let .heartbeat(effects, playing):
            renderLock.withLock { ctx in
                ctx.bridgeStatus.connected = true
                ctx.bridgeStatus.activeEffects = Int(effects)
                ctx.bridgeStatus.playingEffects = Int(playing)
                ctx.bridgeStatus.lastMessageNs = nowNs
                ctx.bridgeStatus.lastSequence = header.sequence
                ctx.bridgeStatus.messageCount &+= 1
            }

        case let .effectSet(es):
            effectStore.upsert(id: es.effectID, params: es.params, nowNs: nowNs)
            if es.flags.contains(.start) {
                effectStore.start(id: es.effectID, iterations: es.iterations, solo: false, nowNs: nowNs)
            }
            recordBridgeActivity(header: header, nowNs: nowNs)

        case let .effectStart(id, iterations, solo):
            effectStore.start(id: id, iterations: iterations, solo: solo, nowNs: nowNs)
            recordBridgeActivity(header: header, nowNs: nowNs)

        case let .effectStop(id):
            effectStore.stop(id: id, nowNs: nowNs)
            recordBridgeActivity(header: header, nowNs: nowNs)

        case let .effectUnload(id):
            effectStore.unload(id: id, nowNs: nowNs)
            recordBridgeActivity(header: header, nowNs: nowNs)

        case let .deviceCommand(cmd):
            switch cmd {
            case .reset: effectStore.reset(nowNs: nowNs)
            case .stopAll: effectStore.stopAll(nowNs: nowNs)
            case .pause: effectStore.setPaused(true)
            case .resume: effectStore.setPaused(false)
            case .actuatorsOn: effectStore.setActuators(true)
            case .actuatorsOff: effectStore.setActuators(false)
            }
            recordBridgeActivity(header: header, nowNs: nowNs)

        case let .deviceGain(gain):
            effectStore.setDeviceGain(Double(gain) / 10_000.0)
            recordBridgeActivity(header: header, nowNs: nowNs)

        case let .autocenter(enabled):
            effectStore.setAutocenterRequested(enabled)
            recordBridgeActivity(header: header, nowNs: nowNs)
        }
    }

    private func recordBridgeActivity(header: BridgeProtocol.Header, nowNs: UInt64) {
        renderLock.withLock { ctx in
            ctx.bridgeStatus.connected = true
            ctx.bridgeStatus.lastMessageNs = nowNs
            ctx.bridgeStatus.lastSequence = header.sequence
            ctx.bridgeStatus.messageCount &+= 1
            ctx.bridgeStatus.activeEffects = effectStore.effectCount
            ctx.bridgeStatus.playingEffects = effectStore.playingCount
        }
    }

    // MARK: - Real-Time Render Tick

    /// Executes one deterministic FFB synthesis + mixing + limiting + driver output step.
    /// Can be called directly by tests via `stepManual(nowNs:dt:)`.
    @discardableResult
    public func stepManual(nowNs: UInt64 = MonotonicClock.nanoseconds(), dt: Double = 1.0 / 500.0) -> LimiterOutput {
        renderTick(nowNs: nowNs, dt: dt)
        return renderLock.withLock { $0.lastLimiterOut }
    }

    private func renderTick(nowNs: UInt64, dt: Double) {
        let driver = driverLock.value

        // If built-in demo mode is active, advance the virtual lap telemetry
        let shouldSynthesizeDemo = renderLock.withLock { ctx -> Double? in
            guard ctx.demoModeActive else { return nil }
            ctx.demoPhaseSec += dt
            return ctx.demoPhaseSec
        }
        if let tSec = shouldSynthesizeDemo {
            let packets = TelemetrySimulator.makeDemoPackets(timeSeconds: tSec)
            for p in packets {
                telemetryState.ingest(p, nowNs: nowNs)
            }
            if let sim = driver as? SimulatedWheelDriver {
                let targetSteer = sin(tSec * 1.15) * 0.48 + 0.15 * sin(tSec * 2.7)
                let throttle = clamp(0.55 + 0.45 * sin(tSec * 0.9), 0, 1)
                let brake = clamp(-sin(tSec * 0.9) * 0.85, 0, 1)
                sim.setUserControls(handTarget: targetSteer, throttle: throttle, brake: brake)
            }
        }

        // If Assetto Corsa mode is selected (and not in synthetic demo mode), poll shared memory at ~250 Hz
        let shouldPollAC = renderLock.withLock { ctx -> Bool in
            guard ctx.config.selectedGame == .assettoCorsa, !ctx.demoModeActive else { return false }
            if nowNs &- ctx.lastACPollNs >= 4_000_000 {
                ctx.lastACPollNs = nowNs
                return true
            }
            return false
        }
        if shouldPollAC {
            _ = assettoCorsaReader.poll(into: telemetryState, nowNs: nowNs)
        }

        let telSnap = telemetryState.snapshot()
        let telFresh = telSnap.isFresh(nowNs: nowNs, timeoutMs: 350)

        let (limiterOut, ledFraction, ledFlash, shouldSendLEDs) = renderLock.withLock {
            ctx -> (LimiterOutput, Double, Double, Bool) in
            let wheel = ctx.wheelEstimator.state
            let preset = ctx.preset
            let halfLock = max(45.0, preset.steering.rotationDegrees * 0.5)

            // 1. DirectInput bridge force
            let (diForce, playingCount) = effectStore.render(
                nowNs: nowNs,
                wheel: wheel,
                scaling: ctx.conditionScaling,
                halfRangeDegrees: halfLock,
                nativeSettings: preset.native
            )
            ctx.bridgeStatus.activeEffects = effectStore.effectCount
            ctx.bridgeStatus.playingEffects = playingCount
            // Liveness comes from messages (the proxy heartbeats every 500 ms), never from "an
            // effect is still playing": a crashed game leaves infinite effects playing forever.
            let bridgeFresh = (nowNs >= effectStore.lastUpdateNs && effectStore.lastUpdateNs > 0 &&
                Double(nowNs &- effectStore.lastUpdateNs) / 1_000_000 <= 2500)
                || ctx.bridgeStatus.isFresh(nowNs: nowNs, timeoutMs: 1000)

            // 2. Telemetry steering + 9 haptic layers + conditioning
            let hap = ctx.hapticsEngine.process(
                telemetry: telSnap,
                wheel: wheel,
                preset: preset,
                dt: dt,
                telemetryFresh: telFresh
            )

            // 3. Mix according to mode
            let rawMixed: Double
            let sourceFresh: Bool
            switch preset.mode {
            case .native:
                rawMixed = (bridgeFresh ? diForce : 0) + hap.conditioning
                sourceFresh = bridgeFresh || abs(hap.conditioning) > 1e-4
            case .hybrid:
                let steeringBase = bridgeFresh ? diForce : (telFresh ? hap.aligningTorque : 0)
                rawMixed = steeringBase + hap.hapticsTotal + hap.conditioning
                sourceFresh = bridgeFresh || telFresh || abs(hap.conditioning) > 1e-4
            case .telemetry:
                rawMixed = hap.aligningTorque + hap.hapticsTotal + hap.conditioning
                sourceFresh = telFresh || abs(hap.conditioning) > 1e-4
            }

            let signedRequest = preset.steering.invertForce ? -rawMixed : rawMixed
            let withMinForce = HapticsEngine.applyMinimumForce(signedRequest, minimumForce: preset.output.minimumForce)
            let limited = ctx.limiter.process(withMinForce, dt: dt, sourceFresh: sourceFresh)

            ctx.lastNativeForce = diForce
            ctx.lastHaptics = hap
            ctx.lastLimiterOut = limited

            // Record history at ~60 Hz for the UI charts
            if nowNs &- ctx.lastHistoryRecordNs >= 16_000_000 || ctx.history.isEmpty {
                ctx.lastHistoryRecordNs = nowNs
                let sample = ForceTelemetrySample(
                    id: ctx.nextSampleID,
                    timestampNs: nowNs,
                    requestedTorque: limited.requested,
                    outputTorque: limited.command,
                    nativeForce: diForce,
                    aligningForce: hap.aligningTorque,
                    hapticsForce: hap.hapticsTotal,
                    conditioningForce: hap.conditioning,
                    steeringAngleDeg: wheel.angleDegrees,
                    clipped: limited.clipped
                )
                ctx.nextSampleID &+= 1
                ctx.history.append(sample)
                if ctx.history.count > Self.historyCapacity {
                    ctx.history.removeFirst(ctx.history.count - Self.historyCapacity)
                }
            }

            let sendLED = driver.capabilities.hasLEDs && (nowNs &- ctx.lastLEDUpdateNs >= 16_000_000)
            if sendLED {
                ctx.lastLEDUpdateNs = nowNs
            }
            return (limited, hap.ledFraction, hap.ledFlash ? 1.0 : 0.0, sendLED)
        }

        try? driver.setTorque(limiterOut.command)
        if shouldSendLEDs {
            try? driver.setLEDs(fraction: ledFraction, flash: ledFlash > 0.5)
        }
    }

    private func bindDriverInput(_ driver: WheelDriver) {
        driver.transport.setInputReportHandler { [weak self, weak driver] reportID, bytes, timestampNs in
            guard let self, let driver else { return }
            guard let sample = driver.decodeInput(reportID: reportID, bytes: bytes) else { return }
            self.renderLock.withLock { ctx in
                ctx.wheelEstimator.ingest(
                    sample,
                    hardwareRangeDegrees: ctx.preset.steering.rotationDegrees,
                    timestampNs: timestampNs
                )
            }
        }
    }

    // MARK: - Snapshot for UI & CLI

    public func snapshot() -> FFBEngineSnapshot {
        let nowNs = MonotonicClock.nanoseconds()
        let driver = driverLock.value
        let tel = telemetryState.snapshot()
        let telFresh = tel.isFresh(nowNs: nowNs, timeoutMs: 350)

        var snap = FFBEngineSnapshot()
        snap.isRunning = runningLock.value
        snap.activeWheelModel = driver.model
        snap.activeWheelCapabilities = driver.capabilities
        snap.discoveredWheels = deviceManager.discoveredDevices
        snap.telemetry = tel
        snap.telemetryFresh = telFresh
        snap.loopStats = realtimeLoop?.stats() ?? RealtimeLoopStats()
        let activeTelReceiver = (activeGame == .beamNG) ? (beamNGReceiver ?? telemetryReceiver) : telemetryReceiver
        snap.telemetryUDPStats = activeTelReceiver?.stats() ?? UDPReceiverStats()
        snap.bridgeUDPStats = bridgeReceiver?.stats() ?? UDPReceiverStats()

        renderLock.withLock { ctx in
            snap.demoModeActive = ctx.demoModeActive
            snap.selectedGame = ctx.config.selectedGame
            snap.updateRateHz = realtimeLoop?.rateHz ?? ctx.config.targetRateHz
            snap.activePreset = ctx.preset
            snap.wheelState = ctx.wheelEstimator.state
            snap.bridgeStatus = ctx.bridgeStatus
            snap.haptics = ctx.lastHaptics
            snap.nativeForce = ctx.lastNativeForce
            snap.requestedTorque = ctx.lastLimiterOut.requested
            snap.outputTorque = ctx.lastLimiterOut.command
            snap.clipped = ctx.lastLimiterOut.clipped
            snap.clipLevel = ctx.limiter.clipLevel
            snap.peakTorque = ctx.limiter.peak
            snap.clipRatio = ctx.limiter.clipRatio
            snap.clipCount = ctx.limiter.clipCount
            snap.sampleCount = ctx.limiter.sampleCount
            snap.history = ctx.history
        }
        return snap
    }
}
