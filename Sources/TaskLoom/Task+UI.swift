import Foundation

/// A synchronous, sendable closure that runs on the main actor.
public typealias UITaskCallback = @MainActor @Sendable () -> Void
/// An asynchronous, nonthrowing closure that runs on the main actor, as passed to `UITask`.
public typealias UITaskAsyncCallback = @MainActor @Sendable () async -> Void

/// Creates and runs a task on the main actor that does not throw errors
/// - Parameters:
///   - priority: Task priority level (default: .medium)
///   - handler: The async closure to execute on the main actor
/// - Returns: A Task handle that can be cancelled
@discardableResult public func UITask(
    _ priority: TaskPriority = .medium,
    _ handler: @escaping UITaskAsyncCallback
) -> _Concurrency.Task<Void, Never> {
    Task(priority: priority) { @MainActor in
        await handler()
    }
}
