#if canImport(Combine)
    import Combine
    import Foundation
    import Synchronization

    /// Counts the subscribers that have not cancelled.
    private final class SubscriberCount: Sendable {
        private let count = Mutex(0)

        func add() {
            count.withLock { $0 += 1 }
        }

        /// Returns whether the last subscriber just left.
        func remove() -> Bool {
            count.withLock { count in
                count -= 1
                return count == 0
            }
        }
    }

    @MainActor
    public extension Future {
        /// Creates a publisher that wraps an async throwing operation
        /// - Parameter code: An async throwing closure that returns a result
        /// - Returns: A publisher that emits the result of the async operation or fails with an error
        ///
        /// The operation starts immediately, once, and its result is shared by every subscriber.
        /// It is cancelled when every subscriber has cancelled; it must cooperate with cancellation
        /// to stop promptly. Subscribing after that receives the cancelled operation's result.
        ///
        /// Create the publisher on the main actor. You can subscribe to it and cancel subscriptions on any thread.
        ///
        /// Example:
        /// ```
        /// let publisher = Future<String, Error>.asynchronous {
        ///     try await fetchDataFromServer()
        /// }
        /// ```
        static func asynchronous<ResultType: Sendable, ErrorType: Error>(_ code: @escaping @Sendable () async throws(ErrorType) -> ResultType) -> AnyPublisher<ResultType, ErrorType> {
            let work = Task { @MainActor () -> Result<ResultType, ErrorType> in
                do throws(ErrorType) {
                    return try await .success(code())
                } catch {
                    return .failure(error)
                }
            }
            let subscribers = SubscriberCount()
            return Future<ResultType, ErrorType> { @MainActor promise in
                Task { @MainActor in
                    await promise(work.value)
                }
            }
            // Subscribers may arrive and cancel on any thread, so these must not inherit main-actor isolation.
            .handleEvents(
                receiveSubscription: { @Sendable _ in subscribers.add() },
                receiveCancel: { @Sendable in
                    if subscribers.remove() {
                        work.cancel()
                    }
                }
            )
            .eraseToAnyPublisher()
        }
    }

#endif
