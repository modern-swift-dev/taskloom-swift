import TaskLoom
import TaskLoomTesting
import Testing

@Suite(.timeLimit(.minutes(1))) @MainActor struct TaskHelperDelayTests {
    @Test func `delay counts from the call while the main actor is busy`() async throws {
        let clock = ManualClock()
        var ranAt: Duration?
        let task: Task<Void, Never> = DelayedTask(delay: .seconds(5), clock: clock) { ranAt = clock.now.offset }
        // The task cannot start before this function suspends.
        clock.advance(by: .seconds(4))
        try await clock.waitUntilSleeping()
        clock.advance(by: .seconds(1))
        await task.value
        #expect(ranAt == .seconds(5))
    }

    @Test func `throwing delay counts from the call while the main actor is busy`() async throws {
        let clock = ManualClock()
        var ranAt: Duration?
        let task: Task<Void, any Error> = DelayedTask(delay: .seconds(5), clock: clock) { ranAt = clock.now.offset }
        clock.advance(by: .seconds(6))
        try await task.value
        #expect(ranAt == .seconds(6))
    }

    @Test func `first repetition counts from the call and later ones from the previous end`() async throws {
        let clock = ManualClock()
        var ranAt: [Duration] = []
        let task = RepeatingTask(interval: .seconds(5), clock: clock) {
            ranAt.append(clock.now.offset)
            // The handler itself takes two seconds.
            clock.advance(by: .seconds(2))
            return ranAt.count < 3
        }
        clock.advance(by: .seconds(4))
        for step in [Duration.seconds(1), .seconds(5), .seconds(5)] {
            try await clock.waitUntilSleeping()
            clock.advance(by: step)
        }
        await task.value
        #expect(ranAt == [.seconds(5), .seconds(12), .seconds(19)])
    }

    @Test(arguments: [Double.infinity, .greatestFiniteMagnitude, 1e19])
    func `endless delays wait and can be cancelled`(seconds: Double) async {
        let delayed: Task<Void, any Error> = DelayedTask(delay: seconds) { Issue.record("The delay ended") }
        let repeating = RepeatingTask(interval: seconds) {
            Issue.record("The interval ended")
            return false
        }
        // Gives both time to start sleeping on the real clock.
        for _ in 0 ..< 100 {
            await Task.yield()
        }
        delayed.cancel()
        repeating.cancel()
        await #expect(throws: CancellationError.self) { try await delayed.value }
        await repeating.value
    }

    @Test func `longest duration waits and can be cancelled`() async {
        let delayed: Task<Void, any Error> = DelayedTask(delay: .seconds(Int64.max), clock: ContinuousClock()) {
            Issue.record("The delay ended")
        }
        for _ in 0 ..< 100 {
            await Task.yield()
        }
        delayed.cancel()
        await #expect(throws: CancellationError.self) { try await delayed.value }
    }

    @Test(arguments: [-Double.infinity, -1, 0])
    func `negative delays run at once`(seconds: Double) async {
        var runs = 0
        let task: Task<Void, Never> = DelayedTask(delay: seconds) { runs += 1 }
        await task.value
        await RepeatingTask(interval: seconds) {
            runs += 1
            return runs < 3
        }.value
        #expect(runs == 3)
    }

    #if os(macOS) || os(Linux)
        @Test func `delay that is not a number stops with precondition failure`() async {
            await #expect(processExitsWith: .failure) {
                await (DelayedTask(delay: .nan) {} as Task<Void, Never>).value
            }
            await #expect(processExitsWith: .failure) {
                await RepeatingTask(interval: .nan) { false }.value
            }
        }
    #endif
}
