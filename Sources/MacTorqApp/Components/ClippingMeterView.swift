import MacTorqCore
import SwiftUI

public struct ClippingMeterView: View {
    public let snapshot: FFBEngineSnapshot
    public let onReset: () -> Void

    public init(snapshot: FFBEngineSnapshot, onReset: @escaping () -> Void) {
        self.snapshot = snapshot
        self.onReset = onReset
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Live FFB Torque & Clipping Meter", systemImage: "waveform.path.ecg")
                    .font(.headline)
                Spacer()
                if snapshot.clipped || snapshot.clipLevel > 0.25 {
                    Text("CLIPPING")
                        .font(.caption.bold())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Color.red.opacity(0.85))
                        .foregroundStyle(.white)
                        .clipShape(Capsule())
                } else {
                    Text("HEADROOM OK")
                        .font(.caption.bold())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Color.green.opacity(0.2))
                        .foregroundStyle(.green)
                        .clipShape(Capsule())
                }
                Button("Reset Peak", action: onReset)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }

            // Bidirectional Torque Bar with Soft-Knee & Hard Ceiling Markers
            GeometryReader { geo in
                let w = geo.size.width
                let h = geo.size.height
                let mid = w * 0.5
                let ceiling = clamp(snapshot.activePreset.output.torqueCeiling, 0.05, 1.0)
                let knee = ceiling * clamp(snapshot.activePreset.output.softKnee, 0.5, 1.0)
                let outFrac = clamp(snapshot.outputTorque, -1.0, 1.0)
                let barWidth = abs(outFrac) * mid

                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.secondary.opacity(0.15))

                    // Soft-knee markers
                    Rectangle()
                        .fill(Color.yellow.opacity(0.5))
                        .frame(width: 2, height: h)
                        .offset(x: mid + knee * mid)
                    Rectangle()
                        .fill(Color.yellow.opacity(0.5))
                        .frame(width: 2, height: h)
                        .offset(x: mid - knee * mid)

                    // Hard ceiling markers
                    Rectangle()
                        .fill(Color.red.opacity(0.8))
                        .frame(width: 2, height: h)
                        .offset(x: mid + ceiling * mid)
                    Rectangle()
                        .fill(Color.red.opacity(0.8))
                        .frame(width: 2, height: h)
                        .offset(x: mid - ceiling * mid)

                    // Active output bar
                    RoundedRectangle(cornerRadius: 4)
                        .fill(barColor(abs(outFrac), knee: knee, ceiling: ceiling))
                        .frame(width: max(2, barWidth), height: h - 6)
                        .offset(x: outFrac >= 0 ? mid : mid - barWidth)

                    // Center zero tick
                    Rectangle()
                        .fill(Color.primary.opacity(0.6))
                        .frame(width: 2, height: h)
                        .offset(x: mid - 1)
                }
            }
            .frame(height: 24)

            HStack(spacing: 18) {
                metricPill("Output", String(format: "%+.0f%% (%+.2f Nm)", snapshot.outputTorque * 100, snapshot.outputTorqueNm))
                metricPill("Requested", String(format: "%+.0f%%", snapshot.requestedTorque * 100))
                metricPill("Peak Hold", String(format: "%.0f%%", snapshot.peakTorque * 100))
                metricPill("Clip Ratio", String(format: "%.2f%%", snapshot.clipRatio * 100))
                metricPill("Ceiling", String(format: "%.0f%%", snapshot.activePreset.output.torqueCeiling * 100))
            }

            // Rolling Oscilloscope Canvas
            Canvas { ctx, size in
                let midY = size.height * 0.5
                let ceiling = clamp(snapshot.activePreset.output.torqueCeiling, 0.05, 1.0)
                let ceilYTop = midY - CGFloat(ceiling) * (midY - 4)
                let ceilYBot = midY + CGFloat(ceiling) * (midY - 4)

                // Zero line
                var zeroLine = Path()
                zeroLine.move(to: CGPoint(x: 0, y: midY))
                zeroLine.addLine(to: CGPoint(x: size.width, y: midY))
                ctx.stroke(zeroLine, with: .color(.secondary.opacity(0.3)), lineWidth: 1)

                // Ceiling lines
                var ceilPath = Path()
                ceilPath.move(to: CGPoint(x: 0, y: ceilYTop))
                ceilPath.addLine(to: CGPoint(x: size.width, y: ceilYTop))
                ceilPath.move(to: CGPoint(x: 0, y: ceilYBot))
                ceilPath.addLine(to: CGPoint(x: size.width, y: ceilYBot))
                ctx.stroke(ceilPath, with: .color(.red.opacity(0.35)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))

                let samples = snapshot.history
                guard samples.count > 1 else { return }
                let stepX = size.width / CGFloat(max(1, FFBEngine.historyCapacity - 1))

                // Requested torque (faint orange)
                var reqPath = Path()
                for (idx, s) in samples.enumerated() {
                    let x = CGFloat(idx) * stepX
                    let y = midY - CGFloat(clamp(s.requestedTorque, -1.2, 1.2)) * (midY - 4)
                    if idx == 0 { reqPath.move(to: CGPoint(x: x, y: y)) }
                    else { reqPath.addLine(to: CGPoint(x: x, y: y)) }
                }
                ctx.stroke(reqPath, with: .color(.orange.opacity(0.5)), lineWidth: 1.2)

                // Output torque (bright cyan)
                var outPath = Path()
                for (idx, s) in samples.enumerated() {
                    let x = CGFloat(idx) * stepX
                    let y = midY - CGFloat(clamp(s.outputTorque, -1.0, 1.0)) * (midY - 4)
                    if idx == 0 { outPath.move(to: CGPoint(x: x, y: y)) }
                    else { outPath.addLine(to: CGPoint(x: x, y: y)) }
                }
                ctx.stroke(outPath, with: .color(.cyan), lineWidth: 2.0)
            }
            .frame(height: 110)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.25)))
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private func barColor(_ mag: Double, knee: Double, ceiling: Double) -> Color {
        if mag >= ceiling - 0.005 { return .red }
        if mag >= knee { return .orange }
        return .cyan
    }

    private func metricPill(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(.caption, design: .monospaced).bold())
        }
    }
}
