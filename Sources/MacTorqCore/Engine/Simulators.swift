import Foundation

/// Generates synthetic F1 25 telemetry frames (both parsed `F1Packet` values and raw F1 25 UDP datagrams).
public enum TelemetrySimulator {
    /// Generates a set of F1 25 packets (`motion`, `motionEx`, `carTelemetry`, `carStatus`, `session`)
    /// representing a dynamic virtual lap at `timeSeconds`.
    public static func makeDemoPackets(
        timeSeconds t: Double,
        sessionUID: UInt64 = 0xF125_CAFE_BABE_0001,
        frameIdentifier: UInt32 = 0
    ) -> [F1Packet] {
        let frame = frameIdentifier == 0 ? UInt32(max(0, Int(t * 60.0))) : frameIdentifier

        // Virtual lap profile: corners, straights, braking zones, kerbs, and gear shifts
        let cornerWave = sin(t * 1.15) + 0.35 * sin(t * 2.3)
        let steer = Float(clamp(cornerWave * 0.55, -1.0, 1.0))
        let brakingPhase = sin(t * 0.9)
        let brake = Float(clamp(-brakingPhase * 1.1 - 0.15, 0, 1))
        let throttle = Float(clamp(brakingPhase * 1.1 + 0.35, 0, 1))
        let speedKph = UInt16(clamp(195.0 + 115.0 * Double(throttle) - 110.0 * Double(brake), 65, 338))
        let speedMps = Float(speedKph) / 3.6

        // Gear 2...8 based on speed
        let gearInt = clamp(Int((Double(speedKph) - 40.0) / 36.0) + 2, 2, 8)
        let gear = Int8(gearInt)
        let gearSubPhase = ((Double(speedKph) - 40.0) / 36.0) - floor((Double(speedKph) - 40.0) / 36.0)
        let rpm = UInt16(clamp(9200.0 + gearSubPhase * 3600.0, 4500, 13_200))
        let revPercent = UInt8(clamp((Double(rpm) - 9500.0) / 35.0, 0, 100))

        // Lateral G and front axle tyre lateral forces
        let latG = -steer * (1.2 + Float(speedKph) / 95.0)
        let longG = throttle * 1.3 - brake * 4.2

        var motion = F1CarMotion()
        motion.worldVelocity = SIMD3<Float>(speedMps, 0, 0)
        motion.gForceLateral = latG
        motion.gForceLongitudinal = longG
        motion.gForceVertical = 1.0
        motion.yaw = steer * 0.25

        var motionEx = F1MotionEx()
        let frontLatPerWheel = -latG * 1150.0
        motionEx.wheelLatForce = SIMD4<Float>(
            frontLatPerWheel * 0.85,
            frontLatPerWheel * 0.85,
            frontLatPerWheel,
            frontLatPerWheel
        )
        let slipAngle = abs(steer) * 0.14 // radians (~8 deg at full lock)
        motionEx.wheelSlipAngle = SIMD4<Float>(slipAngle * 0.6, slipAngle * 0.6, slipAngle, slipAngle)

        // Rear traction slip when accelerating hard out of slow corners, front lock under heavy braking
        let rearSlip: Float = (throttle > 0.75 && speedKph < 175) ? 0.22 : 0.02
        let frontSlip: Float = (brake > 0.80) ? -0.22 : -0.02
        motionEx.wheelSlipRatio = SIMD4<Float>(rearSlip, rearSlip, frontSlip, frontSlip)

        // Road suspension velocity ripple
        let suspL = Float(sin(t * 42.0) * 0.18 + cos(t * 79.0) * 0.11)
        let suspR = Float(cos(t * 39.0) * 0.18 - sin(t * 73.0) * 0.11)
        motionEx.suspensionVelocity = SIMD4<Float>(suspL * 0.8, suspR * 0.8, suspL, suspR)
        motionEx.frontWheelsAngle = steer * 0.32
        motionEx.wheelVertForce = SIMD4<Float>(3400, 3400, 2900, 2900)

        var ct = F1CarTelemetry()
        ct.speedKph = speedKph
        ct.throttle = throttle
        ct.steer = steer
        ct.brake = brake
        ct.gear = gear
        ct.engineRPM = rpm
        ct.drs = (speedKph > 285 && abs(steer) < 0.1) ? 1 : 0
        ct.revLightsPercent = revPercent
        ct.brakesTemperature = SIMD4<UInt16>(580, 580, 640, 640)
        ct.tyresSurfaceTemperature = SIMD4<UInt8>(96, 96, 99, 99)
        ct.tyresInnerTemperature = SIMD4<UInt8>(101, 101, 103, 103)
        ct.engineTemperature = 112
        ct.tyresPressure = SIMD4<Float>(22.5, 22.5, 23.0, 23.0)

        // Periodically ride the apex kerb when steering angle is high
        let onLeftKerb = steer > 0.42
        let onRightKerb = steer < -0.42
        ct.surfaceType = SIMD4<UInt8>(
            F1Surface.tarmac.rawValue,
            F1Surface.tarmac.rawValue,
            onLeftKerb ? F1Surface.rumbleStrip.rawValue : F1Surface.tarmac.rawValue,
            onRightKerb ? F1Surface.rumbleStrip.rawValue : F1Surface.tarmac.rawValue
        )

        var cs = F1CarStatus()
        cs.antiLockBrakes = 1
        cs.tractionControl = 1
        cs.maxRPM = 13_000
        cs.idleRPM = 4_200
        cs.maxGears = 8
        cs.drsAllowed = 1
        cs.actualTyreCompound = 16 // C5 Soft
        cs.visualTyreCompound = 16

        var sess = F1SessionInfo()
        sess.trackTemperature = 36
        sess.airTemperature = 24
        sess.totalLaps = 50
        sess.trackLength = 5412
        sess.sessionType = 10 // Race

        func hdr(_ id: F1PacketID) -> F1PacketHeader {
            F1PacketHeader(
                packetFormat: 2025,
                gameYear: 25,
                gameMajorVersion: 1,
                gameMinorVersion: 0,
                packetVersion: 1,
                packetID: id.rawValue,
                sessionUID: sessionUID,
                sessionTime: Float(t),
                frameIdentifier: frame,
                overallFrameIdentifier: frame,
                playerCarIndex: 0
            )
        }

        return [
            .session(hdr(.session), sess),
            .carStatus(hdr(.carStatus), cs),
            .motion(hdr(.motion), motion),
            .motionEx(hdr(.motionEx), motionEx),
            .carTelemetry(hdr(.carTelemetry), ct, suggestedGear: gear),
        ]
    }

