import Foundation

/// A composable, lazy async task that cannot fail.
///
/// `AsyncTask` is the non-throwing counterpart to `AsyncOperation`. Use it when your
/// async work cannot fail, or when you want to handle errors internally and provide defaults.
///
/// ```swift
/// // Basic usage
/// let result = await AsyncTask { await computeValue() }
///     .timeout(.seconds(5), default: .defaultValue)
///     .execute()
///
/// // Convert from AsyncOperation with fallback
/// let task = AsyncOperation { try await fetchConfig() }
///     .toTask(default: Config.default)
/// ```
public struct AsyncTask<Success: Sendable>: Sendable {

    /// The underlying async task.
    private let task: @Sendable () async -> Success

    /// Creates a new async task.
    /// - Parameter task: The async closure to execute.
    public init(_ task: @escaping @Sendable () async -> Success) {
        self.task = task
    }

    /// Executes the task and returns the result.
    /// - Returns: The result of the task.
    public func execute() async -> Success {
        await task()
    }

    // MARK: - Timeout

    /// Adds a timeout to the task with a default value.
    ///
    /// If the task does not complete within the specified duration,
    /// it will be cancelled and the default value will be returned. Cancelling the caller
    /// before then cancels the task but returns the task's own result, not the default.
    ///
    /// - Parameters:
    ///   - duration: The maximum time to wait for the task to complete.
    ///   - defaultValue: The value to return if the timeout is reached.
    /// - Returns: A new task with timeout applied.
    public func timeout(_ duration: Duration, default defaultValue: Success) -> AsyncTask<Success> {
        timeout(duration, clock: ContinuousClock(), default: defaultValue)
    }

    /// Adds a timeout measured by the supplied clock. Cancellation is cooperative:
    /// this still waits for the operation to finish after cancelling it.
    public func timeout<C: Clock>(
        _ duration: Duration,
        clock: C,
        default defaultValue: Success
    ) -> AsyncTask<Success> where C.Duration == Duration {
        AsyncTask {
            await self.timeout(until: clock.now.advanced(by: duration.limitedToLongestWait), clock: clock, default: defaultValue).execute()
        }
    }

    /// Adds an absolute deadline to the task with a default value.
    ///
    /// If the task does not complete before the deadline, it will be cancelled and the default
    /// value will be returned. A deadline that has already passed returns the default value
    /// without starting the task. Cancelling the caller before the deadline cancels the task
    /// but returns the task's own result, not the default.
    ///
    /// - Parameters:
    ///   - deadline: The instant on the continuous clock by which the task must complete.
    ///   - defaultValue: The value to return if the deadline is reached.
    /// - Returns: A new task with the deadline applied.
    public func timeout(until deadline: ContinuousClock.Instant, default defaultValue: Success) -> AsyncTask<Success> {
        timeout(until: deadline, clock: ContinuousClock(), default: defaultValue)
    }

    /// Adds an absolute deadline measured by the supplied clock. Cancellation is cooperative:
    /// this still waits for the task to finish after cancelling it.
    public func timeout<C: Clock>(
        until deadline: C.Instant,
        clock: C,
        default defaultValue: Success
    ) -> AsyncTask<Success> {
        AsyncTask {
            guard clock.now < deadline else {
                return defaultValue
            }

            return await withTaskGroup(of: TimeoutEvent<Success>.self) { group in
                group.addTask {
                    await .finished(self.task())
                }

                group.addTask {
                    do {
                        try await clock.sleep(until: deadline, tolerance: nil)
                        return .deadlineReached
                    } catch {
                        return .timerCancelled
                    }
                }

                for await event in group {
                    switch event {
                        case let .finished(value):
                            group.cancelAll()
                            return value
                        case .deadlineReached:
                            group.cancelAll()
                            return defaultValue
                        case .timerCancelled:
                            // The caller was cancelled before the deadline, so wait for the task's own result.
                            continue
                    }
                }
                preconditionFailure("The group always contains the task, which always finishes")
            }
        }
    }

    // MARK: - Concurrency Limiting

    /// Limits the task using a semaphore.
    ///
    /// - Parameter semaphore: The semaphore to use for concurrency limiting.
    /// - Returns: A throwing operation that acquires a permit before executing.
    /// Cancellation while acquiring a permit throws; the task body remains nonthrowing.
    public func limited(by semaphore: AsyncSemaphore) -> AsyncOperation<Success> {
        AsyncOperation {
            try await semaphore.withPermit {
                await self.task()
            }
        }
    }

    /// Limits how often the task starts using a rate limiter.
    ///
    /// - Parameter limiter: The rate limiter to take a token from.
    /// - Returns: A throwing operation that takes a token before executing.
    /// Cancellation while waiting for a token throws; the task body remains nonthrowing.
    public func limited(by limiter: RateLimiter) -> AsyncOperation<Success> {
        AsyncOperation {
            try await limiter.acquireForLimitedWork()
            return await self.task()
        }
    }

