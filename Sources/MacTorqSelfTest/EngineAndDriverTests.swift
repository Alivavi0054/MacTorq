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
        test("accepts F1 25 packetFormat 2026 (2026 Season expansion) and marks the snapshot fresh") { t in
            // F1 25 with the 2026 Season expansion advertises packetFormat = 2026 / gameYear = 26
            // while still emitting the 2025 struct layout. Every such datagram must decode.
            func reformat(_ packet: F1Packet) -> [UInt8] {
                var raw = TelemetrySimulator.encodeDatagram(packet)
                raw[0] = 0xEA // 2026 = 0x07EA, little-endian
                raw[1] = 0x07
                raw[2] = 26   // gameYear
                return raw
            }

            let packets = TelemetrySimulator.makeDemoPackets(
                timeSeconds: 7.5, sessionUID: 0x2026_2026, frameIdentifier: 2026
            )
            let state = TelemetryState()
            let nowNs: UInt64 = 20_000_000_000
            for pkt in packets {
                let decoded = try F1TelemetryParser.parse(reformat(pkt))
                t.equal(decoded.header.packetFormat, 2026)
                t.equal(decoded.header.gameYear, 26)
                state.ingest(decoded, nowNs: nowNs)
            }

            let snap = state.snapshot()
            t.expect(snap.isFresh(nowNs: nowNs + 50_000_000), "2026 packets must mark telemetry fresh")
            t.expect(snap.hasMotionEx, "2026 motionEx must decode")
            t.equal(snap.header?.sessionUID, 0x2026_2026)
            t.expect(snap.carTelemetry.speedKph > 60, "2026 carTelemetry must decode with the 2025 layout")
            t.equal(snap.carStatus.maxRPM, 13_000)

            // Trailing bytes appended by a newer revision must be tolerated, not rejected.
            let padded = reformat(packets[packets.count - 1]) + [UInt8](repeating: 0xAB, count: 32)
            let paddedDecoded = try F1TelemetryParser.parse(padded)
            t.equal(paddedDecoded.header.packetFormat, 2026)

            // 2022 and older use a 24-byte header and different strides: reject, never misdecode.
            var old = TelemetrySimulator.encodeDatagram(packets[0])
            old[0] = 0xE6 // 2022 = 0x07E6
            old[1] = 0x07
            t.throwsError({ _ = try F1TelemetryParser.parse(old) }, "format 2022 must be rejected")
        },
        test("setDriver releases the previous transport before binding the replacement") { t in
            // Regression: the old IOHIDDevice used to stay open and scheduled on the run loop
            // until the driver happened to be deallocated, so re-selecting the active wheel
            // opened a second handle on the same device and failed with 0xE00002C2.
            let g29 = try t.unwrap(WheelCatalog.model(id: "logitech.g29"))
            let firstTransport = MockHIDTransport(info: HIDDeviceInfo(
                registryID: 0x1000, vendorID: 0x046D, productID: 0xC24F, product: "Logitech G29"
            ))
            let secondTransport = MockHIDTransport(info: HIDDeviceInfo(
                registryID: 0x2000, vendorID: 0x046D, productID: 0xC24F, product: "Logitech G29"
            ))
            let first = LogitechClassicDriver(model: g29, transport: firstTransport)
            let second = LogitechClassicDriver(model: g29, transport: secondTransport)

            let engine = FFBEngine(initialDriver: first)
            t.equal(firstTransport.closeCount, 0, "initial driver must not be closed")

            engine.setDriver(second)
            t.equal(firstTransport.closeCount, 1, "previous transport must be closed exactly once")
            t.equal(secondTransport.closeCount, 0, "new transport must stay open")
            t.expect(engine.activeDriver === second, "new driver must be active")

            // Re-selecting the already-active driver must not close the device out from under itself.
            engine.setDriver(second)
            t.equal(secondTransport.closeCount, 0, "re-selecting the active driver must not close it")
            t.expect(engine.activeDriver === second)
        },
        test("an undecodable F1 datagram is never reinterpreted as BeamNG OutGauge") { t in
            // Regression for a SIGTRAP crash when entering Time Trial. An F1 packet the
            // parser rejected fell through to BeamNGTelemetryParser, which accepts any
            // datagram over 92 bytes, so F1 bytes were read as OutGauge floats and
            // `Int(og.rpm.rounded())` trapped on a garbage value.
            let engine = FFBEngine()

            // A valid 2026 header carrying a packet ID no build knows yet.
            var future = TelemetrySimulator.encodeDatagram(
                .carTelemetry(F1PacketHeader(packetID: F1PacketID.carTelemetry.rawValue), F1CarTelemetry(), suggestedGear: 3)
            )
            future[0] = 0xEA; future[1] = 0x07   // packetFormat 2026
            future[5] = 99                       // unknown packet ID
            future.withUnsafeBytes { engine.handleTelemetryDatagram($0, nowNs: 1_000_000_000) }
            // Forward compatibility: a known-format header with an unknown ID still counts
            // as the game talking, so telemetry must read as fresh rather than crash.
            t.expect(engine.telemetryState.snapshot().isFresh(nowNs: 1_050_000_000),
                     "unknown packet ID inside a valid header must be ignored, not rejected")

            // A truncated F1 datagram: large enough for OutGauge, too short for its packet.
            var truncated = [UInt8](repeating: 0, count: 400)
            truncated[0] = 0xEA; truncated[1] = 0x07
            truncated[5] = F1PacketID.carTelemetry.rawValue
            truncated.withUnsafeBytes { engine.handleTelemetryDatagram($0, nowNs: 2_000_000_000) }

            // Float bit patterns that trap under `Int(_:)`: NaN, +inf, -inf, and huge.
            for pattern: UInt32 in [0x7FC0_0000, 0x7F80_0000, 0xFF80_0000, 0xFF7F_FFFF, 0x7F7F_FFFF] {
                var hostile = [UInt8](repeating: 0, count: 200)
                hostile[0] = 0xEA; hostile[1] = 0x07
                hostile[5] = F1PacketID.motion.rawValue
                for offset in stride(from: 8, to: 196, by: 4) {
                    hostile[offset + 0] = UInt8(pattern & 0xFF)
                    hostile[offset + 1] = UInt8((pattern >> 8) & 0xFF)
                    hostile[offset + 2] = UInt8((pattern >> 16) & 0xFF)
                    hostile[offset + 3] = UInt8((pattern >> 24) & 0xFF)
                }
                hostile.withUnsafeBytes { engine.handleTelemetryDatagram($0, nowNs: 3_000_000_000) }
            }

            // Same hostile floats routed straight at the BeamNG OutGauge decoder, which is
            // where the trapping conversions actually lived.
            for pattern: UInt32 in [0x7FC0_0000, 0xFF80_0000, 0xFF7F_FFFF] {
                var og = [UInt8](repeating: 0, count: 96)
                for offset in stride(from: 12, to: 92, by: 4) {
                    og[offset + 0] = UInt8(pattern & 0xFF)
                    og[offset + 1] = UInt8((pattern >> 8) & 0xFF)
                    og[offset + 2] = UInt8((pattern >> 16) & 0xFF)
                    og[offset + 3] = UInt8((pattern >> 24) & 0xFF)
                }
                og.withUnsafeBytes { engine.handleBeamNGDatagram($0, nowNs: 4_000_000_000) }
            }

            // Reaching here without trapping is the assertion; confirm the engine still works.
            let good = TelemetrySimulator.makeDemoPackets(timeSeconds: 1, sessionUID: 7, frameIdentifier: 1)
            for pkt in good {
                var raw = TelemetrySimulator.encodeDatagram(pkt)
                raw[0] = 0xEA; raw[1] = 0x07
                raw.withUnsafeBytes { engine.handleTelemetryDatagram($0, nowNs: 5_000_000_000) }
            }
            let snap = engine.telemetryState.snapshot()
            t.expect(snap.isFresh(nowNs: 5_050_000_000), "engine must still ingest good packets")
            t.expect(snap.carTelemetry.speedKph > 60, "good telemetry must survive the hostile input")
        },
        test("non-trapping numeric conversions clamp instead of crashing") { t in
            t.equal(safeInt(Double.nan), 0)
            t.equal(safeInt(Double.infinity), Int.max)
            t.equal(safeInt(-Double.infinity), Int.min)
            t.equal(safeInt(Float.greatestFiniteMagnitude), Int.max)
            t.equal(safeInt(-Float.greatestFiniteMagnitude), Int.min)
            t.equal(safeInt(42.9), 42)
            t.equal(safeRoundedInt(42.6), 43)
            t.equal(safeRoundedInt(Double.nan), 0)
            t.equal(finiteOr(Double.nan), 0)
            t.equal(finiteOr(Double.nan, 7), 7)
            t.equal(finiteOr(3.5), 3.5)
            // UInt16(clamping:) around a trapping Int(_:) is the pattern this replaces.
            t.equal(UInt16(clamping: max(0, safeRoundedInt(Double.nan))), 0)
            t.equal(UInt16(clamping: max(0, safeRoundedInt(-Double.infinity))), 0)
            t.equal(UInt16(clamping: max(0, safeRoundedInt(Double.infinity))), UInt16.max)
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
        test("Assetto Corsa shared memory (acpmf_physics, acpmf_graphics, acpmf_static) and BeamNG UDP telemetry") { t in
            let fm = FileManager.default
            let shmDir = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("mactorq-ac-shm-\(UUID().uuidString)", isDirectory: true)
            defer { try? fm.removeItem(at: shmDir) }

            let reader = AssettoCorsaSharedMemoryReader(directory: shmDir)
            var phys = ACPhysicsPage()
            phys.packetId = 42
            phys.gas = 0.85
            phys.brake = 0.1
            phys.gear = 5 // 4th forward gear in AC (0=R, 1=N, 2=1st...)
            phys.rpms = 8100
            phys.steerAngle = 0.22
            phys.speedKmh = 188
            phys.accG = SIMD3<Float>(1.65, 1.0, 0.55)
            phys.wheelLoad = SIMD4<Float>(3100, 3100, 3500, 3500)
            phys.wheelSlip = SIMD4<Float>(0.04, 0.04, 0.18, 0.18)
            phys.wheelAngularSpeed = SIMD4<Float>(155, 155, 158, 158)
            phys.suspensionTravel = SIMD4<Float>(0.04, 0.04, 0.05, 0.05)
            phys.kerbVibration = 0.25

            var gfx = ACGraphicsPage()
            gfx.packetId = 10
            gfx.status = .live

            var st = ACStaticPage()
            st.maxRpm = 8600

            try reader.writePages(physics: phys, graphics: gfx, staticPage: st)
            let telState = TelemetryState()
            let nowNs: UInt64 = 2_000_000_000
            t.expect(reader.poll(into: telState, nowNs: nowNs))
            let acSnap = telState.snapshot()
            t.equal(acSnap.carTelemetry.speedKph, 188)
            t.equal(acSnap.carTelemetry.gear, 4)
            t.equal(acSnap.carTelemetry.engineRPM, 8100)
            t.equal(acSnap.carStatus.maxRPM, 8600)
            t.expect(abs(acSnap.motion.gForceLateral - 1.65) < 0.001)
            t.expect(abs(acSnap.motionEx.wheelLatForce[F1Wheel.frontLeft]) > 500)

            // BeamNG.drive MotionSim (BNG1) + OutGauge UDP round-trip
            var bm = BeamNGMotionPacket()
            bm.velocity = SIMD3<Float>(0, 45.0, 0) // 162 km/h
            bm.acceleration = SIMD3<Float>(14.71, 4.9, 9.81) // ~1.5G lat, ~0.5G long
            let bmBytes = BeamNGTelemetryParser.encodeMotion(bm)
            let parsedBM = try BeamNGTelemetryParser.parse(bmBytes)
            telState.ingestBeamNG(parsedBM, nowNs: nowNs + 5_000_000)

            var og = BeamNGOutGaugePacket()
            og.gear = 4 // 3rd forward gear
            og.speedMps = 45.0
            og.rpm = 6800
            og.throttle = 0.9
            og.brake = 0.0
            og.showLights = BeamNGOutGaugePacket.dlTC
            let ogBytes = BeamNGTelemetryParser.encodeOutGauge(og)
            let parsedOG = try BeamNGTelemetryParser.parse(ogBytes)
            telState.ingestBeamNG(parsedOG, nowNs: nowNs + 6_000_000)

            let beamSnap = telState.snapshot()
            t.equal(beamSnap.carTelemetry.speedKph, 162)
            t.equal(beamSnap.carTelemetry.gear, 3)
            t.equal(beamSnap.carTelemetry.engineRPM, 6800)
            t.equal(beamSnap.carStatus.tractionControl, 1)
            t.expect(beamSnap.motion.gForceLateral > 1.4)
        },
        test("evaluateResponseCurve and UpdateChecker semantic version comparison") { t in
            var preset = FactoryPresets.generic
            preset.telemetryForce.responseCurveGamma = 0.75
            preset.telemetryForce.aligningTorqueGain = 1.0
            preset.output.masterGain = 0.9
            preset.output.torqueCeiling = 0.8
            preset.output.softKnee = 0.85

            let zeroEval = HapticsEngine.evaluateResponseCurve(input: 0, preset: preset)
            t.equal(zeroEval.limited, 0)
            let midEval = HapticsEngine.evaluateResponseCurve(input: 0.5, preset: preset)
            t.expect(midEval.limited > 0.4 && midEval.limited <= 0.8)
            let maxEval = HapticsEngine.evaluateResponseCurve(input: 1.0, preset: preset)
            t.expect(maxEval.limited <= 0.8 + 1e-6)
            t.expect(maxEval.clipped)

            // UpdateChecker version comparison & JSON decoding
            t.expect(MacTorqVersion.isNewer(remoteTag: "v1.2.0", than: "1.1.0"))
            t.expect(!MacTorqVersion.isNewer(remoteTag: "v1.1.0", than: "1.1.0"))
            t.expect(!MacTorqVersion.isNewer(remoteTag: "v1.0.0", than: "1.1.0"))

            let releaseJSON = Data("""
            {
              "tag_name": "v1.2.0",
              "name": "MacTorq v1.2.0",
              "html_url": "https://github.com/Alivavi0054/MacTorq/releases/tag/v1.2.0",
              "body": "Release notes"
            }
            """.utf8)
            let info = try UpdateChecker.parseReleaseData(releaseJSON, currentVersion: "1.1.0")
            t.expect(info.isUpdateAvailable)
            t.equal(info.latestVersion, "1.2.0")
            t.equal(info.tagName, "v1.2.0")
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

            // An unchanged force level is not re-sent; a new level or a stop is.
            let forceWrites = { mock.writes.filter { $0.bytes.first == 0x11 }.count }
            let before = forceWrites()
            try drv.setTorque(0.5)
            t.equal(forceWrites(), before, "unchanged level skipped")
            try drv.setTorque(0.6)
            t.equal(forceWrites(), before + 1, "new level sent")
            try drv.stopAllForces()
            try drv.setTorque(0.6)
            t.equal(forceWrites(), before + 2, "same level re-sent after a stop")

            // Decode standard 8-byte classic G29/G27 input report
            let report: [UInt8] = [0x08, 0x01, 0x00, 0x00, 0x80, 0x00, 0xFF, 0x80]
            let sample = try t.unwrap(report.withUnsafeBytes { drv.decodeInput(reportID: 0, bytes: $0) })
            t.near(sample.steering, 0, tolerance: 0.001)
            t.near(sample.throttle, 1.0, tolerance: 0.001)
            t.near(sample.brake, 0.0, tolerance: 0.001)

            // Decode extended 11-byte G29 native input report (4 button bytes + 16-bit steer + Y/Rz/Clutch)
            // Unpressed pedals (0xFF) must read 0.0 (0%) by default
            let restingG29: [UInt8] = [0x08, 0x00, 0x00, 0x00, 0x00, 0x80, 0xFF, 0xFF, 0xFF, 0x00, 0x00]
            let restingSample = try t.unwrap(restingG29.withUnsafeBytes { drv.decodeInput(reportID: 0, bytes: $0) })
            t.near(restingSample.steering, 0.0, tolerance: 0.001)
            t.near(restingSample.throttle, 0.0, tolerance: 0.001)
            t.near(restingSample.brake, 0.0, tolerance: 0.001)
            t.near(restingSample.clutch, 0.0, tolerance: 0.001)
        },
        test("Logitech G29 (046d:c24f) real USB HID descriptor maps Byte 6 Z->Throttle, Byte 7 Rz->Brake, Byte 8 Y->Clutch with 0% unpressed") { t in
            // Exact USB HID Report Descriptor from connected Logitech G29 (046d:c24f):
            // - Bits 0..3: Hat Switch (0x39, 4-bit)
            // - Bits 4..28: 25 Buttons (0x09:0x01..0x19) + 3-bit constant padding (total 32 bits = Bytes 0..3)
            // - Bytes 4..5: 16-bit Generic Desktop X (0x30) -> Steering (0..65535)
            // - Byte 6: 8-bit Generic Desktop Z (0x32) -> Physical Throttle / Gas (255 = 0%, 0 = 100%)
            // - Byte 7: 8-bit Generic Desktop Rz (0x35) -> Physical Brake (255 = 0%, 0 = 100%)
            // - Byte 8: 8-bit Generic Desktop Y (0x31) -> Physical Clutch (255 = 0%, 0 = 100%)
            let realG29Descriptor: [UInt8] = [
                0x05, 0x01,                   // Usage Page (Generic Desktop)
                0x09, 0x04,                   // Usage (Joystick)
                0xA1, 0x01,                   // Collection (Application)
                0x09, 0x39,                   //   Usage (Hat Switch)
                0x15, 0x00,                   //   Logical Minimum (0)
                0x25, 0x07,                   //   Logical Maximum (7)
                0x35, 0x00,                   //   Physical Minimum (0)
                0x46, 0x3B, 0x01,             //   Physical Maximum (315)
                0x65, 0x14,                   //   Unit (Degrees)
                0x75, 0x04,                   //   Report Size (4)
                0x95, 0x01,                   //   Report Count (1)
                0x81, 0x42,                   //   Input (Data,Var,Abs,Null)
                0x05, 0x09,                   //   Usage Page (Button)
                0x19, 0x01,                   //   Usage Minimum (1)
                0x29, 0x19,                   //   Usage Maximum (25)
                0x65, 0x00,                   //   Unit (None)
                0x25, 0x01,                   //   Logical Maximum (1)
                0x45, 0x01,                   //   Physical Maximum (1)
                0x75, 0x01,                   //   Report Size (1)
                0x95, 0x19,                   //   Report Count (25)
                0x81, 0x02,                   //   Input (Data,Var,Abs)
                0x75, 0x01,                   //   Report Size (1)
                0x95, 0x03,                   //   Report Count (3)
                0x81, 0x03,                   //   Input (Cnst,Var,Abs)
                0x05, 0x01,                   //   Usage Page (Generic Desktop)
                0x09, 0x30,                   //   Usage (X - Steering)
                0x27, 0xFF, 0xFF, 0x00, 0x00, //   Logical Maximum (65535)
                0x47, 0xFF, 0xFF, 0x00, 0x00, //   Physical Maximum (65535)
                0x75, 0x10,                   //   Report Size (16)
                0x95, 0x01,                   //   Report Count (1)
                0x81, 0x02,                   //   Input (Data,Var,Abs)
                0x09, 0x32,                   //   Usage (Z - Byte 6: Physical Throttle / Gas)
                0x09, 0x35,                   //   Usage (Rz - Byte 7: Physical Brake)
                0x09, 0x31,                   //   Usage (Y - Byte 8: Physical Clutch)
                0x26, 0xFF, 0x00,             //   Logical Maximum (255)
                0x46, 0xFF, 0x00,             //   Physical Maximum (255)
                0x75, 0x08,                   //   Report Size (8)
                0x95, 0x03,                   //   Report Count (3)
                0x81, 0x02,                   //   Input (Data,Var,Abs)
                0xC0,                         // End Collection
            ]

            let elements = HIDReportDescriptorParser.parse(bytes: realG29Descriptor)
            let layout = HIDReportDescriptorParser.analyze(elements: elements)
            t.equal(layout.steeringElement?.usage, HIDUsage.gdX)
            t.equal(layout.steeringElement?.bitOffset, 32)
            t.equal(layout.steeringElement?.logicalMax, 65_535)
            t.equal(layout.throttleElement?.usage, HIDUsage.gdZ)
            t.equal(layout.throttleElement?.bitOffset, 48) // Byte 6 = Throttle
            t.equal(layout.brakeElement?.usage, HIDUsage.gdRz)
            t.equal(layout.brakeElement?.bitOffset, 56)    // Byte 7 = Brake
            t.equal(layout.clutchElement?.usage, HIDUsage.gdY)
            t.equal(layout.clutchElement?.bitOffset, 64)   // Byte 8 = Clutch

            // Test with both G29 (LogitechClassicDriver) and G920 (InputOnlyWheelDriver)
            let g29 = try t.unwrap(WheelCatalog.model(id: "logitech.g29"))
            let g29Transport = MockHIDTransport(
                info: HIDDeviceInfo(registryID: 10, vendorID: g29.vendorID, productID: 0xC24F, product: "G29"),
                elements: elements
            )
            let g29Driver = LogitechClassicDriver(model: g29, transport: g29Transport)

            let g920 = try t.unwrap(WheelCatalog.model(id: "logitech.g920"))
            let g920Transport = MockHIDTransport(
                info: HIDDeviceInfo(registryID: 11, vendorID: g920.vendorID, productID: 0xC262, product: "G920"),
                elements: elements
            )
            let g920Driver = HIDDeviceManager.makeDriver(model: g920, transport: g920Transport)

            for drv in [g29Driver as WheelDriver, g920Driver] {
                // 1. All pedals unpressed (Bytes 6, 7, 8 = 0xFF): must be 0% (0.0), not inverted
                let unpressed: [UInt8] = [0x08, 0x00, 0x00, 0x00, 0x00, 0x80, 0xFF, 0xFF, 0xFF, 0x00, 0x00, 0x00]
                let s0 = try t.unwrap(unpressed.withUnsafeBytes { drv.decodeInput(reportID: 0, bytes: $0) })
                t.near(s0.throttle, 0.0, tolerance: 0.001, "\(drv.model.name) unpressed throttle")
                t.near(s0.brake, 0.0, tolerance: 0.001, "\(drv.model.name) unpressed brake")
                t.near(s0.clutch, 0.0, tolerance: 0.001, "\(drv.model.name) unpressed clutch")

                // 2. Press ONLY Throttle (Byte 6 = 0x00): throttle = 1.0, brake = 0.0, clutch = 0.0
                let throttleOnly: [UInt8] = [0x08, 0x00, 0x00, 0x00, 0x00, 0x80, 0x00, 0xFF, 0xFF, 0x00, 0x00, 0x00]
                let sTh = try t.unwrap(throttleOnly.withUnsafeBytes { drv.decodeInput(reportID: 0, bytes: $0) })
                t.near(sTh.throttle, 1.0, tolerance: 0.001, "\(drv.model.name) full throttle")
                t.near(sTh.brake, 0.0, tolerance: 0.001, "\(drv.model.name) brake while pressing throttle")
                t.near(sTh.clutch, 0.0, tolerance: 0.001, "\(drv.model.name) clutch while pressing throttle")

                // 3. Press ONLY Brake (Byte 7 = 0x00): brake = 1.0, throttle = 0.0, clutch = 0.0
                let brakeOnly: [UInt8] = [0x08, 0x00, 0x00, 0x00, 0x00, 0x80, 0xFF, 0x00, 0xFF, 0x00, 0x00, 0x00]
                let sBr = try t.unwrap(brakeOnly.withUnsafeBytes { drv.decodeInput(reportID: 0, bytes: $0) })
                t.near(sBr.throttle, 0.0, tolerance: 0.001, "\(drv.model.name) throttle while pressing brake")
                t.near(sBr.brake, 1.0, tolerance: 0.001, "\(drv.model.name) full brake")
                t.near(sBr.clutch, 0.0, tolerance: 0.001, "\(drv.model.name) clutch while pressing brake")

                // 4. Press ONLY Clutch (Byte 8 = 0x00): clutch = 1.0, throttle = 0.0, brake = 0.0
                let clutchOnly: [UInt8] = [0x08, 0x00, 0x00, 0x00, 0x00, 0x80, 0xFF, 0xFF, 0x00, 0x00, 0x00, 0x00]
                let sCl = try t.unwrap(clutchOnly.withUnsafeBytes { drv.decodeInput(reportID: 0, bytes: $0) })
                t.near(sCl.throttle, 0.0, tolerance: 0.001, "\(drv.model.name) throttle while pressing clutch")
                t.near(sCl.brake, 0.0, tolerance: 0.001, "\(drv.model.name) brake while pressing clutch")
                t.near(sCl.clutch, 1.0, tolerance: 0.001, "\(drv.model.name) full clutch")
            }

            // 5. Verify custom PedalSettings axis swap & inversion override
            var customPedals = PedalSettings(
                profile: .custom,
                throttleSource: .axisRz,
                brakeSource: .axisZ,
                clutchSource: .axisY,
                invertThrottle: false,
                invertBrake: false,
                invertClutch: true
            )
            customPedals.minDeadzone = 0.05
            g29Driver.setPedalSettings(customPedals)
            // Byte 7 (Rz) = 0x00 -> now mapped to Throttle (1.0); Byte 8 (Y) = 0xFF (unpressed 0.0) -> inverted to 1.0
            let customReport: [UInt8] = [0x08, 0x00, 0x00, 0x00, 0x00, 0x80, 0xFF, 0x00, 0xFF, 0x00, 0x00, 0x00]
            let sCustom = try t.unwrap(customReport.withUnsafeBytes { g29Driver.decodeInput(reportID: 0, bytes: $0) })
            t.near(sCustom.throttle, 1.0, tolerance: 0.001)
            t.near(sCustom.brake, 0.0, tolerance: 0.001)
            t.near(sCustom.clutch, 1.0, tolerance: 0.001)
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
        test("enables winebus hidraw for racing wheels without disturbing existing entries") { t in
            // Wine's macOS IOHID backend tags wheels as hidraw devices and winebus.sys drops
            // them unless their VID:PID is in EnableHidraw, so the wheel never reaches
            // DirectInput at all. Verified against CrossOver's own trace:
            //   warn:hid:bus_main_thread ignoring hidraw device 046d:c24f with usages 0001:0004
            let g29 = "046D:C24F"
            t.expect(CrossOverManager.wheelHidrawVIDPIDs.contains(g29), "G29 must be in the hidraw list")

            let bare = """
                WINE REGISTRY Version 2

                [System\\\\CurrentControlSet\\\\Services\\\\winebus] 1792284364
                "Description"="Wine HID bus driver"
                "Start"=dword:00000003

                [System\\\\CurrentControlSet\\\\Services\\\\winehid] 1792284364
                "Description"="Wine HID Minidriver"
                """
            t.expect(!CrossOverManager.hasWinebusHidraw(in: bare, vidPids: [g29]),
                     "a bottle with no EnableHidraw must report unconfigured")

            let applied = CrossOverManager.applyingWinebusHidraw(to: bare, vidPids: [g29])
            t.expect(CrossOverManager.hasWinebusHidraw(in: applied, vidPids: [g29]))
            t.expect(applied.contains("\"EnableHidraw\"=\"046D:C24F\""), "entry must be written verbatim")
            // The value must land inside the winebus section, not the winehid one.
            let winebusIdx = try t.unwrap(applied.range(of: "Services\\\\winebus"))
            let winehidIdx = try t.unwrap(applied.range(of: "Services\\\\winehid"))
            let entryIdx = try t.unwrap(applied.range(of: "\"EnableHidraw\""))
            t.expect(entryIdx.lowerBound > winebusIdx.upperBound && entryIdx.upperBound < winehidIdx.lowerBound,
                     "EnableHidraw must be inside the winebus section")
            t.expect(applied.contains("\"Description\"=\"Wine HID bus driver\""), "existing values preserved")

            // A pre-existing unrelated entry must be merged, never overwritten.
            let withOther = CrossOverManager.applyingWinebusHidraw(
                to: bare.replacingOccurrences(
                    of: "\"Start\"=dword:00000003",
                    with: "\"Start\"=dword:00000003\n\"EnableHidraw\"=\"054C:09CC\""
                ),
                vidPids: [g29]
            )
            t.expect(withOther.contains("054C:09CC"), "pre-existing hidraw entry must survive")
            t.expect(withOther.contains("046D:C24F"), "new entry must be added")
            t.equal(withOther.components(separatedBy: "\"EnableHidraw\"").count - 1, 1,
                    "exactly one EnableHidraw value may remain")

            // Idempotent: applying twice changes nothing.
            t.equal(CrossOverManager.applyingWinebusHidraw(to: applied, vidPids: [g29]), applied)

            // Removal restores the original content.
            let removed = CrossOverManager.removingWinebusHidraw(from: applied)
            t.expect(!CrossOverManager.hasWinebusHidraw(in: removed, vidPids: [g29]))
            t.expect(removed.contains("\"Description\"=\"Wine HID bus driver\""))

            // A bottle with no winebus section at all still gets one.
            let fresh = CrossOverManager.applyingWinebusHidraw(to: "WINE REGISTRY Version 2\n", vidPids: [g29])
            t.expect(CrossOverManager.hasWinebusHidraw(in: fresh, vidPids: [g29]),
                     "winebus section must be created when absent")
        },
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
        test("persists custom bottles directory in UserDefaults and recursively discovers drive_c, c_drive, and system.reg bottles") { t in
            let fm = FileManager.default
            let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("mactorq-custom-bottles-\(UUID().uuidString)", isDirectory: true)
            defer { try? fm.removeItem(at: tempRoot) }

            let suiteName = "app.mactorq.test.\(UUID().uuidString)"
            let defaults = try t.unwrap(UserDefaults(suiteName: suiteName))
            defer { defaults.removePersistentDomain(forName: suiteName) }

            // Create nested bottles using drive_c, c_drive, and system.reg
            let bottleA = tempRoot.appendingPathComponent("Nested/Group1/BottleDriveC", isDirectory: true)
            try fm.createDirectory(at: bottleA.appendingPathComponent("drive_c/windows/system32"), withIntermediateDirectories: true)

            let bottleB = tempRoot.appendingPathComponent("Nested/Group2/BottleCDrive", isDirectory: true)
            try fm.createDirectory(at: bottleB.appendingPathComponent("c_drive/windows/system32"), withIntermediateDirectories: true)

            let bottleC = tempRoot.appendingPathComponent("Deep/Sub/BottleSystemReg", isDirectory: true)
            try fm.createDirectory(at: bottleC, withIntermediateDirectories: true)
            try Data("WINE REGISTRY Version 2\n".utf8).write(to: bottleC.appendingPathComponent("system.reg"))

            let mgr1 = CrossOverManager(userDefaults: defaults)
            t.expect(!mgr1.hasCustomBottlesDirectory)
            mgr1.setCustomBottlesDirectory(tempRoot)
            t.expect(mgr1.hasCustomBottlesDirectory)
            t.equal(mgr1.bottlesDirectory.standardizedFileURL.path, tempRoot.standardizedFileURL.path)

            // New manager instance remembers the custom path from UserDefaults
            let mgr2 = CrossOverManager(userDefaults: defaults)
            t.expect(mgr2.hasCustomBottlesDirectory)
            t.equal(mgr2.bottlesDirectory.standardizedFileURL.path, tempRoot.standardizedFileURL.path)

            let found = mgr2.discoverBottles()
            t.equal(found.map(\.name), ["BottleCDrive", "BottleDriveC", "BottleSystemReg"])

            // Reset to default clears UserDefaults and reverts to defaultBottlesDirectory
            mgr2.resetBottlesDirectoryToDefault()
            t.expect(!mgr2.hasCustomBottlesDirectory)
            t.expect(defaults.string(forKey: CrossOverManager.customBottlesDirectoryDefaultsKey) == nil)
        },
    ]),
    TestSuite("Engine.Pipeline", [
        test("minimum force has no step at zero, so centre crossings cannot rock the wheel") { t in
            let f = { HapticsEngine.applyMinimumForce($0, minimumForce: 0.06) }
            t.near(f(0), 0)
            t.expect(abs(f(0.001)) < 0.01, "tiny request stays tiny: \(f(0.001))")
            t.near(f(-0.001), -f(0.001))
            t.near(f(0.5), 0.5 + 0.06 * 0.5, "full boost above the ramp")
            t.near(f(1), 1)
        },
        test("Le Mans Ultimate has its own 900° native preset and the profile uses it") { t in
            let lmu = FactoryPresets.all.first { $0.name == StarterProfiles.leMansUltimate.defaultPreset }
            t.equal(lmu?.game, "le-mans-ultimate")
            t.equal(lmu?.steering.rotationDegrees, 900)
            t.equal(lmu?.mode, .native)
            t.equal(lmu?.output.minimumForce, 0)
        },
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
        test("a game that dies mid-effect releases the wheel; heartbeats keep it alive") { t in
            func run(heartbeats: Bool) -> Double {
                let engine = FFBEngine(configuration: FFBEngineConfiguration(), initialDriver: SimulatedWheelDriver())
                var preset = FactoryPresets.generic
                preset.mode = .native
                engine.applyPreset(preset)
                let start: UInt64 = 5_000_000_000
                engine.ingestBridgeMessage(
                    header: .init(type: .hello, sequence: 1, processID: 42, timestampUs: 0),
                    message: .hello(.init(vendorID: 0x046D, productID: 0xC24F, is64Bit: true, wideAPI: true,
                                          proxyVersion: 0x010100, exeName: "game.exe", deviceName: "G29")),
                    nowNs: start)
                var cf = DIEffectParameters(type: .constantForce)
                cf.constantMagnitude = 8000
                engine.ingestBridgeMessage(
                    header: .init(type: .effectSet, sequence: 2, processID: 42, timestampUs: 1),
                    message: .effectSet(.init(effectID: 1, flags: [.start], iterations: BridgeProtocol.infinite, params: cf)),
                    nowNs: start)
                var out = LimiterOutput()
                for step in 1...2_500 { // 5 s at 500 Hz, no further effect updates
                    let now = start + UInt64(step) * 2_000_000
                    if heartbeats && step % 250 == 0 {
                        engine.ingestBridgeMessage(
                            header: .init(type: .heartbeat, sequence: UInt32(step), processID: 42, timestampUs: 0),
                            message: .heartbeat(effects: 1, playing: 1), nowNs: now)
                    }
                    out = engine.stepManual(nowNs: now, dt: 0.002)
                }
                return out.command
            }
            // MacTorq's own conditioning (centering, friction) legitimately remains; the game's
            // force must not.
            let silent = run(heartbeats: false)
            let alive = run(heartbeats: true)
            t.expect(abs(alive) > 0.3, "live game lost its force: \(alive)")
            t.expect(abs(silent) < abs(alive) * 0.1, "stuck force after the game went silent: \(silent) vs \(alive)")
        },
    ]),
]
