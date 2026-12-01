import Foundation

// F1 25 UDP telemetry (packet format 2025). Layouts follow the official
// "F1 25 UDP Specification" by Codemasters/EA: all packets are packed
// little-endian structs that start with a 29-byte header. Earlier formats
// (2023, 2024) share the header and the layouts used here, so they are
// accepted too; fields added later are optional.
//
// Only the player's car is extracted. Wheel arrays are ordered
// RL, RR, FL, FR (indices 0...3), exactly as in the game's packets.

public enum F1PacketID: UInt8, Sendable, CaseIterable {
    case motion = 0, session, lapData, event, participants, carSetups, carTelemetry, carStatus
    case finalClassification, lobbyInfo, carDamage, sessionHistory, tyreSets, motionEx, timeTrial, lapPositions
}

/// Wheel index helpers for the game's RL, RR, FL, FR ordering.
public enum F1Wheel {
    public static let rearLeft = 0, rearRight = 1, frontLeft = 2, frontRight = 3
}

/// Driving surface reported per wheel in the car telemetry packet.
public enum F1Surface: UInt8, Sendable, CaseIterable {
    case tarmac = 0, rumbleStrip, concrete, rock, gravel, mud, sand, grass, water, cobblestone, metal, ridged

    /// Kerb-like surfaces rendered by the "Rumble strips & kerbs" layer.
    public var isKerb: Bool { self == .rumbleStrip || self == .ridged }

    /// Off-track roughness 0...1 used by the "Grass & gravel" layer (0 = smooth).
    public var offTrackRoughness: Double {
        switch self {
        case .tarmac, .rumbleStrip, .concrete, .metal, .ridged, .water: 0
        case .grass: 0.6
        case .mud: 0.7
        case .sand: 0.8
        case .cobblestone: 0.5
        case .gravel: 1.0
        case .rock: 1.0
        }
    }
}

public struct F1PacketHeader: Sendable, Equatable {
    public static let size = 29
    public static let maxCars = 22

    public var packetFormat: UInt16
    public var gameYear: UInt8
    public var gameMajorVersion: UInt8
    public var gameMinorVersion: UInt8
    public var packetVersion: UInt8
    public var packetID: UInt8
    public var sessionUID: UInt64
    public var sessionTime: Float
    public var frameIdentifier: UInt32
    public var overallFrameIdentifier: UInt32
    public var playerCarIndex: UInt8
    public var secondaryPlayerCarIndex: UInt8

    public init(packetFormat: UInt16 = 2025, gameYear: UInt8 = 25, gameMajorVersion: UInt8 = 1, gameMinorVersion: UInt8 = 0,
                packetVersion: UInt8 = 1, packetID: UInt8, sessionUID: UInt64 = 0, sessionTime: Float = 0,
                frameIdentifier: UInt32 = 0, overallFrameIdentifier: UInt32 = 0, playerCarIndex: UInt8 = 0,
                secondaryPlayerCarIndex: UInt8 = 255) {
        self.packetFormat = packetFormat
        self.gameYear = gameYear
        self.gameMajorVersion = gameMajorVersion
        self.gameMinorVersion = gameMinorVersion
        self.packetVersion = packetVersion
        self.packetID = packetID
        self.sessionUID = sessionUID
        self.sessionTime = sessionTime
        self.frameIdentifier = frameIdentifier
        self.overallFrameIdentifier = overallFrameIdentifier
        self.playerCarIndex = playerCarIndex
        self.secondaryPlayerCarIndex = secondaryPlayerCarIndex
    }

    public var kind: F1PacketID? { F1PacketID(rawValue: packetID) }
}

/// `CarMotionData` for the player's car (60 bytes per car).
public struct F1CarMotion: Sendable, Equatable {
    public static let size = 60
    public var worldPosition = SIMD3<Float>()
    public var worldVelocity = SIMD3<Float>()
    public var gForceLateral: Float = 0
    public var gForceLongitudinal: Float = 0
    public var gForceVertical: Float = 0
    public var yaw: Float = 0
    public var pitch: Float = 0
    public var roll: Float = 0
    public init() {}
}

