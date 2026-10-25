import Foundation

/// Errors raised while decoding fixed-layout binary packets.
public enum ByteReaderError: Error, Equatable, CustomStringConvertible {
    case outOfBounds(offset: Int, needed: Int, available: Int)

    public var description: String {
        switch self {
        case let .outOfBounds(offset, needed, available):
            return "read of \(needed) byte(s) at offset \(offset) exceeds buffer of \(available) byte(s)"
        }
    }
}

/// Bounds-checked little-endian cursor over a byte buffer.
///
/// All F1 UDP and MacTorq bridge packets are packed little-endian structs, so
/// reads are performed with unaligned loads at explicit offsets.
public struct ByteReader {
    public let bytes: UnsafeRawBufferPointer
    public private(set) var offset: Int

    public init(_ bytes: UnsafeRawBufferPointer, offset: Int = 0) {
        self.bytes = bytes
        self.offset = offset
    }

    public var remaining: Int { bytes.count - offset }

    @inline(__always)
    private mutating func load<T: FixedWidthInteger>(_: T.Type) throws -> T {
        let size = MemoryLayout<T>.size
        guard offset >= 0, offset + size <= bytes.count else {
            throw ByteReaderError.outOfBounds(offset: offset, needed: size, available: bytes.count)
        }
        let value = bytes.loadUnaligned(fromByteOffset: offset, as: T.self)
        offset += size
        return T(littleEndian: value)
    }

    public mutating func u8() throws -> UInt8 { try load(UInt8.self) }
    public mutating func i8() throws -> Int8 { try load(Int8.self) }
    public mutating func u16() throws -> UInt16 { try load(UInt16.self) }
    public mutating func i16() throws -> Int16 { try load(Int16.self) }
    public mutating func u32() throws -> UInt32 { try load(UInt32.self) }
    public mutating func i32() throws -> Int32 { try load(Int32.self) }
    public mutating func u64() throws -> UInt64 { try load(UInt64.self) }
    public mutating func i64() throws -> Int64 { try load(Int64.self) }
    public mutating func f32() throws -> Float { Float(bitPattern: try u32()) }
    public mutating func f64() throws -> Double { Double(bitPattern: try u64()) }

    /// Reads `count` consecutive floats.
    public mutating func f32Array(_ count: Int) throws -> [Float] {
        var out = [Float]()
        out.reserveCapacity(count)
        for _ in 0..<count { out.append(try f32()) }
        return out
    }

    public mutating func u8Array(_ count: Int) throws -> [UInt8] {
        guard count >= 0, offset + count <= bytes.count else {
            throw ByteReaderError.outOfBounds(offset: offset, needed: count, available: bytes.count)
        }
        let out = [UInt8](bytes[offset..<(offset + count)])
        offset += count
        return out
    }

    /// Reads a fixed-size, NUL-padded UTF-8 string field.
    public mutating func fixedString(_ length: Int) throws -> String {
        let raw = try u8Array(length)
        let end = raw.firstIndex(of: 0) ?? raw.count
        return String(decoding: raw[0..<end], as: UTF8.self)
    }

    public mutating func skip(_ count: Int) throws {
        guard count >= 0, offset + count <= bytes.count else {
            throw ByteReaderError.outOfBounds(offset: offset, needed: count, available: bytes.count)
        }
        offset += count
    }

    public mutating func seek(to newOffset: Int) throws {
        guard newOffset >= 0, newOffset <= bytes.count else {
            throw ByteReaderError.outOfBounds(offset: newOffset, needed: 0, available: bytes.count)
        }
        offset = newOffset
    }
}

/// Little-endian byte writer used to build HID reports and bridge packets.
public struct ByteWriter {
    public private(set) var bytes: [UInt8]

    public init(capacity: Int = 64) {
        bytes = []
        bytes.reserveCapacity(capacity)
    }

    public mutating func u8(_ v: UInt8) { bytes.append(v) }
    public mutating func i8(_ v: Int8) { bytes.append(UInt8(bitPattern: v)) }
    public mutating func u16(_ v: UInt16) { append(v) }
    public mutating func i16(_ v: Int16) { append(v) }
    public mutating func u32(_ v: UInt32) { append(v) }
    public mutating func i32(_ v: Int32) { append(v) }
    public mutating func u64(_ v: UInt64) { append(v) }
    public mutating func f32(_ v: Float) { append(v.bitPattern) }
    public mutating func zeros(_ n: Int) { bytes.append(contentsOf: repeatElement(0, count: n)) }
    public mutating func raw(_ data: [UInt8]) { bytes.append(contentsOf: data) }

    public mutating func fixedString(_ s: String, length: Int) {
        var utf8 = Array(s.utf8.prefix(length - 1))
        utf8.append(contentsOf: repeatElement(0, count: length - utf8.count))
        bytes.append(contentsOf: utf8)
    }

    private mutating func append<T: FixedWidthInteger>(_ v: T) {
        withUnsafeBytes(of: v.littleEndian) { bytes.append(contentsOf: $0) }
    }
}
