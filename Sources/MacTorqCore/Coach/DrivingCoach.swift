import Foundation

/// Single telemetry sample captured along a lap for the AI Driving Coach.
public struct CoachTelemetrySample: Codable, Equatable, Sendable {
    public var lapDistanceMeters: Float
    public var elapsedSeconds: Float
    public var speedKph: Float
    public var throttle: Float
    public var brake: Float
    public var steer: Float
    public var gear: Int
    public var rearSlipRatio: Float
    public var frontSlipAngle: Float
    public var lateralG: Float
    public var longitudinalG: Float
    /// Horizontal-plane world position (F1 and AC: X and Z; Y is up), for the track map.
    public var worldX: Float
    public var worldZ: Float
    /// Mean front-wheel slip-ratio magnitude; high under braking means a lock-up.
    public var frontSlipRatio: Float
    /// Two or more wheels on grass, gravel or another off-track surface.
    public var offTrack: Bool

    public init(
        lapDistanceMeters: Float,
        elapsedSeconds: Float,
        speedKph: Float,
        throttle: Float,
        brake: Float,
        steer: Float,
        gear: Int = 4,
        rearSlipRatio: Float = 0,
        frontSlipAngle: Float = 0,
        lateralG: Float = 0,
        longitudinalG: Float = 0,
        worldX: Float = 0,
        worldZ: Float = 0,
        frontSlipRatio: Float = 0,
        offTrack: Bool = false
    ) {
        self.lapDistanceMeters = lapDistanceMeters
        self.elapsedSeconds = elapsedSeconds
        self.speedKph = speedKph
        self.throttle = throttle
        self.brake = brake
        self.steer = steer
        self.gear = gear
        self.rearSlipRatio = rearSlipRatio
        self.frontSlipAngle = frontSlipAngle
        self.lateralG = lateralG
        self.longitudinalG = longitudinalG
        self.worldX = worldX
        self.worldZ = worldZ
        self.frontSlipRatio = frontSlipRatio
        self.offTrack = offTrack
    }

    /// Builds a coach sample from a live `TelemetrySnapshot`.
    ///
    /// Slip comes from the `MotionEx` packet, whose wheel order is `F1Wheel`
    /// (rear-left, rear-right, front-left, front-right) — not the FL-first order most
    /// sims use. Indexing it positionally is how you end up coaching front-axle
    /// understeer off the rear tyres, so the named constants are load-bearing here.
    public init(snapshot: TelemetrySnapshot, lapDistanceMeters: Float, elapsedSeconds: Float) {
        let slipRatio = snapshot.motionEx.wheelSlipRatio
        let slipAngle = snapshot.motionEx.wheelSlipAngle
        let rearSlip = (abs(slipRatio[F1Wheel.rearLeft]) + abs(slipRatio[F1Wheel.rearRight])) * 0.5
        let frontSlip = (abs(slipAngle[F1Wheel.frontLeft]) + abs(slipAngle[F1Wheel.frontRight])) * 0.5
        let frontRatio = (abs(slipRatio[F1Wheel.frontLeft]) + abs(slipRatio[F1Wheel.frontRight])) * 0.5
        let wheelsOff = (0..<4).filter {
            (F1Surface(rawValue: snapshot.carTelemetry.surfaceType[$0])?.offTrackRoughness ?? 0) > 0
        }.count
        self.init(
            lapDistanceMeters: lapDistanceMeters,
            elapsedSeconds: elapsedSeconds,
            speedKph: Float(snapshot.carTelemetry.speedKph),
            throttle: snapshot.carTelemetry.throttle,
            brake: snapshot.carTelemetry.brake,
            steer: snapshot.carTelemetry.steer,
            gear: Int(snapshot.carTelemetry.gear),
            rearSlipRatio: rearSlip,
            frontSlipAngle: frontSlip,
            lateralG: snapshot.motion.gForceLateral,
            longitudinalG: snapshot.motion.gForceLongitudinal,
            worldX: snapshot.motion.worldPosition.x,
            worldZ: snapshot.motion.worldPosition.z,
            frontSlipRatio: frontRatio,
            offTrack: wheelsOff >= 2
        )
    }
}

/// Complete telemetry recording of a single lap.
public struct RecordedLap: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var lapNumber: Int
    public var gameId: String
    public var lapTimeSeconds: Double
    public var trackLengthMeters: Float
    public var samples: [CoachTelemetrySample]
    /// Stable track identifier (`TrackIdentity.key`); empty when the sim does not name it.
    public var trackKey: String
    public var trackName: String
    public var recordedAt: Date
    /// False when the game flagged the lap (track limits, pit lane); such laps are analysed
    /// but never become the reference best.
    public var isValid: Bool
    public var invalidReason: String?

    public init(
        id: UUID = UUID(),
        lapNumber: Int,
        gameId: String,
        lapTimeSeconds: Double,
        trackLengthMeters: Float,
        samples: [CoachTelemetrySample],
        trackKey: String = "",
        trackName: String = "",
        recordedAt: Date = Date(),
        isValid: Bool = true,
        invalidReason: String? = nil
    ) {
        self.id = id
        self.lapNumber = lapNumber
        self.gameId = gameId
        self.lapTimeSeconds = lapTimeSeconds
        self.trackLengthMeters = trackLengthMeters
        self.samples = samples
        self.trackKey = trackKey
        self.trackName = trackName
        self.recordedAt = recordedAt
        self.isValid = isValid
        self.invalidReason = invalidReason
    }

    /// Personal bests are kept per track (`trackKey` already names the game).
    public var referenceKey: String { trackKey.isEmpty ? gameId : trackKey }
}