/// `PacketMotionExData` — extended physics for the player's car only.
public struct F1MotionEx: Sendable, Equatable {
    public var suspensionPosition = SIMD4<Float>()
    public var suspensionVelocity = SIMD4<Float>()
    public var suspensionAcceleration = SIMD4<Float>()
    public var wheelSpeed = SIMD4<Float>()
    public var wheelSlipRatio = SIMD4<Float>()
    /// Slip angle per wheel, radians.
    public var wheelSlipAngle = SIMD4<Float>()
    /// Lateral tyre force per wheel, newtons.
    public var wheelLatForce = SIMD4<Float>()
    /// Longitudinal tyre force per wheel, newtons.
    public var wheelLongForce = SIMD4<Float>()
    public var heightOfCOGAboveGround: Float = 0
    /// Velocity in the car's local frame, m/s.
    public var localVelocity = SIMD3<Float>()
    public var angularVelocity = SIMD3<Float>()
    public var angularAcceleration = SIMD3<Float>()
    /// Current front wheel steering angle, radians.
    public var frontWheelsAngle: Float = 0
    /// Vertical tyre load per wheel, newtons (format 2024+).
    public var wheelVertForce = SIMD4<Float>()
    public init() {}

    /// Bytes after the header for each format revision.
    static let payloadSize2023 = 188 // 47 floats
    static let payloadSize2024 = 208 // + vertical force, aero heights, roll angles, chassis yaw
    static let payloadSize2025 = 244 // + chassis pitch, camber, camber gain
}

/// `CarTelemetryData` for the player's car (60 bytes per car).
public struct F1CarTelemetry: Sendable, Equatable {
    public static let size = 60
    public var speedKph: UInt16 = 0
    public var throttle: Float = 0
    /// -1 (full lock left) ... +1 (full lock right).
    public var steer: Float = 0
    public var brake: Float = 0
    /// 0...100.
    public var clutch: UInt8 = 0
    /// -1 reverse, 0 neutral, 1...8.
    public var gear: Int8 = 0
    public var engineRPM: UInt16 = 0
    public var drs: UInt8 = 0
    public var revLightsPercent: UInt8 = 0
    public var revLightsBitValue: UInt16 = 0
    public var brakesTemperature = SIMD4<UInt16>()
    public var tyresSurfaceTemperature = SIMD4<UInt8>()
    public var tyresInnerTemperature = SIMD4<UInt8>()
    public var engineTemperature: UInt16 = 0
    public var tyresPressure = SIMD4<Float>()
    public var surfaceType = SIMD4<UInt8>()
    public init() {}

    public func surface(_ wheel: Int) -> F1Surface { F1Surface(rawValue: surfaceType[wheel]) ?? .tarmac }
}

/// `CarStatusData` for the player's car (55 bytes per car).
public struct F1CarStatus: Sendable, Equatable {
    public static let size = 55
    public var tractionControl: UInt8 = 0
    public var antiLockBrakes: UInt8 = 0
    public var fuelMix: UInt8 = 0
    public var frontBrakeBias: UInt8 = 0
    public var pitLimiterStatus: UInt8 = 0
    public var fuelInTank: Float = 0
    public var fuelCapacity: Float = 0
    public var fuelRemainingLaps: Float = 0
    public var maxRPM: UInt16 = 0
    public var idleRPM: UInt16 = 0
    public var maxGears: UInt8 = 0
    public var drsAllowed: UInt8 = 0
    public var drsActivationDistance: UInt16 = 0
    public var actualTyreCompound: UInt8 = 0
    public var visualTyreCompound: UInt8 = 0
    public var tyresAgeLaps: UInt8 = 0
    public var vehicleFIAFlags: Int8 = 0
    public var enginePowerICE: Float = 0
    public var enginePowerMGUK: Float = 0
    public var ersStoreEnergy: Float = 0
    public var ersDeployMode: UInt8 = 0
    public var ersHarvestedThisLapMGUK: Float = 0
    public var ersHarvestedThisLapMGUH: Float = 0
    public var ersDeployedThisLap: Float = 0
    public var networkPaused: UInt8 = 0
    public init() {}
}

