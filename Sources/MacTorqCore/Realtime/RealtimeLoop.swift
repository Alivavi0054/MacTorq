import Darwin
import Foundation

/// Statistics published by a `RealtimeLoop`.
public struct RealtimeLoopStats: Sendable, Equatable {
    /// Achieved tick period, milliseconds.
    public var period = LatencySummary()
    /// Time spent inside the tick body, milliseconds.
    public var work = LatencySummary()
    /// Ticks whose start was more than 2x the nominal period late.
    public var overruns: UInt64 = 0
    public var ticks: UInt64 = 0
    public var timeConstraintActive = false
    public var rateHz: Double = 0
}

/// A dedicated thread that runs a closure at a fixed rate with Mach
/// time-constraint scheduling and absolute-deadline sleeping (`mach_wait_until`),
/// which keeps jitter well below a millisecond on Apple Silicon.
///
/// The tick body runs on the loop thread; it must not block, allocate heavily,
/// or log. Use `stats()` from another thread to read timing statistics.
public final class RealtimeLoop: @unchecked Sendable {
    public typealias Tick = (_ now: UInt64, _ dt: Double) -> Void

    public let name: String
    public let rateHz: Double
    private let tick: Tick
    private let running = Locked(false)
    private let statsBox = Locked(RealtimeLoopStats())
    private var thread: Thread?
    private let finished = DispatchSemaphore(value: 0)
    private var activity: NSObjectProtocol?

    /// - Parameters:
    ///   - rateHz: Tick frequency (clamped to 50...2000 Hz).
    ///   - tick: Called every period with the monotonic time (ns) and elapsed seconds since the last tick.
    public init(name: String, rateHz: Double, tick: @escaping Tick) {
        self.name = name
        self.rateHz = min(2000, max(50, rateHz))
        self.tick = tick
    }

    public var isRunning: Bool { running.value }

    public func start() {
        guard !running.withLock({ r -> Bool in
            if r { return true }
            r = true
            return false
        }) else { return }
        // Prevent App Nap and timer coalescing from throttling the FFB loop.
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .latencyCritical, .idleSystemSleepDisabled],
            reason: "MacTorq force-feedback rendering")
        let t = Thread { [weak self] in self?.run() }
        t.name = name
        t.qualityOfService = .userInteractive
        t.stackSize = 1 << 20
        thread = t
        t.start()
    }

    /// Stops the loop and waits (up to 1s) for the thread to exit.
    public func stop() {
        let wasRunning = running.withLock { r -> Bool in
            let w = r
            r = false
            return w
        }
        guard wasRunning else { return }
        _ = finished.wait(timeout: .now() + 1)
        thread = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    public func stats() -> RealtimeLoopStats { statsBox.value }

    private func run() {
        defer { finished.signal() }
        let periodNs = UInt64(1_000_000_000 / rateHz)
        let tcActive = Self.applyTimeConstraintPolicy(periodNs: periodNs)
        var periodWindow = LatencyWindow(capacity: 4096)
        var workWindow = LatencyWindow(capacity: 4096)
        var overruns: UInt64 = 0
        var ticks: UInt64 = 0
        let periodMach = MonotonicClock.nanosecondsToMach(periodNs)
        var deadline = mach_absolute_time() + periodMach
        var last = MonotonicClock.nanoseconds()
        var lastPublish = last

        while running.value {
            mach_wait_until(deadline)
            let now = MonotonicClock.nanoseconds()
            let dtNs = now &- last
            last = now
            let dt = min(0.05, Double(dtNs) / 1_000_000_000)
            tick(now, dt)
            let end = MonotonicClock.nanoseconds()
            ticks &+= 1
            periodWindow.record(Double(dtNs) / 1_000_000)
            workWindow.record(Double(end &- now) / 1_000_000)
            if dtNs > periodNs * 2 { overruns &+= 1 }

            deadline &+= periodMach
            let machNow = mach_absolute_time()
            if deadline < machNow {
                // We fell behind (e.g. system stall). Re-anchor instead of bursting ticks.
                deadline = machNow + periodMach
            }
            if end &- lastPublish > 250_000_000 {
                lastPublish = end
                let snapshot = RealtimeLoopStats(period: periodWindow.summary(), work: workWindow.summary(),
                                                 overruns: overruns, ticks: ticks,
                                                 timeConstraintActive: tcActive, rateHz: rateHz)
                statsBox.set(snapshot)
            }
        }
    }

    /// Promotes the calling thread to the Mach real-time band.
    /// Returns `true` when the kernel accepted the policy.
    @discardableResult
    public static func applyTimeConstraintPolicy(periodNs: UInt64) -> Bool {
        let period = UInt32(clamping: MonotonicClock.nanosecondsToMach(periodNs))
        var policy = thread_time_constraint_policy_data_t(
            period: period,
            computation: UInt32(clamping: MonotonicClock.nanosecondsToMach(min(periodNs / 4, 500_000))),
            constraint: UInt32(clamping: MonotonicClock.nanosecondsToMach(periodNs / 2)),
            preemptible: 1)
        let count = mach_msg_type_number_t(
            MemoryLayout<thread_time_constraint_policy_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &policy) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                thread_policy_set(pthread_mach_thread_np(pthread_self()),
                                  thread_policy_flavor_t(THREAD_TIME_CONSTRAINT_POLICY), $0, count)
            }
        }
        return result == KERN_SUCCESS
    }
}