    // MARK: - Lifecycle Hooks

    /// Adds a callback that executes when the task completes.
    ///
    /// - Parameter handler: A closure called with the result.
    /// - Returns: A new task with the completion handler attached.
    public func onComplete(
        _ handler: @escaping @Sendable (Success) async -> Void
    ) -> AsyncTask<Success> {
        AsyncTask {
            let result = await self.task()
            await handler(result)
            return result
        }
    }

    // MARK: - Transformation

    /// Transforms the result of the task.
    ///
    /// - Parameter transform: A closure that transforms the result.
    /// - Returns: A new task with the transformed result type.
    public func map<NewSuccess: Sendable>(
        _ transform: @escaping @Sendable (Success) async -> NewSuccess
    ) -> AsyncTask<NewSuccess> {
        AsyncTask<NewSuccess> {
            await transform(self.task())
        }
    }

    /// Chains another task that depends on the result of this one.
    ///
    /// - Parameter transform: A closure that takes the result and returns a new task.
    /// - Returns: A new task representing the chained tasks.
    public func flatMap<NewSuccess: Sendable>(
        _ transform: @escaping @Sendable (Success) async -> AsyncTask<NewSuccess>
    ) -> AsyncTask<NewSuccess> {
        AsyncTask<NewSuccess> {
            let intermediate = await self.task()
            return await transform(intermediate).execute()
        }
    }

    // MARK: - Conversion

    /// Converts this task to a throwing operation.
    ///
    /// - Returns: An `AsyncOperation` that wraps this task.
    public func toOperation() -> AsyncOperation<Success> {
        AsyncOperation { await self.task() }
    }
}

/// What happened first while an `AsyncTask` ran against a deadline.
private enum TimeoutEvent<Success: Sendable> {
    case finished(Success)
    case deadlineReached
    case timerCancelled
}

// MARK: - Convenience Initializers

public extension AsyncTask {
    /// Creates a task that immediately returns the given value.
    ///
    /// - Parameter value: The value to return.
    static func just(_ value: Success) -> AsyncTask<Success> {
        AsyncTask { value }
    }
}

// MARK: - Race & Combine

public extension AsyncTask {
    /// Races multiple tasks and returns the result of the first to complete.
    ///
    /// - Parameter tasks: The tasks to race.
    /// - Returns: A task that returns the first result.
    static func race(_ tasks: [AsyncTask<Success>]) -> AsyncTask<Success> {
        precondition(!tasks.isEmpty, "Cannot race zero tasks")

        return AsyncTask {
            await withTaskGroup(of: Success.self) { group in
                for task in tasks {
                    group.addTask {
                        await task.execute()
                    }
                }

                guard let result = await group.next() else {
                    preconditionFailure("A nonempty task group must produce a result")
                }
                group.cancelAll()
                return result
            }
        }
    }

    /// Executes multiple tasks concurrently and collects all results.
    ///
    /// - Parameter tasks: The tasks to execute.
    /// - Returns: A task that returns all results in order.
    static func all(_ tasks: [AsyncTask<Success>]) -> AsyncTask<[Success]> {
        AsyncTask<[Success]> {
            await withTaskGroup(of: (Int, Success).self) { group in
                for (index, task) in tasks.enumerated() {
                    group.addTask {
                        (index, await task.execute())
                    }
                }

                var results = [(Int, Success)]()
                results.reserveCapacity(tasks.count)

                for await result in group {
                    results.append(result)
                }

                return results.sorted { $0.0 < $1.0 }.map(\.1)
            }
        }
    }
}

// MARK: - AsyncOperation Conversion

public extension AsyncOperation {
    /// Converts this operation to a non-throwing task with a default value.
    ///
    /// If the operation fails, the default value will be returned.
    ///
    /// - Parameter defaultValue: The value to return on failure.
    /// - Returns: An `AsyncTask` that cannot fail.
    func toTask(default defaultValue: Success) -> AsyncTask<Success> {
        AsyncTask {
            (try? await self.execute()) ?? defaultValue
        }
    }

    /// Converts this operation to a non-throwing task with a default closure.
    ///
    /// If the operation fails, the default closure will be executed.
    ///
    /// - Parameter defaultValue: A closure that provides the default value.
    /// - Returns: An `AsyncTask` that cannot fail.
    func toTask(
        default defaultValue: @escaping @Sendable () async -> Success
    ) -> AsyncTask<Success> {
        AsyncTask {
            do {
                return try await self.execute()
            } catch {
                return await defaultValue()
            }
        }
    }
}