/// Leading fields of `PacketSessionData` (the rest is not needed for force feedback).
public struct F1SessionInfo: Sendable, Equatable {
    public static let prefixSize = 19
    public var weather: UInt8 = 0
    public var trackTemperature: Int8 = 0
    public var airTemperature: Int8 = 0
    public var totalLaps: UInt8 = 0
    public var trackLength: UInt16 = 0
    public var sessionType: UInt8 = 0
    public var trackID: Int8 = -1
    /// Track name for sims that send one as text (Assetto Corsa); F1 identifies the
    /// circuit by `trackID` only.
    public var trackName: String = ""
    public var formula: UInt8 = 0
    public var sessionTimeLeft: UInt16 = 0
    public var sessionDuration: UInt16 = 0
    public var pitSpeedLimit: UInt8 = 0
    public var gamePaused: UInt8 = 0
    public var isSpectating: UInt8 = 0
    public var spectatorCarIndex: UInt8 = 0
    public init() {}
}

/// Events relevant to force feedback; everything else is kept as its 4-letter code.
/// Player-car fields of the `LapData` packet (ID 2): where on the lap the car is, and its
/// lap timing. The per-car stride grew from 50 to 57 bytes in format 2024 (minutes parts for
/// the gap fields and the speed-trap fields), which moves `lapDistance` from offset 18 to 20.
public struct F1LapData: Sendable, Equatable {
    public var lastLapTimeMs: UInt32 = 0
    public var currentLapTimeMs: UInt32 = 0
    /// Metres from the start line; negative before the car first crosses it.
    public var lapDistance: Float = 0
    public var totalDistance: Float = 0
    public var currentLapNum: UInt8 = 0
    /// 0 = none, 1 = pitting, 2 = in pit area.
    public var pitStatus: UInt8 = 0
    public var sector: UInt8 = 0
    public var currentLapInvalid: UInt8 = 0

    public init() {}

    static func stride(format: UInt16) -> Int { format >= 2024 ? 57 : 50 }
    static func distanceOffset(format: UInt16) -> Int { format >= 2024 ? 20 : 18 }
}

public enum F1Event: Sendable, Equatable {
    case sessionStarted
    case sessionEnded
    case collision(vehicle1: UInt8, vehicle2: UInt8)
    case flashback(frameIdentifier: UInt32, sessionTime: Float)
    case buttons(UInt32)
    case other(String)

    public var code: String {
        switch self {
        case .sessionStarted: "SSTA"
        case .sessionEnded: "SEND"
        case .collision: "COLL"
        case .flashback: "FLBK"
        case .buttons: "BUTN"
        case let .other(c): c
        }
    }
}

public enum F1Packet: Sendable, Equatable {
    case motion(F1PacketHeader, F1CarMotion)
    case motionEx(F1PacketHeader, F1MotionEx)
    case carTelemetry(F1PacketHeader, F1CarTelemetry, suggestedGear: Int8)
    case carStatus(F1PacketHeader, F1CarStatus)
    case session(F1PacketHeader, F1SessionInfo)
    case lapData(F1PacketHeader, F1LapData)
    case event(F1PacketHeader, F1Event)
    /// A valid packet type MacTorq does not decode (lap data, participants, ...).
    case ignored(F1PacketHeader)

    public var header: F1PacketHeader {
        switch self {
        case let .motion(h, _), let .motionEx(h, _), let .carTelemetry(h, _, _), let .carStatus(h, _), let .lapData(h, _),
             let .session(h, _), let .event(h, _), let .ignored(h): h
        }
    }
}

