import Darwin
import Foundation

/// Supported racing simulators for real-time telemetry ingestion.
public enum TelemetryGame: String, Codable, Sendable, CaseIterable, Identifiable {
    case f1_25 = "f1-25"
    case assettoCorsa = "assetto-corsa"
    case beamNG = "beamng"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .f1_25: "F1 25"
        case .assettoCorsa: "Assetto Corsa"
        case .beamNG: "BeamNG.drive"
        }
    }

    public var defaultPort: UInt16 {
        switch self {
        case .f1_25: 20777
        case .assettoCorsa: 9996
        case .beamNG: 4444
        }
    }

    public var transportSummary: String {
        switch self {
        case .f1_25: "UDP :20777"
        case .assettoCorsa: "SHM (acpmf_*) / UDP :9996"
        case .beamNG: "UDP :4444 (BNG1 / OutGauge)"
        }
    }
}

// MARK: - Assetto Corsa Shared Memory (acpmf_physics, acpmf_graphics, acpmf_static)

/// Assetto Corsa session status in `acpmf_graphics`.
public enum ACStatus: Int32, Sendable, Equatable {
    case off = 0
    case replay = 1
    case live = 2
    case pause = 3
}

/// Decoded contents of Assetto Corsa's `acpmf_physics` shared-memory page (`SPageFilePhysics`).
/// Wheel arrays in Assetto Corsa are ordered `[FL, FR, RL, RR]`.
public struct ACPhysicsPage: Sendable, Equatable {
    public static let minimumByteSize = 256

    public var packetId: Int32 = 0
    public var gas: Float = 0               // 0...1
    public var brake: Float = 0             // 0...1
    public var fuel: Float = 0
    public var gear: Int32 = 1              // 0 = R, 1 = N, 2 = 1st, 3 = 2nd...
    public var rpms: Int32 = 0
    public var steerAngle: Float = 0        // -1...1
    public var speedKmh: Float = 0
    public var velocity = SIMD3<Float>()    // m/s
    public var accG = SIMD3<Float>()        // x = lat G, y = vert G, z = long G
    public var wheelSlip = SIMD4<Float>()   // FL, FR, RL, RR
    public var wheelLoad = SIMD4<Float>()   // FL, FR, RL, RR (N)
    public var wheelsPressure = SIMD4<Float>()
    public var wheelAngularSpeed = SIMD4<Float>() // rad/s (FL, FR, RL, RR)
    public var tyreWear = SIMD4<Float>()
    public var tyreDirtyLevel = SIMD4<Float>()
    public var tyreCoreTemperature = SIMD4<Float>()
    public var camberRAD = SIMD4<Float>()
    public var suspensionTravel = SIMD4<Float>()  // metres (FL, FR, RL, RR)
    public var drs: Float = 0
    public var tc: Float = 0
    public var heading: Float = 0
    public var pitch: Float = 0
    public var roll: Float = 0
    public var cgHeight: Float = 0
    public var carDamage = SIMD4<Float>()
    public var numberOfTyresOut: Int32 = 0
    public var pitLimiterOn: Int32 = 0
    public var abs: Float = 0
    public var clutch: Float = 1            // 1 = engaged (pedal up), 0 = disengaged (pedal down)
    public var slipAngle = SIMD4<Float>()   // radians (FL, FR, RL, RR), optional extended or derived
    public var kerbVibration: Float = 0

    public init() {}
}

/// Decoded contents of Assetto Corsa's `acpmf_graphics` shared-memory page (`SPageFileGraphic`).
public struct ACGraphicsPage: Sendable, Equatable {
    public static let minimumByteSize = 16

    public var packetId: Int32 = 0
    public var status: ACStatus = .live
    public var sessionType: Int32 = 0
    public var surfaceGrip: Float = 1.0
    public var isInPit: Int32 = 0

    // Lap timing and position, present only in the full `SPageFileGraphic` layout that the
    // game itself publishes. The compact test/bridge page leaves `hasLapData` false.
    public var hasLapData = false
    public var completedLaps: Int32 = 0
    public var currentLapTimeMs: Int32 = 0
    public var lastLapTimeMs: Int32 = 0
    public var bestLapTimeMs: Int32 = 0
    /// 0...1 progress along the track spline.
    public var normalizedCarPosition: Float = 0
    public var carCoordinates = SIMD3<Float>()
    public var isInPitLane: Int32 = 0

    /// Size of AC's `SPageFileGraphic` up to and including `surfaceGrip`.
    public static let fullLayoutByteSize = 284

    public init() {}
}

/// Decoded contents of Assetto Corsa's `acpmf_static` shared-memory page (`SPageFileStatic`).
public struct ACStaticPage: Sendable, Equatable {
    public static let minimumByteSize = 16

    public var maxRpm: Int32 = 8500
    public var maxFuel: Float = 100
    public var maxTorque: Float = 450
    public var maxPower: Float = 400
    public var carModel: String = "ac_car"
    public var trackName: String = "ac_track"
    public var trackConfiguration: String = ""
    /// Track length in metres (`trackSPlineLength`); 0 when the page did not carry it.
    public var trackSplineLength: Float = 0

