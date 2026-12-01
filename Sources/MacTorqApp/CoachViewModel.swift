import Combine
import Foundation
import MacTorqCore

/// Live recorder status, published on its own so the progress line can tick at 5 Hz
/// without redrawing the coach's charts.
@MainActor
final class CoachLiveStatus: ObservableObject {
    @Published var status = LapRecorderStatus()
}

/// State behind the Driving Coach tab: records laps from live telemetry, keeps them per
/// track on disk, analyses the selected lap against the best one, and asks the on-device
/// AI engineer to explain it.
@MainActor
final class CoachViewModel: ObservableObject {
    enum AIState: Equatable {
        case idle, thinking, done, failed(String), unavailable(String)
    }

    let live = CoachLiveStatus()
    /// Laps on the track being shown, oldest first.
    @Published private(set) var laps: [RecordedLap] = []
    @Published private(set) var analysis: LapAnalysis?
    /// Chart series for `analysis`, built once per lap rather than on every redraw.
    @Published private(set) var charts: CoachCharts?
    /// nil compares against the best valid lap.
    @Published private(set) var referenceChoice: UUID?
    @Published private(set) var aiText: String?
    @Published private(set) var aiState: AIState = .idle
    @Published private(set) var answer: String?
    @Published private(set) var answerState: AIState = .idle
    @Published private(set) var isDemo = false

    private let store: LapStore
    private let feed = LiveLapFeed()
    private let ai = CoachAIEngineer()
    private var aiGeneration = 0

    init(engine: FFBEngine, store: LapStore = LapStore()) {
        self.store = store
        laps = store.mostRecentTrackLaps()
        if let last = laps.last { analyze(last) }

        feed.start(
            telemetry: engine.telemetryState,
            game: { [engine] in engine.activeGame },
            onUpdate: { [weak self] status, lap in
                Task { @MainActor in self?.handle(status, lap) }
            }
        )
    }

    var trackName: String? {
        live.status.track?.displayName ?? analysis.map { $0.current.trackName }.flatMap { $0.isEmpty ? nil : $0 }
    }

    var bestLap: RecordedLap? { LapStore.best(in: laps) }

    private func handle(_ status: LapRecorderStatus, _ lap: RecordedLap?) {
        if live.status != status { live.status = status }
        guard let lap else { return }
        do {
            try store.save(lap)
        } catch {
            logWarning(.coach, "Could not save lap \(lap.lapNumber): \(error.localizedDescription)")
        }
        if isDemo || laps.last?.referenceKey != lap.referenceKey {
            isDemo = false
            laps = store.laps(forReferenceKey: lap.referenceKey)
            referenceChoice = nil
        }
        if !laps.contains(where: { $0.id == lap.id }) { laps.append(lap) }
        logInfo(.coach, "Recorded lap \(lap.lapNumber) on \(lap.trackName): \(RuleBasedCoachAdvisor.formatLapTime(lap.lapTimeSeconds))\(lap.isValid ? "" : " (invalid)")")
        analyze(lap)
    }

    func select(_ lap: RecordedLap) {
        analyze(lap)
    }

    func setReference(_ id: UUID?) {
        referenceChoice = id
        if let current = analysis?.current { analyze(current) }
    }

    func loadDemo() {
        let demo = DrivingCoachSession.makeDemoComparison()
        isDemo = true
        laps = [demo.personalBest, demo.currentLap]
        referenceChoice = nil
        analyze(demo.currentLap)
    }

    func deleteTrackHistory() {
        guard let key = analysis?.current.referenceKey, !isDemo else { return }
        store.deleteAll(forReferenceKey: key)
        laps = []
        analysis = nil
        charts = nil
        aiText = nil
        aiState = .idle
    }

    private func analyze(_ lap: RecordedLap) {
        let reference = referenceChoice.flatMap { id in laps.first { $0.id == id && $0.id != lap.id } }
            ?? LapStore.best(in: laps, excluding: lap.id)
        let result = LapAnalyzer.analyze(current: lap, reference: reference)
        analysis = result
        charts = CoachCharts(result)
        answer = nil
        answerState = .idle
        requestDebrief()
    }

    func requestDebrief() {
        guard let analysis else { return }
        aiGeneration += 1
        let generation = aiGeneration
        aiText = nil
        if case let .unavailable(reason) = CoachAIEngineer.status {
            aiState = .unavailable(reason)
            return
        }
        aiState = .thinking
        Task { [ai] in
            do {
                let text = try await ai.debrief(analysis)
                guard generation == self.aiGeneration else { return }
                self.aiText = text
                self.aiState = .done
            } catch {
                guard generation == self.aiGeneration else { return }
                self.aiState = .failed(error.localizedDescription)
            }
        }
    }

    func ask(_ question: String) {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, aiState == .done, answerState != .thinking else { return }
        let generation = aiGeneration
        answerState = .thinking
        answer = nil
        Task { [ai] in
            do {
                let text = try await ai.ask(q)
                guard generation == self.aiGeneration else { return }
                self.answer = text
                self.answerState = .done
            } catch {
                guard generation == self.aiGeneration else { return }
                self.answerState = .failed(error.localizedDescription)
            }
        }
    }
}
