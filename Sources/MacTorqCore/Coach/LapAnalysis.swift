import Foundation

/// One point of a lap resampled onto a fixed distance grid, for charts.
public struct LapTracePoint: Codable, Equatable, Sendable {
    public var distance: Float
    public var time: Float
    public var speedKph: Float
    public var throttle: Float
    public var brake: Float
    public var steer: Float
    public var gear: Int
    public var x: Float
    public var z: Float
}

/// Time gap to the reference at a distance. Positive = slower than the reference.
public struct DeltaPoint: Codable, Equatable, Sendable {
    public var distance: Float
    public var seconds: Float
}

/// A point of the track map. `value` is -1...1: with a reference lap, negative is time
/// gained and positive time lost; without one it is speed, 0 slowest and 1 fastest.
public struct TrackMapPoint: Codable, Equatable, Sendable {
    public var x: Float
    public var z: Float
    public var distance: Float
    public var value: Float
}

public struct CornerVerdict: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case strong, solid, losing
    }

    public var id: Int { cornerNumber }
    public var cornerNumber: Int
    public var kind: Kind
    /// Time gained (-) or lost (+) through the corner; nil without a reference lap.
    public var timeDeltaSeconds: Double?
    public var startDistance: Float
    public var apexDistance: Float
    public var endDistance: Float
    public var apexX: Float
    public var apexZ: Float
    public var minSpeedKph: Float
    public var referenceMinSpeedKph: Float?
    public var headline: String
    public var advice: String
}

/// Everything the coach screen shows about one lap.
public struct LapAnalysis: Equatable, Sendable {
    public var current: RecordedLap
    public var reference: RecordedLap?
    public var report: LapComparisonReport
    public var briefing: CoachBriefing
    public var currentTrace: [LapTracePoint]
    public var referenceTrace: [LapTracePoint]
    public var deltaTrace: [DeltaPoint]
    public var map: [TrackMapPoint]
    public var corners: [CornerVerdict]
    /// What to fix, biggest time cost first.
    public var insights: [CoachingInsight]
    /// What went well, in plain words.
    public var strengths: [String]
    public var brakingScore: Float
    public var throttleScore: Float
    public var steeringScore: Float
    public var overallScore: Float

    public var hasReference: Bool { reference != nil }
    public var lapDeltaSeconds: Double? { reference.map { current.lapTimeSeconds - $0.lapTimeSeconds } }
    /// The map has real positions (some sims send none).
    public var hasTrackMap: Bool {
        guard let xs = map.map(\.x).minMax, let zs = map.map(\.z).minMax else { return false }
        return max(xs.max - xs.min, zs.max - zs.min) > 50
    }
    /// Sum of the time lost in corners where the lap was slower than the reference.
    public var potentialGainSeconds: Double {
        corners.compactMap(\.timeDeltaSeconds).filter { $0 > 0 }.reduce(0, +)
    }

    public var grade: String {
        switch overallScore {
        case 92...: "A+"
        case 85..<92: "A"
        case 75..<85: "B"
        case 65..<75: "C"
        case 50..<65: "D"
        default: "E"
        }
    }
}

public enum LapAnalyzer {
    static let gridMeters: Float = 5

