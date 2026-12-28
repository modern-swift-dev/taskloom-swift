import Dispatch
import Synchronization
import TaskLoom
import TaskLoomTesting
import Testing

@Suite(.timeLimit(.minutes(1))) struct ManualClockTests {
    @Test func `sleepers with equal deadlines resume in registration order`() async throws {
        #expect(try await resumeOrder(ofDeadlines: Array(repeating: .seconds(1), count: 8)) == Array(0 ..< 8))
    }

    @Test func `sleepers resume in deadline order and ties in registration order`() async throws {
        #expect(try await resumeOrder(ofDeadlines: [3, 1, 2, 1, 3].map { .seconds($0) }) == [1, 3, 2, 0, 4])
    }

    @Test func `cancelling a sleeper keeps the order of the others`() async throws {
        let deadlines = Array(repeating: Duration.seconds(1), count: 8)
        #expect(try await resumeOrder(ofDeadlines: deadlines, cancelling: 3) == [0, 1, 2, 4, 5, 6, 7])
    }

    /// Registers one sleeper per deadline, in order, and returns the indices in the order they were resumed.
    /// The tasks run on an executor that starts jobs in the order they are resumed.
    private func resumeOrder(ofDeadlines deadlines: [Duration], cancelling cancelled: Int? = nil) async throws -> [Int] {
        let clock = ManualClock()
        let executor = FIFOExecutor()
        let order = Mutex<[Int]>([])
        var tasks: [Task<Void, any Error>] = []
        for (index, deadline) in deadlines.enumerated() {
            tasks.append(Task(executorPreference: executor) {
                try await clock.sleep(for: deadline)
                order.withLock { $0.append(index) }
            })
            try await clock.waitUntilSleeping(count: index + 1)
        }
        if let cancelled {
            tasks[cancelled].cancel()
            _ = await tasks[cancelled].result
        }
        clock.advance(by: .seconds(10))
        for (index, task) in tasks.enumerated() where index != cancelled {
            try await task.value
        }
        return order.withLock { $0 }
    }

    @Test func `deadlines and cancellation`() async throws {
        let clock = ManualClock()
        let first = Task { try await clock.sleep(for: .seconds(2)) }
        let second = Task { try await clock.sleep(for: .seconds(5)) }
        try await clock.waitUntilSleeping(count: 2)
        clock.advance(by: .seconds(2))
        try await first.value
        #expect(clock.sleepingCount == 1)
        #expect(clock.now.offset == .seconds(2))
        second.cancel()
        await #expect(throws: CancellationError.self) { try await second.value }
        #expect(clock.sleepingCount == 0)
    }

    @Test func `cancelled before registering`() async {
        let clock = ManualClock()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await clock.sleep(for: .seconds(1))
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(clock.sleepingCount == 0)
    }

    @Test func `observer cancellation`() async {
        let clock = ManualClock()
        let observer = Task { try await clock.waitUntilSleeping() }
        observer.cancel()
        await #expect(throws: CancellationError.self) { try await observer.value }
    }

    /// Resuming sleepers under the clock's lock used to deadlock against cancellation within a few dozen rounds.
    @Test(.timeLimit(.minutes(1))) func `advancing while cancelling does not deadlock`() async throws {
        for _ in 0 ..< 1000 {
            let clock = ManualClock()
            let sleepers = (0 ..< 8).map { _ in Task { try? await clock.sleep(for: .seconds(1)) } }
            try await clock.waitUntilSleeping(count: 8)
            await withTaskGroup(of: Void.self) { group in
                group.addTask { clock.advance(by: .seconds(1)) }
                for sleeper in sleepers {
                    group.addTask { sleeper.cancel() }
                }
            }
            for sleeper in sleepers {
                await sleeper.value
            }
            #expect(clock.sleepingCount == 0)
        }
    }

    @Test @MainActor func `delayed task uses clock`() async throws {
        let clock = ManualClock()
        var called = false
        let task = DelayedTask(delay: .seconds(3), clock: clock) { called = true }
        try await clock.waitUntilSleeping()
        #expect(!called)
        clock.advance(by: .seconds(3))
        await task.value
        #expect(called)
    }

    @Test @MainActor func `cancelled delay does not invoke handler`() async throws {
        let clock = ManualClock()
        var called = false
        let task = DelayedTask(delay: .seconds(3), clock: clock) { called = true }
        try await clock.waitUntilSleeping()
        task.cancel()
        await task.value
        #expect(!called)
        #expect(clock.sleepingCount == 0)
    }

    @Test @MainActor func `repeating task uses clock for every iteration`() async throws {
        let clock = ManualClock()
        var iterations = 0
        let task = RepeatingTask(interval: .seconds(1), clock: clock) {
            iterations += 1
            return iterations < 2
        }
        try await clock.waitUntilSleeping()
        clock.advance(by: .seconds(1))
        try await clock.waitUntilSleeping()
        #expect(iterations == 1)
        clock.advance(by: .seconds(1))
        await task.value
        #expect(iterations == 2)
    }

    @Test func `timeout uses clock`() async throws {
        let clock = ManualClock()
        let task = Task {
            await AsyncTask {
                try? await clock.sleep(for: .seconds(100))
                return 42
            }.timeout(.seconds(5), clock: clock, default: 0).execute()
        }
        try await clock.waitUntilSleeping(count: 2)
        clock.advance(by: .seconds(5))
        #expect(await task.value == 0)
        #expect(clock.sleepingCount == 0)
    }
}

private final class FIFOExecutor: TaskExecutor {
    private let queue = DispatchQueue(label: "FIFOExecutor")

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        queue.async { job.runSynchronously(on: self.asUnownedTaskExecutor()) }
    }
}
