import Foundation
import Logging

/// Creates and runs a repeating task on the main actor
/// - Parameters:
///   - priority: Task priority level (default: .low)
///   - interval: Time in seconds to wait before each iteration. Zero only yields between iterations.
///   - handler: The async closure to execute repeatedly. Returns bool indicating whether to continue repeating.
/// - Returns: A Task handle that can be cancelled
@discardableResult public func RepeatingTask(
    priority: TaskPriority = .low,
    interval: TimeInterval,
    _ handler: @MainActor @Sendable @escaping () async -> Bool
) -> _Concurrency.Task<Void, Never> {
    RepeatingTask(priority: priority, interval: .seconds(interval), clock: ContinuousClock(), handler)
}

/// Repeats a main-actor handler, waiting on the clock before each iteration.
/// A zero interval yields instead, so other main-actor work still runs between iterations.
/// Returns when the handler returns false, sleeping fails, or the task is cancelled.
@discardableResult public func RepeatingTask<C: Clock>(
    priority: TaskPriority = .low,
    interval: Duration,
    clock: C,
    _ handler: @MainActor @Sendable @escaping () async -> Bool
) -> Task<Void, Never> where C.Duration == Duration {
    Task(priority: priority) { @MainActor in
        do {
            while !Task.isCancelled {
                if interval > .zero {
                    try await clock.sleep(for: interval)
                } else {
                    await Task.yield()
                }
                try Task.checkCancellation()
                if !(await handler()) {
                    return
                }
            }
        } catch is CancellationError {
            // Cancellation is an expected way to stop repeating.
        } catch {
            taskLoomLogger.error("\(error)")
        }
    }
}
