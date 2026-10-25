import Darwin
import Foundation

public enum UDPSocketError: Error, CustomStringConvertible {
    case create(Int32)
    case option(String, Int32)
    case bind(port: UInt16, errno: Int32)
    case send(Int32)

    public var description: String {
        switch self {
        case let .create(e): return "socket() failed: \(String(cString: strerror(e)))"
        case let .option(name, e): return "setsockopt(\(name)) failed: \(String(cString: strerror(e)))"
        case let .bind(port, e): return "bind to UDP port \(port) failed: \(String(cString: strerror(e)))"
        case let .send(e): return "sendto() failed: \(String(cString: strerror(e)))"
        }
    }
}

/// Counters exposed by `UDPReceiver` for the Diagnostics view.
public struct UDPReceiverStats: Sendable, Equatable {
    public var packets: UInt64 = 0
    public var bytes: UInt64 = 0
    public var lastPacketNs: UInt64 = 0
    public var port: UInt16 = 0
    public var bound = false
    public var lastError: String?
}

/// Blocking UDP receiver on a dedicated high-priority thread.
///
/// BSD sockets are used instead of Network.framework: a blocking `recvfrom`
/// wakes within microseconds of datagram arrival and adds no per-packet
/// allocation or queue hops. Packets are delivered on the receive thread.
public final class UDPReceiver: @unchecked Sendable {
    public typealias Handler = (_ datagram: UnsafeRawBufferPointer, _ receivedNs: UInt64) -> Void

    public let port: UInt16
    public let bindAddress: String
    private let handler: Handler
    private let running = Locked(false)
    private let statsBox = Locked(UDPReceiverStats())
    private let fdBox = Locked<Int32>(-1)
    private let exited = DispatchSemaphore(value: 0)
    private let threadName: String

    /// - Parameters:
    ///   - port: UDP port to bind.
    ///   - bindAddress: `127.0.0.1` for loopback-only (default) or `0.0.0.0` to accept LAN traffic.
    public init(port: UInt16, bindAddress: String = "127.0.0.1", name: String, handler: @escaping Handler) {
        self.port = port
        self.bindAddress = bindAddress
        self.handler = handler
        self.threadName = name
    }

    public func stats() -> UDPReceiverStats { statsBox.value }

    public var isRunning: Bool { running.value }

    /// Binds the socket and starts the receive thread. Throws if the port is unavailable.
    public func start() throws {
        guard !running.value else { return }
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { throw UDPSocketError.create(errno) }
        var yes: Int32 = 1
        if setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size)) != 0 {
            let e = errno
            close(fd)
            throw UDPSocketError.option("SO_REUSEADDR", e)
        }
        // A large receive buffer absorbs bursts (F1 25 sends ~15 packet types per frame).
        var rcvbuf: Int32 = 4 * 1024 * 1024
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &rcvbuf, socklen_t(MemoryLayout<Int32>.size))
        // 200 ms receive timeout lets the thread notice `stop()` promptly.
        var tv = timeval(tv_sec: 0, tv_usec: 200_000)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr(bindAddress)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard rc == 0 else {
            let e = errno
            close(fd)
            statsBox.withLock { $0.lastError = UDPSocketError.bind(port: port, errno: e).description }
            throw UDPSocketError.bind(port: port, errno: e)
        }
        fdBox.set(fd)
        running.set(true)
        statsBox.withLock { [port] in
            $0.port = port
            $0.bound = true
            $0.lastError = nil
        }
        let thread = Thread { [weak self] in self?.receiveLoop(fd: fd) }
        thread.name = threadName
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    public func stop() {
        guard running.withLock({ r -> Bool in
            let w = r
            r = false
            return w
        }) else { return }
        _ = exited.wait(timeout: .now() + 1)
        let fd = fdBox.withLock { f -> Int32 in
            let old = f
            f = -1
            return old
        }
        if fd >= 0 { close(fd) }
        statsBox.withLock { $0.bound = false }
    }

    private func receiveLoop(fd: Int32) {
        defer { exited.signal() }
        let capacity = 65_536
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 16)
        defer { buffer.deallocate() }
        var pending: (packets: UInt64, bytes: UInt64) = (0, 0)
        var lastFlush = MonotonicClock.nanoseconds()
        while running.value {
            let n = recv(fd, buffer, capacity, 0)
            let now = MonotonicClock.nanoseconds()
            if n > 0 {
                handler(UnsafeRawBufferPointer(start: buffer, count: n), now)
                pending.packets += 1
                pending.bytes += UInt64(n)
            } else if n < 0 {
                let e = errno
                if e != EAGAIN && e != EWOULDBLOCK && e != EINTR {
                    statsBox.withLock { $0.lastError = "recv: \(String(cString: strerror(e)))" }
                    usleep(10_000)
                }
            }
            if pending.packets > 0 && (now &- lastFlush > 50_000_000 || n <= 0) {
                let p = pending
                statsBox.withLock {
                    $0.packets &+= p.packets
                    $0.bytes &+= p.bytes
                    $0.lastPacketNs = now
                }
                pending = (0, 0)
                lastFlush = now
            }
        }
    }
}

/// Fire-and-forget UDP sender used to forward telemetry to other tools (e.g. SimHub, dashboards).
public final class UDPSender: @unchecked Sendable {
    private let fd: Int32
    private var addr: sockaddr_in
    public let host: String
    public let port: UInt16

    public init(host: String, port: UInt16) throws {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { throw UDPSocketError.create(errno) }
        var nonBlocking = fcntl(fd, F_GETFL)
        nonBlocking |= O_NONBLOCK
        _ = fcntl(fd, F_SETFL, nonBlocking)
        self.fd = fd
        self.host = host
        self.port = port
        var a = sockaddr_in()
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = port.bigEndian
        a.sin_addr.s_addr = inet_addr(host)
        addr = a
    }

    deinit { close(fd) }

    @discardableResult
    public func send(_ bytes: UnsafeRawBufferPointer) -> Bool {
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(fd, bytes.baseAddress, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return rc == bytes.count
    }

    @discardableResult
    public func send(_ bytes: [UInt8]) -> Bool {
        bytes.withUnsafeBytes { send($0) }
    }
}