    /// Size of AC's `SPageFileStatic` up to and including `trackConfiguration`.
    public static let fullLayoutByteSize = 590

    public init() {}
}

/// Parses and encodes Assetto Corsa shared memory (`acpmf_physics`, `acpmf_graphics`, `acpmf_static`).
public enum AssettoCorsaTelemetryParser {
    public static let physicsSegmentName = "acpmf_physics"
    public static let graphicsSegmentName = "acpmf_graphics"
    public static let staticSegmentName = "acpmf_static"

    public static func parsePhysics(_ bytes: UnsafeRawBufferPointer) throws -> ACPhysicsPage {
        guard bytes.count >= ACPhysicsPage.minimumByteSize else {
            throw F1ParseError.tooShort(bytes.count)
        }
        var r = ByteReader(bytes)
        var p = ACPhysicsPage()
        p.packetId = try r.i32()
        p.gas = try r.f32()
        p.brake = try r.f32()
        p.fuel = try r.f32()
        p.gear = try r.i32()
        p.rpms = try r.i32()
        p.steerAngle = try r.f32()
        p.speedKmh = try r.f32()
        p.velocity = SIMD3(try r.f32(), try r.f32(), try r.f32())
        p.accG = SIMD3(try r.f32(), try r.f32(), try r.f32())
        p.wheelSlip = SIMD4(try r.f32(), try r.f32(), try r.f32(), try r.f32())
        p.wheelLoad = SIMD4(try r.f32(), try r.f32(), try r.f32(), try r.f32())
        p.wheelsPressure = SIMD4(try r.f32(), try r.f32(), try r.f32(), try r.f32())
        p.wheelAngularSpeed = SIMD4(try r.f32(), try r.f32(), try r.f32(), try r.f32())
        p.tyreWear = SIMD4(try r.f32(), try r.f32(), try r.f32(), try r.f32())
        p.tyreDirtyLevel = SIMD4(try r.f32(), try r.f32(), try r.f32(), try r.f32())
        p.tyreCoreTemperature = SIMD4(try r.f32(), try r.f32(), try r.f32(), try r.f32())
        p.camberRAD = SIMD4(try r.f32(), try r.f32(), try r.f32(), try r.f32())
        p.suspensionTravel = SIMD4(try r.f32(), try r.f32(), try r.f32(), try r.f32())
        p.drs = try r.f32()
        p.tc = try r.f32()
        p.heading = try r.f32()
        p.pitch = try r.f32()
        p.roll = try r.f32()
        p.cgHeight = try r.f32()
        let d0 = try r.f32(), d1 = try r.f32(), d2 = try r.f32(), d3 = try r.f32()
        _ = try r.f32() // 5th damage zone
        p.carDamage = SIMD4(d0, d1, d2, d3)
        p.numberOfTyresOut = try r.i32()
        p.pitLimiterOn = try r.i32()
        p.abs = try r.f32()

        if r.remaining >= 24 {
            p.clutch = try r.f32()
            p.slipAngle = SIMD4(try r.f32(), try r.f32(), try r.f32(), try r.f32())
            p.kerbVibration = try r.f32()
        } else {
            // Derive slip angle (radians) per wheel from lateral G, wheel slip, and steering angle
            let speedMps = max(1.0, p.speedKmh / 3.6)
            let baseSlip = atan2(abs(p.accG.x) * 9.81, speedMps * 8.5)
            p.slipAngle = SIMD4(
                baseSlip + abs(p.wheelSlip[0]) * 0.08,
                baseSlip + abs(p.wheelSlip[1]) * 0.08,
                baseSlip * 0.75,
                baseSlip * 0.75
            )
        }
        return p
    }

    public static func encodePhysics(_ p: ACPhysicsPage) -> [UInt8] {
        var w = ByteWriter(capacity: 280)
        w.i32(p.packetId)
        w.f32(p.gas)
        w.f32(p.brake)
        w.f32(p.fuel)
        w.i32(p.gear)
        w.i32(p.rpms)
        w.f32(p.steerAngle)
        w.f32(p.speedKmh)
        w.f32(p.velocity.x); w.f32(p.velocity.y); w.f32(p.velocity.z)
        w.f32(p.accG.x); w.f32(p.accG.y); w.f32(p.accG.z)
        for i in 0..<4 { w.f32(p.wheelSlip[i]) }
        for i in 0..<4 { w.f32(p.wheelLoad[i]) }
        for i in 0..<4 { w.f32(p.wheelsPressure[i]) }
        for i in 0..<4 { w.f32(p.wheelAngularSpeed[i]) }
        for i in 0..<4 { w.f32(p.tyreWear[i]) }
        for i in 0..<4 { w.f32(p.tyreDirtyLevel[i]) }
        for i in 0..<4 { w.f32(p.tyreCoreTemperature[i]) }
        for i in 0..<4 { w.f32(p.camberRAD[i]) }
        for i in 0..<4 { w.f32(p.suspensionTravel[i]) }
        w.f32(p.drs)
        w.f32(p.tc)
        w.f32(p.heading)
        w.f32(p.pitch)
        w.f32(p.roll)
        w.f32(p.cgHeight)
        for i in 0..<4 { w.f32(p.carDamage[i]) }
        w.f32(0) // 5th damage float
        w.i32(p.numberOfTyresOut)
        w.i32(p.pitLimiterOn)
        w.f32(p.abs)
        w.f32(p.clutch)
        for i in 0..<4 { w.f32(p.slipAngle[i]) }
        w.f32(p.kerbVibration)
        return w.bytes
    }