    /// Analyses `current`, against `reference` when given (normally the best valid lap on
    /// the same track). Without a reference the lap is judged on its own: lock-ups,
    /// wheelspin, coasting, track limits and steering.
    public static func analyze(current: RecordedLap, reference: RecordedLap?) -> LapAnalysis {
        var report = DrivingCoachSession.compare(currentLap: current, personalBestLap: reference ?? current)
        let curTrace = resample(current)
        let refTrace = reference.map(resample) ?? []
        let delta = deltaTrace(current: curTrace, reference: refTrace)

        // Corner time from the delta trace: the gap at the exit minus the gap at the entry.
        if !delta.isEmpty {
            for i in report.corners.indices {
                let c = report.corners[i]
                report.corners[i].cornerTimeDeltaSeconds =
                    Double(value(in: delta, at: c.endDistanceMeters) - value(in: delta, at: c.startDistanceMeters))
            }
        }
        let briefing = RuleBasedCoachAdvisor().generateBriefing(from: report)
        let solo = soloFindings(in: current, corners: report.corners)

        var insights = briefing.insights.filter { $0.severity != .optimal }
        if reference == nil {
            // Against itself every delta is zero; only the absolute rules mean anything.
            insights = insights.filter { $0.category == .steeringSmoothness }
        }
        insights += solo.insights
        if reference != nil {
            // With a reference the real cost of a corner is measured, so a rule's rough
            // estimate must not rank a corner above what it actually lost.
            let measured = Dictionary(uniqueKeysWithValues: report.corners.map { ($0.cornerNumber, $0.cornerTimeDeltaSeconds) })
            for i in insights.indices {
                guard let n = insights[i].cornerNumber, let dt = measured[n] else { continue }
                insights[i].estimatedTimeLossSeconds = min(insights[i].estimatedTimeLossSeconds, max(dt, 0.01))
                if dt < 0.05 { insights[i].severity = .refinement }
            }
        }
        insights.sort { $0.estimatedTimeLossSeconds > $1.estimatedTimeLossSeconds }

        let corners = report.corners.map { verdict(for: $0, trace: curTrace, hasReference: reference != nil, insights: insights) }

        var braking = reference == nil ? 100 : report.overallBrakingScore
        var throttle = report.overallThrottleExitScore
        let steering = report.overallSteeringSmoothnessScore
        braking -= Float(solo.lockups) * 8
        throttle -= Float(solo.wheelspins) * 6
        braking = clamp(braking, 0, 100)
        throttle = clamp(throttle, 0, 100)
        let overall = clamp((braking + throttle + steering) / 3 - Float(solo.offTracks) * 5, 0, 100)

        var strengths: [String] = []
        for c in corners where c.kind == .strong {
            strengths.append(String(format: "Turn %d: %.2f s faster than your best", c.cornerNumber, -(c.timeDeltaSeconds ?? 0)))
        }
        if solo.lockups == 0 { strengths.append("No lock-ups: good brake control") }
        if solo.wheelspins == 0 { strengths.append("No wheelspin on corner exits") }
        if solo.offTracks == 0 { strengths.append("Stayed inside track limits all lap") }
        if steering >= 85 { strengths.append("Smooth, confident steering") }
        if reference != nil && braking >= 90 { strengths.append("Braking points match your best lap") }

        return LapAnalysis(
            current: current,
            reference: reference,
            report: report,
            briefing: briefing,
            currentTrace: curTrace,
            referenceTrace: refTrace,
            deltaTrace: delta,
            map: mapPoints(trace: curTrace, delta: delta),
            corners: corners,
            insights: insights,
            strengths: strengths,
            brakingScore: braking,
            throttleScore: throttle,
            steeringScore: steering,
            overallScore: overall
        )
    }

    // MARK: - Resampling

    /// Linear interpolation of the lap onto a `gridMeters` distance grid.
    static func resample(_ lap: RecordedLap) -> [LapTracePoint] {
        let s = lap.samples.sorted { $0.lapDistanceMeters < $1.lapDistanceMeters }
        guard let first = s.first, let last = s.last, s.count >= 2 else { return [] }
        var out: [LapTracePoint] = []
        var j = 0
        var d = (first.lapDistanceMeters / gridMeters).rounded(.up) * gridMeters
        while d <= last.lapDistanceMeters {
            while j < s.count - 2 && s[j + 1].lapDistanceMeters < d { j += 1 }
            let a = s[j], b = s[j + 1]
            let span = b.lapDistanceMeters - a.lapDistanceMeters
            let f = span > 0 ? clamp((d - a.lapDistanceMeters) / span, 0, 1) : 0
            func mix(_ u: Float, _ v: Float) -> Float { u + (v - u) * f }
            out.append(LapTracePoint(
                distance: d,
                time: mix(a.elapsedSeconds, b.elapsedSeconds),
                speedKph: mix(a.speedKph, b.speedKph),
                throttle: mix(a.throttle, b.throttle),
                brake: mix(a.brake, b.brake),
                steer: mix(a.steer, b.steer),
                gear: f < 0.5 ? a.gear : b.gear,
                x: mix(a.worldX, b.worldX),
                z: mix(a.worldZ, b.worldZ)
            ))
            d += gridMeters
        }
        return out
    }

    static func deltaTrace(current: [LapTracePoint], reference: [LapTracePoint]) -> [DeltaPoint] {
        guard !reference.isEmpty else { return [] }
        // Both traces sit on the same grid, so match points by distance.
        var refTime: [Int: Float] = [:]
        for p in reference { refTime[Int((p.distance / gridMeters).rounded())] = p.time }
        return current.compactMap { p in
            refTime[Int((p.distance / gridMeters).rounded())].map { DeltaPoint(distance: p.distance, seconds: p.time - $0) }
        }
    }

    static func value(in delta: [DeltaPoint], at distance: Float) -> Float {
        guard let first = delta.first else { return 0 }
        let i = Int(((distance - first.distance) / gridMeters).rounded())
        return delta[clamp(i, 0, delta.count - 1)].seconds
    }

