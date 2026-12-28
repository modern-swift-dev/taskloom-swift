import TaskLoom
import Testing

/// Uses real clocks, because the limits come from what they can represent.
@Suite(.timeLimit(.minutes(1))) struct ExtremeDurationTests {
    @Test func `longest timeout returns the result`() async throws {
        #expect(try await AsyncOperation { 1 }.timeout(.seconds(Int64.max)).execute() == 1)
        #expect(try await AsyncOperation { 1 }.timeout(.seconds(Int64.max), clock: SuspendingClock()).execute() == 1)
        #expect(await AsyncTask { 1 }.timeout(.seconds(Int64.max), default: 0).execute() == 1)
        #expect(await AsyncTask { 1 }.timeout(.seconds(Int64.max), clock: SuspendingClock(), default: 0).execute() == 1)
    }

    @Test func `most negative timeout times out`() async {
        await #expect(throws: AsyncOperationError.self) {
            try await AsyncOperation { 1 }.timeout(.seconds(Int64.min)).execute()
        }
        #expect(await AsyncTask { 1 }.timeout(.seconds(Int64.min), default: 0).execute() == 0)
    }

    @Test(arguments: [
        BackoffStrategy.constant(.seconds(Int64.max)),
        .linear(base: .seconds(Int64.max)),
        .exponential(base: .seconds(Int64.max)),
        .custom { _ in .seconds(Int64.max) }
    ])
    func `retry waits for the longest delay and can be cancelled`(backoff: BackoffStrategy) async {
        struct Failure: Error {}
        let failed = TestSignal()
        let task = Task {
            try await AsyncOperation<Int> {
                await failed.signal()
                throw Failure()
            }
            .retry(2, backoff: backoff)
            .execute()
        }
        await failed.wait()
        // Give the retry time to reach its sleep. If it has not, cancellation ends it there instead.
        for _ in 0 ..< 100 {
            await Task.yield()
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test(arguments: [
        BackoffStrategy.none,
        .constant(.seconds(1)),
        .linear(base: .seconds(1)),
        .exponential(base: .seconds(1)),
        .exponentialWithJitter(base: .seconds(1)),
        .fixed([.seconds(1), .seconds(2)])
    ])
    func `every strategy accepts the lowest and highest attempt`(strategy: BackoffStrategy) {
        for attempt in [Int.min, -1, Int.max - 1, Int.max] {
            #expect(strategy.delay(for: attempt) >= .zero)
        }
    }

    @Test func `attempts below zero use the first delay`() {
        #expect(BackoffStrategy.linear(base: .seconds(1)).delay(for: -1) == .seconds(1))
        #expect(BackoffStrategy.exponential(base: .seconds(1)).delay(for: -1) == .seconds(1))
        #expect(BackoffStrategy.fixed([.seconds(1), .seconds(2)]).delay(for: -1) == .seconds(1))
    }

    @Test(arguments: [0, 1, 63, 1000, Int.max])
    func `negative base never gives a positive delay`(attempt: Int) {
        let base = Duration.seconds(-3600)
        #expect(BackoffStrategy.linear(base: base).delay(for: attempt) <= .zero)
        #expect(BackoffStrategy.exponential(base: base).delay(for: attempt) <= .zero)
        #expect(BackoffStrategy.exponentialWithJitter(base: base).delay(for: attempt) <= .zero)
    }
}