    public static func parseGraphics(_ bytes: UnsafeRawBufferPointer) throws -> ACGraphicsPage {
        guard bytes.count >= ACGraphicsPage.minimumByteSize else {
            throw F1ParseError.tooShort(bytes.count)
        }
        var r = ByteReader(bytes)
        var g = ACGraphicsPage()
        g.packetId = try r.i32()
        let rawStatus = try r.i32()
        g.status = ACStatus(rawValue: rawStatus) ?? .live
        g.sessionType = try r.i32()
        guard bytes.count >= ACGraphicsPage.fullLayoutByteSize else {
            g.surfaceGrip = try r.f32()
            if r.remaining >= 4 {
                g.isInPit = try r.i32()
            }
            return g
        }
        // Full SPageFileGraphic: four wchar_t[15] time strings sit between `session` and
        // `completedLaps`, so the numeric fields start at 132.
        try r.seek(to: 132)
        g.completedLaps = try r.i32()
        _ = try r.i32() // position
        g.currentLapTimeMs = try r.i32()
        g.lastLapTimeMs = try r.i32()
        g.bestLapTimeMs = try r.i32()
        try r.seek(to: 160)
        g.isInPit = try r.i32()
        try r.seek(to: 248) // after tyreCompound wchar_t[33] and replayTimeMultiplier
        g.normalizedCarPosition = try r.f32()
        g.carCoordinates = SIMD3(try r.f32(), try r.f32(), try r.f32())
        try r.seek(to: 276)
        g.isInPitLane = try r.i32()
        g.surfaceGrip = try r.f32()
        g.hasLapData = true
        return g
    }

    /// Encodes the compact page, or the game's full layout when `g.hasLapData` is set.
    public static func encodeGraphics(_ g: ACGraphicsPage) -> [UInt8] {
        var w = ByteWriter(capacity: ACGraphicsPage.fullLayoutByteSize)
        w.i32(g.packetId)
        w.i32(g.status.rawValue)
        w.i32(g.sessionType)
        guard g.hasLapData else {
            w.f32(g.surfaceGrip)
            w.i32(g.isInPit)
            return w.bytes
        }
        w.zeros(120) // currentTime, lastTime, bestTime, split
        w.i32(g.completedLaps)
        w.i32(1)
        w.i32(g.currentLapTimeMs)
        w.i32(g.lastLapTimeMs)
        w.i32(g.bestLapTimeMs)
        w.zeros(8) // sessionTimeLeft, distanceTraveled
        w.i32(g.isInPit)
        w.zeros(84) // sector fields, numberOfLaps, tyreCompound, padding, replayTimeMultiplier
        w.f32(g.normalizedCarPosition)
        w.f32(g.carCoordinates.x); w.f32(g.carCoordinates.y); w.f32(g.carCoordinates.z)
        w.zeros(12) // penaltyTime, flag, idealLineOn
        w.i32(g.isInPitLane)
        w.f32(g.surfaceGrip)
        return w.bytes
    }

    public static func parseStatic(_ bytes: UnsafeRawBufferPointer) throws -> ACStaticPage {
        guard bytes.count >= ACStaticPage.minimumByteSize else {
            throw F1ParseError.tooShort(bytes.count)
        }
        var r = ByteReader(bytes)
        var s = ACStaticPage()
        guard bytes.count >= ACStaticPage.fullLayoutByteSize else {
            s.maxRpm = try r.i32()
            s.maxFuel = try r.f32()
            s.maxTorque = try r.f32()
            s.maxPower = try r.f32()
            return s
        }
        // Full SPageFileStatic: version strings, session/car counts, then wchar_t[33] names.
        try r.seek(to: 68)
        s.carModel = try wideString(&r, count: 33)
        s.trackName = try wideString(&r, count: 33)
        try r.seek(to: 404)
        s.maxTorque = try r.f32()
        s.maxPower = try r.f32()
        s.maxRpm = try r.i32()
        s.maxFuel = try r.f32()
        try r.seek(to: 520)
        s.trackSplineLength = try r.f32()
        s.trackConfiguration = try wideString(&r, count: 33)
        return s
    }

    /// Reads a NUL-terminated UTF-16LE `wchar_t[count]` field (Windows `wchar_t` is 2 bytes).
    static func wideString(_ r: inout ByteReader, count: Int) throws -> String {
        var units: [UInt16] = []
        for _ in 0..<count { units.append(try r.u16()) }
        return String(decoding: units.prefix { $0 != 0 }, as: UTF16.self)
    }

