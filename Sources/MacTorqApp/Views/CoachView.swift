import Charts
import MacTorqCore
import SwiftUI

/// Driving Coach: records every lap from live telemetry, then shows where it was won and
/// lost on a track map and in traces against the best lap, with an AI engineer's debrief.
struct CoachView: View {
    @ObservedObject var coach: CoachViewModel
    /// Distance under the pointer on any chart, mirrored on the map and the readout.
    @StateObject private var cursor = ViewState<Double?>(nil)
    @StateObject private var selectedCorner = ViewState<Int?>(nil)
    @StateObject private var question = ViewState("")

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                LiveRecordingBar(live: coach.live)
                if let analysis = coach.analysis, let charts = coach.charts {
                    lapStrip(analysis)
                    summaryRow(analysis)
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 16) {
                            mapCard(analysis).frame(minWidth: 420)
                            engineerCard(analysis).frame(width: 360)
                        }
                        VStack(alignment: .leading, spacing: 16) {
                            mapCard(analysis)
                            engineerCard(analysis)
                        }
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 16) {
                            fixFirstCard(analysis)
                            strengthsCard(analysis).frame(width: 360)
                        }
                        VStack(alignment: .leading, spacing: 16) {
                            fixFirstCard(analysis)
                            strengthsCard(analysis)
                        }
                    }
                    chartsCard(analysis, charts)
                    cornersCard(analysis)
                } else {
                    emptyState
                }
            }
            .padding(20)
        }
    }

    // MARK: - Header

    private var header: some View {
        PageHeader(
            title: "Driving Coach",
            subtitle: coach.trackName.map { "\($0) · every lap is analysed against your best" }
                ?? "Drive a lap and the coach shows you where to find time",
            symbol: "figure.walk.motion"
        ) {
            HStack {
                Button {
                    selectedCorner.value = nil
                    coach.loadDemo()
                } label: {
                    Label("Demo Lap", systemImage: "play.circle")
                }
                if coach.analysis != nil && !coach.isDemo {
                    Menu {
                        Button("Delete Laps on This Track", role: .destructive) { coach.deleteTrackHistory() }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
            }
        }
    }

    // MARK: - Lap picker

    private func lapStrip(_ a: LapAnalysis) -> some View {
        let best = coach.bestLap?.id
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Laps").font(.headline)
                Text(coach.isDemo ? "Demo" : "\(coach.laps.count) saved on this track")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Menu {
                    Button("Best lap (automatic)") { coach.setReference(nil) }
                    Divider()
                    ForEach(coach.laps.reversed().filter { $0.id != a.current.id }) { lap in
                        Button("Lap \(lap.lapNumber) · \(RuleBasedCoachAdvisor.formatLapTime(lap.lapTimeSeconds))") {
                            coach.setReference(lap.id)
                        }
                    }
                } label: {
                    Label(a.reference.map { "Compared with lap \($0.lapNumber)" } ?? "Nothing to compare yet",
                          systemImage: "arrow.left.arrow.right")
                }
                .fixedSize()
                .disabled(coach.laps.count < 2)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(coach.laps.reversed()) { lap in
                        let selected = lap.id == a.current.id
                        Button {
                            selectedCorner.value = nil
                            coach.select(lap)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 4) {
                                    Text("Lap \(lap.lapNumber)").font(.caption.bold())
                                    if lap.id == best { Image(systemName: "star.fill").foregroundStyle(.yellow) }
                                    if !lap.isValid { Image(systemName: "xmark.octagon").foregroundStyle(Theme.critical) }
                                }
                                Text(RuleBasedCoachAdvisor.formatLapTime(lap.lapTimeSeconds))
                                    .font(.callout.monospacedDigit())
                                    .strikethrough(!lap.isValid)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(selected ? Theme.accent.opacity(0.22) : Theme.well,
                                        in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(selected ? Theme.accent : .clear, lineWidth: 1.5))
                        }
                        .buttonStyle(.plain)
                        .help(lap.invalidReason.map { "Invalid lap: \($0). Not used as your best." } ?? "Analyse this lap")
                    }
                }
            }
        }
        .card(accent: Theme.accent)
    }

    // MARK: - Summary

    private func summaryRow(_ a: LapAnalysis) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Lap \(a.current.lapNumber)\(a.current.isValid ? "" : " · invalid")")
                    .font(.caption.bold()).foregroundStyle(.secondary)
                Text(RuleBasedCoachAdvisor.formatLapTime(a.current.lapTimeSeconds))
                    .font(.system(size: 30, weight: .bold, design: .rounded).monospacedDigit())
                if let d = a.lapDeltaSeconds, let ref = a.reference {
                    Label(String(format: "%+.3f s vs lap %d", d, ref.lapNumber),
                          systemImage: d <= 0 ? "arrow.down.right" : "arrow.up.right")
                        .font(.callout.bold().monospacedDigit())
                        .foregroundStyle(d <= 0 ? Theme.good : Theme.critical)
                    if a.potentialGainSeconds > 0.01 {
                        Text(String(format: "%.2f s to gain in corners", a.potentialGainSeconds))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text("First lap here: next laps get compared to your best")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(accent: Theme.accent)

            VStack(spacing: 4) {
                Text(a.grade)
                    .font(.system(size: 34, weight: .heavy, design: .rounded))
                Text("Lap grade").font(.caption).foregroundStyle(.secondary)
                Text("\(Int(a.overallScore))/100").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
            .frame(width: 110)
            .card(accent: .purple)

            scoreCard("Braking", a.brakingScore, "Where and how hard you brake", "gauge.with.needle")
            scoreCard("Throttle", a.throttleScore, "Getting back on power out of corners", "bolt.fill")
            scoreCard("Steering", a.steeringScore, "Smooth hands, no sawing at the wheel", "steeringwheel")
        }
    }

    private func scoreCard(_ title: String, _ score: Float, _ hint: String, _ icon: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon).font(.caption.bold()).foregroundStyle(.secondary)
            Text("\(Int(score))").font(.title2.bold().monospacedDigit())
            ProgressView(value: Double(score), total: 100).tint(Theme.thisLap)
            Text(hint).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(accent: Theme.accent)
    }

    // MARK: - Track map

    private func mapCard(_ a: LapAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Track Map").font(.headline)
                Spacer()
                if a.hasReference {
                    legendSwatch(Theme.timeGained, "Faster than best")
                    legendSwatch(Color.gray, "Same")
                    legendSwatch(Theme.timeLost, "Slower")
                } else {
                    legendSwatch(Theme.thisLap.opacity(0.35), "Slow")
                    legendSwatch(Theme.thisLap, "Fast")
                }
            }
            if a.hasTrackMap {
                TrackMapView(
                    analysis: a,
                    cursorDistance: cursor.value,
                    selectedCorner: selectedCorner.value,
                    onSelectCorner: { selectedCorner.value = $0 == selectedCorner.value ? nil : $0 }
                )
                .frame(height: 380)
                Text("Click a corner number to zoom the graphs to it.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("This game didn't send the car's position, so there is no map for this lap. The graphs below still show everything.")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
            }
        }
        .card(accent: Theme.accent)
    }

    private func legendSwatch(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 14, height: 6)
            Text(text).font(.caption2).foregroundStyle(.secondary)
        }
    }

    // MARK: - AI engineer

    private func engineerCard(_ a: LapAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Race Engineer", systemImage: "brain.head.profile").font(.headline)
                Spacer()
                if coach.aiState == .thinking { ProgressView().controlSize(.small) }
            }
            switch coach.aiState {
            case .thinking:
                Text("Looking through your lap…").font(.callout).foregroundStyle(.secondary)
            case .done:
                Text(coach.aiText ?? "").font(.callout).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            case let .failed(message):
                Text(a.briefing.engineerNarrative).font(.callout)
                Text("AI engineer failed: \(message)").font(.caption).foregroundStyle(.secondary)
                Button("Try Again") { coach.requestDebrief() }
            case let .unavailable(reason):
                Text(a.briefing.summaryHeadline).font(.callout.bold())
                Text(a.insights.first.map { "Biggest gain: \($0.headline). \($0.recommendation)" } ?? a.briefing.engineerNarrative)
                    .font(.callout)
                Label(reason, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
            case .idle:
                EmptyView()
            }

            if coach.aiState == .done {
                Divider()
                HStack {
                    TextField("Ask about this lap, e.g. “How do I take Turn 3?”", text: $question.value)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(send)
                    Button("Ask", action: send)
                        .disabled(question.value.trimmingCharacters(in: .whitespaces).isEmpty || coach.answerState == .thinking)
                }
                switch coach.answerState {
                case .thinking: ProgressView().controlSize(.small)
                case .done: Text(coach.answer ?? "").font(.callout).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                case let .failed(m): Text(m).font(.caption).foregroundStyle(.secondary)
                default: EmptyView()
                }
                Text("Runs on this Mac with Apple Intelligence. Nothing leaves your computer.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(accent: .indigo)
    }

    private func send() {
        coach.ask(question.value)
        question.value = ""
    }

    // MARK: - Fix first / went well

    private func fixFirstCard(_ a: LapAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Fix These First").font(.headline)
            if a.insights.isEmpty {
                Label("Nothing big to fix. Keep stringing laps like this together.", systemImage: "checkmark.seal.fill")
                    .foregroundStyle(Theme.good)
            }
            ForEach(Array(a.insights.prefix(3).enumerated()), id: \.element.id) { index, insight in
                Button {
                    selectedCorner.value = insight.cornerNumber
                } label: {
                    HStack(alignment: .top, spacing: 12) {
                        Text("\(index + 1)")
                            .font(.title3.bold())
                            .frame(width: 30, height: 30)
                            .background(Theme.critical.opacity(0.15), in: Circle())
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(insight.headline).font(.subheadline.bold())
                                Spacer()
                                Text(String(format: "~%.2f s", insight.estimatedTimeLossSeconds))
                                    .font(.caption.bold().monospacedDigit()).foregroundStyle(.secondary)
                            }
                            Text(insight.recommendation).font(.callout)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(insight.metricSummary).font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .well()
                }
                .buttonStyle(.plain)
            }
            if a.insights.count > 3 {
                Text("+\(a.insights.count - 3) smaller things in the corner list below")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(accent: Theme.critical)
    }

    private func strengthsCard(_ a: LapAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("What You Did Well").font(.headline)
            ForEach(a.strengths, id: \.self) { s in
                Label(s, systemImage: "checkmark.circle.fill")
                    .font(.callout)
                    .labelStyle(TintedIconLabel(tint: Theme.good))
            }
            if a.strengths.isEmpty {
                Text("Keep going: clean laps unlock more here.").font(.callout).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(accent: Theme.good)
    }

    // MARK: - Charts

    private func chartsCard(_ a: LapAnalysis, _ c: CoachCharts) -> some View {
        let corner = selectedCorner.value.flatMap { n in a.corners.first { $0.cornerNumber == n } }
        let domain: ClosedRange<Double> = corner.map {
            max(c.domain.lowerBound, Double($0.startDistance) - 60)...min(c.domain.upperBound, Double($0.endDistance) + 60)
        } ?? c.domain
        let zone = corner.map { Double($0.startDistance)...Double($0.endDistance) }

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Telemetry").font(.headline)
                if let corner {
                    Text("Turn \(corner.cornerNumber)").font(.subheadline.bold()).foregroundStyle(Theme.accent)
                    Button("Show whole lap") { selectedCorner.value = nil }.controlSize(.small)
                }
                Spacer()
                legendSwatch(Theme.thisLap, "Lap \(a.current.lapNumber)")
                if let ref = a.reference { legendSwatch(Theme.referenceLap, "Lap \(ref.lapNumber) (best)") }
            }
            readout(a, c)

            if !c.delta.isEmpty {
                chartTitle("Gap to best", "Below the line you're ahead, above it you're behind. Where it climbs, you're losing time.")
                Chart {
                    ForEach(c.delta) { p in
                        AreaMark(x: .value("Distance", p.distance), yStart: .value("Zero", 0), yEnd: .value("Gap", min(0, p.value)))
                            .foregroundStyle(by: .value("Side", "Ahead"))
                    }
                    ForEach(c.delta) { p in
                        AreaMark(x: .value("Distance", p.distance), yStart: .value("Zero", 0), yEnd: .value("Gap", max(0, p.value)))
                            .foregroundStyle(by: .value("Side", "Behind"))
                    }
                    ForEach(c.delta) { p in
                        LineMark(x: .value("Distance", p.distance), y: .value("Gap (s)", p.value))
                            .foregroundStyle(Color.primary.opacity(0.75))
                            .lineStyle(StrokeStyle(lineWidth: 1.5))
                    }
                    RuleMark(y: .value("Zero", 0)).foregroundStyle(Color.secondary.opacity(0.5))
                    overlays(zone)
                }
                .chartForegroundStyleScale(["Ahead": Theme.timeGained.opacity(0.35), "Behind": Theme.timeLost.opacity(0.35)])
                .chartLegend(.hidden)
                .chartXScale(domain: domain)
                .chartYAxisLabel("seconds")
                .chartXSelection(value: $cursor.value)
                .frame(height: 130)
            }

            chartTitle("Speed", "Higher is faster. Dips are corners: the bottom of each dip is your minimum speed.")
            seriesChart(c.speed, domain: domain, zone: zone, unit: "km/h", height: 170)
            chartTitle("Throttle", "How far down the accelerator was, 0–100%.")
            seriesChart(c.throttle, domain: domain, zone: zone, unit: "%", height: 100, yDomain: 0...100)
            chartTitle("Brake", "How hard you braked. Start earlier than your best = time lost.")
            seriesChart(c.brake, domain: domain, zone: zone, unit: "%", height: 100, yDomain: 0...100)
            chartTitle("Steering", "Left is down, right is up. A smooth curve is good; zig-zags mean corrections.")
            seriesChart(c.steer, domain: domain, zone: zone, unit: "lock %", height: 100, yDomain: -100...100)
            Text("Distance from the start line (metres). Hover any graph to read values.")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .card(accent: Theme.accent)
    }

    @ChartContentBuilder
    private func overlays(_ zone: ClosedRange<Double>?) -> some ChartContent {
        if let zone {
            RectangleMark(xStart: .value("Start", zone.lowerBound), xEnd: .value("End", zone.upperBound))
                .foregroundStyle(Theme.accent.opacity(0.08))
        }
        if let x = cursor.value {
            RuleMark(x: .value("Distance", x)).foregroundStyle(Color.secondary.opacity(0.8))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
        }
    }

    private func chartTitle(_ title: String, _ hint: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.subheadline.bold())
            Text(hint).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.top, 4)
    }

    private func seriesChart(
        _ points: [CoachCharts.Point],
        domain: ClosedRange<Double>,
        zone: ClosedRange<Double>?,
        unit: String,
        height: CGFloat,
        yDomain: ClosedRange<Double>? = nil
    ) -> some View {
        Chart {
            ForEach(points) { p in
                LineMark(x: .value("Distance", p.distance), y: .value(unit, p.value))
                    .foregroundStyle(by: .value("Lap", p.series))
                    .lineStyle(StrokeStyle(lineWidth: 2))
            }
            overlays(zone)
        }
        .chartForegroundStyleScale([CoachCharts.thisLap: Theme.thisLap, CoachCharts.best: Theme.referenceLap])
        .chartLegend(.hidden)
        .chartXScale(domain: domain)
        .chartYScale(domain: yDomain ?? Self.span(points))
        .chartYAxisLabel(unit)
        .chartXSelection(value: $cursor.value)
        .frame(height: height)
    }

    private static func span(_ points: [CoachCharts.Point]) -> ClosedRange<Double> {
        let values = points.map(\.value)
        let lo = values.min() ?? 0, hi = values.max() ?? 1
        let pad = max(1, (hi - lo) * 0.08)
        return (lo - pad)...(hi + pad)
    }

    /// One line of values at the hovered distance, so nobody has to read values off an axis.
    private func readout(_ a: LapAnalysis, _ c: CoachCharts) -> some View {
        let d = cursor.value
        let cur = d.flatMap { c.sample(a.currentTrace, at: $0) }
        let ref = d.flatMap { c.sample(a.referenceTrace, at: $0) }
        let gap = d.flatMap { c.gap(at: $0) }
        return HStack(spacing: 16) {
            if let d, let cur {
                Text(String(format: "%.0f m", d)).bold()
                Text(String(format: "%.0f km/h", cur.speedKph)).foregroundStyle(Theme.thisLap)
                if let ref { Text(String(format: "best %.0f km/h", ref.speedKph)).foregroundStyle(Theme.referenceLap) }
                Text(String(format: "gear %d", cur.gear))
                Text(String(format: "throttle %.0f%%  brake %.0f%%", cur.throttle * 100, cur.brake * 100))
                if let gap { Text(String(format: "gap %+.2f s", gap)).bold() }
            } else {
                Text("Hover a graph to see the numbers at that point").foregroundStyle(.secondary)
            }
            Spacer()
        }
        .font(.caption.monospacedDigit())
        .padding(8)
        .well()
    }

    // MARK: - Corners

    private func cornersCard(_ a: LapAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Corner by Corner").font(.headline)
            ForEach(a.corners) { c in
                let selected = selectedCorner.value == c.cornerNumber
                Button {
                    selectedCorner.value = selected ? nil : c.cornerNumber
                } label: {
                    HStack(alignment: .top, spacing: 12) {
                        VerdictBadge(kind: c.kind, number: c.cornerNumber)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(c.headline).font(.subheadline.bold())
                            Text(c.advice).font(.callout).fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: 14) {
                                Text(String(format: "min speed %.0f km/h", c.minSpeedKph))
                                if let r = c.referenceMinSpeedKph { Text(String(format: "best %.0f km/h", r)) }
                                Text(String(format: "%.0f–%.0f m", c.startDistance, c.endDistance))
                            }
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let dt = c.timeDeltaSeconds {
                            Text(String(format: "%+.2f s", dt))
                                .font(.subheadline.bold().monospacedDigit())
                                .foregroundStyle(dt < -0.05 ? Theme.good : (dt > 0.05 ? Theme.critical : .secondary))
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .well()
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(selected ? Theme.accent : .clear, lineWidth: 1.5))
                }
                .buttonStyle(.plain)
            }
        }
        .card(accent: Theme.accent)
    }

    // MARK: - Empty

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("No laps yet", systemImage: "flag.checkered").font(.title3.bold())
            Text("Drive a full lap and it appears here on its own: the coach detects the track, saves every lap and compares it with your best one. Turn on telemetry in the game first:")
                .font(.callout)
            VStack(alignment: .leading, spacing: 8) {
                Label("F1 25: Settings › Telemetry Settings › UDP Telemetry On, port 20777, format 2025. A send rate of 60 Hz gives smoother graphs.", systemImage: "1.circle")
                Label("Assetto Corsa: lap timing comes from the game's shared memory; select Assetto Corsa as the telemetry game on the Dashboard.", systemImage: "2.circle")
                Label("BeamNG.drive sends no lap timing, so it can't be coached yet.", systemImage: "3.circle")
            }
            .font(.callout)
            Button("Try a Demo Lap") { coach.loadDemo() }.buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: 640, alignment: .leading)
        .card(accent: Theme.accent)
    }
}

