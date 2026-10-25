import Foundation

/// Swift mirror of `Windows/MacTorqDI/mactorq_bridge.h` (protocol version 1).
public enum BridgeProtocol {
    public static let magic: UInt32 = 0x4251_544D // "MTQB"
    public static let version: UInt16 = 1
    public static let defaultPort: UInt16 = 41820
    public static let headerSize = 24
    public static let helloSize = 140
    public static let heartbeatSize = 8
    public static let effectSetSize = 100
    public static let effectStartSize = 12
    public static let u32PayloadSize = 4
    public static let infinite: UInt32 = .max

    public enum MessageType: UInt16, Sendable {
        case hello = 0x01
        case goodbye = 0x02
        case heartbeat = 0x03
        case effectSet = 0x10
        case effectStart = 0x11
        case effectStop = 0x12
        case effectUnload = 0x13
        case deviceCommand = 0x20
        case deviceGain = 0x21
        case autocenter = 0x22
    }

    public enum DeviceCommand: UInt32, Sendable {
        case reset = 1, stopAll, pause, resume, actuatorsOn, actuatorsOff
    }

    public struct EffectFlags: OptionSet, Sendable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        public static let hasEnvelope = EffectFlags(rawValue: 0x01)
        public static let start = EffectFlags(rawValue: 0x02)
        public static let noRestart = EffectFlags(rawValue: 0x04)
    }

    public struct Header: Sendable, Equatable {
        public var type: MessageType
        public var sequence: UInt32
        public var processID: UInt32
        public var timestampUs: UInt64
        public init(type: MessageType, sequence: UInt32, processID: UInt32, timestampUs: UInt64) {
            self.type = type
            self.sequence = sequence
            self.processID = processID
            self.timestampUs = timestampUs
        }
    }

    public struct Hello: Sendable, Equatable {
        public var vendorID: UInt16
        public var productID: UInt16
        public var is64Bit: Bool
        public var wideAPI: Bool
        public var proxyVersion: UInt32
        public var exeName: String
        public var deviceName: String
        public init(vendorID: UInt16, productID: UInt16, is64Bit: Bool, wideAPI: Bool, proxyVersion: UInt32,
                    exeName: String, deviceName: String) {
            self.vendorID = vendorID
            self.productID = productID
            self.is64Bit = is64Bit
            self.wideAPI = wideAPI
            self.proxyVersion = proxyVersion
            self.exeName = exeName
            self.deviceName = deviceName
        }

        public var proxyVersionString: String {
            "\(proxyVersion >> 16).\((proxyVersion >> 8) & 0xFF).\(proxyVersion & 0xFF)"
        }
    }

    public struct EffectSet: Sendable, Equatable {
        public var effectID: UInt32
        public var flags: EffectFlags
        public var iterations: UInt32
        public var params: DIEffectParameters
        public init(effectID: UInt32, flags: EffectFlags, iterations: UInt32, params: DIEffectParameters) {
            self.effectID = effectID
            self.flags = flags
            self.iterations = iterations
            self.params = params
        }
    }

    public enum Message: Sendable, Equatable {
        case hello(Hello)
        case goodbye
        case heartbeat(effects: UInt32, playing: UInt32)
        case effectSet(EffectSet)
        case effectStart(id: UInt32, iterations: UInt32, solo: Bool)
        case effectStop(id: UInt32)
        case effectUnload(id: UInt32)
        case deviceCommand(DeviceCommand)
        case deviceGain(UInt32)
        case autocenter(Bool)

        public var type: MessageType {
            switch self {
            case .hello: .hello
            case .goodbye: .goodbye
            case .heartbeat: .heartbeat
            case .effectSet: .effectSet
            case .effectStart: .effectStart
            case .effectStop: .effectStop
            case .effectUnload: .effectUnload
            case .deviceCommand: .deviceCommand
            case .deviceGain: .deviceGain
            case .autocenter: .autocenter
            }
        }
    }

    public enum DecodeError: Error, Equatable, CustomStringConvertible {
        case tooShort(Int)
        case badMagic(UInt32)
        case unsupportedVersion(UInt16)
        case unknownType(UInt16)
        case badPayload(MessageType, Int)
        case invalidValue(String)

        public var description: String {
            switch self {
            case let .tooShort(n): "datagram too short (\(n) bytes)"
            case let .badMagic(m): String(format: "bad magic 0x%08X", m)
            case let .unsupportedVersion(v): "unsupported protocol version \(v)"
            case let .unknownType(t): String(format: "unknown message type 0x%04X", t)
            case let .badPayload(t, n): "payload of \(n) bytes is wrong size for \(t)"
            case let .invalidValue(s): "invalid value: \(s)"
            }
        }
    }

    // MARK: Decoding

    public static func decode(_ data: UnsafeRawBufferPointer) throws -> (Header, Message) {
        guard data.count >= headerSize else { throw DecodeError.tooShort(data.count) }
        var r = ByteReader(data)
        let m = try r.u32()
        guard m == magic else { throw DecodeError.badMagic(m) }
        let v = try r.u16()
        guard v == version else { throw DecodeError.unsupportedVersion(v) }
        let rawType = try r.u16()
        guard let type = MessageType(rawValue: rawType) else { throw DecodeError.unknownType(rawType) }
        let header = Header(type: type, sequence: try r.u32(), processID: try r.u32(), timestampUs: try r.u64())
        let payloadCount = data.count - headerSize

        func need(_ n: Int) throws {
            guard payloadCount >= n else { throw DecodeError.badPayload(type, payloadCount) }
        }

        let message: Message
        switch type {
        case .hello:
            try need(helloSize)
            let vid = try r.u16(), pid = try r.u16(), flags = try r.u32(), ver = try r.u32()
            let exe = try r.fixedString(64), dev = try r.fixedString(64)
            message = .hello(Hello(vendorID: vid, productID: pid, is64Bit: flags & 1 != 0, wideAPI: flags & 2 != 0,
                                   proxyVersion: ver, exeName: exe, deviceName: dev))
        case .goodbye:
            message = .goodbye
        case .heartbeat:
            try need(heartbeatSize)
            message = .heartbeat(effects: try r.u32(), playing: try r.u32())
        case .effectSet:
            try need(effectSetSize)
            let id = try r.u32()
            let rawEffect = try r.u8()
            guard let effectType = DIEffectType(rawValue: rawEffect) else {
                throw DecodeError.invalidValue("effect type \(rawEffect)")
            }
            let flags = EffectFlags(rawValue: try r.u8())
            _ = try r.u16()
            var p = DIEffectParameters(type: effectType)
            p.gain = min(try r.u32(), 10_000)
            p.durationUs = try r.u32()
            p.startDelayUs = try r.u32()
            p.samplePeriodUs = try r.u32()
            let proj = Double(try r.f32())
            p.axisProjection = proj.isFinite ? clamp(proj, -1, 1) : 0
            p.constantMagnitude = clamp(try r.i32(), -10_000, 10_000)
            p.rampStart = clamp(try r.i32(), -10_000, 10_000)
            p.rampEnd = clamp(try r.i32(), -10_000, 10_000)
            p.periodicMagnitude = min(try r.u32(), 10_000)
            p.periodicOffset = clamp(try r.i32(), -10_000, 10_000)
            p.periodicPhase = try r.u32() % 36_000
            p.periodicPeriodUs = try r.u32()
            p.condition = DICondition(
                offset: clamp(try r.i32(), -10_000, 10_000),
                positiveCoefficient: clamp(try r.i32(), -10_000, 10_000),
                negativeCoefficient: clamp(try r.i32(), -10_000, 10_000),
                positiveSaturation: min(try r.u32(), 10_000),
                negativeSaturation: min(try r.u32(), 10_000),
                deadBand: clamp(try r.i32(), 0, 10_000))
            let env = DIEnvelope(attackLevel: min(try r.u32(), 10_000), attackTimeUs: try r.u32(),
                                 fadeLevel: min(try r.u32(), 10_000), fadeTimeUs: try r.u32())
            p.envelope = flags.contains(.hasEnvelope) ? env : nil
            let iterations = try r.u32()
            guard id != 0 else { throw DecodeError.invalidValue("effect id 0") }
            message = .effectSet(EffectSet(effectID: id, flags: flags, iterations: iterations, params: p))
        case .effectStart:
            try need(effectStartSize)
            let id = try r.u32(), it = try r.u32(), fl = try r.u32()
            message = .effectStart(id: id, iterations: it, solo: fl & 1 != 0)
        case .effectStop:
            try need(u32PayloadSize)
            message = .effectStop(id: try r.u32())
        case .effectUnload:
            try need(u32PayloadSize)
            message = .effectUnload(id: try r.u32())
        case .deviceCommand:
            try need(u32PayloadSize)
            let raw = try r.u32()
            guard let cmd = DeviceCommand(rawValue: raw) else { throw DecodeError.invalidValue("command \(raw)") }
            message = .deviceCommand(cmd)
        case .deviceGain:
            try need(u32PayloadSize)
            message = .deviceGain(min(try r.u32(), 10_000))
        case .autocenter:
            try need(u32PayloadSize)
            message = .autocenter(try r.u32() != 0)
        }
        return (header, message)
    }

    public static func decode(_ bytes: [UInt8]) throws -> (Header, Message) {
        try bytes.withUnsafeBytes { try decode($0) }
    }

    // MARK: Encoding (used by tests, mactorqctl's bridge simulator, and documentation)

    public static func encode(_ message: Message, sequence: UInt32, processID: UInt32 = 0, timestampUs: UInt64 = 0) -> [UInt8] {
        var w = ByteWriter(capacity: headerSize + effectSetSize)
        w.u32(magic)
        w.u16(version)
        w.u16(message.type.rawValue)
        w.u32(sequence)
        w.u32(processID)
        w.u64(timestampUs)
        switch message {
        case let .hello(h):
            w.u16(h.vendorID)
            w.u16(h.productID)
            w.u32((h.is64Bit ? 1 : 0) | (h.wideAPI ? 2 : 0))
            w.u32(h.proxyVersion)
            w.fixedString(h.exeName, length: 64)
            w.fixedString(h.deviceName, length: 64)
        case .goodbye:
            break
        case let .heartbeat(effects, playing):
            w.u32(effects)
            w.u32(playing)
        case let .effectSet(e):
            let p = e.params
            w.u32(e.effectID)
            w.u8(p.type.rawValue)
            var flags = e.flags
            if p.envelope != nil { flags.insert(.hasEnvelope) } else { flags.remove(.hasEnvelope) }
            w.u8(flags.rawValue)
            w.u16(0)
            w.u32(p.gain)
            w.u32(p.durationUs)
            w.u32(p.startDelayUs)
            w.u32(p.samplePeriodUs)
            w.f32(Float(p.axisProjection))
            w.i32(p.constantMagnitude)
            w.i32(p.rampStart)
            w.i32(p.rampEnd)
            w.u32(p.periodicMagnitude)
            w.i32(p.periodicOffset)
            w.u32(p.periodicPhase)
            w.u32(p.periodicPeriodUs)
            w.i32(p.condition.offset)
            w.i32(p.condition.positiveCoefficient)
            w.i32(p.condition.negativeCoefficient)
            w.u32(p.condition.positiveSaturation)
            w.u32(p.condition.negativeSaturation)
            w.i32(p.condition.deadBand)
            let env = p.envelope ?? DIEnvelope()
            w.u32(env.attackLevel)
            w.u32(env.attackTimeUs)
            w.u32(env.fadeLevel)
            w.u32(env.fadeTimeUs)
            w.u32(e.iterations)
        case let .effectStart(id, iterations, solo):
            w.u32(id)
            w.u32(iterations)
            w.u32(solo ? 1 : 0)
        case let .effectStop(id), let .effectUnload(id):
            w.u32(id)
        case let .deviceCommand(c):
            w.u32(c.rawValue)
        case let .deviceGain(g):
            w.u32(g)
        case let .autocenter(on):
            w.u32(on ? 1 : 0)
        }
        return w.bytes
    }
}