    /// Encodes the compact page, or the game's full layout when `s.trackSplineLength` is set.
    public static func encodeStatic(_ s: ACStaticPage) -> [UInt8] {
        var w = ByteWriter(capacity: ACStaticPage.fullLayoutByteSize)
        guard s.trackSplineLength > 0 else {
            w.i32(s.maxRpm)
            w.f32(s.maxFuel)
            w.f32(s.maxTorque)
            w.f32(s.maxPower)
            return w.bytes
        }
        func wide(_ text: String) {
            let units = Array(text.utf16.prefix(32))
            for u in units { w.u16(u) }
            w.zeros((33 - units.count) * 2)
        }
        w.zeros(68)
        wide(s.carModel)
        wide(s.trackName)
        w.zeros(404 - 200)
        w.f32(s.maxTorque)
        w.f32(s.maxPower)
        w.i32(s.maxRpm)
        w.f32(s.maxFuel)
        w.zeros(520 - 420)
        w.f32(s.trackSplineLength)
        wide(s.trackConfiguration)
        return w.bytes
    }
}

/// Reads Assetto Corsa `acpmf_physics`, `acpmf_graphics`, and `acpmf_static` shared memory
/// from POSIX `shm_open` or memory-mapped files in a bridge directory (e.g. CrossOver/Wine `/tmp`).
public final class AssettoCorsaSharedMemoryReader: @unchecked Sendable {
    public let directory: URL
    private var lastPhysicsPacketID: Int32 = -1
    private var lastSuspensionTravel = SIMD4<Float>()
    private var lastSampleNs: UInt64 = 0

    public init(directory: URL = URL(fileURLWithPath: "/tmp", isDirectory: true)) {
        self.directory = directory
    }

    public func reset() {
        lastPhysicsPacketID = -1
        lastSuspensionTravel = SIMD4<Float>()
        lastSampleNs = 0
    }

    /// Writes `acpmf_physics`, `acpmf_graphics`, and `acpmf_static` pages into `directory` (used by bridges/tests).
    public func writePages(physics: ACPhysicsPage, graphics: ACGraphicsPage = ACGraphicsPage(), staticPage: ACStaticPage = ACStaticPage()) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(AssettoCorsaTelemetryParser.encodePhysics(physics))
            .write(to: directory.appendingPathComponent(AssettoCorsaTelemetryParser.physicsSegmentName), options: .atomic)
        try Data(AssettoCorsaTelemetryParser.encodeGraphics(graphics))
            .write(to: directory.appendingPathComponent(AssettoCorsaTelemetryParser.graphicsSegmentName), options: .atomic)
        try Data(AssettoCorsaTelemetryParser.encodeStatic(staticPage))
            .write(to: directory.appendingPathComponent(AssettoCorsaTelemetryParser.staticSegmentName), options: .atomic)
    }

    /// Polls `acpmf_physics`, `acpmf_graphics`, and `acpmf_static` and updates `telemetryState` if a new frame is present.
    @discardableResult
    public func poll(into telemetryState: TelemetryState, nowNs: UInt64 = MonotonicClock.nanoseconds()) -> Bool {
        guard let physData = readSegment(named: AssettoCorsaTelemetryParser.physicsSegmentName, minBytes: ACPhysicsPage.minimumByteSize),
              let physics = try? physData.withUnsafeBytes({ try AssettoCorsaTelemetryParser.parsePhysics($0) }) else {
            return false
        }
        let graphics: ACGraphicsPage
        if let gfxData = readSegment(named: AssettoCorsaTelemetryParser.graphicsSegmentName, minBytes: ACGraphicsPage.minimumByteSize),
           let parsedGfx = try? gfxData.withUnsafeBytes({ try AssettoCorsaTelemetryParser.parseGraphics($0) }) {
            graphics = parsedGfx
        } else {
            graphics = ACGraphicsPage()
        }
        let staticPage: ACStaticPage
        if let stData = readSegment(named: AssettoCorsaTelemetryParser.staticSegmentName, minBytes: ACStaticPage.minimumByteSize),
           let parsedSt = try? stData.withUnsafeBytes({ try AssettoCorsaTelemetryParser.parseStatic($0) }) {
            staticPage = parsedSt
        } else {
            staticPage = ACStaticPage()
        }

        guard graphics.status != .off else { return false }

        let dt: Float
        if lastSampleNs > 0 && nowNs > lastSampleNs {
            dt = max(0.0005, min(0.1, Float(nowNs &- lastSampleNs) / 1_000_000_000.0))
        } else {
            dt = 1.0 / 250.0
        }
        let suspVelAC: SIMD4<Float>
        if lastSampleNs > 0 {
            suspVelAC = (physics.suspensionTravel - lastSuspensionTravel) / dt
        } else {
            suspVelAC = SIMD4<Float>()
        }
        lastSuspensionTravel = physics.suspensionTravel
        lastSampleNs = nowNs
        lastPhysicsPacketID = physics.packetId

        telemetryState.ingestAssettoCorsa(
            physics: physics,
            graphics: graphics,
            staticPage: staticPage,
            suspensionVelocityAC: suspVelAC,
            nowNs: nowNs
        )
        return true
    }

    private typealias ShmOpenFn = @convention(c) (UnsafePointer<CChar>, Int32, UInt32) -> Int32

    private func readSegment(named name: String, minBytes: Int) -> Data? {
        // 1. Check file-backed shared memory in configured directory
        let fileURL = directory.appendingPathComponent(name)
        if let data = try? Data(contentsOf: fileURL, options: .mappedIfSafe), data.count >= minBytes {
            return data
        }
        // 2. Check POSIX shm_open("/acpmf_*") via dynamic symbol resolution (shm_open is variadic in Darwin headers)
        guard let sym = Darwin.dlsym(UnsafeMutableRawPointer(bitPattern: -2), "shm_open") else {
            return nil
        }
        let shmOpen = unsafeBitCast(sym, to: ShmOpenFn.self)
        let shmName = name.hasPrefix("/") ? name : "/\(name)"
        let fd = shmName.withCString { cStr in
            shmOpen(cStr, O_RDONLY, 0)
        }
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0, Int(st.st_size) >= minBytes else { return nil }
        let len = Int(st.st_size)
        guard let ptr = Darwin.mmap(nil, len, PROT_READ, MAP_SHARED, fd, 0), ptr != MAP_FAILED else {
            return nil
        }
        defer { Darwin.munmap(ptr, len) }
        return Data(bytes: ptr, count: len)
    }
}