// MARK: - Live recording bar

/// Shows what the recorder is doing; observes only the live status so it can tick
/// without redrawing the charts.
private struct LiveRecordingBar: View {
    @ObservedObject var live: CoachLiveStatus

    var body: some View {
        let s = live.status
        HStack(spacing: 12) {
            Circle().fill(color(s.phase)).frame(width: 9, height: 9)
            Text(title(s)).font(.callout.bold())
            if s.phase == .recording {
                ProgressView(value: s.progress).frame(maxWidth: 260)
                Text(String(format: "%@ · %.0f m", RuleBasedCoachAdvisor.formatLapTime(s.currentLapSeconds), s.lapDistanceMeters))
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                if s.lapInvalid {
                    Label("Invalid", systemImage: "xmark.octagon").font(.caption.bold()).foregroundStyle(Theme.critical)
                }
            }
            Spacer()
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .well(cornerRadius: 12)
    }

    private func title(_ s: LapRecorderStatus) -> String {
        let track = s.track?.displayName ?? "unknown track"
        switch s.phase {
        case .waitingForTelemetry: return "Waiting for telemetry from the game"
        case .noLapData: return "Telemetry is live, but this game sends no lap timing"
        case .paused: return "Paused · \(track)"
        case .waitingForLineCrossing: return "\(track) · recording starts when you cross the line"
        case .recording: return "Recording lap \(s.lapNumber) · \(track)"
        }
    }

    private func color(_ p: LapRecorderStatus.Phase) -> Color {
        switch p {
        case .recording: Theme.critical
        case .waitingForLineCrossing, .paused: Theme.waiting
        case .noLapData: Theme.waiting
        case .waitingForTelemetry: Theme.offline
        }
    }
}

// MARK: - Corner badge

private struct VerdictBadge: View {
    var kind: CornerVerdict.Kind
    var number: Int

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Text("\(number)")
                .font(.headline.monospacedDigit())
                .frame(width: 34, height: 34)
                .background(tint.opacity(0.18), in: Circle())
            Image(systemName: icon)
                .font(.caption.bold())
                .foregroundStyle(tint)
                .background(Circle().fill(Theme.surface).padding(-1))
        }
        .accessibilityLabel("Turn \(number), \(kind.rawValue)")
    }

    private var tint: Color {
        switch kind {
        case .strong: Theme.good
        case .solid: .secondary
        case .losing: Theme.critical
        }
    }

    private var icon: String {
        switch kind {
        case .strong: "arrow.up.circle.fill"
        case .solid: "equal.circle.fill"
        case .losing: "exclamationmark.circle.fill"
        }
    }
}