public enum F1ParseError: Error, Equatable, CustomStringConvertible {
    case tooShort(Int)
    case unsupportedFormat(UInt16)
    case unknownPacketID(UInt8)
    case truncated(F1PacketID, Int)
    case badPlayerIndex(UInt8)

    public var description: String {
        switch self {
        case let .tooShort(n): "datagram too short (\(n) bytes)"
        case let .unsupportedFormat(f):
            "unsupported packet format \(f) — set UDP Format to 2023 or later in the game"
        case let .unknownPacketID(i): "unknown packet id \(i)"
        case let .truncated(id, n): "\(id) packet truncated (\(n) bytes)"
        case let .badPlayerIndex(i): "invalid player car index \(i)"
        }
    }
}

public enum F1TelemetryParser {
    public static let defaultPort: UInt16 = 20777

    /// Packet formats this parser decodes.
    ///
    /// The 29-byte header and the per-car strides used below were introduced in format
    /// 2023 and are unchanged through 2025, so 2023/2024/2025 all decode with one set of
    /// offsets. F1 25 with the 2026 Season expansion advertises `packetFormat = 2026`
    /// while still emitting the 2025 layout (new fields, if any, are appended and ignored
    /// by `layoutFormat`), so newer formats are accepted optimistically up to 2030.
    ///
    /// Formats 2020...2022 are deliberately **not** accepted: their header is 24 bytes and
    /// their per-car strides differ, so decoding them here would silently produce garbage
    /// steering/force values rather than a clear error.
    public static let supportedFormats: ClosedRange<UInt16> = 2023...2030

    /// Newest format whose struct layout this parser implements.
    static let newestKnownLayout: UInt16 = 2025

    /// Maps an advertised packet format onto the struct layout used to decode it.
    /// Formats newer than `newestKnownLayout` are read with the newest known layout and
    /// any bytes appended by the newer revision are ignored.
    static func layoutFormat(_ format: UInt16) -> UInt16 {
        min(format, newestKnownLayout)
    }

    /// Minimum datagram sizes (header included) for the decoded packet types.
    static func minimumSize(_ id: F1PacketID, format: UInt16) -> Int {
        let h = F1PacketHeader.size, cars = F1PacketHeader.maxCars
        switch id {
        case .motion: return h + cars * F1CarMotion.size
        case .motionEx: return h + F1MotionEx.payloadSize2023
        case .carTelemetry: return h + cars * F1CarTelemetry.size + 3
        case .carStatus: return h + cars * F1CarStatus.size
        case .session: return h + F1SessionInfo.prefixSize
        case .lapData: return h + cars * F1LapData.stride(format: format)
        case .event: return h + 4
        default: return h
        }
    }

    /// Cheap check for "this datagram is an F1 telemetry packet", used to route datagrams
    /// on the shared telemetry port.
    ///
    /// The BeamNG OutGauge parser accepts *any* datagram over its minimum size, so an F1
    /// packet that fails to decode must never be offered to it — it would read F1 bytes as
    /// floats and feed garbage into the force-feedback pipeline.
    public static func looksLikeF1Datagram(_ data: UnsafeRawBufferPointer) -> Bool {
        guard data.count >= F1PacketHeader.size else { return false }
        var r = ByteReader(data)
        guard let format = try? r.u16() else { return false }
        return supportedFormats.contains(format)
    }

    public static func parseHeader(_ r: inout ByteReader) throws -> F1PacketHeader {
        F1PacketHeader(packetFormat: try r.u16(), gameYear: try r.u8(), gameMajorVersion: try r.u8(),
                       gameMinorVersion: try r.u8(), packetVersion: try r.u8(), packetID: try r.u8(),
                       sessionUID: try r.u64(), sessionTime: try r.f32(), frameIdentifier: try r.u32(),
                       overallFrameIdentifier: try r.u32(), playerCarIndex: try r.u8(),
                       secondaryPlayerCarIndex: try r.u8())
    }

