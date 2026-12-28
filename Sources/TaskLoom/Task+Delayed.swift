import Foundation
import Logging

/// Creates and runs a delayed task on the main actor that does not throw errors
/// - Parameters:
///   - priority: Task priority level (default: .medium)
///   - delay: Time in seconds between this call and the handler (default: 0). A negative value counts as 0,
///     and infinity waits until the task is cancelled. NaN stops with a precondition failure.
///   - handler: The async closure to execute after the delay
/// - Returns: A Task handle that can be cancelled
@discardableResult public func DelayedTask(
    priority: TaskPriority = .medium,
    delay: TimeInterval = 0,
    _ handler: @MainActor @Sendable @escaping () async -> Void
) -> _Concurrency.Task<Void, Never> {
    DelayedTask(priority: priority, delay: .delay(seconds: delay, parameterName: "delay"), clock: ContinuousClock(), handler)
}

/// Creates and runs a delayed task on the main actor that can throw errors
/// - Parameters:
///   - priority: Task priority level (default: .medium)
///   - delay: Time in seconds between this call and the handler (default: 0). A negative value counts as 0,
///     and infinity waits until the task is cancelled. NaN stops with a precondition failure.
///   - handler: The async throwing closure to execute after the delay
/// - Returns: A Task handle that can be cancelled
/// - Throws: Rethrows any error thrown by the handler
@discardableResult public func DelayedTask(
    priority: TaskPriority = .medium,
    delay: TimeInterval = 0,
    _ handler: @MainActor @Sendable @escaping () async throws -> Void
) -> _Concurrency.Task<Void, any Error> {
    DelayedTask(priority: priority, delay: .delay(seconds: delay, parameterName: "delay"), clock: ContinuousClock(), handler)
}

/// Runs a main-actor handler after a delay measured by the supplied clock, starting from this call.
/// Cancellation during the delay prevents the handler from running.
@discardableResult public func DelayedTask<C: Clock>(
    priority: TaskPriority = .medium,
    delay: Duration = .zero,
    clock: C,
    _ handler: @MainActor @Sendable @escaping () async -> Void
) -> Task<Void, Never> where C.Duration == Duration {
    // Computed before the task starts, which may be later if the main actor is busy.
    let deadline = clock.now.advanced(by: delay.limitedToLongestWait)
    return Task(priority: priority) { @MainActor in
        do {
            if delay > .zero {
                try await clock.sleep(until: deadline, tolerance: nil)
            }
            try Task.checkCancellation()
            await handler()
        } catch is CancellationError {
            // Cancellation is an expected way to stop a delayed task.
        } catch {
            taskLoomLogger.error("\(error)")
        }
    }
}

/// Runs a throwing main-actor handler after a delay measured by the supplied clock, starting from this call.
/// Cancellation during the delay throws `CancellationError`.
@discardableResult public func DelayedTask<C: Clock>(
    priority: TaskPriority = .medium,
    delay: Duration = .zero,
    clock: C,
    _ handler: @MainActor @Sendable @escaping () async throws -> Void
) -> Task<Void, any Error> where C.Duration == Duration {
    // Computed before the task starts, which may be later if the main actor is busy.
    let deadline = clock.now.advanced(by: delay.limitedToLongestWait)
    return Task(priority: priority) { @MainActor in
        if delay > .zero {
            try await clock.sleep(until: deadline, tolerance: nil)
        }
        try Task.checkCancellation()
        try await handler()
    }
}
