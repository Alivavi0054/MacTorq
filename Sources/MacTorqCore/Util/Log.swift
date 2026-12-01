import Foundation
import os

/// Severity of a diagnostic log entry.
public enum LogLevel: Int, Comparable, Codable, Sendable, CaseIterable {
    case debug = 0, info, notice, warning, error

    public static func < (lhs: LogLevel, rhs: LogLevel) -> Bool { lhs.rawValue < rhs.rawValue }

    public var label: String {
        switch self {
        case .debug: "DEBUG"
        case .info: "INFO"
        case .notice: "NOTICE"
        case .warning: "WARN"
        case .error: "ERROR"
        }
    }

    var osType: OSLogType {
        switch self {
        case .debug: .debug
        case .info: .info
        case .notice: .default
        case .warning: .error
        case .error: .fault
        }
    }
}

/// Subsystem that produced a log entry; used for filtering in the Diagnostics view.
public enum LogCategory: String, Codable, Sendable, CaseIterable {
    case engine, hid, ffb, telemetry, bridge, crossover, presets, app, runtime, setup, coach
}

public struct LogEntry: Identifiable, Sendable, Codable, Equatable {
    public let id: UInt64
    public let date: Date
    public let level: LogLevel
    public let category: LogCategory
    public let message: String

    public var formatted: String {
        "\(Log.timestampFormatter.string(from: date)) [\(level.label)] [\(category.rawValue)] \(message)"
    }
}

/// Process-wide logger: mirrors to unified logging, keeps an in-memory ring
/// buffer for the Diagnostics view, and optionally writes a rotating file in
/// `~/Library/Logs/MacTorq`.
///
/// Logging is never called from inside the real-time render tick; the render
/// loop records statistics and the engine logs them from a slower thread.
public final class Log: @unchecked Sendable {
    public static let shared = Log()

    // ISO8601DateFormatter is documented thread-safe for formatting once configured.
    nonisolated(unsafe) static let timestampFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    public static let ringCapacity = 5_000

    private struct State {
        var ring: [LogEntry] = []
        var nextID: UInt64 = 1
        var minimumLevel: LogLevel = .info
        var subscribers: [UUID: @Sendable (LogEntry) -> Void] = [:]
        var fileHandle: FileHandle?
        var fileURL: URL?
        var bytesWritten = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let osLoggers: [LogCategory: Logger]
    private let fileQueue = DispatchQueue(label: "app.mactorq.log.file", qos: .utility)

    private init() {
        var loggers: [LogCategory: Logger] = [:]
        for c in LogCategory.allCases {
            loggers[c] = Logger(subsystem: "app.mactorq", category: c.rawValue)
        }
        osLoggers = loggers
    }

    public var minimumLevel: LogLevel {
        get { state.withLock { $0.minimumLevel } }
        set { state.withLock { $0.minimumLevel = newValue } }
    }

    /// Directory for log files.
    public static var logDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/MacTorq", isDirectory: true)
    }

    /// Starts writing log entries to a timestamped file. Safe to call repeatedly.
    public func enableFileLogging() {
        let dir = Self.logDirectory
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            pruneOldLogs(in: dir, keep: 10)
            let stamp = ISO8601DateFormatter().string(from: Date())
                .replacingOccurrences(of: ":", with: "-")
            let url = dir.appendingPathComponent("MacTorq_\(stamp).log")
            FileManager.default.createFile(atPath: url.path, contents: nil)
            let handle = try FileHandle(forWritingTo: url)
            state.withLock {
                try? $0.fileHandle?.close()
                $0.fileHandle = handle
                $0.fileURL = url
                $0.bytesWritten = 0
            }
        } catch {
            osLoggers[.app]?.error("Could not enable file logging: \(error.localizedDescription, privacy: .public)")
        }
    }

    public var currentLogFile: URL? { state.withLock { $0.fileURL } }

    private func pruneOldLogs(in dir: URL, keep: Int) {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let logs = files.filter { $0.pathExtension == "log" }.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a > b
        }
        for old in logs.dropFirst(max(0, keep - 1)) { try? FileManager.default.removeItem(at: old) }
    }

    public func log(_ level: LogLevel, _ category: LogCategory, _ message: @autoclosure () -> String) {
        guard level >= minimumLevel else { return }
        let text = message()
        osLoggers[category]?.log(level: level.osType, "\(text, privacy: .public)")
        let (entry, subs, handle): (LogEntry, [@Sendable (LogEntry) -> Void], FileHandle?) = state.withLock { s in
            let e = LogEntry(id: s.nextID, date: Date(), level: level, category: category, message: text)
            s.nextID &+= 1
            s.ring.append(e)
            if s.ring.count > Self.ringCapacity { s.ring.removeFirst(s.ring.count - Self.ringCapacity) }
            return (e, Array(s.subscribers.values), s.fileHandle)
        }
        if let handle {
            let line = Data((entry.formatted + "\n").utf8)
            fileQueue.async { [weak self] in
                handle.write(line)
                self?.rotateIfNeeded(adding: line.count)
            }
        }
        for s in subs { s(entry) }
    }

    private func rotateIfNeeded(adding count: Int) {
        let needsRotate = state.withLock { s -> Bool in
            s.bytesWritten += count
            return s.bytesWritten > 20 * 1024 * 1024
        }
        if needsRotate { enableFileLogging() }
    }

    public func snapshot() -> [LogEntry] { state.withLock { $0.ring } }

    public func clear() { state.withLock { $0.ring.removeAll() } }

    /// Registers a callback for every new entry. Returns a token for `unsubscribe`.
    @discardableResult
    public func subscribe(_ handler: @escaping @Sendable (LogEntry) -> Void) -> UUID {
        let id = UUID()
        state.withLock { $0.subscribers[id] = handler }
        return id
    }

    public func unsubscribe(_ token: UUID) {
        state.withLock { _ = $0.subscribers.removeValue(forKey: token) }
    }

    /// Writes the in-memory buffer to a text file (Diagnostics > Export).
    public func export(to url: URL) throws {
        let text = snapshot().map(\.formatted).joined(separator: "\n")
        try Data(text.utf8).write(to: url, options: .atomic)
    }
}

// Short call-site helpers.
public func logDebug(_ c: LogCategory, _ m: @autoclosure () -> String) { Log.shared.log(.debug, c, m()) }
public func logInfo(_ c: LogCategory, _ m: @autoclosure () -> String) { Log.shared.log(.info, c, m()) }
public func logNotice(_ c: LogCategory, _ m: @autoclosure () -> String) { Log.shared.log(.notice, c, m()) }
public func logWarning(_ c: LogCategory, _ m: @autoclosure () -> String) { Log.shared.log(.warning, c, m()) }
public func logError(_ c: LogCategory, _ m: @autoclosure () -> String) { Log.shared.log(.error, c, m()) }
