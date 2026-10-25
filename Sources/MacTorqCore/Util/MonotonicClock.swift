import Darwin

/// Monotonic nanosecond clock backed by `mach_absolute_time`.
public enum MonotonicClock {
    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    /// Current monotonic time in nanoseconds.
    @inline(__always)
    public static func nanoseconds() -> UInt64 {
        machToNanoseconds(mach_absolute_time())
    }

    /// Current monotonic time in seconds.
    @inline(__always)
    public static func seconds() -> Double {
        Double(nanoseconds()) / 1_000_000_000
    }

    @inline(__always)
    public static func machToNanoseconds(_ ticks: UInt64) -> UInt64 {
        let tb = timebase
        if tb.numer == tb.denom { return ticks }
        return ticks / UInt64(tb.denom) * UInt64(tb.numer)
            + (ticks % UInt64(tb.denom)) * UInt64(tb.numer) / UInt64(tb.denom)
    }

    @inline(__always)
    public static func nanosecondsToMach(_ ns: UInt64) -> UInt64 {
        let tb = timebase
        if tb.numer == tb.denom { return ns }
        return ns / UInt64(tb.numer) * UInt64(tb.denom)
            + (ns % UInt64(tb.numer)) * UInt64(tb.denom) / UInt64(tb.numer)
    }
}
