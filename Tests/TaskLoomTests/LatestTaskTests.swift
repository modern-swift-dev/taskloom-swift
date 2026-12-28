import TaskLoom
import Testing

@Suite(.timeLimit(.minutes(1))) @MainActor struct LatestTaskTests {
    @Test func `superseded work cannot deliver even when it ignores cancellation`() async {
        let latest = LatestTask()
        let firstStarted = TestSignal()
        let releaseFirst = TestSignal()
        var received: [Int] = []
        let first = latest.submit {
            await firstStarted.signal()
            await releaseFirst.wait()
            return 1
        } onCompletion: { result in
            if case let .success(value) = result {
                received.append(value)
            }
        }
        await firstStarted.wait()
        #expect(latest.isRunning)
        let second = latest.submit { 2 } onCompletion: { result in
            if case let .success(value) = result {
                received.append(value)
            }
        }
        await second.value
        await releaseFirst.signal()
        await first.value
        #expect(received == [2])
        #expect(!latest.isRunning)
    }

    @Test func `explicit cancellation suppresses delivery`() async {
        let latest = LatestTask()
        let started = TestSignal()
        let release = TestSignal()
        var delivered = false
        let task = latest.submit {
            await started.signal()
            await release.wait()
        } onCompletion: { _ in delivered = true }
        await started.wait()
        latest.cancel()
        #expect(!latest.isRunning)
        await release.signal()
        await task.value
        #expect(!delivered)
    }

    @Test func `delivers failure but suppresses cancellation errors`() async {
        enum Failure: Error { case expected }
        let latest = LatestTask()
        var receivedFailure = false
        let failure = latest.submit { () throws -> Int in
            throw Failure.expected
        } onCompletion: { result in
            if case let .failure(error) = result {
                receivedFailure = error is Failure
            }
        }
        await failure.value
        #expect(receivedFailure)
        var deliveredCancellation = false
        let cancelled = latest.submit { () throws -> Int in
            throw CancellationError()
        } onCompletion: { _ in deliveredCancellation = true }
        await cancelled.value
        #expect(!deliveredCancellation)
        #expect(!latest.isRunning)
    }

    @Test func `request submitted while cancelling stays under control`() async {
        let latest = LatestTask()
        let firstStarted = TestSignal()
        let secondStarted = TestSignal()
        let secondCancelled = TestSignal()
        let deliveries = Deliveries()
        let first = latest.submit {
            await withTaskCancellationHandler {
                await firstStarted.signal()
                await secondStarted.wait()
                return 1
            } onCancel: {
                // `cancel()` is called on the main actor, which runs this handler synchronously.
                MainActor.assumeIsolated {
                    _ = latest.submit {
                        await secondStarted.signal()
                        try? await Task.sleep(for: .seconds(3600))
                        await secondCancelled.signal()
                        return 2
                    } onCompletion: { _ in deliveries.total += 1 }
                }
            }
        } onCompletion: { _ in deliveries.total += 1 }
        await firstStarted.wait()

        latest.cancel()
        #expect(latest.isRunning)
        await secondStarted.wait()

        latest.cancel()
        #expect(!latest.isRunning)
        await secondCancelled.wait()
        await first.value
        // A later request finishing proves the main actor is past any wrong delivery of the second.
        await latest.submit {} onCompletion: { _ in }.value
        #expect(deliveries.total == 0)
    }

    @Test func `replacing a request also replaces one submitted while cancelling`() async {
        let latest = LatestTask()
        let started = TestSignal()
        let deliveries = Deliveries()
        latest.submit {
            await withTaskCancellationHandler {
                await started.signal()
                try? await Task.sleep(for: .seconds(3600))
            } onCancel: {
                MainActor.assumeIsolated {
                    deliveries.nested = latest.submit { Issue.record("The replaced request ran") } onCompletion: { _ in }
                }
            }
        } onCompletion: { _ in }
        await started.wait()

        await latest.submit {} onCompletion: { _ in deliveries.total += 1 }.value
        await deliveries.nested?.value
        #expect(deliveries.nested?.isCancelled == true)
        #expect(deliveries.total == 1)
    }

    @Test func `releasing the coordinator cancels a request submitted while cancelling`() async {
        var latest: LatestTask? = LatestTask()
        let firstStarted = TestSignal()
        let secondStarted = TestSignal()
        let secondCancelled = TestSignal()
        latest?.submit { [weak latest] in
            await withTaskCancellationHandler {
                await firstStarted.signal()
                await secondStarted.wait()
            } onCancel: {
                MainActor.assumeIsolated {
                    _ = latest?.submit {
                        await secondStarted.signal()
                        try? await Task.sleep(for: .seconds(3600))
                        await secondCancelled.signal()
                    } onCompletion: { _ in }
                }
            }
        } onCompletion: { _ in }
        await firstStarted.wait()
        latest?.cancel()
        await secondStarted.wait()
        latest = nil
        await secondCancelled.wait()
    }

    @Test func `completion can submit another request`() async {
        let latest = LatestTask()
        var second: Task<Void, Never>?
        var received: [Int] = []
        let first = latest.submit { 1 } onCompletion: { result in
            if case let .success(value) = result {
                received.append(value)
            }
            second = latest.submit { 2 } onCompletion: { result in
                if case let .success(value) = result {
                    received.append(value)
                }
            }
        }
        await first.value
        await second?.value
        #expect(received == [1, 2])
        #expect(!latest.isRunning)
    }
}

@MainActor private final class Deliveries {
    var total = 0
    var nested: Task<Void, Never>?
}