// MARK: - BeamNG.drive Native UDP Telemetry (MotionSim BNG1 & OutGauge)

/// BeamNG.drive MotionSim (`BNG1`) UDP packet containing 6-DOF vehicle kinematics and G-forces.
public struct BeamNGMotionPacket: Sendable, Equatable {
    public static let magic: UInt32 = 0x3147_4E42 // "BNG1" little-endian
    public static let size = 88

    public var worldPosition = SIMD3<Float>()
    public var velocity = SIMD3<Float>()        // m/s (y = forward)
    public var acceleration = SIMD3<Float>()    // m/s^2 (x = lat, y = long, z = vert)
    public var upVector = SIMD3<Float>(0, 0, 1)
    public var rollPos: Float = 0
    public var pitchPos: Float = 0
    public var yawPos: Float = 0
    public var rollRate: Float = 0
    public var pitchRate: Float = 0
    public var yawRate: Float = 0
    public var rollAcc: Float = 0
    public var pitchAcc: Float = 0
    public var yawAcc: Float = 0

    public init() {}

    public var speedMps: Float {
        sqrt(velocity.x * velocity.x + velocity.y * velocity.y + velocity.z * velocity.z)
    }

    public var gForceLateral: Float { acceleration.x / 9.80665 }
    public var gForceLongitudinal: Float { acceleration.y / 9.80665 }
    public var gForceVertical: Float { acceleration.z / 9.80665 }
}

/// BeamNG.drive OutGauge UDP packet containing engine RPM, gear, pedals, speed, and ABS/TC dash lights.
public struct BeamNGOutGaugePacket: Sendable, Equatable {
    public static let minimumSize = 92
    public static let dlShift: UInt32 = 0x0001
    public static let dlTC: UInt32 = 0x0010
    public static let dlABS: UInt32 = 0x0400

    public var timeMs: UInt32 = 0
    public var carName: String = "beam"
    public var flags: UInt16 = 0
    /// OutGauge gear: 0 = Reverse, 1 = Neutral, 2 = 1st, 3 = 2nd...
    public var gear: UInt8 = 1
    public var speedMps: Float = 0
    public var rpm: Float = 0
    public var turboBar: Float = 0
    public var engineTempC: Float = 90
    public var fuelFraction: Float = 0.5
    public var dashLights: UInt32 = 0
    public var showLights: UInt32 = 0
    public var throttle: Float = 0
    public var brake: Float = 0
    public var clutch: Float = 0

    public init() {}

    /// Normalized gear matching F1 convention (-1 = R, 0 = N, 1...8 = forward gears).
    public var normalizedGear: Int8 {
        switch gear {
        case 0: -1
        case 1: 0
        default: Int8(clamping: Int(gear) - 1)
        }
    }

    public var absActive: Bool { (showLights & Self.dlABS) != 0 }
    public var tcActive: Bool { (showLights & Self.dlTC) != 0 }
}

public enum BeamNGPacket: Sendable, Equatable {
    case motion(BeamNGMotionPacket)
    case outGauge(BeamNGOutGaugePacket)
}

/// Parser and encoder for BeamNG.drive native UDP telemetry (`BNG1` MotionSim and `OutGauge`).
public enum BeamNGTelemetryParser {
    public static let defaultPort: UInt16 = 4444

