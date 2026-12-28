/// Coordinates requests whose results update state on the main actor.
///
/// Submitting a request cancels the previous one. Only the current request can
/// deliver its result, even if earlier work ignores cancellation. Delivery is
/// synchronous on the main actor so replacement cannot interleave between the
/// current-request check and the state update.
@MainActor
public final class LatestTask {
    private final class Generation: Sendable {}
    private var generation: Generation?
    private var task: Task<Void, Never>?

    /// Whether the current request is still running.
    public var isRunning: Bool {
        task != nil
    }

    /// Creates a coordinator with no request in progress.
    public init() {}

    deinit {
        task?.cancel()
    }

    /// Replaces the current request and delivers its success or failure.
    ///
    /// Cancellation errors and results from cancelled or superseded requests are
    /// not delivered. The operation must cooperate with cancellation to stop its
    /// work promptly. The returned handle can be awaited to observe completion.
    /// Avoid capturing this coordinator strongly in long-running operations.
    ///
    /// Replacing a request runs its cancellation handlers. A request that one of them submits is replaced as well.
    @discardableResult
    public func submit<Output: Sendable>(
        operation: @escaping @Sendable () async throws -> Output,
        onCompletion: @escaping @MainActor @Sendable (Result<Output, any Error>) -> Void
    ) -> Task<Void, Never> {
        // A cancellation handler may submit a request of its own, which this one replaces as well.
        while isRunning {
            cancel()
        }
        let generation = Generation()
        self.generation = generation
        let task = Task { @MainActor [weak self] in
            let result: Result<Output, any Error>
            do {
                try Task.checkCancellation()
                result = .success(try await operation())
            } catch {
                result = .failure(error)
            }

            guard let self, self.generation === generation else {
                return
            }
            self.task = nil
            self.generation = nil
            guard !Task.isCancelled else {
                return
            }
            if case let .failure(error) = result, error is CancellationError {
                return
            }
            onCompletion(result)
        }
        self.task = task
        return task
    }

    /// Invalidates pending delivery and requests cancellation of the current work.
    ///
    /// This runs the cancellation handlers of that work. If one of them submits a new request, that request
    /// becomes the current one and is not cancelled, so ``isRunning`` can still be `true` afterwards.
    public func cancel() {
        let cancelled = task
        generation = nil
        task = nil
        // Runs the operation's cancellation handlers, which may submit a new request, so it must come last.
        cancelled?.cancel()
    }
}
