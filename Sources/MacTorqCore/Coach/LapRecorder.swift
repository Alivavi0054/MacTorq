import Foundation

/// What the recorder is doing right now, for the coach's live status line.
public struct LapRecorderStatus: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        /// No telemetry from the selected game.
        case waitingForTelemetry
        /// Telemetry arrives but carries no lap timing (BeamNG, or AC without the full page).
        case noLapData
        case paused
        /// Joined mid-lap: the first full lap starts at the next line crossing.
        case waitingForLineCrossing
        case recording
    }

    public var phase: Phase = .waitingForTelemetry
    public var track: TrackIdentity?
    public var lapNumber = 0
    public var lapDistanceMeters: Float = 0
    public var currentLapSeconds: Double = 0
    public var lapInvalid = false

    public init() {}

    /// 0...1 progress around the lap, when the track length is known.
    public var progress: Double {
        guard let length = track?.lengthMeters, length > 0 else { return 0 }
        return clamp(Double(lapDistanceMeters / length), 0, 1)
    }
}

/// Cuts a live telemetry stream into complete laps.
///
/// Feed it snapshots at any rate; it keeps one sample per `sampleSpacingMeters` of track.
/// A lap is emitted when the lap number increments, and only when it was driven from the
/// line (joining mid-lap yields nothing) and covers most of the track. Flashbacks and
/// rewinds are handled by dropping samples past the rewound distance.
public final class LapRecorder: @unchecked Sendable {
    public static let sampleSpacingMeters: Float = 2

    private struct Buffer {
        var lapNumber: Int
        var startedAtLine: Bool
        var samples: [CoachTelemetrySample] = []
        var invalid = false
        var visitedPit = false
    }

    private var buffer: Buffer?
    private var sessionKey: String?
    public private(set) var status = LapRecorderStatus()

    public init() {}

    public func reset() {
        buffer = nil
        sessionKey = nil
        status = LapRecorderStatus()
    }

    /// Processes one snapshot and returns a lap if this snapshot completed one.
    public func process(
        _ snap: TelemetrySnapshot,
        game: TelemetryGame,
        nowNs: UInt64 = MonotonicClock.nanoseconds()
    ) -> RecordedLap? {
        guard snap.isFresh(nowNs: nowNs, timeoutMs: 1500) else {
            status.phase = .waitingForTelemetry
            return nil
        }
        guard snap.lastLapDataNs > 0, nowNs &- snap.lastLapDataNs < 1_500_000_000 else {
            status.phase = .noLapData
            return nil
        }
        let track = TrackIdentity.resolve(game: game, snapshot: snap)
        status.track = track

        // A new session or a different circuit invalidates whatever was being recorded.
        let key = "\(game.rawValue)|\(snap.header?.sessionUID ?? 0)|\(track?.key ?? "")"
        if key != sessionKey {
            sessionKey = key
            buffer = nil
        }
        guard !snap.isPausedOrSpectating else {
            status.phase = .paused
            return nil
        }

        let lap = snap.lap
        let lapNumber = Int(lap.currentLapNum)
        let distance = lap.lapDistance
        status.lapNumber = lapNumber
        status.lapDistanceMeters = max(0, distance)
        status.currentLapSeconds = Double(lap.currentLapTimeMs) / 1000

        var completed: RecordedLap?
        if var current = buffer {
            if lapNumber == current.lapNumber + 1 {
                completed = finish(current, lapTimeMs: lap.lastLapTimeMs, game: game, track: track)
                buffer = Buffer(lapNumber: lapNumber, startedAtLine: true)
            } else if lapNumber != current.lapNumber {
                // Restart, or a jump of more than one lap: nothing recorded so far is usable.
                buffer = Buffer(lapNumber: lapNumber, startedAtLine: distance >= 0 && distance < 30)
            } else if let last = current.samples.last, distance < last.lapDistanceMeters - 5 {
                // Flashback / rewind: forget the part of the lap that was undone.
                current.samples.removeAll { $0.lapDistanceMeters > distance }
                current.invalid = lap.currentLapInvalid != 0
                buffer = current
            }
        } else {
            buffer = Buffer(lapNumber: lapNumber, startedAtLine: distance >= 0 && distance < 30)
        }

        guard var current = buffer else { return completed }
        current.invalid = current.invalid || lap.currentLapInvalid != 0
        current.visitedPit = current.visitedPit || lap.pitStatus != 0
        // Only laps driven from the line are kept, and a lap's first sample must be near the
        // line: a packet still carrying last lap's distance must not anchor the new lap.
        let wanted = current.samples.last.map { distance - $0.lapDistanceMeters >= Self.sampleSpacingMeters }
            ?? (distance >= 0 && distance < 200)
        if current.startedAtLine && wanted {
            current.samples.append(CoachTelemetrySample(
                snapshot: snap,
                lapDistanceMeters: distance,
                elapsedSeconds: Float(lap.currentLapTimeMs) / 1000
            ))
        }
        buffer = current
        status.lapInvalid = current.invalid
        status.phase = current.startedAtLine ? .recording : .waitingForLineCrossing
        return completed
    }