    public static func parse(_ data: UnsafeRawBufferPointer) throws -> BeamNGPacket {
        guard data.count >= BeamNGMotionPacket.size else {
            throw F1ParseError.tooShort(data.count)
        }
        var r = ByteReader(data)
        let firstWord = try r.u32()

        if firstWord == BeamNGMotionPacket.magic {
            var m = BeamNGMotionPacket()
            m.worldPosition = SIMD3(try r.f32(), try r.f32(), try r.f32())
            m.velocity = SIMD3(try r.f32(), try r.f32(), try r.f32())
            m.acceleration = SIMD3(try r.f32(), try r.f32(), try r.f32())
            m.upVector = SIMD3(try r.f32(), try r.f32(), try r.f32())
            m.rollPos = try r.f32()
            m.pitchPos = try r.f32()
            m.yawPos = try r.f32()
            m.rollRate = try r.f32()
            m.pitchRate = try r.f32()
            m.yawRate = try r.f32()
            m.rollAcc = try r.f32()
            m.pitchAcc = try r.f32()
            m.yawAcc = try r.f32()
            return .motion(m)
        }

        // OutGauge packet (92 or 96 bytes)
        guard data.count >= BeamNGOutGaugePacket.minimumSize else {
            throw F1ParseError.tooShort(data.count)
        }
        var og = BeamNGOutGaugePacket()
        og.timeMs = firstWord
        let carBytes = try r.u8Array(4)
        og.carName = String(decoding: carBytes.prefix { $0 != 0 }, as: UTF8.self)
        og.flags = try r.u16()
        og.gear = try r.u8()
        _ = try r.u8() // plid
        og.speedMps = try r.f32()
        og.rpm = try r.f32()
        og.turboBar = try r.f32()
        og.engineTempC = try r.f32()
        og.fuelFraction = try r.f32()
        _ = try r.f32() // oilPressure
        _ = try r.f32() // oilTemp
        og.dashLights = try r.u32()
        og.showLights = try r.u32()
        og.throttle = try r.f32()
        og.brake = try r.f32()
        og.clutch = try r.f32()
        return .outGauge(og)
    }

    public static func parse(_ bytes: [UInt8]) throws -> BeamNGPacket {
        try bytes.withUnsafeBytes { try parse($0) }
    }

    public static func encodeMotion(_ m: BeamNGMotionPacket) -> [UInt8] {
        var w = ByteWriter(capacity: BeamNGMotionPacket.size)
        w.u32(BeamNGMotionPacket.magic)
        w.f32(m.worldPosition.x); w.f32(m.worldPosition.y); w.f32(m.worldPosition.z)
        w.f32(m.velocity.x); w.f32(m.velocity.y); w.f32(m.velocity.z)
        w.f32(m.acceleration.x); w.f32(m.acceleration.y); w.f32(m.acceleration.z)
        w.f32(m.upVector.x); w.f32(m.upVector.y); w.f32(m.upVector.z)
        w.f32(m.rollPos); w.f32(m.pitchPos); w.f32(m.yawPos)
        w.f32(m.rollRate); w.f32(m.pitchRate); w.f32(m.yawRate)
        w.f32(m.rollAcc); w.f32(m.pitchAcc); w.f32(m.yawAcc)
        return w.bytes
    }

    public static func encodeOutGauge(_ og: BeamNGOutGaugePacket) -> [UInt8] {
        var w = ByteWriter(capacity: 96)
        w.u32(og.timeMs)
        let nameBytes = Array(og.carName.utf8.prefix(4))
        w.raw(nameBytes + Array(repeating: 0, count: max(0, 4 - nameBytes.count)))
        w.u16(og.flags)
        w.u8(og.gear)
        w.u8(0) // plid
        w.f32(og.speedMps)
        w.f32(og.rpm)
        w.f32(og.turboBar)
        w.f32(og.engineTempC)
        w.f32(og.fuelFraction)
        w.f32(0) // oilPressure
        w.f32(0) // oilTemp
        w.u32(og.dashLights)
        w.u32(og.showLights)
        w.f32(og.throttle)
        w.f32(og.brake)
        w.f32(og.clutch)
        w.zeros(32) // display1 + display2
        w.i32(0)    // optional id
        return w.bytes
    }
}

// MARK: - TelemetryState Multi-Sim Ingestion