private struct TintedIconLabel: LabelStyle {
    var tint: Color
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            configuration.icon.foregroundStyle(tint)
            configuration.title
        }
    }
}

// MARK: - Track map

/// Top-down map of the lap, coloured by where time was gained or lost (or by speed when
/// there is nothing to compare with), with a numbered marker per corner.
struct TrackMapView: View {
    var analysis: LapAnalysis
    var cursorDistance: Double?
    var selectedCorner: Int?
    var onSelectCorner: (Int) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { geo in
            let fit = MapFit(points: analysis.map, size: geo.size)
            ZStack {
                Canvas { ctx, _ in draw(ctx, fit) }
                ForEach(analysis.corners) { c in
                    let p = fit.point(c.apexX, c.apexZ)
                    Button { onSelectCorner(c.cornerNumber) } label: {
                        Text("\(c.cornerNumber)")
                            .font(.caption.bold().monospacedDigit())
                            .foregroundStyle(.white)
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(badgeColor(c.kind)))
                            .overlay(Circle().stroke(selectedCorner == c.cornerNumber ? Color.primary : Color.white.opacity(0.9),
                                                     lineWidth: selectedCorner == c.cornerNumber ? 3 : 1.5))
                    }
                    .buttonStyle(.plain)
                    .help(c.headline)
                    .position(fit.offset(p, from: fit.centre, by: 18))
                }
            }
        }
    }

    private func badgeColor(_ k: CornerVerdict.Kind) -> Color {
        switch k {
        case .strong: Theme.good
        case .solid: Color.gray
        case .losing: Theme.critical
        }
    }

    private func draw(_ ctx: GraphicsContext, _ fit: MapFit) {
        let pts = analysis.map
        guard pts.count > 1 else { return }
        var outline = Path()
        outline.move(to: fit.point(pts[0].x, pts[0].z))
        for p in pts.dropFirst() { outline.addLine(to: fit.point(p.x, p.z)) }
        ctx.stroke(outline, with: .color(.primary.opacity(0.12)), style: StrokeStyle(lineWidth: 14, lineCap: .round, lineJoin: .round))

        let dark = scheme == .dark
        for i in 1..<pts.count {
            var seg = Path()
            seg.move(to: fit.point(pts[i - 1].x, pts[i - 1].z))
            seg.addLine(to: fit.point(pts[i].x, pts[i].z))
            let color = analysis.hasReference
                ? MapColor.diverging(pts[i].value, dark: dark)
                : MapColor.speed(pts[i].value, dark: dark)
            ctx.stroke(seg, with: .color(color), style: StrokeStyle(lineWidth: 6, lineCap: .round))
        }

        // Start/finish line and driving direction.
        let start = fit.point(pts[0].x, pts[0].z)
        ctx.fill(Path(ellipseIn: CGRect(x: start.x - 6, y: start.y - 6, width: 12, height: 12)), with: .color(.primary))
        ctx.draw(Text("Start").font(.caption2.bold()), at: CGPoint(x: start.x, y: start.y - 14))

        if let d = cursorDistance, let p = pts.min(by: { abs(Double($0.distance) - d) < abs(Double($1.distance) - d) }) {
            let c = fit.point(p.x, p.z)
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - 7, y: c.y - 7, width: 14, height: 14)), with: .color(.white))
            ctx.stroke(Path(ellipseIn: CGRect(x: c.x - 7, y: c.y - 7, width: 14, height: 14)), with: .color(.black), lineWidth: 2)
        }
    }
}

