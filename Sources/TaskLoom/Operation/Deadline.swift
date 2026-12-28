/// Runs `work` and returns its value, or `nil` if `deadline` is reached first.
///
/// Cancellation is cooperative: `work` is cancelled at the deadline, and this function still waits for it to
/// finish. Cancelling the caller before the deadline cancels `work` too, but returns the value it finishes with.
func value<Value: Sendable, C: Clock>(
    before deadline: C.Instant,
    clock: C,
    of work: @escaping @Sendable () async -> Value
) async -> Value? {
    await withTaskGroup(of: DeadlineEvent<Value>.self) { group in
        group.addTask {
            await .finished(work())
        }

        group.addTask {
            do {
                try await clock.sleep(until: deadline, tolerance: nil)
                return .deadlineReached
            } catch {
                // The caller may be cancelled after the deadline but before this task wakes up.
                return clock.now < deadline ? .timerCancelled : .deadlineReached
            }
        }

        for await event in group {
            switch event {
                case let .finished(value):
                    group.cancelAll()
                    return value
                case .deadlineReached:
                    group.cancelAll()
                    return nil
                case .timerCancelled:
                    // The caller was cancelled before the deadline, so wait for the work's own result.
                    continue
            }
        }
        preconditionFailure("The group always contains the work, which always finishes")
    }
}

private enum DeadlineEvent<Value: Sendable>: Sendable {
    case finished(Value)
    case deadlineReached
    case timerCancelled
}