    static func mapPoints(trace: [LapTracePoint], delta: [DeltaPoint]) -> [TrackMapPoint] {
        guard !trace.isEmpty else { return [] }
        if delta.count >= 9 {
            // Colour by how fast the gap is changing over ±20 m: gaining or losing time here.
            let k = 4
            var slopes = [Float](repeating: 0, count: delta.count)
            for i in delta.indices {
                let a = delta[max(0, i - k)], b = delta[min(delta.count - 1, i + k)]
                slopes[i] = b.seconds - a.seconds
            }
            let scale = max(0.01, percentile(slopes.map(abs), 0.95))
            var byDistance: [Int: Float] = [:]
            for (i, p) in delta.enumerated() { byDistance[Int(p.distance)] = clamp(slopes[i] / scale, -1, 1) }
            return trace.map { TrackMapPoint(x: $0.x, z: $0.z, distance: $0.distance, value: byDistance[Int($0.distance)] ?? 0) }
        }
        let speeds = trace.map(\.speedKph)
        let lo = speeds.min() ?? 0, hi = max((speeds.max() ?? 1), lo + 1)
        return trace.map { TrackMapPoint(x: $0.x, z: $0.z, distance: $0.distance, value: ($0.speedKph - lo) / (hi - lo)) }
    }

    static func percentile(_ values: [Float], _ p: Float) -> Float {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        return sorted[min(sorted.count - 1, Int(Float(sorted.count - 1) * p))]
    }

    // MARK: - Corner verdicts

    static func verdict(
        for c: CornerComparison,
        trace: [LapTracePoint],
        hasReference: Bool,
        insights: [CoachingInsight]
    ) -> CornerVerdict {
        let apex = trace.min { abs($0.distance - c.apexDistanceMeters) < abs($1.distance - c.apexDistanceMeters) }
        let own = insights.filter { $0.cornerNumber == c.cornerNumber }
        let n = c.cornerNumber
        let kind: CornerVerdict.Kind
        let headline: String
        let advice: String

        if hasReference {
            let dt = c.cornerTimeDeltaSeconds
            if dt < -0.05 {
                kind = .strong
                headline = String(format: "Turn %d: gained %.2f s", n, -dt)
                advice = String(format: "Faster than your best here: braked at %.0f m and carried %.0f km/h. Do the same again.",
                                c.currentBrakePointMeters, c.currentApexSpeedKph)
            } else if dt <= 0.05 {
                kind = .solid
                headline = "Turn \(n): on par with your best"
                advice = own.first.map { "No real time lost here, but: \($0.recommendation)" }
                    ?? "Within a few hundredths of your best lap. Nothing to change."
            } else {
                kind = .losing
                headline = String(format: "Turn %d: lost %.2f s", n, max(0, dt))
                if let top = own.first {
                    advice = top.recommendation
                } else if c.currentApexSpeedKph < c.pbApexSpeedKph - 3 {
                    advice = String(format: "Slower in the middle of the corner (%.0f vs %.0f km/h). Release the brake more gently so the car turns, and carry more speed to the apex.",
                                    c.currentApexSpeedKph, c.pbApexSpeedKph)
                } else {
                    advice = "Slower on the exit. Straighten the wheel earlier so you can go to full throttle sooner."
                }
            }
        } else {
            kind = own.isEmpty ? .solid : .losing
            headline = own.isEmpty ? "Turn \(n): clean" : "Turn \(n): needs work"
            advice = own.first?.recommendation
                ?? String(format: "Minimum speed %.0f km/h. Drive another lap to compare against.", c.currentApexSpeedKph)
        }

        return CornerVerdict(
            cornerNumber: n,
            kind: kind,
            timeDeltaSeconds: hasReference ? c.cornerTimeDeltaSeconds : nil,
            startDistance: c.startDistanceMeters,
            apexDistance: c.apexDistanceMeters,
            endDistance: c.endDistanceMeters,
            apexX: apex?.x ?? 0,
            apexZ: apex?.z ?? 0,
            minSpeedKph: c.currentApexSpeedKph,
            referenceMinSpeedKph: hasReference ? c.pbApexSpeedKph : nil,
            headline: headline,
            advice: advice
        )
    }

    // MARK: - Absolute (single-lap) findings

    struct SoloFindings {
        var insights: [CoachingInsight] = []
        var lockups = 0
        var wheelspins = 0
        var offTracks = 0
    }