/// Scales world X/Z into the view, keeping the track's aspect ratio.
struct MapFit {
    let minX: Float, minZ: Float, scale: CGFloat, ox: CGFloat, oz: CGFloat
    let centre: CGPoint

    init(points: [TrackMapPoint], size: CGSize) {
        let xs = points.map(\.x), zs = points.map(\.z)
        let lo = SIMD2(xs.min() ?? 0, zs.min() ?? 0), hi = SIMD2(xs.max() ?? 1, zs.max() ?? 1)
        let w = CGFloat(max(1, hi.x - lo.x)), h = CGFloat(max(1, hi.y - lo.y))
        let pad: CGFloat = 30
        scale = min((size.width - pad * 2) / w, (size.height - pad * 2) / h)
        ox = (size.width - w * scale) / 2
        oz = (size.height - h * scale) / 2
        minX = lo.x; minZ = lo.y
        centre = CGPoint(x: size.width / 2, y: size.height / 2)
    }

    func point(_ x: Float, _ z: Float) -> CGPoint {
        CGPoint(x: ox + CGFloat(x - minX) * scale, y: oz + CGFloat(z - minZ) * scale)
    }

    /// Pushes a corner badge outward from the track centre so it sits beside the line.
    func offset(_ p: CGPoint, from c: CGPoint, by distance: CGFloat) -> CGPoint {
        let dx = p.x - c.x, dy = p.y - c.y
        let len = max(1, (dx * dx + dy * dy).squareRoot())
        return CGPoint(x: p.x + dx / len * distance, y: p.y + dy / len * distance)
    }
}

