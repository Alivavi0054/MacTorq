import MacTorqCore
import SwiftUI

public struct LogViewerView: View {
    @ObservedObject public var vm: AppViewModel

    public init(vm: AppViewModel) {
        self.vm = vm
    }

    public var body: some View {
        let s = vm.snapshot
        VStack(alignment: .leading, spacing: 12) {
            // Real-time loop & UDP diagnostics header
            HStack(spacing: 18) {
                diagMetric("Loop Rate", String(format: "%.0f Hz", s.loopStats.rateHz))
                diagMetric("Period p50 / p99", String(format: "%.2f / %.2f ms", s.loopStats.period.p50, s.loopStats.period.p99))
                diagMetric("Work p99", String(format: "%.3f ms", s.loopStats.work.p99))
                diagMetric("Overruns", "\(s.loopStats.overruns)")
                diagMetric("Telemetry Pkts", "\(s.telemetryUDPStats.packets)")
                diagMetric("Bridge Pkts", "\(s.bridgeUDPStats.packets)")
                Spacer()
                Picker("Category", selection: $vm.selectedLogCategory) {
                    Text("All Categories").tag(LogCategory?.none)
                    ForEach(LogCategory.allCases, id: \.self) { c in
                        Text(c.rawValue.uppercased()).tag(LogCategory?.some(c))
                    }
                }
                .frame(width: 160)

                Button("Clear") {
                    vm.clearLogs()
                }
                .buttonStyle(.bordered)
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))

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
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .padding(16)
    }

    private func diagMetric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(.caption, design: .monospaced).bold())
        }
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