/// Focus domain of a driving coach insight.
public enum CoachingCategory: String, Codable, CaseIterable, Sendable {
    case brakingPoint = "Braking Points"
    case throttleExit = "Throttle Application on Exit"
    case steeringSmoothness = "Steering Smoothness"
    case lockup = "Brake Lock-ups"
    case coasting = "Coasting"
    case trackLimits = "Track Limits"
}

public enum CoachingSeverity: String, Codable, CaseIterable, Sendable {
    case majorGain = "Major Time Gain"
    case refinement = "Refinement"
    case optimal = "Optimal"
}

/// Actionable per-corner or lap-wide coaching insight produced by comparing Current Lap vs Personal Best.
public struct CoachingInsight: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var category: CoachingCategory
    public var severity: CoachingSeverity
    public var cornerNumber: Int?
    public var distanceMeters: Float
    public var estimatedTimeLossSeconds: Double
    public var headline: String
    public var recommendation: String
    public var metricSummary: String

    public init(
        id: String,
        category: CoachingCategory,
        severity: CoachingSeverity,
        cornerNumber: Int?,
        distanceMeters: Float,
        estimatedTimeLossSeconds: Double,
        headline: String,
        recommendation: String,
        metricSummary: String
    ) {
        self.id = id
        self.category = category
        self.severity = severity
        self.cornerNumber = cornerNumber
        self.distanceMeters = distanceMeters
        self.estimatedTimeLossSeconds = estimatedTimeLossSeconds
        self.headline = headline
        self.recommendation = recommendation
        self.metricSummary = metricSummary
    }
}

/// Quantitative comparison of a single corner zone between the Current Lap and Personal Best Lap.
public struct CornerComparison: Codable, Identifiable, Equatable, Sendable {
    public var id: Int { cornerNumber }
    public var cornerNumber: Int
    public var startDistanceMeters: Float
    public var apexDistanceMeters: Float
    public var endDistanceMeters: Float

    /// Positive means current lap braked later than PB; negative means current lap braked earlier than PB.
    public var brakingPointDeltaMeters: Float
    public var pbBrakePointMeters: Float
    public var currentBrakePointMeters: Float

    /// Minimum speed at apex (km/h).
    public var pbApexSpeedKph: Float
    public var currentApexSpeedKph: Float

    /// Distance from apex to full throttle (`>= 80%`) commitment on corner exit.
    /// Positive delta means delayed throttle pickup on exit compared to PB.
    public var throttlePickupDeltaMeters: Float
    public var peakExitRearSlip: Float

    /// Steering smoothness score (0-100, higher is smoother with fewer mid-corner micro-corrections).
    public var pbSteeringSmoothness: Float
    public var currentSteeringSmoothness: Float

    /// Time lost (+) or gained (-) through this corner zone relative to PB.
    public var cornerTimeDeltaSeconds: Double
}

/// Complete telemetry comparison between the driver's Current Lap and Personal Best Lap.
public struct LapComparisonReport: Codable, Equatable, Sendable {
    public var gameId: String
    public var personalBestLapNumber: Int
    public var currentLapNumber: Int
    public var personalBestTimeSeconds: Double
    public var currentLapTimeSeconds: Double
    public var lapDeltaSeconds: Double

    public var overallBrakingScore: Float
    public var overallThrottleExitScore: Float
    public var overallSteeringSmoothnessScore: Float

    public var corners: [CornerComparison]

    public init(
        gameId: String,
        personalBestLapNumber: Int,
        currentLapNumber: Int,
        personalBestTimeSeconds: Double,
        currentLapTimeSeconds: Double,
        lapDeltaSeconds: Double,
        overallBrakingScore: Float,
        overallThrottleExitScore: Float,
        overallSteeringSmoothnessScore: Float,
        corners: [CornerComparison]
    ) {
        self.gameId = gameId
        self.personalBestLapNumber = personalBestLapNumber
        self.currentLapNumber = currentLapNumber
        self.personalBestTimeSeconds = personalBestTimeSeconds
        self.currentLapTimeSeconds = currentLapTimeSeconds
        self.lapDeltaSeconds = lapDeltaSeconds
        self.overallBrakingScore = overallBrakingScore
        self.overallThrottleExitScore = overallThrottleExitScore
        self.overallSteeringSmoothnessScore = overallSteeringSmoothnessScore
        self.corners = corners
    }
}

