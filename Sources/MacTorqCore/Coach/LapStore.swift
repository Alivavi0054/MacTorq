import Foundation

/// Recorded laps on disk, one JSON file per lap under a folder per game and track, so
/// personal bests survive restarts. Each track keeps its newest `keepPerTrack` laps plus
/// its fastest valid lap.
public final class LapStore: @unchecked Sendable {
    public let directory: URL
    public let keepPerTrack: Int
    private let lock = NSLock()

    public static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MacTorq/Coach", isDirectory: true)
    }

    public init(directory: URL = LapStore.defaultDirectory, keepPerTrack: Int = 30) {
        self.directory = directory
        self.keepPerTrack = keepPerTrack
    }

    private func folder(for referenceKey: String) -> URL {
        directory.appendingPathComponent(TrackIdentity.slug(referenceKey), isDirectory: true)
    }

    public func save(_ lap: RecordedLap) throws {
        lock.lock(); defer { lock.unlock() }
        let dir = folder(for: lap.referenceKey)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(lap).write(to: dir.appendingPathComponent("\(lap.id.uuidString).json"), options: .atomic)
        prune(dir)
    }

    /// Laps for one game/track, oldest first.
    public func laps(forReferenceKey key: String) -> [RecordedLap] {
        lock.lock(); defer { lock.unlock() }
        return load(folder(for: key))
    }

    /// Laps of the track driven most recently, so the coach opens on the last session.
    public func mostRecentTrackLaps() -> [RecordedLap] {
        lock.lock(); defer { lock.unlock() }
        let dirs = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        func modified(_ u: URL) -> Date {
            (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        }
        guard let newest = dirs.max(by: { modified($0) < modified($1) }) else { return [] }
        return load(newest)
    }

    public func deleteAll(forReferenceKey key: String) {
        lock.lock(); defer { lock.unlock() }
        try? FileManager.default.removeItem(at: folder(for: key))
    }

    private func load(_ dir: URL) -> [RecordedLap] {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? decoder.decode(RecordedLap.self, from: Data(contentsOf: $0)) }
            .sorted { $0.recordedAt < $1.recordedAt }
    }

    private func prune(_ dir: URL) {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        guard files.filter({ $0.hasSuffix(".json") }).count > keepPerTrack else { return }
        let laps = load(dir)
        guard laps.count > keepPerTrack else { return }
        let best = laps.filter(\.isValid).min { $0.lapTimeSeconds < $1.lapTimeSeconds }?.id
        for lap in laps.dropLast(keepPerTrack) where lap.id != best {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(lap.id.uuidString).json"))
        }
    }

    /// Fastest valid lap among `laps`, ignoring `excluding`.
    public static func best(in laps: [RecordedLap], excluding: UUID? = nil) -> RecordedLap? {
        laps.filter { $0.isValid && $0.id != excluding }.min { $0.lapTimeSeconds < $1.lapTimeSeconds }
    }
}