extension TelemetryState {
    /// Converts an Assetto Corsa shared-memory frame (`acpmf_physics`, `acpmf_graphics`, `acpmf_static`)
    /// into the unified `TelemetrySnapshot` used by `HapticsEngine`.
    public func ingestAssettoCorsa(
        physics p: ACPhysicsPage,
        graphics g: ACGraphicsPage = ACGraphicsPage(),
        staticPage st: ACStaticPage = ACStaticPage(),
        suspensionVelocityAC: SIMD4<Float> = SIMD4<Float>(),
        nowNs: UInt64 = MonotonicClock.nanoseconds()
    ) {
        // Reorder AC wheels [FL=0, FR=1, RL=2, RR=3] -> MacTorq F1Wheel [RL=0, RR=1, FL=2, FR=3]
        func toF1Order(_ ac: SIMD4<Float>) -> SIMD4<Float> {
            SIMD4<Float>(ac[2], ac[3], ac[0], ac[1])
        }

        var motion = F1CarMotion()
        motion.worldVelocity = p.velocity
        motion.gForceLateral = p.accG.x
        motion.gForceVertical = p.accG.y
        motion.gForceLongitudinal = p.accG.z
        motion.yaw = p.heading
        motion.pitch = p.pitch
        motion.roll = p.roll

        var mx = F1MotionEx()
        mx.suspensionPosition = toF1Order(p.suspensionTravel)
        mx.suspensionVelocity = toF1Order(suspensionVelocityAC)
        mx.wheelSpeed = toF1Order(p.wheelAngularSpeed) * 0.33 // approx linear m/s for 0.33m tyre radius
        mx.wheelSlipAngle = toF1Order(p.slipAngle)
        mx.wheelVertForce = toF1Order(p.wheelLoad)

        // Signed longitudinal slip ratio: negative under braking, positive under throttle
        let slipSign: Float = p.brake > p.gas ? -1.0 : 1.0
        mx.wheelSlipRatio = toF1Order(p.wheelSlip) * slipSign

        // Front & rear lateral tyre forces derived from lateral G and vertical wheel loads
        let frontLoad = max(1200.0, p.wheelLoad[0] + p.wheelLoad[1])
        let rearLoad = max(1200.0, p.wheelLoad[2] + p.wheelLoad[3])
        let frontLatPerWheel = -p.accG.x * frontLoad * 0.55
        let rearLatPerWheel = -p.accG.x * rearLoad * 0.45
        mx.wheelLatForce = SIMD4<Float>(rearLatPerWheel, rearLatPerWheel, frontLatPerWheel, frontLatPerWheel)
        mx.frontWheelsAngle = p.steerAngle * 0.35

        var ct = F1CarTelemetry()
        ct.speedKph = UInt16(clamping: max(0, safeRoundedInt(p.speedKmh)))
        ct.throttle = clamp(p.gas, 0, 1)
        ct.brake = clamp(p.brake, 0, 1)
        ct.steer = clamp(p.steerAngle, -1, 1)
        ct.clutch = UInt8(clamping: safeRoundedInt(clamp(1.0 - finiteOr(p.clutch), 0, 1) * 100.0))
        // AC gear: 0 = R (-1), 1 = N (0), 2 = 1st (1)...
        ct.gear = Int8(clamping: Int(p.gear) - 1)
        ct.engineRPM = UInt16(clamping: max(0, Int(p.rpms)))
        ct.drs = p.drs > 0.5 ? 1 : 0
        let maxRpm = UInt16(clamping: max(4000, Int(st.maxRpm)))
        let rpmRatio = Double(ct.engineRPM) / Double(maxRpm)
        ct.revLightsPercent = UInt8(clamping: safeRoundedInt(clamp((rpmRatio - 0.75) / 0.25, 0, 1) * 100.0))
        ct.tyresPressure = toF1Order(p.wheelsPressure)

        // Surface classification from kerbVibration, numberOfTyresOut, and tyreDirtyLevel
        let dirty = toF1Order(p.tyreDirtyLevel)
        var surfaces = SIMD4<UInt8>(repeating: F1Surface.tarmac.rawValue)
        for w in 0..<4 {
            if p.kerbVibration > 0.08 || abs(mx.suspensionVelocity[w]) > 0.35 {
                surfaces[w] = F1Surface.rumbleStrip.rawValue
            } else if p.numberOfTyresOut >= 2 || dirty[w] > 0.35 {
                surfaces[w] = F1Surface.gravel.rawValue
            }
        }
        ct.surfaceType = surfaces

        var cs = F1CarStatus()
        cs.maxRPM = maxRpm
        cs.idleRPM = 1000
        cs.antiLockBrakes = p.abs > 0.01 ? 1 : 0
        cs.tractionControl = p.tc > 0.01 ? 1 : 0
        cs.pitLimiterStatus = p.pitLimiterOn != 0 ? 1 : 0

        var sess = F1SessionInfo()
        sess.gamePaused = (g.status == .pause || g.status == .replay) ? 1 : 0
        if st.trackSplineLength > 0 {
            sess.trackLength = UInt16(clamping: safeRoundedInt(st.trackSplineLength))
            sess.trackName = st.trackConfiguration.isEmpty ? st.trackName : "\(st.trackName)/\(st.trackConfiguration)"
        }

        let header = F1PacketHeader(
            packetFormat: 2025,
            gameYear: 25,
            packetID: F1PacketID.carTelemetry.rawValue,
            sessionUID: 0xAC00_0001,
            sessionTime: Float(nowNs) / 1_000_000_000.0,
            frameIdentifier: UInt32(bitPattern: p.packetId)
        )
        ingest(.session(header, sess), nowNs: nowNs)
        ingest(.carStatus(header, cs), nowNs: nowNs)
        ingest(.motion(header, motion), nowNs: nowNs)
        ingest(.motionEx(header, mx), nowNs: nowNs)
        ingest(.carTelemetry(header, ct, suggestedGear: ct.gear), nowNs: nowNs)

        if g.hasLapData && st.trackSplineLength > 0 {
            motion.worldPosition = g.carCoordinates
            ingest(.motion(header, motion), nowNs: nowNs)
            var lap = F1LapData()
            lap.currentLapNum = UInt8(clamping: Int(g.completedLaps) + 1)
            lap.currentLapTimeMs = UInt32(clamping: Int(g.currentLapTimeMs))
            lap.lastLapTimeMs = UInt32(clamping: Int(g.lastLapTimeMs))
            lap.lapDistance = clamp(finiteOr(g.normalizedCarPosition), 0, 1) * st.trackSplineLength
            lap.pitStatus = (g.isInPit != 0 || g.isInPitLane != 0) ? 2 : 0
            // AC's default rule: more than two wheels off the track invalidates the lap.
            lap.currentLapInvalid = p.numberOfTyresOut > 2 ? 1 : 0
            ingest(.lapData(header, lap), nowNs: nowNs)
        }
    }