    public static func parse(_ data: UnsafeRawBufferPointer) throws -> F1Packet {
        guard data.count >= F1PacketHeader.size else { throw F1ParseError.tooShort(data.count) }
        var r = ByteReader(data)
        let header = try parseHeader(&r)
        guard supportedFormats.contains(header.packetFormat) else {
            throw F1ParseError.unsupportedFormat(header.packetFormat)
        }
        // A packet ID this build does not know, inside an otherwise valid header, means the
        // game revision added a packet type (F1 25's 2026 expansion does exactly this).
        // The header already proved this is an F1 datagram, so skip it rather than failing:
        // a thrown error here used to send the datagram down the BeamNG fallback path.
        guard let id = header.kind else { return .ignored(header) }
        // Decode with the newest layout we implement; a newer format's extra trailing
        // bytes are simply left unread.
        let layout = layoutFormat(header.packetFormat)
        guard data.count >= minimumSize(id, format: layout) else {
            throw F1ParseError.truncated(id, data.count)
        }
        let player = Int(header.playerCarIndex)
        func seekToCar(_ stride: Int) throws {
            guard player < F1PacketHeader.maxCars else { throw F1ParseError.badPlayerIndex(header.playerCarIndex) }
            try r.seek(to: F1PacketHeader.size + player * stride)
        }

        switch id {
        case .motion:
            try seekToCar(F1CarMotion.size)
            var m = F1CarMotion()
            m.worldPosition = try f3(&r)
            m.worldVelocity = try f3(&r)
            try r.skip(12) // forward + right direction vectors (int16 x 6)
            m.gForceLateral = try r.f32()
            m.gForceLongitudinal = try r.f32()
            m.gForceVertical = try r.f32()
            m.yaw = try r.f32()
            m.pitch = try r.f32()
            m.roll = try r.f32()
            return .motion(header, m)

        case .motionEx:
            var m = F1MotionEx()
            m.suspensionPosition = try f4(&r)
            m.suspensionVelocity = try f4(&r)
            m.suspensionAcceleration = try f4(&r)
            m.wheelSpeed = try f4(&r)
            m.wheelSlipRatio = try f4(&r)
            m.wheelSlipAngle = try f4(&r)
            m.wheelLatForce = try f4(&r)
            m.wheelLongForce = try f4(&r)
            m.heightOfCOGAboveGround = try r.f32()
            m.localVelocity = try f3(&r)
            m.angularVelocity = try f3(&r)
            m.angularAcceleration = try f3(&r)
            m.frontWheelsAngle = try r.f32()
            if r.remaining >= 16 { m.wheelVertForce = try f4(&r) }
            return .motionEx(header, m)

        case .carTelemetry:
            try seekToCar(F1CarTelemetry.size)
            var t = F1CarTelemetry()
            t.speedKph = try r.u16()
            t.throttle = try r.f32()
            t.steer = try r.f32()
            t.brake = try r.f32()
            t.clutch = try r.u8()
            t.gear = try r.i8()
            t.engineRPM = try r.u16()
            t.drs = try r.u8()
            t.revLightsPercent = try r.u8()
            t.revLightsBitValue = try r.u16()
            t.brakesTemperature = SIMD4(try r.u16(), try r.u16(), try r.u16(), try r.u16())
            t.tyresSurfaceTemperature = SIMD4(try r.u8(), try r.u8(), try r.u8(), try r.u8())
            t.tyresInnerTemperature = SIMD4(try r.u8(), try r.u8(), try r.u8(), try r.u8())
            t.engineTemperature = try r.u16()
            t.tyresPressure = try f4(&r)
            t.surfaceType = SIMD4(try r.u8(), try r.u8(), try r.u8(), try r.u8())
            try r.seek(to: F1PacketHeader.size + F1PacketHeader.maxCars * F1CarTelemetry.size + 2)
            let suggested = try r.i8()
            return .carTelemetry(header, t, suggestedGear: suggested)

        case .carStatus:
            try seekToCar(F1CarStatus.size)
            var s = F1CarStatus()
            s.tractionControl = try r.u8()
            s.antiLockBrakes = try r.u8()
            s.fuelMix = try r.u8()
            s.frontBrakeBias = try r.u8()
            s.pitLimiterStatus = try r.u8()
            s.fuelInTank = try r.f32()
            s.fuelCapacity = try r.f32()
            s.fuelRemainingLaps = try r.f32()
            s.maxRPM = try r.u16()
            s.idleRPM = try r.u16()
            s.maxGears = try r.u8()
            s.drsAllowed = try r.u8()
            s.drsActivationDistance = try r.u16()
            s.actualTyreCompound = try r.u8()
            s.visualTyreCompound = try r.u8()
            s.tyresAgeLaps = try r.u8()
            s.vehicleFIAFlags = try r.i8()
            s.enginePowerICE = try r.f32()
            s.enginePowerMGUK = try r.f32()
            s.ersStoreEnergy = try r.f32()
            s.ersDeployMode = try r.u8()
            s.ersHarvestedThisLapMGUK = try r.f32()
            s.ersHarvestedThisLapMGUH = try r.f32()
            s.ersDeployedThisLap = try r.f32()
            s.networkPaused = try r.u8()
            return .carStatus(header, s)

        case .session:
            var s = F1SessionInfo()
            s.weather = try r.u8()
            s.trackTemperature = try r.i8()
            s.airTemperature = try r.i8()
            s.totalLaps = try r.u8()
            s.trackLength = try r.u16()
            s.sessionType = try r.u8()
            s.trackID = try r.i8()
            s.formula = try r.u8()
            s.sessionTimeLeft = try r.u16()
            s.sessionDuration = try r.u16()
            s.pitSpeedLimit = try r.u8()
            s.gamePaused = try r.u8()
            s.isSpectating = try r.u8()
            s.spectatorCarIndex = try r.u8()
            return .session(header, s)

        case .lapData:
            let stride = F1LapData.stride(format: layout)
            try seekToCar(stride)
            let base = F1PacketHeader.size + player * stride
            let dist = base + F1LapData.distanceOffset(format: layout)
            var l = F1LapData()
            l.lastLapTimeMs = try r.u32()
            l.currentLapTimeMs = try r.u32()
            try r.seek(to: dist)
            l.lapDistance = try r.f32()
            l.totalDistance = try r.f32()
            _ = try r.f32() // safetyCarDelta
            _ = try r.u8() // carPosition
            l.currentLapNum = try r.u8()
            l.pitStatus = try r.u8()
            _ = try r.u8() // numPitStops
            l.sector = try r.u8()
            l.currentLapInvalid = try r.u8()
            return .lapData(header, l)

        case .event:
            let code = String(decoding: try r.u8Array(4), as: UTF8.self)
            let event: F1Event
            switch code {
            case "SSTA": event = .sessionStarted
            case "SEND": event = .sessionEnded
            case "COLL":
                event = r.remaining >= 2 ? .collision(vehicle1: try r.u8(), vehicle2: try r.u8()) : .other(code)
            case "FLBK":
                event = r.remaining >= 8 ? .flashback(frameIdentifier: try r.u32(), sessionTime: try r.f32()) : .other(code)
            case "BUTN":
                event = r.remaining >= 4 ? .buttons(try r.u32()) : .other(code)
            default: event = .other(code)
            }
            return .event(header, event)

        default:
            return .ignored(header)
        }
    }

    public static func parse(_ bytes: [UInt8]) throws -> F1Packet {
        try bytes.withUnsafeBytes { try parse($0) }
    }

    @inline(__always)
    private static func f3(_ r: inout ByteReader) throws -> SIMD3<Float> {
        SIMD3(try r.f32(), try r.f32(), try r.f32())
    }

    @inline(__always)
    private static func f4(_ r: inout ByteReader) throws -> SIMD4<Float> {
        SIMD4(try r.f32(), try r.f32(), try r.f32(), try r.f32())
    }
}