    /// Runs of consecutive samples matching `test`, as (start, end) distances, longest first.
    static func runs(_ samples: [CoachTelemetrySample], minLength: Float, _ test: (CoachTelemetrySample) -> Bool) -> [(start: Float, end: Float)] {
        var out: [(start: Float, end: Float)] = []
        var start: Float?
        var last: Float = 0
        for s in samples {
            if test(s) {
                if start == nil { start = s.lapDistanceMeters }
                last = s.lapDistanceMeters
            } else if let st = start {
                if last - st >= minLength { out.append((st, last)) }
                start = nil
            }
        }
        if let st = start, last - st >= minLength { out.append((st, last)) }
        return out.sorted { $0.end - $0.start > $1.end - $1.start }
    }

    static func soloFindings(in lap: RecordedLap, corners: [CornerComparison]) -> SoloFindings {
        let samples = lap.samples.sorted { $0.lapDistanceMeters < $1.lapDistanceMeters }
        var f = SoloFindings()

        func corner(near d: Float) -> Int? {
            corners.first { d >= $0.startDistanceMeters - 80 && d <= $0.endDistanceMeters }?.cornerNumber
        }
        func place(_ d: Float) -> String {
            corner(near: d).map { "Turn \($0)" } ?? String(format: "%.0f m", d)
        }

        let lockups = runs(samples, minLength: 4) { $0.brake > 0.3 && $0.frontSlipRatio > 0.2 }
        f.lockups = lockups.count
        for r in lockups.prefix(3) {
            f.insights.append(CoachingInsight(
                id: "lockup-\(Int(r.start))",
                category: .lockup,
                severity: r.end - r.start > 15 ? .majorGain : .refinement,
                cornerNumber: corner(near: r.start),
                distanceMeters: r.start,
                estimatedTimeLossSeconds: Double(r.end - r.start) * 0.006 + 0.05,
                headline: "\(place(r.start)): front tyres locked under braking",
                recommendation: "Press the brake hard at first, then ease off as the car slows. Locked tyres don't turn and they flat-spot. If it keeps happening, move brake bias a step to the rear.",
                metricSummary: String(format: "Locked for %.0f m from %.0f m", r.end - r.start, r.start)
            ))
        }

        let spins = runs(samples, minLength: 6) { $0.throttle > 0.5 && $0.rearSlipRatio > 0.2 }
        f.wheelspins = spins.count
        for r in spins.prefix(3) {
            f.insights.append(CoachingInsight(
                id: "wheelspin-\(Int(r.start))",
                category: .throttleExit,
                severity: r.end - r.start > 25 ? .majorGain : .refinement,
                cornerNumber: corner(near: r.start),
                distanceMeters: r.start,
                estimatedTimeLossSeconds: Double(r.end - r.start) * 0.004 + 0.04,
                headline: "\(place(r.start)): rear wheels spinning on exit",
                recommendation: "Squeeze the throttle on instead of stamping on it, and only go to 100% once the steering is nearly straight.",
                metricSummary: String(format: "Wheelspin for %.0f m from %.0f m", r.end - r.start, r.start)
            ))
        }

        let coasts = runs(samples, minLength: 30) { $0.throttle < 0.1 && $0.brake < 0.05 && $0.speedKph > 50 && !$0.offTrack }
        for r in coasts.prefix(2) {
            f.insights.append(CoachingInsight(
                id: "coast-\(Int(r.start))",
                category: .coasting,
                severity: r.end - r.start > 60 ? .majorGain : .refinement,
                cornerNumber: corner(near: r.end),
                distanceMeters: r.start,
                estimatedTimeLossSeconds: Double(r.end - r.start) * 0.002,
                headline: String(format: "%@: coasting for %.0f m", place(r.end), r.end - r.start),
                recommendation: "You were off both pedals. Stay on the throttle longer and brake later and harder, so you go straight from one pedal to the other.",
                metricSummary: String(format: "No pedal from %.0f to %.0f m", r.start, r.end)
            ))
        }

        let offs = runs(samples, minLength: 2) { $0.offTrack }
        f.offTracks = offs.count
        for r in offs.prefix(3) {
            f.insights.append(CoachingInsight(
                id: "offtrack-\(Int(r.start))",
                category: .trackLimits,
                severity: .majorGain,
                cornerNumber: corner(near: r.start),
                distanceMeters: r.start,
                estimatedTimeLossSeconds: 0.25,
                headline: "\(place(r.start)): ran off the track",
                recommendation: "Brake a little earlier and aim for a later apex so the exit doesn't run you wide. Going off costs grip and can invalidate the lap.",
                metricSummary: String(format: "Off track %.0f-%.0f m", r.start, r.end)
            ))
        }
        return f
    }
}

extension Array where Element == Float {
    var minMax: (min: Float, max: Float)? {
        guard let lo = self.min(), let hi = self.max() else { return nil }
        return (lo, hi)
    }
}
