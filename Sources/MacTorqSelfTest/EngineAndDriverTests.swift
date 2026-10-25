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
        test("Logitech G29 and G920 HID descriptors map Y->Throttle, Rz->Brake, X/Slider->Clutch with 0% unpressed") { t in
            // Logitech G29 / G920 HID Report Descriptor:
            // - Steering: 16-bit Generic Desktop X (0x30), Logical 0..65535 (encoded via 0x26 0xFF 0xFF)
            // - Throttle: 8-bit Generic Desktop Y (0x31), Logical 0..255 (encoded via 0x25 0xFF)
            // -Clutch (Slider / secondary X): 8-bit Generic Desktop Slider (0x36) / X (0x30), Logical 0..255
            // - Brake: 8-bit Generic Desktop Rz (0x35), Logical 0..255
            let logitechDescriptor: [UInt8] = [
                0x05, 0x01,       // Usage Page (Generic Desktop)
                0x09, 0x04,       // Usage (Joystick)
                0xA1, 0x01,       // Collection (Application)
                0x09, 0x30,       //   Usage (X - Steering)
                0x15, 0x00,       //   Logical Minimum (0)
                0x26, 0xFF, 0xFF, //   Logical Maximum (65535)
                0x75, 0x10,       //   Report Size (16)
                0x95, 0x01,       //   Report Count (1)
                0x81, 0x02,       //   Input (Data,Var,Abs)
                0x09, 0x31,       //   Usage (Y - Throttle / Gas)
                0x09, 0x36,       //   Usage (Slider - Clutch)
                0x09, 0x35,       //   Usage (Rz - Brake)
                0x15, 0x00,       //   Logical Minimum (0)
                0x25, 0xFF,       //   Logical Maximum (255)
                0x75, 0x08,       //   Report Size (8)
                0x95, 0x03,       //   Report Count (3)
                0x81, 0x02,       //   Input (Data,Var,Abs)
                0xC0,             // End Collection
            ]

            let elements = HIDReportDescriptorParser.parse(bytes: logitechDescriptor)
            let layout = HIDReportDescriptorParser.analyze(elements: elements)
            t.equal(layout.steeringElement?.usage, HIDUsage.gdX)
            t.equal(layout.steeringElement?.logicalMax, 65_535)
            t.equal(layout.throttleElement?.usage, HIDUsage.gdY)
            t.equal(layout.throttleElement?.logicalMax, 255)
            t.equal(layout.brakeElement?.usage, HIDUsage.gdRz)
            t.equal(layout.brakeElement?.logicalMax, 255)
            t.equal(layout.clutchElement?.usage, HIDUsage.gdSlider)
            t.equal(layout.clutchElement?.logicalMax, 255)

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
                // 1. All pedals unpressed (raw = 0xFF): must be 0% (0.0), not inverted
                let unpressed: [UInt8] = [0x00, 0x80, 0xFF, 0xFF, 0xFF, 0x00, 0x00]
                let s0 = try t.unwrap(unpressed.withUnsafeBytes { drv.decodeInput(reportID: 0, bytes: $0) })
                t.near(s0.throttle, 0.0, tolerance: 0.001, "\(drv.model.name) unpressed throttle")
                t.near(s0.brake, 0.0, tolerance: 0.001, "\(drv.model.name) unpressed brake")
                t.near(s0.clutch, 0.0, tolerance: 0.001, "\(drv.model.name) unpressed clutch")

                // 2. Press ONLY Throttle (Axis.Y = byte 2 -> 0x00): throttle = 1.0, brake = 0.0, clutch = 0.0
                let throttleOnly: [UInt8] = [0x00, 0x80, 0x00, 0xFF, 0xFF, 0x00, 0x00]
                let sTh = try t.unwrap(throttleOnly.withUnsafeBytes { drv.decodeInput(reportID: 0, bytes: $0) })
                t.near(sTh.throttle, 1.0, tolerance: 0.001, "\(drv.model.name) full throttle")
                t.near(sTh.brake, 0.0, tolerance: 0.001, "\(drv.model.name) brake while pressing throttle")
                t.near(sTh.clutch, 0.0, tolerance: 0.001, "\(drv.model.name) clutch while pressing throttle")

                // 3. Press ONLY Brake (Axis.Rz = byte 4 -> 0x00): brake = 1.0, throttle = 0.0, clutch = 0.0
                let brakeOnly: [UInt8] = [0x00, 0x80, 0xFF, 0xFF, 0x00, 0x00, 0x00]
                let sBr = try t.unwrap(brakeOnly.withUnsafeBytes { drv.decodeInput(reportID: 0, bytes: $0) })
                t.near(sBr.throttle, 0.0, tolerance: 0.001, "\(drv.model.name) throttle while pressing brake")
                t.near(sBr.brake, 1.0, tolerance: 0.001, "\(drv.model.name) full brake")
                t.near(sBr.clutch, 0.0, tolerance: 0.001, "\(drv.model.name) clutch while pressing brake")

                // 4. Press ONLY Clutch (Axis.Slider = byte 3 -> 0x00): clutch = 1.0, throttle = 0.0, brake = 0.0
                let clutchOnly: [UInt8] = [0x00, 0x80, 0xFF, 0x00, 0xFF, 0x00, 0x00]
                let sCl = try t.unwrap(clutchOnly.withUnsafeBytes { drv.decodeInput(reportID: 0, bytes: $0) })
                t.near(sCl.throttle, 0.0, tolerance: 0.001, "\(drv.model.name) throttle while pressing clutch")
                t.near(sCl.brake, 0.0, tolerance: 0.001, "\(drv.model.name) brake while pressing clutch")
                t.near(sCl.clutch, 1.0, tolerance: 0.001, "\(drv.model.name) full clutch")
            }

            // 5. Verify custom PedalSettings axis swap & inversion override
            var customPedals = PedalSettings(
                profile: .custom,
                throttleSource: .axisRz,
                brakeSource: .axisY,
                clutchSource: .axisSlider,
                invertThrottle: false,
                invertBrake: false,
                invertClutch: true
            )
            customPedals.minDeadzone = 0.05
            g29Driver.setPedalSettings(customPedals)
            // Byte 4 (Rz) = 0x00 -> now mapped to Throttle (1.0); Byte 3 (Slider) = 0xFF (unpressed 0.0) -> inverted to 1.0
            let customReport: [UInt8] = [0x00, 0x80, 0xFF, 0xFF, 0x00, 0x00, 0x00]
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