    // MARK: - Binary F1 25 Datagram Encoders

    public static func encodeHeader(_ h: F1PacketHeader, into w: inout ByteWriter) {
        w.u16(h.packetFormat)
        w.u8(h.gameYear)
        w.u8(h.gameMajorVersion)
        w.u8(h.gameMinorVersion)
        w.u8(h.packetVersion)
        w.u8(h.packetID)
        w.u64(h.sessionUID)
        w.f32(h.sessionTime)
        w.u32(h.frameIdentifier)
        w.u32(h.overallFrameIdentifier)
        w.u8(h.playerCarIndex)
        w.u8(h.secondaryPlayerCarIndex)
    }

    /// Encodes a binary F1 25 UDP datagram for any `F1Packet` variant.
    public static func encodeDatagram(_ packet: F1Packet) -> [UInt8] {
        let cars = F1PacketHeader.maxCars
        switch packet {
        case let .motion(header, m):
            var w = ByteWriter(capacity: F1PacketHeader.size + cars * F1CarMotion.size)
            encodeHeader(header, into: &w)
            let player = Int(header.playerCarIndex)
            for c in 0..<cars {
                if c == player {
                    w.f32(m.worldPosition.x); w.f32(m.worldPosition.y); w.f32(m.worldPosition.z)
                    w.f32(m.worldVelocity.x); w.f32(m.worldVelocity.y); w.f32(m.worldVelocity.z)
                    w.zeros(12)
                    w.f32(m.gForceLateral); w.f32(m.gForceLongitudinal); w.f32(m.gForceVertical)
                    w.f32(m.yaw); w.f32(m.pitch); w.f32(m.roll)
                } else {
                    w.zeros(F1CarMotion.size)
                }
            }
            return w.bytes

        case let .motionEx(header, mx):
            var w = ByteWriter(capacity: F1PacketHeader.size + 244)
            encodeHeader(header, into: &w)
            func f4(_ v: SIMD4<Float>) { w.f32(v[0]); w.f32(v[1]); w.f32(v[2]); w.f32(v[3]) }
            func f3(_ v: SIMD3<Float>) { w.f32(v.x); w.f32(v.y); w.f32(v.z) }
            f4(mx.suspensionPosition)
            f4(mx.suspensionVelocity)
            f4(mx.suspensionAcceleration)
            f4(mx.wheelSpeed)
            f4(mx.wheelSlipRatio)
            f4(mx.wheelSlipAngle)
            f4(mx.wheelLatForce)
            f4(mx.wheelLongForce)
            w.f32(mx.heightOfCOGAboveGround)
            f3(mx.localVelocity)
            f3(mx.angularVelocity)
            f3(mx.angularAcceleration)
            w.f32(mx.frontWheelsAngle)
            f4(mx.wheelVertForce)
            w.zeros(40) // remaining 2025 fields
            return w.bytes

        case let .carTelemetry(header, t, suggested):
            var w = ByteWriter(capacity: F1PacketHeader.size + cars * F1CarTelemetry.size + 3)
            encodeHeader(header, into: &w)
            let player = Int(header.playerCarIndex)
            for c in 0..<cars {
                if c == player {
                    w.u16(t.speedKph)
                    w.f32(t.throttle)
                    w.f32(t.steer)
                    w.f32(t.brake)
                    w.u8(t.clutch)
                    w.i8(t.gear)
                    w.u16(t.engineRPM)
                    w.u8(t.drs)
                    w.u8(t.revLightsPercent)
                    w.u16(t.revLightsBitValue)
                    for i in 0..<4 { w.u16(t.brakesTemperature[i]) }
                    for i in 0..<4 { w.u8(t.tyresSurfaceTemperature[i]) }
                    for i in 0..<4 { w.u8(t.tyresInnerTemperature[i]) }
                    w.u16(t.engineTemperature)
                    for i in 0..<4 { w.f32(t.tyresPressure[i]) }
                    for i in 0..<4 { w.u8(t.surfaceType[i]) }
                } else {
                    w.zeros(F1CarTelemetry.size)
                }
            }
            w.u8(0) // mfdPanelIndex
            w.u8(255) // mfdPanelIndexSecondaryPlayer
            w.i8(suggested)
            return w.bytes

        case let .carStatus(header, s):
            var w = ByteWriter(capacity: F1PacketHeader.size + cars * F1CarStatus.size)
            encodeHeader(header, into: &w)
            let player = Int(header.playerCarIndex)
            for c in 0..<cars {
                if c == player {
                    w.u8(s.tractionControl)
                    w.u8(s.antiLockBrakes)
                    w.u8(s.fuelMix)
                    w.u8(s.frontBrakeBias)
                    w.u8(s.pitLimiterStatus)
                    w.f32(s.fuelInTank)
                    w.f32(s.fuelCapacity)
                    w.f32(s.fuelRemainingLaps)
                    w.u16(s.maxRPM)
                    w.u16(s.idleRPM)
                    w.u8(s.maxGears)
                    w.u8(s.drsAllowed)
                    w.u16(s.drsActivationDistance)
                    w.u8(s.actualTyreCompound)
                    w.u8(s.visualTyreCompound)
                    w.u8(s.tyresAgeLaps)
                    w.i8(s.vehicleFIAFlags)
                    w.f32(s.enginePowerICE)
                    w.f32(s.enginePowerMGUK)
                    w.f32(s.ersStoreEnergy)
                    w.u8(s.ersDeployMode)
                    w.f32(s.ersHarvestedThisLapMGUK)
                    w.f32(s.ersHarvestedThisLapMGUH)
                    w.f32(s.ersDeployedThisLap)
                    w.u8(s.networkPaused)
                } else {
                    w.zeros(F1CarStatus.size)
                }
            }
            return w.bytes

        case let .session(header, s):
            var w = ByteWriter(capacity: F1PacketHeader.size + 64)
            encodeHeader(header, into: &w)
            w.u8(s.weather)
            w.i8(s.trackTemperature)
            w.i8(s.airTemperature)
            w.u8(s.totalLaps)
            w.u16(s.trackLength)
            w.u8(s.sessionType)
            w.i8(s.trackID)
            w.u8(s.formula)
            w.u16(s.sessionTimeLeft)
            w.u16(s.sessionDuration)
            w.u8(s.pitSpeedLimit)
            w.u8(s.gamePaused)
            w.u8(s.isSpectating)
            w.u8(s.spectatorCarIndex)
            w.zeros(32)
            return w.bytes

        case let .lapData(header, l):
            let stride = F1LapData.stride(format: header.packetFormat)
            let pad = F1LapData.distanceOffset(format: header.packetFormat) - 8
            var w = ByteWriter(capacity: F1PacketHeader.size + F1PacketHeader.maxCars * stride + 2)
            encodeHeader(header, into: &w)
            for car in 0..<F1PacketHeader.maxCars {
                guard car == Int(header.playerCarIndex) else { w.zeros(stride); continue }
                w.u32(l.lastLapTimeMs)
                w.u32(l.currentLapTimeMs)
                w.zeros(pad)
                w.f32(l.lapDistance)
                w.f32(l.totalDistance)
                w.f32(0)
                w.u8(0)
                w.u8(l.currentLapNum)
                w.u8(l.pitStatus)
                w.u8(0)
                w.u8(l.sector)
                w.u8(l.currentLapInvalid)
                w.zeros(stride - pad - 8 - 18)
            }
            w.zeros(2)
            return w.bytes

        case let .event(header, ev):
            var w = ByteWriter(capacity: F1PacketHeader.size + 16)
            encodeHeader(header, into: &w)
            let codeBytes = Array(ev.code.utf8.prefix(4))
            w.raw(codeBytes + Array(repeating: 0, count: max(0, 4 - codeBytes.count)))
            switch ev {
            case let .collision(v1, v2):
                w.u8(v1); w.u8(v2)
            case let .flashback(frame, time):
                w.u32(frame); w.f32(time)
            case let .buttons(mask):
                w.u32(mask)
            default:
                w.zeros(8)
            }
            return w.bytes

        case let .ignored(header):
            var w = ByteWriter(capacity: F1PacketHeader.size)
            encodeHeader(header, into: &w)
            return w.bytes
        }
    }
}