    /// Ingests a parsed `BeamNGPacket` (`BNG1` MotionSim or `OutGauge`) into `TelemetrySnapshot`.
    public func ingestBeamNG(_ packet: BeamNGPacket, nowNs: UInt64 = MonotonicClock.nanoseconds()) {
        let prev = snapshot()
        let header = F1PacketHeader(
            packetFormat: 2025,
            gameYear: 25,
            packetID: F1PacketID.motionEx.rawValue,
            sessionUID: 0xBEA0_0001,
            sessionTime: Float(nowNs) / 1_000_000_000.0,
            frameIdentifier: UInt32(truncatingIfNeeded: prev.packetCount &+ 1)
        )

        switch packet {
        case let .motion(bm):
            var motion = prev.motion
            motion.worldPosition = bm.worldPosition
            motion.worldVelocity = bm.velocity
            motion.gForceLateral = bm.gForceLateral
            motion.gForceLongitudinal = bm.gForceLongitudinal
            motion.gForceVertical = bm.gForceVertical
            motion.roll = bm.rollPos
            motion.pitch = bm.pitchPos
            motion.yaw = bm.yawPos

            var mx = prev.motionEx
            let latForcePerFrontWheel = -bm.gForceLateral * 1250.0
            mx.wheelLatForce = SIMD4<Float>(
                latForcePerFrontWheel * 0.85,
                latForcePerFrontWheel * 0.85,
                latForcePerFrontWheel,
                latForcePerFrontWheel
            )
            let speed = max(1.0, bm.speedMps)
            let slipAngle = clamp(atan2(abs(bm.acceleration.x), speed * 7.5), 0, 0.35)
            mx.wheelSlipAngle = SIMD4<Float>(slipAngle * 0.7, slipAngle * 0.7, slipAngle, slipAngle)

            // Derive suspension velocity from vertical acceleration and roll/pitch rates
            let vertRipple = (bm.gForceVertical - 1.0) * 0.22
            let rollRipple = bm.rollRate * 0.35
            mx.suspensionVelocity = SIMD4<Float>(
                vertRipple + rollRipple,
                vertRipple - rollRipple,
                vertRipple + rollRipple * 1.15,
                vertRipple - rollRipple * 1.15
            )
            mx.localVelocity = bm.velocity
            mx.angularVelocity = SIMD3<Float>(bm.rollRate, bm.pitchRate, bm.yawRate)
            mx.angularAcceleration = SIMD3<Float>(bm.rollAcc, bm.pitchAcc, bm.yawAcc)

            var ct = prev.carTelemetry
            if ct.speedKph == 0 || bm.speedMps > 0.5 {
                ct.speedKph = UInt16(clamping: max(0, safeRoundedInt(bm.speedMps * 3.6)))
            }
            if abs(bm.rollAcc) > 12.0 {
                ct.surfaceType = SIMD4<UInt8>(
                    F1Surface.tarmac.rawValue,
                    F1Surface.tarmac.rawValue,
                    F1Surface.rumbleStrip.rawValue,
                    F1Surface.rumbleStrip.rawValue
                )
            }

            ingest(.motion(header, motion), nowNs: nowNs)
            ingest(.motionEx(header, mx), nowNs: nowNs)
            ingest(.carTelemetry(header, ct, suggestedGear: ct.gear), nowNs: nowNs)

        case let .outGauge(og):
            var ct = prev.carTelemetry
            ct.speedKph = UInt16(clamping: max(0, safeRoundedInt(og.speedMps * 3.6)))
            ct.throttle = clamp(og.throttle, 0, 1)
            ct.brake = clamp(og.brake, 0, 1)
            ct.clutch = UInt8(clamping: safeRoundedInt(clamp(finiteOr(og.clutch), 0, 1) * 100.0))
            ct.gear = og.normalizedGear
            ct.engineRPM = UInt16(clamping: max(0, safeRoundedInt(og.rpm)))
            ct.engineTemperature = UInt16(clamping: max(0, safeRoundedInt(og.engineTempC)))

            var cs = prev.carStatus
            if cs.maxRPM == 0 { cs.maxRPM = 7500 }
            cs.antiLockBrakes = og.absActive ? 1 : 0
            cs.tractionControl = og.tcActive ? 1 : 0

            var mx = prev.motionEx
            if og.tcActive || (og.throttle > 0.8 && og.speedMps < 28) {
                mx.wheelSlipRatio[F1Wheel.rearLeft] = 0.24
                mx.wheelSlipRatio[F1Wheel.rearRight] = 0.24
            } else {
                mx.wheelSlipRatio[F1Wheel.rearLeft] = 0.02
                mx.wheelSlipRatio[F1Wheel.rearRight] = 0.02
            }
            if og.absActive || og.brake > 0.82 {
                mx.wheelSlipRatio[F1Wheel.frontLeft] = -0.22
                mx.wheelSlipRatio[F1Wheel.frontRight] = -0.22
            } else {
                mx.wheelSlipRatio[F1Wheel.frontLeft] = -0.02
                mx.wheelSlipRatio[F1Wheel.frontRight] = -0.02
            }

            ingest(.carStatus(header, cs), nowNs: nowNs)
            ingest(.motionEx(header, mx), nowNs: nowNs)
            ingest(.carTelemetry(header, ct, suggestedGear: ct.gear), nowNs: nowNs)
        }
    }
}