/// Colour ramps for the map. Diverging: blue (gained) - gray (same) - red (lost).
enum MapColor {
    typealias RGB = (r: Double, g: Double, b: Double)
    static func hex(_ v: UInt32) -> RGB { (Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255) }
    static func mix(_ a: RGB, _ b: RGB, _ t: Double) -> Color {
        Color(red: a.r + (b.r - a.r) * t, green: a.g + (b.g - a.g) * t, blue: a.b + (b.b - a.b) * t)
    }

    static func diverging(_ v: Float, dark: Bool) -> Color {
        let mid = hex(dark ? 0x5A5A56 : 0xB8B7B0)
        let t = Double(min(1, abs(v)))
        return v < 0
            ? mix(mid, hex(dark ? 0x3987E5 : 0x2A78D6), t)
            : mix(mid, hex(dark ? 0xE66767 : 0xE34948), t)
    }

    /// Sequential blue: light for slow, dark (or bright, in dark mode) for fast.
    static func speed(_ v: Float, dark: Bool) -> Color {
        dark ? mix(hex(0x184F95), hex(0x9EC5F4), Double(v)) : mix(hex(0x9EC5F4), hex(0x104281), Double(v))
    }
}

// MARK: - Chart data

/// Chart-ready series for one analysis, thinned to a 10 m grid.
struct CoachCharts {
    struct Point: Identifiable {
        let id: Int
        let distance: Double
        let value: Double
        let series: String
    }

