import Synchronization

/// Runs `work` and returns its value, or `nil` if `deadline` is reached first.
///
/// Cancellation is cooperative: `work` is cancelled at the deadline, and this function still waits for it to
/// finish. Cancelling the caller before the deadline cancels `work` too, but returns the value it finishes with.
func runWork<Value: Sendable, C: Clock>(
    until deadline: C.Instant,
    clock: C,
    _ work: @escaping @Sendable () async -> Value
) async -> Value? {
    let outcome = DeadlineOutcome()
    // Cancellation decides the outcome when it is requested, not when the timer or the work notices it.
    let callerCancelled: @Sendable () -> Void = {
        outcome.decide(clock.now < deadline ? .workFinished : .deadlineReached)
    }
    return await withTaskCancellationHandler {
        await withTaskGroup(of: Value?.self) { group in
            group.addTask {
                // The work cannot finish, and decide the outcome, before this handler has returned.
                let value = await withTaskCancellationHandler(operation: work, onCancel: callerCancelled)
                outcome.decide(.workFinished)
                return value
            }

            group.addTask {
                if (try? await clock.sleep(until: deadline, tolerance: nil)) != nil {
                    outcome.decide(.deadlineReached)
                }
                return nil
            }

            var value: Value?
            for await result in group {
                // Either side ends the other. This also waits for work that is slow to stop.
                group.cancelAll()
                value = result ?? value
            }
            return outcome.isDeadlineReached ? nil : value
        }
    } onCancel: {
        // The work's own handler misses a cancellation that comes before the work has started.
        callerCancelled()
    }
}

/// Which came first: the end of the work or the deadline. Only the first decision counts.
private final class DeadlineOutcome: Sendable {
    enum Decision: Sendable {
        case workFinished
        case deadlineReached
    }

    private let decision = Mutex<Decision?>(nil)

    func decide(_ new: Decision) {
        decision.withLock { $0 = $0 ?? new }
    }

    var isDeadlineReached: Bool {
        decision.withLock { $0 == .deadlineReached }
    }
}
