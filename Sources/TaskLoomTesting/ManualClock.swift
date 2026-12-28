import Foundation
import Synchronization

/// A clock advanced explicitly by tests. Advancing resumes currently due sleepers;
/// use `waitUntilSleeping(count:)` before advancing to synchronize with new work.
public final class ManualClock: Clock, Sendable {
    /// A point on the timeline of a ``ManualClock``.
    public struct Instant: InstantProtocol, Sendable {
        /// The time between the start of the clock and this instant.
        public let offset: Swift.Duration

        /// Creates an instant at `offset` from the start of the clock. The default is the start itself.
        public init(offset: Swift.Duration = .zero) {
            self.offset = offset
        }

        /// Returns the instant `duration` after this one, or before it when `duration` is negative.
        public func advanced(by duration: Swift.Duration) -> Self {
            Self(offset: offset + duration)
        }

        /// Returns the time from this instant to `other`, which is negative when `other` is earlier.
        public func duration(to other: Self) -> Swift.Duration {
            other.offset - offset
        }

        /// Returns whether `lhs` is earlier than `rhs`.
        public static func < (lhs: Self, rhs: Self) -> Bool {
            lhs.offset < rhs.offset
        }
    }

    private struct Sleeper: Sendable {
        let deadline: Instant
        /// The order of registration, which decides between equal deadlines.
        let sequence: UInt64
        let continuation: CheckedContinuation<Void, any Error>
    }

    private struct Observer: Sendable {
        let count: Int
        let continuation: CheckedContinuation<Void, any Error>
    }

    private struct State: Sendable {
        var now = Instant()
        var sleepers: [UUID: Sleeper] = [:]
        var nextSequence: UInt64 = 0
        var observers: [UUID: Observer] = [:]
    }

    /// Continuations are always resumed after this lock is released. The runtime calls cancellation handlers while
    /// holding a task's internal lock, and resuming takes that same lock, so resuming under `state` can deadlock.
    private let state = Mutex(State())

    /// Creates a clock at offset zero with no sleepers.
    public init() {}

    /// The current instant. It changes only when you call ``advance(by:)``.
    public var now: Instant {
        state.withLock { $0.now }
    }

    /// One nanosecond.
    public var minimumResolution: Swift.Duration {
        .nanoseconds(1)
    }

    /// The number of sleeps currently suspended on the clock. A sleep leaves the count when it is
    /// resumed by ``advance(by:)`` or cancelled.
    public var sleepingCount: Int {
        state.withLock { $0.sleepers.count }
    }

    /// Suspends until ``advance(by:)`` moves ``now`` to `deadline` or later. Returns without suspending
    /// when `deadline` is not after ``now``.
    ///
    /// - Parameters:
    ///   - deadline: The instant at which to resume.
    ///   - tolerance: Ignored.
    /// - Throws: `CancellationError` if the task is cancelled before the sleep returns.
    public func sleep(until deadline: Instant, tolerance: Swift.Duration? = nil) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                var immediate: Result<Void, any Error>?
                var ready: [UUID: Observer] = [:]
                state.withLock { state in
                    if Task.isCancelled {
                        immediate = .failure(CancellationError())
                    } else if deadline <= state.now {
                        immediate = .success(())
                    } else {
                        state.sleepers[id] = Sleeper(deadline: deadline, sequence: state.nextSequence, continuation: continuation)
                        state.nextSequence += 1
                        ready = state.observers.filter { $0.value.count <= state.sleepers.count }
                        for key in ready.keys {
                            state.observers.removeValue(forKey: key)
                        }
                    }
                }
                if let immediate {
                    continuation.resume(with: immediate)
                }
                for observer in ready.values {
                    observer.continuation.resume()
                }
            }
        } onCancel: {
            let sleeper = self.state.withLock { $0.sleepers.removeValue(forKey: id) }
            sleeper?.continuation.resume(throwing: CancellationError())
        }
        try Task.checkCancellation()
    }

    /// Advances monotonically and resumes sleepers whose deadlines have passed, earliest deadline first.
    /// Sleepers with equal deadlines resume in the order they started sleeping.
    /// Does not wait for resumed tasks to finish or register their next sleep.
    ///
    /// Resuming a task only makes it ready to run, and the scheduler may run resumed tasks in another order.
    /// A test that needs a strict order must advance to one deadline at a time and wait for each result.
    public func advance(by duration: Swift.Duration) {
        precondition(duration >= .zero, "A clock cannot advance backwards")
        let ready = state.withLock { state in
            state.now = state.now.advanced(by: duration)
            let ready = state.sleepers.filter { $0.value.deadline <= state.now }
            for key in ready.keys {
                state.sleepers.removeValue(forKey: key)
            }
            return ready.values.sorted { ($0.deadline, $0.sequence) < ($1.deadline, $1.sequence) }
        }
        for sleeper in ready {
            sleeper.continuation.resume()
        }
    }

    /// Suspends until at least `count` sleeps are registered. Supports cancellation.
    public func waitUntilSleeping(count: Int = 1) async throws {
        precondition(count >= 0, "Sleeper count must be nonnegative")
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                var immediate: Result<Void, any Error>?
                state.withLock { state in
                    if Task.isCancelled {
                        immediate = .failure(CancellationError())
                    } else if state.sleepers.count >= count {
                        immediate = .success(())
                    } else {
                        state.observers[id] = Observer(count: count, continuation: continuation)
                    }
                }
                if let immediate {
                    continuation.resume(with: immediate)
                }
            }
        } onCancel: {
            let observer = self.state.withLock { $0.observers.removeValue(forKey: id) }
            observer?.continuation.resume(throwing: CancellationError())
        }
        try Task.checkCancellation()
    }
}
