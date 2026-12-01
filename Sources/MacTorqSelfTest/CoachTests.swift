import Foundation
import MacTorqCore

// Tests for the live Driving Coach: lap timing from each sim, track identification, lap
// recording, lap analysis, persistence and the AI prompt.

let coachSuites: [TestSuite] = [

    TestSuite("Coach.LapTiming", [

        test("F1 LapData round-trips for the player car in both stride layouts") { t in
            for format: UInt16 in [2023, 2025] {
                let header = F1PacketHeader(packetFormat: format, packetID: F1PacketID.lapData.rawValue, playerCarIndex: 3)
                var lap = F1LapData()
                lap.lastLapTimeMs = 91_234
                lap.currentLapTimeMs = 12_500
                lap.lapDistance = 812.5
                lap.totalDistance = 5_000
                lap.currentLapNum = 4
                lap.pitStatus = 0
                lap.sector = 1
                lap.currentLapInvalid = 1
                let bytes = TelemetrySimulator.encodeDatagram(.lapData(header, lap))
                guard case let .lapData(_, parsed) = try F1TelemetryParser.parse(bytes) else {
                    t.fail("format \(format): not decoded as lap data"); continue
                }
                t.equal(parsed, lap, "format \(format)")
            }
        },

        test("Assetto Corsa's full graphics and static pages give lap, position and track") { t in
            let dir = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("mactorq-ac-lap-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let reader = AssettoCorsaSharedMemoryReader(directory: dir)

            var phys = ACPhysicsPage()
            phys.speedKmh = 150
            var gfx = ACGraphicsPage()
            gfx.hasLapData = true
            gfx.completedLaps = 2
            gfx.currentLapTimeMs = 30_000
            gfx.lastLapTimeMs = 118_400
            gfx.normalizedCarPosition = 0.25
            gfx.carCoordinates = SIMD3(120, 4, -310)
            var st = ACStaticPage()
            st.trackName = "ks_nordschleife"
            st.trackConfiguration = "endurance"
            st.trackSplineLength = 20_800
            try reader.writePages(physics: phys, graphics: gfx, staticPage: st)

            let state = TelemetryState()
            t.expect(reader.poll(into: state), "the full-layout pages were not read")
            let snap = state.snapshot()
            t.equal(snap.lap.currentLapNum, 3)
            t.equal(snap.lap.lastLapTimeMs, 118_400)
            t.near(Double(snap.lap.lapDistance), 5_200, tolerance: 0.01)
            t.equal(snap.motion.worldPosition, SIMD3<Float>(120, 4, -310))
            let track = try t.unwrap(TrackIdentity.resolve(game: .assettoCorsa, snapshot: snap))
            t.equal(track.displayName, "Nordschleife (Endurance)")
            t.equal(track.key, "assetto-corsa/ks-nordschleife-endurance")
            t.near(Double(track.lengthMeters), 20_800, tolerance: 1)
        },

        test("F1 track IDs resolve to circuit names, BeamNG has none") { t in
            var snap = TelemetrySnapshot()
            snap.session.trackID = 7
            t.equal(TrackIdentity.resolve(game: .f1_25, snapshot: snap)?.displayName, "Silverstone")
            t.equal(TrackIdentity.resolve(game: .f1_25, snapshot: snap)?.key, "f1-25/silverstone")
            snap.session.trackID = -1
            t.expect(TrackIdentity.resolve(game: .f1_25, snapshot: snap) == nil)
            t.expect(TrackIdentity.resolve(game: .beamNG, snapshot: snap) == nil)
        },
    ]),

    TestSuite("Coach.LapRecorder", [

        test("records a full lap after the out-lap and drops the partial one") { t in
            let feed = LapStream(trackLength: 1_000)
            let rec = LapRecorder()
            var laps: [RecordedLap] = []
            laps += feed.drive(rec, lap: 1, from: -120, to: -5) // out-lap behind the line
            t.equal(rec.status.phase, .waitingForLineCrossing)
            laps += feed.drive(rec, lap: 2, from: 0, to: 995)
            t.equal(rec.status.phase, .recording)
            laps += feed.drive(rec, lap: 3, from: 0, to: 20, lastLapMs: 61_250)
            t.equal(laps.count, 1, "only the lap driven from the line counts")
            let lap = try t.unwrap(laps.first)
            t.equal(lap.lapNumber, 2)
            t.near(lap.lapTimeSeconds, 61.25, tolerance: 1e-9)
            t.equal(lap.trackName, "Silverstone")
            t.expect(lap.isValid)
            t.expect(lap.samples.count > 300, "expected a dense trace, got \(lap.samples.count)")
        },

        test("joining mid-lap yields nothing until the next full lap") { t in
            let feed = LapStream(trackLength: 1_000)
            let rec = LapRecorder()
            var laps = feed.drive(rec, lap: 5, from: 400, to: 995)
            laps += feed.drive(rec, lap: 6, from: 0, to: 10, lastLapMs: 60_000)
            t.expect(laps.isEmpty, "a lap joined at 400 m must not be emitted")
        },

        test("a flashback trims the rewound part and an invalid flag sticks") { t in
            let feed = LapStream(trackLength: 1_000)
            let rec = LapRecorder()
            var laps = feed.drive(rec, lap: 1, from: 0, to: 600)
            laps += feed.drive(rec, lap: 1, from: 400, to: 995, invalid: true)
            laps += feed.drive(rec, lap: 2, from: 0, to: 10, lastLapMs: 59_000)
            let lap = try t.unwrap(laps.first)
            let distances = lap.samples.map(\.lapDistanceMeters)
            t.expect(distances == distances.sorted(), "samples must be in track order after a rewind")
            t.expect(!lap.isValid)
            t.equal(lap.invalidReason, "Track limits")
        },
    ]),

    TestSuite("Coach.Analysis", [

        test("a slower lap shows where time went, on the map and per corner") { t in
            let demo = DrivingCoachSession.makeDemoComparison()
            let a = LapAnalyzer.analyze(current: demo.currentLap, reference: demo.personalBest)
            t.expect(a.hasReference)
            t.expect(a.hasTrackMap, "the demo laps carry positions")
            t.equal(a.corners.count, 3)
            t.expect(a.corners.contains { $0.kind == .losing }, "no corner was flagged as losing time")
            t.expect((a.deltaTrace.last?.seconds ?? 0) > 0, "the slower lap must end behind")
            t.expect(a.map.contains { $0.value > 0.5 }, "the map shows no time-loss section")
            t.expect(a.potentialGainSeconds > 0)
            t.expect(!a.insights.isEmpty)
            t.expect(a.overallScore < 95)
        },

        test("the faster lap is credited where it gained") { t in
            let demo = DrivingCoachSession.makeDemoComparison()
            let a = LapAnalyzer.analyze(current: demo.personalBest, reference: demo.currentLap)
            t.expect(a.corners.contains { $0.kind == .strong }, "no corner was credited as a gain")
            t.expect(a.strengths.contains { $0.contains("faster than your best") })
        },

        test("a lone lap is judged on lock-ups, wheelspin and track limits") { t in
            var lap = DrivingCoachSession.makeDemoComparison().personalBest
            for i in lap.samples.indices {
                let d = lap.samples[i].lapDistanceMeters
                if d >= 230 && d <= 260 { lap.samples[i].frontSlipRatio = 0.5 } // T1 braking zone
                if d >= 800 && d <= 815 { lap.samples[i].offTrack = true }
            }
            let a = LapAnalyzer.analyze(current: lap, reference: nil)
            t.expect(!a.hasReference)
            t.expect(a.corners.allSatisfy { $0.timeDeltaSeconds == nil })
            t.expect(a.insights.contains { $0.category == .lockup && $0.cornerNumber == 1 }, "lock-up not attributed to Turn 1")
            t.expect(a.insights.contains { $0.category == .trackLimits })
            t.expect(!a.strengths.contains { $0.contains("track limits") })
        },

        test("the AI prompt carries the track, the gap and per-corner facts") { t in
            let demo = DrivingCoachSession.makeDemoComparison()
            let a = LapAnalyzer.analyze(current: demo.currentLap, reference: demo.personalBest)
            let facts = CoachAIPrompt.facts(for: a)
            t.expect(facts.contains("Demo Circuit"))
            t.expect(facts.contains("Turn 1"))
            t.expect(facts.contains("gap +"))
            t.expect(facts.count < 6_000, "facts must fit the on-device model's context (\(facts.count) chars)")
        },
    ]),

    TestSuite("Coach.LapStore", [

        test("laps persist per track and the best survives pruning") { t in
            let dir = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("mactorq-laps-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let store = LapStore(directory: dir, keepPerTrack: 3)
            func lap(_ n: Int, _ time: Double, valid: Bool = true) -> RecordedLap {
                RecordedLap(lapNumber: n, gameId: "f1-25", lapTimeSeconds: time, trackLengthMeters: 1,
                            samples: [CoachTelemetrySample(lapDistanceMeters: 0, elapsedSeconds: 0, speedKph: 1, throttle: 0, brake: 0, steer: 0)],
                            trackKey: "f1-25/monza", recordedAt: Date(timeIntervalSince1970: Double(n)), isValid: valid)
            }
            try store.save(lap(1, 80.0))
            try store.save(lap(2, 79.0, valid: false))
            for n in 3...6 { try store.save(lap(n, 82 + Double(n))) }
            let laps = store.laps(forReferenceKey: "f1-25/monza")
            t.equal(laps.map(\.lapNumber), [1, 4, 5, 6], "newest three plus the best valid lap")
            t.equal(LapStore.best(in: laps)?.lapNumber, 1)
            t.expect(store.laps(forReferenceKey: "f1-25/spa").isEmpty)
        },
    ]),
]

/// Synthesises F1 snapshots along a lap for the recorder.
private final class LapStream {
    let trackLength: Float
    var nowNs: UInt64 = 1_000_000_000

    init(trackLength: Float) { self.trackLength = trackLength }

    func drive(
        _ rec: LapRecorder,
        lap: Int,
        from: Float,
        to: Float,
        lastLapMs: UInt32 = 0,
        invalid: Bool = false
    ) -> [RecordedLap] {
        var out: [RecordedLap] = []
        var d = from
        while d <= to {
            nowNs += 50_000_000 // 20 Hz, the game's default send rate
            var snap = TelemetrySnapshot()
            snap.header = F1PacketHeader(packetID: F1PacketID.lapData.rawValue, sessionUID: 77)
            snap.lastPacketNs = nowNs
            snap.lastLapDataNs = nowNs
            snap.session.trackID = 7
            snap.session.trackLength = UInt16(trackLength)
            snap.carTelemetry.speedKph = 200
            snap.lap.currentLapNum = UInt8(lap)
            snap.lap.lapDistance = d
            snap.lap.currentLapTimeMs = UInt32(max(0, d) * 60)
            snap.lap.lastLapTimeMs = lastLapMs
            snap.lap.currentLapInvalid = invalid ? 1 : 0
            if let done = rec.process(snap, game: .f1_25, nowNs: nowNs) { out.append(done) }
            d += 2.5
        }
        return out
    }
}