/// Output briefing produced by a `CoachAdvisorProvider` (either Rule-Based or LLM-backed).
public struct CoachBriefing: Codable, Equatable, Sendable {
    public var advisorName: String
    public var summaryHeadline: String
    public var engineerNarrative: String
    public var insights: [CoachingInsight]
    public var llmPromptPreview: String

    public init(
        advisorName: String,
        summaryHeadline: String,
        engineerNarrative: String,
        insights: [CoachingInsight],
        llmPromptPreview: String
    ) {
        self.advisorName = advisorName
        self.summaryHeadline = summaryHeadline
        self.engineerNarrative = engineerNarrative
        self.insights = insights
        self.llmPromptPreview = llmPromptPreview
    }
}

// MARK: - Clean Abstraction for Rule-Based & Optional LLM Advisors

/// Abstraction allowing both the deterministic `RuleBasedCoachAdvisor` and any future LLM advisor
/// (local Ollama, CoreML, or cloud API) to generate coaching briefings from a `LapComparisonReport`.
public protocol CoachAdvisorProvider: Sendable {
    var id: String { get }
    var displayName: String { get }
    func generateBriefing(from report: LapComparisonReport) -> CoachBriefing
}

/// Builds structured system + telemetry user prompts ready for an optional LLM integration layer.
public enum LLMCoachPromptBuilder {
    public static let systemPrompt = """
    You are MacTorq's AI Race Engineer. Analyze the telemetry comparison between the driver's Current Lap and Personal Best (PB) lap.
    Focus strictly on three areas: (1) Braking points, (2) Throttle application on corner exit, and (3) Steering smoothness.
    Provide concise, actionable corner-by-corner feedback quantified in meters, km/h, and tenths of a second.
    """

    public static func buildUserPrompt(from report: LapComparisonReport) -> String {
        var lines: [String] = []
        lines.append(String(
            format: "Game: %@ | PB Lap %d: %.3fs | Current Lap %d: %.3fs (Delta: %+.3fs)",
            report.gameId,
            report.personalBestLapNumber,
            report.personalBestTimeSeconds,
            report.currentLapNumber,
            report.currentLapTimeSeconds,
            report.lapDeltaSeconds
        ))
        lines.append(String(
            format: "Scores — Braking: %.0f/100 | Throttle Exit: %.0f/100 | Steering Smoothness: %.0f/100",
            report.overallBrakingScore,
            report.overallThrottleExitScore,
            report.overallSteeringSmoothnessScore
        ))
        for c in report.corners {
            lines.append(String(
                format: "Turn %d (%.0fm): BrakeDelta=%+.1fm, ApexSpeed=%.1f vs %.1f km/h, ExitThrottleDelay=%+.1fm (RearSlip=%.2f), SteerSmooth=%.0f%% vs %.0f%%, TimeDelta=%+.3fs",
                c.cornerNumber,
                c.apexDistanceMeters,
                c.brakingPointDeltaMeters,
                c.currentApexSpeedKph,
                c.pbApexSpeedKph,
                c.throttlePickupDeltaMeters,
                c.peakExitRearSlip,
                c.currentSteeringSmoothness,
                c.pbSteeringSmoothness,
                c.cornerTimeDeltaSeconds
            ))
        }
        return lines.joined(separator: "\n")
    }
}

/// Optional LLM-backed advisor adapter that wraps `RuleBasedCoachAdvisor` insights and invokes
/// a pluggable completion closure when configured.
public struct PluggableLLMCoachAdvisor: CoachAdvisorProvider {
    public let id = "llm-advisor"
    public let displayName: String
    public let fallbackAdvisor = RuleBasedCoachAdvisor()
    public let completionHandler: @Sendable (String, String) -> String?

    public init(
        displayName: String = "LLM Race Engineer",
        completionHandler: @escaping @Sendable (String, String) -> String?
    ) {
        self.displayName = displayName
        self.completionHandler = completionHandler
    }

    public func generateBriefing(from report: LapComparisonReport) -> CoachBriefing {
        let base = fallbackAdvisor.generateBriefing(from: report)
        let userPrompt = LLMCoachPromptBuilder.buildUserPrompt(from: report)
        if let llmResponse = completionHandler(LLMCoachPromptBuilder.systemPrompt, userPrompt),
           !llmResponse.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return CoachBriefing(
                advisorName: displayName,
                summaryHeadline: base.summaryHeadline,
                engineerNarrative: llmResponse,
                insights: base.insights,
                llmPromptPreview: userPrompt
            )
        }
        return base
    }
}

/// Deterministic rule-based AI Driving Coach comparing Braking Points, Throttle Application on Exit,
/// and Steering Smoothness against the driver's Personal Best lap.
public struct RuleBasedCoachAdvisor: CoachAdvisorProvider {
    public let id = "rule-based"
    public let displayName = "MacTorq Rule-Based Race Engineer"

