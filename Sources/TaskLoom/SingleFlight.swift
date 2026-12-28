import Foundation
import Synchronization

/// The flight whose operation the current task is running inside.
/// Declared outside `SingleFlight` because generic types cannot have static stored properties.
private enum RunningFlight {
    @TaskLocal static var id: UUID?
}

/// Deduplicates concurrent work by key so callers share one in-progress execution.
///
/// The first caller for a key starts a *flight*; callers that arrive while it is
/// running wait for the same result instead of running their own operation.
///
/// ```swift
/// let profiles = SingleFlight<User.ID, Profile>()
///
/// let profile = try await profiles.run(key: userID) {
///     try await api.fetchProfile(userID)
/// }
/// ```
///
/// When the flight finishes, every caller still waiting receives the same value
/// or the same error and the key is cleared. Nothing is cached: the next call
/// for that key starts a new flight. Different keys run independently.
///
/// ## Flights that wait for each other
///
/// An operation may call ``run(key:_:)`` for another key, and then waits for that flight. Flights must
/// not wait for each other in a cycle: an operation that runs its own key, or two operations that run
/// each other's keys, would never finish. A call that would complete such a cycle stops with a
/// precondition failure. A cycle that passes through more than one `SingleFlight` is not detected
/// and never finishes, so do not nest two instances in both orders.
///
/// Unstructured tasks created inside an operation count as part of it, because they inherit its
/// task-local values. A call from such a task is treated as if the operation waited for it; use
/// `Task.detached` if one must join a flight that waits for the operation.
public actor SingleFlight<Key: Hashable & Sendable, Value: Sendable> {
    /// Set as soon as a call is cancelled. Its waiter is removed only when the actor gets to it.
    private final class Cancellation: Sendable {
        let isRequested = Atomic(false)
    }

    private struct Waiter {
        let continuation: CheckedContinuation<Value, any Error>
        let cancellation: Cancellation
        /// The flight whose operation made the call, which waits for as long as this waiter does.
        let callingFlightID: UUID?
    }

    private struct Flight {
        let id: UUID
        let task: Task<Void, Never>
        var waiters: [UUID: Waiter]
    }

    private var flights: [Key: Flight] = [:]

    /// Creates an instance with no flights in progress.
    public init() {}

    /// Returns the result of the flight for `key`, starting one with `operation` if none is running.
    ///
    /// If a flight for `key` is already running, `operation` is not called and this
    /// caller waits for that flight's value or error.
    ///
    /// A flight starts with the current priority of the caller that started it, including any escalation. On Linux and on Apple
    /// platforms version 26 and later, a higher-priority caller that joins raises it. On earlier
    /// versions the flight keeps its original priority.
    ///
    /// Cancelling a caller makes it throw `CancellationError` immediately without
    /// affecting other callers. The flight's work is cancelled only once every
    /// waiting caller has cancelled; the key is then cleared so the next call starts
    /// a new flight. The operation must cooperate with cancellation to stop promptly.
    ///
    /// - Parameters:
    ///   - key: Identifies the work to share. It must be equal to itself, which a floating-point NaN is not;
    ///     such a key stops with a precondition failure.
    ///   - operation: The work to run when no flight for `key` is in progress.
    /// - Returns: The value produced by the flight.
    /// - Throws: The flight's error, or `CancellationError` if this caller is cancelled.
    public func run(
        key: Key,
        _ operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        precondition(isReflexive(key), "SingleFlight: the key is not equal to itself, so its flight could never be found again.")
        let waiterID = UUID()
        let cancellation = Cancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                join(key: key, waiterID: waiterID, continuation: continuation, cancellation: cancellation, operation: operation)
            }
        } onCancel: {
            cancellation.isRequested.store(true, ordering: .sequentiallyConsistent)
            Task { await self.cancelWaiter(waiterID, key: key) }
        }
    }

    /// Whether `key` is equal to itself. Hashable requires it, but floating-point NaN values break the rule.
    private func isReflexive(_ key: Key) -> Bool {
        let copy = key
        return key == copy
    }

    private func join(
        key: Key,
        waiterID: UUID,
        continuation: CheckedContinuation<Value, any Error>,
        cancellation: Cancellation,
        operation: @escaping @Sendable () async throws -> Value
    ) {
        // A caller cancelled before registering never joins or starts a flight.
        guard !Task.isCancelled else {
            continuation.resume(throwing: CancellationError())
            return
        }
        let waiter = Waiter(continuation: continuation, cancellation: cancellation, callingFlightID: RunningFlight.id)
        if let flight = flights[key] {
            if let callingFlightID = waiter.callingFlightID {
                precondition(
                    !isFlight(flight.id, waitingFor: callingFlightID),
                    """
                    SingleFlight: run(key:_:) was called from an operation that the flight for this key is itself \
                    waiting for, directly or through other flights. The flights would wait for each other and never finish.
                    """
                )
            }
            flights[key]?.waiters[waiterID] = waiter
            if #available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *) {
                flight.task.escalatePriority(to: Task.currentPriority)
            }
            return
        }
        let flightID = UUID()
        // Without an explicit priority, the task would ignore that its caller's priority has been raised.
        let task = Task(priority: Task.currentPriority) {
            let result: Result<Value, any Error>
            do {
                result = try await .success(RunningFlight.$id.withValue(flightID) {
                    try await operation()
                })
            } catch {
                result = .failure(error)
            }
            finish(key: key, flightID: flightID, result: result)
        }
        flights[key] = Flight(id: flightID, task: task, waiters: [waiterID: waiter])
    }

    /// Whether `flightID` is `otherID`, or waits for it directly or through other flights.
    private func isFlight(_ flightID: UUID, waitingFor otherID: UUID) -> Bool {
        var visited: Set<UUID> = []
        var pending = [otherID]
        while let id = pending.popLast() {
            if id == flightID {
                return true
            }
            guard visited.insert(id).inserted, let flight = flights.values.first(where: { $0.id == id }) else {
                continue
            }
            pending += flight.waiters.values
                .filter { !$0.cancellation.isRequested.load(ordering: .sequentiallyConsistent) }
                .compactMap(\.callingFlightID)
        }
        return false
    }

    private func finish(key: Key, flightID: UUID, result: Result<Value, any Error>) {
        // A cancelled flight may finish after a newer flight for the same key started.
        guard flights[key]?.id == flightID, let flight = flights.removeValue(forKey: key) else {
            return
        }
        for waiter in flight.waiters.values {
            waiter.continuation.resume(with: result)
        }
    }

    private func cancelWaiter(_ waiterID: UUID, key: Key) {
        guard let waiter = flights[key]?.waiters.removeValue(forKey: waiterID) else {
            return
        }
        waiter.continuation.resume(throwing: CancellationError())
        if flights[key]?.waiters.isEmpty == true {
            flights.removeValue(forKey: key)?.task.cancel()
        }
    }

    /// The number of callers waiting on the flight for `key`, or `nil` when none is in progress.
    func waiterCount(for key: Key) -> Int? {
        flights[key]?.waiters.count
    }
}
