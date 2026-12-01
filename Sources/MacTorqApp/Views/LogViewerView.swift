import MacTorqCore
import SwiftUI

public struct LogViewerView: View {
    @ObservedObject public var vm: AppViewModel

    public init(vm: AppViewModel) {
        self.vm = vm
    }

    public var body: some View {
        let s = vm.snapshot
        VStack(alignment: .leading, spacing: 14) {
            PageHeader(
                title: "Diagnostics",
                subtitle: "Engine timing, network traffic and the live event log.",
                symbol: "terminal"
            ) {
                Picker("Category", selection: $vm.selectedLogCategory) {
                    Text("All Categories").tag(LogCategory?.none)
                    ForEach(LogCategory.allCases, id: \.self) { c in
                        Text(c.rawValue.capitalized).tag(LogCategory?.some(c))
                    }
                }
                .labelsHidden()
                .frame(width: 150)

                Button("Clear") {
                    vm.clearLogs()
                }
                .buttonStyle(.bordered)
            }

            HStack(spacing: 12) {
                diagMetric("Loop rate", String(format: "%.0f Hz", s.loopStats.rateHz))
                diagMetric("Period p50 / p99", String(format: "%.2f / %.2f ms", s.loopStats.period.p50, s.loopStats.period.p99))
                diagMetric("Work p99", String(format: "%.3f ms", s.loopStats.work.p99))
                diagMetric("Overruns", "\(s.loopStats.overruns)")
                diagMetric("Telemetry packets", "\(s.telemetryUDPStats.packets)")
                diagMetric("Bridge packets", "\(s.bridgeUDPStats.packets)")
            }

            List(vm.filteredLogs.reversed()) { entry in
                HStack(alignment: .top, spacing: 10) {
                    Text(entry.level.label)
                        .font(.system(.caption2, design: .monospaced).bold())
                        .foregroundStyle(color(for: entry.level))
                        .frame(width: 52, alignment: .leading)
                    Text(entry.category.rawValue.uppercased())
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(width: 78, alignment: .leading)
                    Text(entry.message)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                }
                .padding(.vertical, 2)
            }
            .scrollContentBackground(.hidden)
            .well(cornerRadius: 12)
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .padding(20)
    }

    private func diagMetric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.system(.callout, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(accent: Theme.accent)
    }

    private func color(for level: LogLevel) -> Color {
        switch level {
        case .debug: .secondary
        case .info: .cyan
        case .notice: .green
        case .warning: .orange
        case .error: .red
        }
    }
}