    public init() {}

    public func generateBriefing(from report: LapComparisonReport) -> CoachBriefing {
        var insights: [CoachingInsight] = []

        for corner in report.corners {
            // 1. Braking Point Rules
            if corner.brakingPointDeltaMeters < -4.5 {
                let earlyMeters = abs(corner.brakingPointDeltaMeters)
                let loss = max(0.03, Double(earlyMeters) * 0.008)
                insights.append(CoachingInsight(
                    id: "T\(corner.cornerNumber)-brake-early",
                    category: .brakingPoint,
                    severity: earlyMeters > 10 ? .majorGain : .refinement,
                    cornerNumber: corner.cornerNumber,
                    distanceMeters: corner.currentBrakePointMeters,
                    estimatedTimeLossSeconds: loss,
                    headline: "Turn \(corner.cornerNumber): Braked \(String(format: "%.1f m", earlyMeters)) early",
                    recommendation: "Push your initial brake application \(String(format: "%.0f m", earlyMeters)) deeper toward the \(String(format: "%.0f m", corner.pbBrakePointMeters)) reference point from your Personal Best.",
                    metricSummary: String(format: "Brake @ %.0f m vs PB %.0f m | Apex %.0f vs %.0f km/h", corner.currentBrakePointMeters, corner.pbBrakePointMeters, corner.currentApexSpeedKph, corner.pbApexSpeedKph)
                ))
            } else if corner.brakingPointDeltaMeters > 4.5 && corner.currentApexSpeedKph < corner.pbApexSpeedKph - 3.0 {
                let lateMeters = corner.brakingPointDeltaMeters
                let apexLoss = corner.pbApexSpeedKph - corner.currentApexSpeedKph
                let loss = max(0.04, Double(apexLoss) * 0.012)
                insights.append(CoachingInsight(
                    id: "T\(corner.cornerNumber)-brake-late-overshoot",
                    category: .brakingPoint,
                    severity: apexLoss > 7 ? .majorGain : .refinement,
                    cornerNumber: corner.cornerNumber,
                    distanceMeters: corner.currentBrakePointMeters,
                    estimatedTimeLossSeconds: loss,
                    headline: "Turn \(corner.cornerNumber): Late braking (\(String(format: "+%.1f m", lateMeters))) compromised apex speed",
                    recommendation: "Brake \(String(format: "%.0f m", lateMeters)) earlier and trail-brake smoothly into the apex to recover \(String(format: "%.1f km/h", apexLoss)) minimum speed.",
                    metricSummary: String(format: "Brake @ %.0f m vs PB %.0f m | Apex -%.1f km/h", corner.currentBrakePointMeters, corner.pbBrakePointMeters, apexLoss)
                ))
            }

            // 2. Throttle Application on Exit Rules
            if corner.throttlePickupDeltaMeters > 5.0 {
                let delayMeters = corner.throttlePickupDeltaMeters
                let loss = max(0.04, Double(delayMeters) * 0.009)
                let slipWarning = corner.peakExitRearSlip > 0.18
                    ? " Progressive squeeze required: rear slip peaked at \(String(format: "%.0f%%", corner.peakExitRearSlip * 100))."
                    : ""
                insights.append(CoachingInsight(
                    id: "T\(corner.cornerNumber)-throttle-exit",
                    category: .throttleExit,
                    severity: delayMeters > 11 ? .majorGain : .refinement,
                    cornerNumber: corner.cornerNumber,
                    distanceMeters: corner.apexDistanceMeters,
                    estimatedTimeLossSeconds: loss,
                    headline: "Turn \(corner.cornerNumber): Full throttle delayed by \(String(format: "%.1f m", delayMeters)) on exit",
                    recommendation: "Rotate the car earlier at mid-corner so you can commit to >80% throttle \(String(format: "%.0f m", delayMeters)) sooner after the apex.\(slipWarning)",
                    metricSummary: String(format: "Exit pickup %+.1f m vs PB | Rear slip %.0f%%", delayMeters, corner.peakExitRearSlip * 100)
                ))
            } else if corner.peakExitRearSlip > 0.22 {
                insights.append(CoachingInsight(
                    id: "T\(corner.cornerNumber)-throttle-wheelspin",
                    category: .throttleExit,
                    severity: .refinement,
                    cornerNumber: corner.cornerNumber,
                    distanceMeters: corner.apexDistanceMeters,
                    estimatedTimeLossSeconds: 0.06,
                    headline: "Turn \(corner.cornerNumber): Excess rear wheelspin on corner exit",
                    recommendation: "Modulate throttle between 60%–85% while unwinding steering lock before applying 100% throttle.",
                    metricSummary: String(format: "Peak rear slip %.0f%%", corner.peakExitRearSlip * 100)
                ))
            }

            // 3. Steering Smoothness Rules
            let smoothnessDrop = corner.pbSteeringSmoothness - corner.currentSteeringSmoothness
            if corner.currentSteeringSmoothness < 78.0 || smoothnessDrop > 10.0 {
                let loss = max(0.02, Double(max(10.0, 90.0 - corner.currentSteeringSmoothness)) * 0.003)
                insights.append(CoachingInsight(
                    id: "T\(corner.cornerNumber)-steering-smoothness",
                    category: .steeringSmoothness,
                    severity: corner.currentSteeringSmoothness < 65.0 ? .majorGain : .refinement,
                    cornerNumber: corner.cornerNumber,
                    distanceMeters: corner.apexDistanceMeters,
                    estimatedTimeLossSeconds: loss,
                    headline: "Turn \(corner.cornerNumber): Mid-corner steering micro-corrections (\(String(format: "%.0f%%", corner.currentSteeringSmoothness)) smoothness)",
                    recommendation: "Avoid sawtooth steering inputs past turn-in; commit to a single smooth arc and let the self-aligning torque guide your hands on exit.",
                    metricSummary: String(format: "Smoothness %.0f%% vs PB %.0f%%", corner.currentSteeringSmoothness, corner.pbSteeringSmoothness)
                ))
            }
        }

        // Sort insights by largest estimated time gain first
        insights.sort { $0.estimatedTimeLossSeconds > $1.estimatedTimeLossSeconds }

        if insights.isEmpty {
            insights.append(CoachingInsight(
                id: "lap-optimal",
                category: .steeringSmoothness,
                severity: .optimal,
                cornerNumber: nil,
                distanceMeters: 0,
                estimatedTimeLossSeconds: 0,
                headline: "Clean, consistent lap matching your Personal Best reference",
                recommendation: "Braking points, exit throttle application, and steering smoothness are within 2% of your Personal Best across all corners.",
                metricSummary: String(format: "Lap Delta %+.3fs", report.lapDeltaSeconds)
            ))
        }

        let deltaStr = String(format: "%+.3fs", report.lapDeltaSeconds)
        let headline = report.lapDeltaSeconds <= 0
            ? "New Personal Best Pace (\(deltaStr))"
            : "Current Lap \(deltaStr) off Personal Best — \(insights.count) key coaching opportunity(s)"

        let topSummary = insights.prefix(3).map { $0.headline }.joined(separator: " • ")
        let narrative = "Compared Lap \(report.currentLapNumber) (\(Self.formatLapTime(report.currentLapTimeSeconds))) against Personal Best Lap \(report.personalBestLapNumber) (\(Self.formatLapTime(report.personalBestTimeSeconds))). Key focus areas: \(topSummary)."

        return CoachBriefing(
            advisorName: displayName,
            summaryHeadline: headline,
            engineerNarrative: narrative,
            insights: insights,
            llmPromptPreview: LLMCoachPromptBuilder.buildUserPrompt(from: report)
        )
    }