    private func finish(_ b: Buffer, lapTimeMs: UInt32, game: TelemetryGame, track: TrackIdentity?) -> RecordedLap? {
        guard b.startedAtLine, let first = b.samples.first, let last = b.samples.last else { return nil }
        let length = track?.lengthMeters ?? 0
        // Without a known length, demand at least a kilometre so a short pit-exit hop is dropped.
        let covered = last.lapDistanceMeters - first.lapDistanceMeters
        guard first.lapDistanceMeters < 60, covered >= (length > 0 ? length * 0.9 : 1000) else { return nil }

        let seconds = lapTimeMs > 0 ? Double(lapTimeMs) / 1000 : Double(last.elapsedSeconds)
        let reason: String? = b.visitedPit ? "Pit lane" : (b.invalid ? "Track limits" : nil)
        return RecordedLap(
            lapNumber: b.lapNumber,
            gameId: game.rawValue,
            lapTimeSeconds: seconds,
            trackLengthMeters: length > 0 ? length : last.lapDistanceMeters,
            samples: b.samples,
            trackKey: track?.key ?? "",
            trackName: track?.displayName ?? "",
            isValid: reason == nil,
            invalidReason: reason
        )
    }
}

/// Polls a `TelemetryState` on a background queue and hands completed laps and status
/// changes to `onUpdate`. It runs off the main thread so recording keeps going while the
/// game window covers MacTorq.
public final class LiveLapFeed: @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.mactorq.coach.recorder", qos: .utility)
    private var timer: DispatchSourceTimer?
    private let recorder = LapRecorder()

    public init() {}

    public func start(
        telemetry: TelemetryState,
        game: @escaping @Sendable () -> TelemetryGame,
        onUpdate: @escaping @Sendable (LapRecorderStatus, RecordedLap?) -> Void
    ) {
        stop()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: .milliseconds(16), leeway: .milliseconds(4))
        var lastStatus = LapRecorderStatus()
        var lastPublishNs: UInt64 = 0
        t.setEventHandler { [recorder] in
            let now = MonotonicClock.nanoseconds()
            let lap = recorder.process(telemetry.snapshot(), game: game(), nowNs: now)
            let status = recorder.status
            // Status is for a progress bar: ~5 Hz is plenty unless something changed shape.
            let phaseChanged = status.phase != lastStatus.phase || status.lapNumber != lastStatus.lapNumber
            if lap != nil || phaseChanged || now &- lastPublishNs > 200_000_000 {
                lastStatus = status
                lastPublishNs = now
                onUpdate(status, lap)
            }
        }
        timer = t
        t.resume()
    }

    public func stop() {
        timer?.cancel()
        timer = nil
    }

    public func reset() {
        queue.async { [recorder] in recorder.reset() }
    }
}
