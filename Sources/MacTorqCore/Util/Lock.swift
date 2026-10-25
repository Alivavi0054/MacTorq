import os

/// A small value-protecting lock built on `OSAllocatedUnfairLock` (macOS 13+).
///
/// Used instead of actors on the force-feedback hot path: the real-time render
/// thread must never suspend or hop executors.
public final class Locked<Value: Sendable>: @unchecked Sendable {
    private let lock: OSAllocatedUnfairLock<Value>

    public init(_ value: Value) {
        lock = OSAllocatedUnfairLock(initialState: value)
    }

    @inlinable
    public var value: Value {
        get { withLock { $0 } }
    }

    public func set(_ newValue: Value) {
        lock.withLock { $0 = newValue }
    }

    /// Runs `body` synchronously while holding the lock. The closure never escapes, so it
    /// need not be `@Sendable` (it may capture local `var`s of the caller).
    @discardableResult
    public func withLock<R>(_ body: (inout Value) throws -> R) rethrows -> R {
        try lock.withLockUnchecked(body)
    }
}