    public static func formatLapTime(_ seconds: Double) -> String {
        let totalMs = max(0, Int((seconds * 1000.0).rounded()))
        let mins = totalMs / 60_000
        let secs = (totalMs % 60_000) / 1000
        let ms = totalMs % 1000
        return String(format: "%d:%02d.%03d", mins, secs, ms)
    }
}

// MARK: - Telemetry Lap Analyzer & Live Session Manager

/// Analyzes `RecordedLap` telemetry traces and manages live lap recording + PB comparison.
public final class DrivingCoachSession: @unchecked Sendable {

    private struct State: Sendable {
        var personalBestByGame: [String: RecordedLap] = [:]
        var lastCompletedLapByGame: [String: RecordedLap] = [:]
    }
    private let state = Locked(State())

    public var advisor: any CoachAdvisorProvider

    public init(advisor: any CoachAdvisorProvider = RuleBasedCoachAdvisor()) {
        self.advisor = advisor
    }

    /// `key` is a lap's `referenceKey`: the game id, plus the track when it is known.
    public func personalBestLap(for key: String) -> RecordedLap? {
        state.withLock { $0.personalBestByGame[key] }
    }

    public func lastCompletedLap(for key: String) -> RecordedLap? {
        state.withLock { $0.lastCompletedLapByGame[key] }
    }

    /// Records a completed lap and automatically updates the Personal Best if faster (or if no PB exists yet).
    /// Returns a `LapComparisonReport` and `CoachBriefing` comparing `lap` against the stored Personal Best.
    @discardableResult
    public func submitCompletedLap(_ lap: RecordedLap) -> (report: LapComparisonReport, briefing: CoachBriefing) {
        let pb: RecordedLap = state.withLock {
            $0.lastCompletedLapByGame[lap.referenceKey] = lap
            if let existingPB = $0.personalBestByGame[lap.referenceKey] {
                if lap.isValid && lap.lapTimeSeconds < existingPB.lapTimeSeconds {
                    $0.personalBestByGame[lap.referenceKey] = lap
                }
                return existingPB
            }
            $0.personalBestByGame[lap.referenceKey] = lap
            return lap
        }
        let report = Self.compare(currentLap: lap, personalBestLap: pb)
        let briefing = advisor.generateBriefing(from: report)
        return (report, briefing)
    }

