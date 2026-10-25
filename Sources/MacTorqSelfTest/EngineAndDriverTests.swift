import Foundation
import MacTorqCore

let engineAndDriverSuites: [TestSuite] = [
    TestSuite("Telemetry.F1ParserAndSynthesizer", [
        test("round-trips F1 25 motion, motionEx, carTelemetry, carStatus, session, and event packets") { t in
            let packets = TelemetrySimulator.makeDemoPackets(timeSeconds: 4.2, sessionUID: 0x1122_3344, frameIdentifier: 99)
            let state = TelemetryState()
            let nowNs: UInt64 = 10_000_000_000
            for pkt in packets {
                let raw = TelemetrySimulator.encodeDatagram(pkt)
                let decoded = try F1TelemetryParser.parse(raw)
                state.ingest(decoded, nowNs: nowNs)
            }
            let snap = state.snapshot()
            t.expect(snap.isFresh(nowNs: nowNs + 50_000_000))
            t.expect(snap.hasMotionEx)
            t.equal(snap.header?.sessionUID, 0x1122_3344)
            t.expect(snap.carTelemetry.speedKph > 60)
            t.equal(snap.carStatus.maxRPM, 13_000)

            // Collision event increments collisionCounter
            let collHdr = F1PacketHeader(packetID: F1PacketID.event.rawValue, sessionUID: 0x1122_3344, playerCarIndex: 0)
            let collBytes = TelemetrySimulator.encodeDatagram(.event(collHdr, .collision(vehicle1: 0, vehicle2: 4)))
            let collDecoded = try F1TelemetryParser.parse(collBytes)
            state.ingest(collDecoded, nowNs: nowNs)
            t.equal(state.snapshot().collisionCounter, 1)
        },
        test("HapticsEngine synthesizes SAT, understeer drop-off, and all 9 haptic layers") { t in
            var engine = HapticsEngine(sampleRateHz: 500)
            var preset = FactoryPresets.generic
            preset.mode = .telemetry
            preset.haptics.enabled = true
            preset.haptics.engine.enabled = true

            var snap = TelemetrySnapshot()
            snap.lastPacketNs = 1_000_000_000
            snap.lastMotionExNs = 1_000_000_000
            snap.lastTelemetryNs = 1_000_000_000
            snap.carStatus.maxRPM = 13_000
            snap.carStatus.antiLockBrakes = 1
            snap.carTelemetry.speedKph = 210
            snap.carTelemetry.engineRPM = 12_700
            snap.carTelemetry.gear = 4
            snap.carTelemetry.throttle = 0.85
            snap.carTelemetry.brake = 0.85
            snap.carTelemetry.surfaceType = SIMD4<UInt8>(
                F1Surface.gravel.rawValue,
                F1Surface.gravel.rawValue,
                F1Surface.rumbleStrip.rawValue,
                F1Surface.rumbleStrip.rawValue
            )
            snap.motionEx.wheelLatForce = SIMD4<Float>(2000, 2000, 3200, 3200)
            snap.motionEx.wheelSlipAngle = SIMD4<Float>(0.03, 0.03, 0.04, 0.04)
            snap.motionEx.wheelSlipRatio = SIMD4<Float>(0.25, 0.25, -0.22, -0.22)
            snap.motionEx.suspensionVelocity = SIMD4<Float>(0.2, -0.2, 0.45, -0.35)

            var wheel = WheelState()
            wheel.position = 0.25
            wheel.angleDegrees = 45
            wheel.velocityDegPerSec = 90
            wheel.accelerationDegPerSec2 = 500
            wheel.timestampNs = 1_000_000_000

            // Tick 1: prime gear and road filter
            _ = engine.process(telemetry: snap, wheel: wheel, preset: preset, dt: 0.002, telemetryFresh: true)

            // Tick 2: shift gear 4 -> 5 and trigger collision
            snap.carTelemetry.gear = 5
            snap.collisionCounter = 1
            var out = HapticsBreakdown()
            for i in 0..<8 {
                snap.motionEx.suspensionVelocity = SIMD4<Float>(0, 0, Float(sin(Double(i) * 0.6) * 0.8), 0)
                out = engine.process(telemetry: snap, wheel: wheel, preset: preset, dt: 0.002, telemetryFresh: true)
            }

            t.expect(abs(out.aligningTorque) > 0.05, "SAT non-zero")
            t.expect(abs(out.curbs) > 0, "curbs non-zero")
            t.expect(abs(out.roadTexture) > 0, "roadTexture non-zero")
            t.expect(abs(out.offTrack) > 0, "offTrack non-zero")
            t.expect(abs(out.absVibration) > 0, "absVibration non-zero")
            t.expect(abs(out.tractionSlip) > 0, "tractionSlip non-zero")
            t.expect(abs(out.wheelLock) > 0, "wheelLock non-zero")
            t.expect(abs(out.gearShift) > 0, "gearShift non-zero")
            t.expect(abs(out.impacts) > 0, "impacts non-zero")
            t.expect(abs(out.engine) > 0, "engine non-zero")
            t.expect(out.ledFraction > 0.8 && out.ledFlash, "rev LEDs at shift limit")

            // Understeer lightening reduces SAT when front slip angle is well above peak
            var highSlipSnap = snap
            highSlipSnap.motionEx.wheelSlipAngle = SIMD4<Float>(0.03, 0.03, 0.28, 0.28) // ~16 deg > 6 deg peak
            var engineLow = HapticsEngine(sampleRateHz: 500)
            var engineHigh = HapticsEngine(sampleRateHz: 500)
            let satNormal = abs(engineLow.process(telemetry: snap, wheel: wheel, preset: preset, dt: 0.02, telemetryFresh: true).aligningTorque)
            let satUndersteer = abs(engineHigh.process(telemetry: highSlipSnap, wheel: wheel, preset: preset, dt: 0.02, telemetryFresh: true).aligningTorque)
            t.expect(satUndersteer < satNormal, "understeer should lighten SAT (\(satUndersteer) < \(satNormal))")
        },
    ]),
    TestSuite("Devices.DriversAndDescriptors", [
        test("HIDReportDescriptorParser parses steering axis and PID constant force report") { t in
            // Compact HID descriptor with Simulation Steering (16-bit signed) + PID Set Constant Force Report (ID 5)
            let desc: [UInt8] = [
                0x05, 0x02,       // Usage Page (Simulation Controls)
                0x09, 0x02,       // Usage (Automobile Simulation Device)
                0xA1, 0x01,       // Collection (Application)
                0x85, 0x01,       //   Report ID (1)
                0x09, 0xC8,       //   Usage (Steering)
                0x16, 0x00, 0x80, //   Logical Minimum (-32768)
                0x26, 0xFF, 0x7F, //   Logical Maximum (32767)
                0x75, 0x10,       //   Report Size (16)
                0x95, 0x01,       //   Report Count (1)
                0x81, 0x02,       //   Input (Data,Var,Abs)
                0x05, 0x0F,       //   Usage Page (PID 0x0F)
                0x09, 0x25,       //   Usage (Set Constant Force Report)
                0xA1, 0x02,       //   Collection (Logical)
                0x85, 0x05,       //     Report ID (5)
                0x09, 0x70,       //     Usage (Magnitude)
                0x16, 0xF0, 0xD8, //     Logical Minimum (-10000)
                0x26, 0x10, 0x27, //     Logical Maximum (10000)
                0x75, 0x10,       //     Report Size (16)
                0x95, 0x01,       //     Report Count (1)
                0x91, 0x02,       //     Output (Data,Var,Abs)
                0xC0,             //   End Collection
                0xC0,             // End Collection
            ]
            let elems = HIDReportDescriptorParser.parse(bytes: desc)
            let layout = HIDReportDescriptorParser.analyze(elements: elems)
            t.expect(layout.hasPIDForceFeedback)
            t.equal(layout.setConstantForceReportID, 5)
            t.equal(layout.constantForceLogicalMin, -10_000)
            t.equal(layout.constantForceLogicalMax, 10_000)
            t.expect(layout.steeringElement != nil)
        },
        test("LogitechClassicDriver encodes 7-byte constant force, range, LEDs, and decodes G29 input") { t in
            let g29 = try t.unwrap(WheelCatalog.model(id: "logitech.g29"))
            let info = HIDDeviceInfo(registryID: 1, vendorID: g29.vendorID, productID: 0xC24F, product: "G29")
            let mock = MockHIDTransport(info: info)
            let drv = LogitechClassicDriver(model: g29, transport: mock)

            try drv.initialize()
            try drv.setRotationRange(360)
            try drv.setTorque(0.5)
            try drv.setLEDs(fraction: 0.6, flash: false)

            // Verify range command 0xF8 0x81 0x68 0x01
            t.expect(mock.writes.contains { $0.bytes == [0xF8, 0x81, 0x68, 0x01, 0x00, 0x00, 0x00] })
            // Verify constant force command 0x11 0x00 <level>
            let expectedLevel = LogitechClassicDriver.encodeTorqueLevel(0.5)
            t.expect(mock.writes.contains { $0.bytes == [0x11, 0x00, expectedLevel, 0x00, 0x00, 0x00, 0x00] })
            // Verify LED bar command 0xF8 0x12 0x07 (3 of 5 LEDs)
            t.expect(mock.writes.contains { $0.bytes == [0xF8, 0x12, 0x07, 0x00, 0x00, 0x00, 0x00] })

            // Decode standard G29 input report
            let report: [UInt8] = [0x08, 0x01, 0x00, 0x00, 0x80, 0x00, 0xFF, 0x80]
            let sample = try t.unwrap(report.withUnsafeBytes { drv.decodeInput(reportID: 0, bytes: $0) })
            t.near(sample.steering, 0, tolerance: 0.001)
            t.near(sample.throttle, 1.0, tolerance: 0.001)
            t.near(sample.brake, 0.0, tolerance: 0.001)
        },
        test("HIDPIDDriver encodes 16-bit constant force output reports") { t in
            let moza = try t.unwrap(WheelCatalog.model(id: "moza.r9"))
            let info = HIDDeviceInfo(registryID: 2, vendorID: moza.vendorID, productID: 0x0002, product: "Moza R9")
            let mock = MockHIDTransport(info: info)
            let drv = HIDPIDDriver(model: moza, transport: mock)

            try drv.initialize()
            mock.clearWrites()
            try drv.setTorque(-0.5)
            let write = try t.unwrap(mock.writes.last)
            t.equal(write.reportID, drv.layout.setConstantForceReportID)
            // Block 1, -5000 (0xEC78 little-endian -> 0x78, 0xEC)
            t.equal(write.bytes, [1, 0x78, 0xEC])
        },
    ]),
    TestSuite("CrossOver.BottleInstaller", [
        test("installs and uninstalls proxy dinput8.dll and user.reg override") { t in
            let fm = FileManager.default
            let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("mactorq-test-\(UUID().uuidString)", isDirectory: true)
            defer { try? fm.removeItem(at: tempRoot) }

            let bottlesDir = tempRoot.appendingPathComponent("Bottles", isDirectory: true)
            let bottleURL = bottlesDir.appendingPathComponent("Steam", isDirectory: true)
            let sys32 = bottleURL.appendingPathComponent("drive_c/windows/system32", isDirectory: true)
            try fm.createDirectory(at: sys32, withIntermediateDirectories: true)

            // Fake original Wine dinput8.dll
            let origDLL = sys32.appendingPathComponent("dinput8.dll")
            try Data("WINE_BUILTIN_DINPUT8".utf8).write(to: origDLL)

            // Fake built MacTorqDI x64 DLL
            let proxyDir = tempRoot.appendingPathComponent("ProxyBuild/x64", isDirectory: true)
            try fm.createDirectory(at: proxyDir, withIntermediateDirectories: true)
            try Data("MZ...MacTorqDI/1.0 MACTORQ_BRIDGE_PORT...".utf8)
                .write(to: proxyDir.appendingPathComponent("dinput8.dll"))

            let mgr = CrossOverManager(
                bottlesDirectory: bottlesDir,
                proxySearchDirectories: [tempRoot.appendingPathComponent("ProxyBuild", isDirectory: true)]
            )
            let discovered = mgr.discoverBottles()
            t.equal(discovered.count, 1)
            t.expect(!discovered[0].isReady)

            let installed = try mgr.installProxy(into: discovered[0])
            t.expect(installed.proxyInstalled)
            t.expect(installed.dllOverrideConfigured)
            t.expect(installed.isReady)
            t.expect(fm.fileExists(atPath: sys32.appendingPathComponent("dinput8_orig.dll").path))

            let uninstalled = try mgr.uninstallProxy(from: installed)
            t.expect(!uninstalled.proxyInstalled)
            t.expect(!uninstalled.dllOverrideConfigured)
            let restoredText = try String(contentsOf: origDLL, encoding: .utf8)
            t.equal(restoredText, "WINE_BUILTIN_DINPUT8")
        },
    ]),
    TestSuite("Engine.Pipeline", [
        test("coordinates bridge effects, telemetry haptics, limiter, and simulated wheel driver") { t in
            let simDriver = SimulatedWheelDriver()
            var config = FFBEngineConfiguration()
            config.targetRateHz = 500
            let engine = FFBEngine(configuration: config, initialDriver: simDriver)

            var preset = FactoryPresets.generic
            preset.mode = .hybrid
            preset.output.masterGain = 0.8
            preset.output.torqueCeiling = 0.9
            engine.applyPreset(preset)

            let nowNs: UInt64 = 5_000_000_000
            // 1. Ingest Bridge HELLO + Constant Force Effect
            let helloHdr = BridgeProtocol.Header(type: .hello, sequence: 1, processID: 42, timestampUs: 1000)
            engine.ingestBridgeMessage(
                header: helloHdr,
                message: .hello(.init(
                    vendorID: 0x046D,
                    productID: 0xC24F,
                    is64Bit: true,
                    wideAPI: true,
                    proxyVersion: 0x010000,
                    exeName: "F1_25.exe",
                    deviceName: "G29"
                )),
                nowNs: nowNs
            )
            var cf = DIEffectParameters(type: .constantForce)
            cf.constantMagnitude = 6000
            let setHdr = BridgeProtocol.Header(type: .effectSet, sequence: 2, processID: 42, timestampUs: 1001)
            engine.ingestBridgeMessage(
                header: setHdr,
                message: .effectSet(.init(effectID: 1, flags: [.start], iterations: BridgeProtocol.infinite, params: cf)),
                nowNs: nowNs
            )

            // 2. Ingest Demo F1 25 Telemetry
            for pkt in TelemetrySimulator.makeDemoPackets(timeSeconds: 2.5) {
                engine.telemetryState.ingest(pkt, nowNs: nowNs)
            }

            // 3. Step engine manually and verify output torque is generated and bounded by ceiling
            var lastOut = LimiterOutput(command: 0, requested: 0, clipped: false)
            for step in 1...25 {
                lastOut = engine.stepManual(nowNs: nowNs + UInt64(step) * 2_000_000, dt: 0.002)
            }
            t.expect(abs(lastOut.command) > 0.05, "expected non-zero motor torque, got \(lastOut.command)")
            t.expect(abs(lastOut.command) <= preset.output.torqueCeiling + 1e-9)

            // 4. Emergency stop zeroes output
            engine.emergencyStop()
            t.equal(simDriver.currentState.lastTorque, 0)
        },
    ]),
]