    static let thisLap = "This lap"
    static let best = "Best"

    let speed: [Point]
    let throttle: [Point]
    let brake: [Point]
    let steer: [Point]
    let delta: [Point]
    let domain: ClosedRange<Double>
    private let firstDistance: Float
    private let deltaStart: Float
    private let deltaSeconds: [Float]

    init(_ a: LapAnalysis) {
        func series(_ value: (LapTracePoint) -> Float, scale: Double = 1) -> [Point] {
            var out: [Point] = []
            for (name, trace, base) in [(Self.thisLap, a.currentTrace, 0), (Self.best, a.referenceTrace, 1_000_000)] {
                for (i, p) in trace.enumerated() where i % 2 == 0 {
                    out.append(Point(id: base + i, distance: Double(p.distance), value: Double(value(p)) * scale, series: name))
                }
            }
            return out
        }
        speed = series(\.speedKph)
        throttle = series(\.throttle, scale: 100)
        brake = series(\.brake, scale: 100)
        steer = series(\.steer, scale: 100)
        delta = a.deltaTrace.enumerated().compactMap { i, p in
            i % 2 == 0 ? Point(id: i, distance: Double(p.distance), value: Double(p.seconds), series: "Gap") : nil
        }
        let lo = Double(a.currentTrace.first?.distance ?? 0)
        let hi = Double(max(a.currentTrace.last?.distance ?? 1, a.referenceTrace.last?.distance ?? 1))
        domain = lo...max(lo + 1, hi)
        firstDistance = a.currentTrace.first?.distance ?? 0
        deltaStart = a.deltaTrace.first?.distance ?? 0
        deltaSeconds = a.deltaTrace.map(\.seconds)
    }

    func sample(_ trace: [LapTracePoint], at d: Double) -> LapTracePoint? {
        guard let first = trace.first else { return nil }
        let i = Int(((Float(d) - first.distance) / 5).rounded())
        return trace.indices.contains(i) ? trace[i] : nil
    }

    func gap(at d: Double) -> Float? {
        let i = Int(((Float(d) - deltaStart) / 5).rounded())
        return deltaSeconds.indices.contains(i) ? deltaSeconds[i] : nil
    }
}