    /// Sets an explicit Personal Best reference lap for a game.
    public func setPersonalBestLap(_ lap: RecordedLap) {
        state.withLock {
            $0.personalBestByGame[lap.referenceKey] = lap
        }
    }

    /// Compares a `currentLap` against a `personalBestLap` across all detected corner zones.
    public static func compare(currentLap: RecordedLap, personalBestLap: RecordedLap) -> LapComparisonReport {
        let zones = detectCornerZones(in: personalBestLap)
        var cornerComparisons: [CornerComparison] = []

        var brakeScoreAccum: Float = 0
        var throttleScoreAccum: Float = 0
        var steerScoreAccum: Float = 0

        for (index, zone) in zones.enumerated() {
            let pbSlice = samples(in: personalBestLap.samples, from: zone.start, to: zone.end)
            let curSlice = samples(in: currentLap.samples, from: zone.start, to: zone.end)
            guard !pbSlice.isEmpty && !curSlice.isEmpty else { continue }

            let pbBrakeDist = firstBrakingDistance(in: pbSlice) ?? zone.start
            let curBrakeDist = firstBrakingDistance(in: curSlice) ?? zone.start
            let brakeDelta = curBrakeDist - pbBrakeDist

            let pbApex = pbSlice.min(by: { $0.speedKph < $1.speedKph }) ?? pbSlice[0]
            let curApex = curSlice.min(by: { $0.speedKph < $1.speedKph }) ?? curSlice[0]

            let pbPickupDist = exitThrottlePickupDistance(in: pbSlice, afterDistance: pbApex.lapDistanceMeters)
            let curPickupDist = exitThrottlePickupDistance(in: curSlice, afterDistance: curApex.lapDistanceMeters)
            let pickupDelta = curPickupDist - pbPickupDist

            let peakRearSlip = curSlice
                .filter { $0.lapDistanceMeters >= curApex.lapDistanceMeters }
                .map(\.rearSlipRatio)
                .max() ?? 0

            let pbSmooth = computeSteeringSmoothness(in: pbSlice)
            let curSmooth = computeSteeringSmoothness(in: curSlice)

            let pbDuration = Double((pbSlice.last?.elapsedSeconds ?? 0) - (pbSlice.first?.elapsedSeconds ?? 0))
            let curDuration = Double((curSlice.last?.elapsedSeconds ?? 0) - (curSlice.first?.elapsedSeconds ?? 0))
            let timeDelta = curDuration - pbDuration

            let cornerBrakeScore = max(0, min(100, 100 - abs(brakeDelta) * 2.5))
            let cornerThrottleScore = max(0, min(100, 100 - max(0, pickupDelta) * 2.2 - max(0, peakRearSlip - 0.15) * 80))

            brakeScoreAccum += cornerBrakeScore
            throttleScoreAccum += cornerThrottleScore
            steerScoreAccum += curSmooth

            cornerComparisons.append(CornerComparison(
                cornerNumber: index + 1,
                startDistanceMeters: zone.start,
                apexDistanceMeters: pbApex.lapDistanceMeters,
                endDistanceMeters: zone.end,
                brakingPointDeltaMeters: brakeDelta,
                pbBrakePointMeters: pbBrakeDist,
                currentBrakePointMeters: curBrakeDist,
                pbApexSpeedKph: pbApex.speedKph,
                currentApexSpeedKph: curApex.speedKph,
                throttlePickupDeltaMeters: pickupDelta,
                peakExitRearSlip: peakRearSlip,
                pbSteeringSmoothness: pbSmooth,
                currentSteeringSmoothness: curSmooth,
                cornerTimeDeltaSeconds: timeDelta
            ))
        }

        let count = Float(max(1, cornerComparisons.count))
        return LapComparisonReport(
            gameId: currentLap.gameId,
            personalBestLapNumber: personalBestLap.lapNumber,
            currentLapNumber: currentLap.lapNumber,
            personalBestTimeSeconds: personalBestLap.lapTimeSeconds,
            currentLapTimeSeconds: currentLap.lapTimeSeconds,
            lapDeltaSeconds: currentLap.lapTimeSeconds - personalBestLap.lapTimeSeconds,
            overallBrakingScore: cornerComparisons.isEmpty ? 95 : (brakeScoreAccum / count),
            overallThrottleExitScore: cornerComparisons.isEmpty ? 95 : (throttleScoreAccum / count),
            overallSteeringSmoothnessScore: cornerComparisons.isEmpty ? computeSteeringSmoothness(in: currentLap.samples) : (steerScoreAccum / count),
            corners: cornerComparisons
        )
    }

    // MARK: - Telemetry Signal Processing Helpers

