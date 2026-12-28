import TaskLoom
import TaskLoomTesting
import Testing

struct DeadlineTimeoutTests {
    private actor Counter {
        var value = 0
        func increment() {
            value += 1
        }
    }

    private func expectTimedOut(_ body: () async throws -> some Any) async {
        do {
            _ = try await body()
            Issue.record("Expected timedOut")
        } catch AsyncOperationError.timedOut {
            // Expected
        } catch {
            Issue.record("Expected timedOut, got \(error)")
        }
    }

    @Test func `deadline cancels work when reached`() async throws {
        let clock = ManualClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        let task = Task {
            try await AsyncOperation {
                try await clock.sleep(for: .seconds(100))
                return 1
            }.timeout(until: deadline, clock: clock).execute()
        }
        try await clock.waitUntilSleeping(count: 2)
        clock.advance(by: .seconds(4))
        await Task.yield()
        #expect(clock.sleepingCount == 2)
        clock.advance(by: .seconds(1))
        await expectTimedOut { try await task.value }
        #expect(clock.sleepingCount == 0)
    }

    @Test func `deadline does not affect work that finishes first`() async throws {
        let clock = ManualClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        let task = Task {
            try await AsyncOperation {
                try await clock.sleep(for: .seconds(2))
                return 1
            }.timeout(until: deadline, clock: clock).execute()
        }
        try await clock.waitUntilSleeping(count: 2)
        clock.advance(by: .seconds(2))
        #expect(try await task.value == 1)
        #expect(clock.sleepingCount == 0)
    }

    @Test func `steps sharing one deadline share one cut off`() async throws {
        let clock = ManualClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        let step = AsyncOperation {
            try await clock.sleep(for: .seconds(3))
            return 1
        }.timeout(until: deadline, clock: clock)
        let task = Task {
            try await step.flatMap { _ in step }.execute()
        }
        try await clock.waitUntilSleeping(count: 2)
        clock.advance(by: .seconds(3))
        try await clock.waitUntilSleeping(count: 2)
        clock.advance(by: .seconds(2))
        await expectTimedOut { try await task.value }
    }

    @Test func `deadline already passed times out without running work`() async {
        let clock = ManualClock()
        clock.advance(by: .seconds(10))
        let started = Counter()
        let operation = AsyncOperation {
            await started.increment()
            return 1
        }.timeout(until: ManualClock.Instant(offset: .seconds(5)), clock: clock)
        await expectTimedOut { try await operation.execute() }
        #expect(await started.value == 0)
    }

    @Test func `deadline already passed still reports parent cancellation`() async {
        let clock = ManualClock()
        clock.advance(by: .seconds(10))
        let cancelled = Task {
            while !Task.isCancelled {
                await Task.yield()
            }
            return try await AsyncOperation { 1 }
                .timeout(until: ManualClock.Instant(offset: .seconds(5)), clock: clock).execute()
        }
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
    }

    @Test func `continuous clock convenience times out past deadline`() async {
        let operation = AsyncOperation {
            try await Task.sleep(for: .seconds(60))
            return 1
        }.timeout(until: ContinuousClock.now - .seconds(1))
        await expectTimedOut { try await operation.execute() }
    }

    @Test func `duration form throws timed out`() async throws {
        let clock = ManualClock()
        let task = Task {
            try await AsyncOperation {
                try await clock.sleep(for: .seconds(100))
                return 1
            }.timeout(.seconds(5), clock: clock).execute()
        }
        try await clock.waitUntilSleeping(count: 2)
        clock.advance(by: .seconds(5))
        await expectTimedOut { try await task.value }
    }

    @Test func `task returns default at deadline`() async throws {
        let clock = ManualClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        let task = Task {
            await AsyncTask {
                try? await clock.sleep(for: .seconds(100))
                return 42
            }.timeout(until: deadline, clock: clock, default: 0).execute()
        }
        try await clock.waitUntilSleeping(count: 2)
        clock.advance(by: .seconds(5))
        #expect(await task.value == 0)
        #expect(clock.sleepingCount == 0)
    }

    @Test func `cancelling the caller returns the tasks own result`() async throws {
        let clock = ManualClock()
        let task = Task {
            await AsyncTask {
                try? await clock.sleep(for: .seconds(100))
                return 42
            }.timeout(.seconds(5), clock: clock, default: 0).execute()
        }
        try await clock.waitUntilSleeping(count: 2)
        task.cancel()
        #expect(await task.value == 42)
        #expect(clock.now.offset == .zero)
    }

    @Test(arguments: [true, false])
    func `cancelling the caller before the deadline gives the operations own result`(succeeds: Bool) async throws {
        struct Failure: Error {}
        for _ in 0 ..< 50 {
            let clock = ManualClock()
            let task = Task {
                try await AsyncOperation {
                    try? await clock.sleep(for: .seconds(100))
                    guard succeeds else {
                        throw Failure()
                    }
                    return 42
                }.timeout(.seconds(5), clock: clock).execute()
            }
            try await clock.waitUntilSleeping(count: 2)
            task.cancel()
            if succeeds {
                #expect(try await task.value == 42)
            } else {
                await #expect(throws: Failure.self) { try await task.value }
            }
        }
    }

    @Test func `cancelling the caller surfaces a cooperative cancellation error`() async throws {
        let clock = ManualClock()
        let task = Task {
            try await AsyncOperation { try await clock.sleep(for: .seconds(100)) }
                .timeout(.seconds(5), clock: clock).execute()
        }
        try await clock.waitUntilSleeping(count: 2)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func `deadline passing just after the cancellation does not time out`() async throws {
        for _ in 0 ..< 50 {
            let clock = ManualClock()
            let work: @Sendable () async -> Int = {
                try? await clock.sleep(for: .seconds(100))
                return 42
            }
            let task = Task { await AsyncTask(work).timeout(.seconds(5), clock: clock, default: 0).execute() }
            let operation = Task { try await AsyncOperation(work).timeout(.seconds(5), clock: clock).execute() }
            try await clock.waitUntilSleeping(count: 4)
            task.cancel()
            operation.cancel()
            clock.advance(by: .seconds(5))
            #expect(await task.value == 42)
            #expect(try await operation.value == 42)
        }
    }

    @Test func `cancelling the caller after the deadline still times out`() async throws {
        for _ in 0 ..< 500 {
            let clock = ManualClock()
            let work: @Sendable () async -> Int = {
                try? await clock.sleep(for: .seconds(100))
                return 42
            }
            let task = Task { await AsyncTask(work).timeout(.seconds(5), clock: clock, default: 0).execute() }
            let operation = Task { try await AsyncOperation(work).timeout(.seconds(5), clock: clock).execute() }
            try await clock.waitUntilSleeping(count: 4)
            // The timers are due but may not have reported yet.
            clock.advance(by: .seconds(5))
            task.cancel()
            operation.cancel()
            #expect(await task.value == 0)
            await expectTimedOut { try await operation.value }
        }
    }

    @Test func `task returns default when deadline already passed`() async {
        let clock = ManualClock()
        clock.advance(by: .seconds(10))
        let result = await AsyncTask { 42 }
            .timeout(until: ManualClock.Instant(offset: .seconds(5)), clock: clock, default: 0).execute()
        #expect(result == 0)
    }
}
