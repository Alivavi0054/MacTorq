import Foundation

/// Fixed-capacity sample window for latency/jitter percentiles.
///
/// `record` is allocation-free so it can be called from the render thread.
public struct LatencyWindow: Sendable {
    private var samples: [Double]
    private var index = 0
    private var filled = 0
    public private(set) var maximum: Double = 0
    public private(set) var total: UInt64 = 0

    public init(capacity: Int = 2048) {
        samples = [Double](repeating: 0, count: max(1, capacity))
    }

    public mutating func record(_ value: Double) {
        samples[index] = value
        index = (index + 1) % samples.count
        filled = min(filled + 1, samples.count)
        if value > maximum { maximum = value }
        total &+= 1
    }

    public mutating func reset() {
        index = 0
        filled = 0
        maximum = 0
    }

    public var count: Int { filled }

    public func summary() -> LatencySummary {
        guard filled > 0 else { return LatencySummary() }
        let sorted = samples.prefix(filled).sorted()
        func pct(_ p: Double) -> Double {
            sorted[min(sorted.count - 1, Int((p * Double(sorted.count - 1)).rounded()))]
        }
        let mean = sorted.reduce(0, +) / Double(sorted.count)
        return LatencySummary(count: filled, mean: mean, p50: pct(0.5), p95: pct(0.95),
                              p99: pct(0.99), max: maximum)
    }
}

/// Percentile summary in the window's unit (milliseconds unless noted).
public struct LatencySummary: Sendable, Equatable, Codable {
    public var count = 0
    public var mean = 0.0
    public var p50 = 0.0
    public var p95 = 0.0
    public var p99 = 0.0
    public var max = 0.0

    public init(count: Int = 0, mean: Double = 0, p50: Double = 0, p95: Double = 0, p99: Double = 0, max: Double = 0) {
        self.count = count
        self.mean = mean
        self.p50 = p50
        self.p95 = p95
        self.p99 = p99
        self.max = max
    }

    public var compact: String {
        guard count > 0 else { return "n=0" }
        return String(format: "n=%d p50=%.3f p95=%.3f p99=%.3f max=%.3f", count, p50, p95, p99, max)
    }
}