    static func detectCornerZones(in lap: RecordedLap) -> [(start: Float, end: Float)] {
        guard !lap.samples.isEmpty else { return [] }
        var zones: [(start: Float, end: Float)] = []
        var inCorner = false
        var zoneStart: Float = 0
        var lastCornerDist: Float = 0

        for sample in lap.samples {
            let isCornering = sample.brake > 0.15 || abs(sample.steer) > 0.22 || abs(sample.lateralG) > 0.85
            if isCornering {
                if !inCorner {
                    inCorner = true
                    zoneStart = max(0, sample.lapDistanceMeters - 30)
                }
                lastCornerDist = sample.lapDistanceMeters
            } else if inCorner && (sample.lapDistanceMeters - lastCornerDist) > 45 {
                let zoneEnd = sample.lapDistanceMeters
                if zoneEnd - zoneStart >= 60 {
                    zones.append((zoneStart, zoneEnd))
                }
                inCorner = false
            }
        }
        if inCorner, let last = lap.samples.last, last.lapDistanceMeters - zoneStart >= 60 {
            zones.append((zoneStart, last.lapDistanceMeters))
        }
        return zones
    }

    private static func samples(in all: [CoachTelemetrySample], from start: Float, to end: Float) -> [CoachTelemetrySample] {
        all.filter { $0.lapDistanceMeters >= start && $0.lapDistanceMeters <= end }
    }

    private static func firstBrakingDistance(in slice: [CoachTelemetrySample]) -> Float? {
        slice.first(where: { $0.brake >= 0.15 })?.lapDistanceMeters
    }

    private static func exitThrottlePickupDistance(in slice: [CoachTelemetrySample], afterDistance apexDist: Float) -> Float {
        let postApex = slice.filter { $0.lapDistanceMeters >= apexDist }
        if let fullThrottleSample = postApex.first(where: { $0.throttle >= 0.80 }) {
            return max(0, fullThrottleSample.lapDistanceMeters - apexDist)
        }
        if let last = postApex.last {
            return max(0, last.lapDistanceMeters - apexDist)
        }
        return 0
    }

    public static func computeSteeringSmoothness(in slice: [CoachTelemetrySample]) -> Float {
        guard slice.count >= 3 else { return 95.0 }
        var totalAbsSecondDerivative: Float = 0
        var scrubPenalty: Float = 0
        for i in 1..<(slice.count - 1) {
            let d1 = slice[i].steer - slice[i - 1].steer
            let d2 = slice[i + 1].steer - slice[i].steer
            // Penalize direction reversals / sawtooth micro-corrections
            if d1 * d2 < 0 {
                totalAbsSecondDerivative += abs(d2 - d1) * 1.8
            } else {
                totalAbsSecondDerivative += abs(d2 - d1) * 0.4
            }
            if abs(slice[i].steer) > 0.45 && slice[i].frontSlipAngle > 0.14 {
                scrubPenalty += (slice[i].frontSlipAngle - 0.14) * 15.0
            }
        }
        let normalizedRoughness = (totalAbsSecondDerivative / Float(slice.count)) * 120.0 + scrubPenalty
        return max(25.0, min(100.0, 100.0 - normalizedRoughness))
    }

    // MARK: - Synthetic Multi-Corner Reference & Current Lap Generator

