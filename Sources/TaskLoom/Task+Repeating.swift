import Foundation
import Logging

/// Creates and runs a repeating task on the main actor
/// - Parameters:
///   - priority: Task priority level (default: .low)
///   - interval: Time in seconds to wait before each iteration: from this call to the first one, and from the
///     end of each iteration to the next. Zero or a negative value only yields between iterations, and infinity
///     waits until the task is cancelled. NaN stops with a precondition failure.
///   - handler: The async closure to execute repeatedly. Returns bool indicating whether to continue repeating.
/// - Returns: A Task handle that can be cancelled
@discardableResult public func RepeatingTask(
    priority: TaskPriority = .low,
    interval: TimeInterval,
    _ handler: @MainActor @Sendable @escaping () async -> Bool
) -> _Concurrency.Task<Void, Never> {
    RepeatingTask(priority: priority, interval: .delay(seconds: interval, parameterName: "interval"), clock: ContinuousClock(), handler)
}

/// Repeats a main-actor handler, waiting on the clock before each iteration. The first wait starts from this
/// call, and each later one when the previous iteration ends.
/// A zero interval yields instead, so other main-actor work still runs between iterations.
/// Returns when the handler returns false, sleeping fails, or the task is cancelled.
@discardableResult public func RepeatingTask<C: Clock>(
    priority: TaskPriority = .low,
    interval: Duration,
    clock: C,
    _ handler: @MainActor @Sendable @escaping () async -> Bool
) -> Task<Void, Never> where C.Duration == Duration {
    // Computed before the task starts, which may be later if the main actor is busy.
    let interval = interval.limitedToLongestWait
    let firstDeadline = clock.now.advanced(by: interval)
    return Task(priority: priority) { @MainActor in
        var deadline = firstDeadline
        do {
            while !Task.isCancelled {
                if interval > .zero {
                    try await clock.sleep(until: deadline, tolerance: nil)
                } else {
                    await Task.yield()
                }
                try Task.checkCancellation()
                if !(await handler()) {
                    return
                }
                deadline = clock.now.advanced(by: interval)
            }
        } catch is CancellationError {
            // Cancellation is an expected way to stop repeating.
        } catch {
            taskLoomLogger.error("\(error)")
        }
    }
}
