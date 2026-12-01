import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Whether the AI race engineer can run on this Mac.
public enum CoachAIStatus: Equatable, Sendable {
    case available
    case unavailable(String)
}

/// Builds the facts the AI engineer is allowed to talk about. The analysis is the ground
/// truth; the model only turns it into plain coaching, so everything it may cite is here.
public enum CoachAIPrompt {
    public static let instructions = """
    You are a friendly, expert race engineer coaching a sim racer right after a lap.
    Use ONLY the telemetry facts you are given. Never invent numbers, corner names or track details.
    Talk to a beginner: short sentences, no jargon. If you use a racing term, explain it in a few words.
    Answer in plain text without markdown headings or tables.
    """

    public static let debriefRequest = """
    Debrief this lap in under 180 words, in this order:
    1. One sentence on how the lap went.
    2. "Fix first:" the two or three changes worth the most time. For each: the turn, what happened, and exactly what to do on the next lap.
    3. "Keep doing:" one thing that went well.
    """

    public static func facts(for a: LapAnalysis) -> String {
        var lines: [String] = []
        let track = a.current.trackName.isEmpty ? "unknown track" : a.current.trackName
        lines.append("Game: \(a.current.gameId). Track: \(track). Lap \(a.current.lapNumber): \(RuleBasedCoachAdvisor.formatLapTime(a.current.lapTimeSeconds))\(a.current.isValid ? "" : " (invalid: \(a.current.invalidReason ?? "flagged"))").")
        if let ref = a.reference, let d = a.lapDeltaSeconds {
            lines.append(String(format: "Compared with best lap %d: %@, gap %+.3f s. Time left on the table in corners: %.2f s.",
                                ref.lapNumber, RuleBasedCoachAdvisor.formatLapTime(ref.lapTimeSeconds), d, a.potentialGainSeconds))
        } else {
            lines.append("No earlier lap on this track to compare with; judge this lap on its own.")
        }
        lines.append(String(format: "Scores out of 100: braking %.0f, throttle on exit %.0f, steering smoothness %.0f. Grade %@.",
                            a.brakingScore, a.throttleScore, a.steeringScore, a.grade))
        lines.append("Corners:")
        for c in a.corners.prefix(14) {
            var line = String(format: "- Turn %d (%.0f m): min speed %.0f km/h", c.cornerNumber, c.apexDistance, c.minSpeedKph)
            if let ref = c.referenceMinSpeedKph { line += String(format: " vs best %.0f", ref) }
            if let dt = c.timeDeltaSeconds { line += String(format: ", %+.2f s vs best", dt) }
            lines.append(line + ".")
        }
        if !a.insights.isEmpty {
            lines.append("Problems found (biggest first):")
            for i in a.insights.prefix(6) {
                lines.append(String(format: "- %@ (%@, about %.2f s). %@", i.headline, i.metricSummary, i.estimatedTimeLossSeconds, i.recommendation))
            }
        }
        if !a.strengths.isEmpty {
            lines.append("Went well: " + a.strengths.prefix(4).joined(separator: "; ") + ".")
        }
        return lines.joined(separator: "\n")
    }
}

/// The AI race engineer: Apple's on-device language model, given the lap analysis as
/// facts. Runs offline with no account or key; the rule-based coach stays the fallback
/// on Macs without Apple Intelligence. A debrief opens a conversation that `ask` continues.
public final class CoachAIEngineer: @unchecked Sendable {
    private var session: AnyObject?

    public init() {}

    public static var status: CoachAIStatus {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return .available
            case .unavailable(.appleIntelligenceNotEnabled):
                return .unavailable("Turn on Apple Intelligence in System Settings to get AI coaching.")
            case .unavailable(.modelNotReady):
                return .unavailable("Apple Intelligence is still downloading its model. Try again in a few minutes.")
            case .unavailable(.deviceNotEligible):
                return .unavailable("This Mac can't run Apple Intelligence, so the built-in coach is used instead.")
            case .unavailable:
                return .unavailable("Apple Intelligence isn't available right now.")
            }
        }
        #endif
        return .unavailable("AI coaching needs macOS 26 or later with Apple Intelligence.")
    }

    /// Starts a new conversation about `analysis` and returns the debrief.
    public func debrief(_ analysis: LapAnalysis) async throws -> String {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            let s = LanguageModelSession(instructions: CoachAIPrompt.instructions + "\n\nLap telemetry facts:\n" + CoachAIPrompt.facts(for: analysis))
            session = s
            return try await s.respond(to: CoachAIPrompt.debriefRequest).content
        }
        #endif
        throw CocoaError(.featureUnsupported)
    }

    /// Follow-up question about the lap last debriefed.
    public func ask(_ question: String) async throws -> String {
        #if canImport(FoundationModels)
        if #available(macOS 26, *), let s = session as? LanguageModelSession {
            return try await s.respond(to: question + "\nAnswer in under 120 words using only the lap facts.").content
        }
        #endif
        throw CocoaError(.featureUnsupported)
    }
}