    /// Builds a realistic 3-corner Personal Best lap and Current Lap pair for immediate UI demonstration
    /// and deterministic unit testing.
    public static func makeDemoComparison(gameId: String = "f1-25") -> (
        personalBest: RecordedLap,
        currentLap: RecordedLap,
        report: LapComparisonReport,
        briefing: CoachBriefing
    ) {
        let trackLength: Float = 1500
        let stepMeters: Float = 5

        func buildLap(
            lapNumber: Int,
            t1BrakeStart: Float,
            t2ExitThrottleDelay: Float,
            t2ExitWheelspin: Float,
            t3SawtoothAmplitude: Float,
            lapTime: Double
        ) -> RecordedLap {
            var samples: [CoachTelemetrySample] = []
            var elapsed: Float = 0

            var dist: Float = 0
            while dist <= trackLength {
                var speed: Float = 285
                var throttle: Float = 1.0
                var brake: Float = 0.0
                var steer: Float = 0.0
                var rearSlip: Float = 0.02
                var frontSlip: Float = 0.02
                var latG: Float = 0.0

                // Turn 1 Heavy Braking Hairpin (200m - 420m, apex at 300m)
                if dist >= t1BrakeStart && dist <= 420 {
                    if dist < 300 {
                        brake = 0.95
                        throttle = 0.0
                        let progress = (dist - t1BrakeStart) / max(1, 300 - t1BrakeStart)
                        speed = 285 - progress * 190
                        steer = -0.35 * progress
                        latG = -1.8 * progress
                    } else {
                        brake = 0.0
                        let exitProgress = (dist - 300) / 120.0
                        throttle = exitProgress >= 0.25 ? 0.90 : 0.45
                        speed = 95 + exitProgress * 140
                        steer = -0.35 * (1.0 - exitProgress)
                        latG = -1.6 * (1.0 - exitProgress)
                    }
                }
                // Turn 2 Medium-Speed Traction Chicane (650m - 900m, apex at 740m)
                else if dist >= 650 && dist <= 900 {
                    if dist < 740 {
                        brake = 0.65
                        throttle = 0.0
                        let progress = (dist - 650) / 90.0
                        speed = 260 - progress * 125
                        steer = 0.48 * progress
                        latG = 2.1 * progress
                    } else {
                        brake = 0.0
                        let distPastApex = dist - 740
                        let fullThrottleThreshold = 25.0 + t2ExitThrottleDelay
                        throttle = distPastApex >= fullThrottleThreshold ? 0.92 : 0.40
                        rearSlip = distPastApex < 70 ? t2ExitWheelspin : 0.04
                        let exitProgress = distPastApex / 160.0
                        speed = 135 + exitProgress * (120 - t2ExitThrottleDelay * 0.5)
                        steer = 0.48 * (1.0 - exitProgress)
                        latG = 1.9 * (1.0 - exitProgress)
                    }
                }
                // Turn 3 High-Speed Sweeper (1100m - 1360m, apex at 1220m)
                else if dist >= 1100 && dist <= 1360 {
                    brake = dist < 1160 ? 0.25 : 0.0
                    throttle = dist < 1220 ? 0.65 : 0.95
                    speed = dist < 1220 ? 210 : 240
                    let index = Int(dist / stepMeters)
                    let oscillation: Float = (index % 2 == 0 ? 1.0 : -1.0) * t3SawtoothAmplitude
                    steer = -0.55 + oscillation
                    frontSlip = t3SawtoothAmplitude > 0.05 ? 0.19 : 0.06
                    latG = -2.6
                }

                let speedMps = max(20.0, speed / 3.6)
                elapsed += stepMeters / speedMps

                samples.append(CoachTelemetrySample(
                    lapDistanceMeters: dist,
                    elapsedSeconds: elapsed,
                    speedKph: speed,
                    throttle: throttle,
                    brake: brake,
                    steer: steer,
                    gear: speed < 120 ? 2 : (speed < 180 ? 4 : 7),
                    rearSlipRatio: rearSlip,
                    frontSlipAngle: frontSlip,
                    lateralG: latG,
                    longitudinalG: brake > 0 ? -brake * 3.5 : throttle * 1.1
                ))

                dist += stepMeters
            }

            return RecordedLap(
                lapNumber: lapNumber,
                gameId: gameId,
                lapTimeSeconds: lapTime,
                trackLengthMeters: trackLength,
                samples: samples,
                trackKey: "demo",
                trackName: "Demo Circuit"
            )
        }

        // Lays a closed track out from the reference lap's steering: heading turns with
        // |steer| (scaled to one full revolution) and the leftover gap is spread along the lap.
        func layOutTrack(_ lap: inout RecordedLap) {
            let turning = lap.samples.reduce(Float(0)) { $0 + abs($1.steer) }
            guard turning > 0 else { return }
            let k = 2 * Float.pi / turning
            var heading: Float = 0, x: Float = 0, z: Float = 0
            var points: [SIMD2<Float>] = []
            for sample in lap.samples {
                points.append(SIMD2(x, z))
                heading += abs(sample.steer) * k
                x += cos(heading) * stepMeters
                z += sin(heading) * stepMeters
            }
            let gap = SIMD2(x, z) - (points.first ?? .zero)
            for i in lap.samples.indices {
                let p = points[i] - gap * Float(i) / Float(points.count)
                lap.samples[i].worldX = p.x
                lap.samples[i].worldZ = p.y
            }
        }

        var pbLap = buildLap(
            lapNumber: 4,
            t1BrakeStart: 215,
            t2ExitThrottleDelay: 0,
            t2ExitWheelspin: 0.08,
            t3SawtoothAmplitude: 0.01,
            lapTime: 78.420
        )

        var currentLap = buildLap(
            lapNumber: 5,
            t1BrakeStart: 195,          // Braked 20m early into Turn 1
            t2ExitThrottleDelay: 20,    // Delayed full throttle pickup by 20m + rear wheelspin in Turn 2
            t2ExitWheelspin: 0.26,
            t3SawtoothAmplitude: 0.18,  // Mid-corner steering micro-corrections in Turn 3
            lapTime: 79.185
        )

        layOutTrack(&pbLap)
        for i in currentLap.samples.indices where i < pbLap.samples.count {
            currentLap.samples[i].worldX = pbLap.samples[i].worldX
            currentLap.samples[i].worldZ = pbLap.samples[i].worldZ
        }

        let report = compare(currentLap: currentLap, personalBestLap: pbLap)
        let briefing = RuleBasedCoachAdvisor().generateBriefing(from: report)
        return (pbLap, currentLap, report, briefing)
    }
}
