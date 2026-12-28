import Synchronization
import TaskLoom
import TaskLoomTesting
import Testing

@Suite(.timeLimit(.minutes(1))) struct RateLimiterTests {
    @Test func `burst tokens are available immediately`() async throws {
        let clock = ManualClock()
        let limiter = RateLimiter(rate: 1, per: .seconds(1), burst: 3, clock: clock)
        for _ in 0 ..< 3 {
            try await limiter.acquire()
        }
        #expect(clock.sleepingCount == 0)
        #expect(await limiter.waitingCount == 0)
    }

    @Test func `acquire after burst waits for one refill interval`() async throws {
        let clock = ManualClock()
        let limiter = RateLimiter(rate: 3, per: .seconds(1), burst: 1, clock: clock)
        try await limiter.acquire()
        let task = Task {
            try await limiter.acquire()
            return clock.now.offset
        }
        try await clock.waitUntilSleeping()
        #expect(await limiter.waitingCount == 1)
        clock.advance(by: .milliseconds(333))
        try await clock.waitUntilSleeping()
        #expect(await limiter.waitingCount == 1)
        clock.advance(by: .milliseconds(1))
        #expect(try await task.value == .milliseconds(334))
        #expect(await limiter.waitingCount == 0)
    }

    @Test func `refill is capped at burst after long idle`() async throws {
        let clock = ManualClock()
        let limiter = RateLimiter(rate: 1, per: .seconds(1), burst: 2, clock: clock)
        try await limiter.acquire()
        try await limiter.acquire()
        clock.advance(by: .seconds(60))
        try await limiter.acquire()
        try await limiter.acquire()
        #expect(clock.sleepingCount == 0)
        let task = Task {
            try await limiter.acquire()
            return clock.now.offset
        }
        try await clock.waitUntilSleeping()
        #expect(await limiter.waitingCount == 1)
        clock.advance(by: .seconds(1))
        #expect(try await task.value == .seconds(61))
    }

    @Test func `fractional refills add up without drift`() async throws {
        let clock = ManualClock()
        let limiter = RateLimiter(rate: 3, per: .seconds(1), burst: 2, clock: clock)
        try await limiter.acquire()
        try await limiter.acquire()
        var tasks: [Task<Void, any Error>] = []
        for index in 1 ... 3 {
            tasks.append(Task { try await limiter.acquire() })
            try await waitForWaitingCount(index, on: limiter)
        }
        // Tokens are due at 1/3 s, 2/3 s and exactly 1 s; each wake-up is rounded up to the next millisecond.
        for (waiting, step) in [(2, Duration.milliseconds(333)), (1, .milliseconds(332)), (0, .milliseconds(332))] {
            try await clock.waitUntilSleeping()
            clock.advance(by: step)
            #expect(clock.sleepingCount == 1)
            #expect(await limiter.waitingCount == waiting + 1)
            clock.advance(by: .milliseconds(1))
            try await waitForWaitingCount(waiting, on: limiter)
        }
        #expect(clock.now.offset == .seconds(1))
        for task in tasks {
            try await task.value
        }
    }

    @Test func `late wake up starts at most burst waiters`() async throws {
        let clock = ManualClock()
        let limiter = RateLimiter(rate: 1, per: .seconds(1), burst: 2, clock: clock)
        try await limiter.acquire()
        try await limiter.acquire()
        var waiters: [Task<Void, any Error>] = []
        for index in 1 ... 5 {
            waiters.append(Task { try await limiter.acquire() })
            try await waitForWaitingCount(index, on: limiter)
        }
        try await clock.waitUntilSleeping()
        // Ten tokens' worth of time passes at once, but the bucket only holds two.
        clock.advance(by: .seconds(10))
        try await clock.waitUntilSleeping()
        #expect(await limiter.waitingCount == 3)
        for remaining in [2, 1, 0] {
            try await clock.waitUntilSleeping()
            clock.advance(by: .seconds(1))
            try await waitForWaitingCount(remaining, on: limiter)
        }
        for waiter in waiters {
            try await waiter.value
        }
    }

    @Test func `waiters are served in arrival order`() async throws {
        let clock = ManualClock()
        let limiter = RateLimiter(rate: 1, per: .seconds(1), burst: 1, clock: clock)
        try await limiter.acquire()
        var waiters: [Task<Void, any Error>] = []
        for index in 1 ... 3 {
            waiters.append(Task { try await limiter.acquire() })
            try await waitForWaitingCount(index, on: limiter)
        }
        for (index, waiter) in waiters.enumerated() {
            try await clock.waitUntilSleeping()
            clock.advance(by: .seconds(1))
            try await waiter.value
            #expect(await limiter.waitingCount == waiters.count - index - 1)
        }
    }

    @Test func `later caller does not overtake queued waiter`() async throws {
        let manual = ManualClock()
        let limiter = RateLimiter(rate: 1, per: .seconds(1), burst: 1, clock: LateWakingClock(base: manual))
        try await limiter.acquire()
        let first = Task { try await limiter.acquire() }
        try await waitForWaitingCount(1, on: limiter)
        try await manual.waitUntilSleeping()
        // The token is now due, but the limiter has not woken up to hand it to `first`.
        manual.advance(by: .seconds(1))
        let later = Task { try await limiter.acquire() }
        try await waitForWaitingCount(2, on: limiter)
        manual.advance(by: LateWakingClock.lag)
        try await first.value
        #expect(await limiter.waitingCount == 1)
        try await manual.waitUntilSleeping()
        manual.advance(by: .seconds(1) + LateWakingClock.lag)
        try await later.value
    }

    @Test func `cancelled head waiter throws and next waiter is served on time`() async throws {
        let clock = ManualClock()
        let limiter = RateLimiter(rate: 1, per: .seconds(1), burst: 1, clock: clock)
        try await limiter.acquire()
        let head = Task { try await limiter.acquire() }
        try await waitForWaitingCount(1, on: limiter)
        let next = Task {
            try await limiter.acquire()
            return clock.now.offset
        }
        try await waitForWaitingCount(2, on: limiter)
        head.cancel()
        await #expect(throws: CancellationError.self) { try await head.value }
        #expect(await limiter.waitingCount == 1)
        try await clock.waitUntilSleeping()
        clock.advance(by: .seconds(1))
        #expect(try await next.value == .seconds(1))
    }

    @Test func `cancelling the only waiter keeps its token`() async throws {
        let clock = ManualClock()
        let limiter = RateLimiter(rate: 1, per: .seconds(1), burst: 1, clock: clock)
        try await limiter.acquire()
        let waiter = Task { try await limiter.acquire() }
        try await clock.waitUntilSleeping()
        waiter.cancel()
        await #expect(throws: CancellationError.self) { try await waiter.value }
        #expect(await limiter.waitingCount == 0)
        // The task that serves waiters stops sleeping when nobody waits.
        while clock.sleepingCount > 0 {
            try Task.checkCancellation()
            await Task.yield()
        }
        clock.advance(by: .seconds(1))
        try await limiter.acquire()
        let afterRefill = Task { try await limiter.acquire() }
        try await waitForWaitingCount(1, on: limiter)
        try await clock.waitUntilSleeping()
        clock.advance(by: .seconds(1))
        try await afterRefill.value
    }

    @Test func `already cancelled caller throws without taking token`() async throws {
        let clock = ManualClock()
        let limiter = RateLimiter(rate: 1, per: .seconds(1), burst: 1, clock: clock)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await limiter.acquire()
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        try await limiter.acquire()
        #expect(clock.sleepingCount == 0)
        #expect(await limiter.waitingCount == 0)
    }

    @Test func `limited operation starts when token is available`() async throws {
        let clock = ManualClock()
        let limiter = RateLimiter(rate: 1, per: .seconds(1), burst: 1, clock: clock)
        let operation = AsyncOperation { clock.now.offset }.limited(by: limiter)
        #expect(try await operation.execute() == .zero)
        let second = Task { try await operation.execute() }
        try await clock.waitUntilSleeping()
        clock.advance(by: .seconds(1))
        #expect(try await second.value == .seconds(1))
    }

    @Test func `limited task starts when token is available`() async throws {
        let clock = ManualClock()
        let limiter = RateLimiter(rate: 1, per: .seconds(1), burst: 1, clock: clock)
        let operation = AsyncTask { clock.now.offset }.limited(by: limiter)
        #expect(try await operation.execute() == .zero)
        let second = Task { try await operation.execute() }
        try await clock.waitUntilSleeping()
        clock.advance(by: .seconds(1))
        #expect(try await second.value == .seconds(1))
    }

    @Test func `trace shows waiting for permit while waiting for token`() async throws {
        let clock = ManualClock()
        let recorder = OperationTraceRecorder(recordsEvents: true)
        let limiter = RateLimiter(rate: 1, per: .seconds(1), burst: 1, clock: clock)
        try await limiter.acquire()
        let task = Task {
            try await AsyncOperation { 1 }.limited(by: limiter).traced("limited", recorder: recorder).execute()
        }
        try await waitForWaitingCount(1, on: limiter)
        #expect(await recorder.activeOperations().first?.waitingForPermit == true)
        try await clock.waitUntilSleeping()
        clock.advance(by: .seconds(1))
        #expect(try await task.value == 1)
        #expect(await recorder.events().map(\.kind) == [.started, .waitingForPermit, .acquiredPermit, .succeeded])
    }

    @Test func `trace reports cancelled token wait`() async throws {
        let recorder = OperationTraceRecorder(recordsEvents: true)
        let limiter = RateLimiter(rate: 1, per: .seconds(1), burst: 1, clock: ManualClock())
        try await limiter.acquire()
        let task = Task {
            try await AsyncOperation { 1 }.limited(by: limiter).traced("limited", recorder: recorder).execute()
        }
        try await waitForWaitingCount(1, on: limiter)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        let kinds = await recorder.events().map(\.kind)
        #expect(kinds.filter { $0 != .cancellationRequested } == [.started, .waitingForPermit, .permitWaitCancelled, .failed])
    }

    @Test func `low priority first waiter does not lower the priority of serving the others`() async throws {
        let manual = ManualClock()
        let clock = PriorityRecordingClock(base: manual)
        let limiter = RateLimiter(rate: 1, per: .seconds(1), burst: 1, clock: clock)
        try await limiter.acquire()
        let first = Task.detached(priority: .low) { try await limiter.acquire() }
        try await waitForWaitingCount(1, on: limiter)
        let second = Task.detached(priority: .high) { try await limiter.acquire() }
        try await waitForWaitingCount(2, on: limiter)
        for waiter in [first, second] {
            try await manual.waitUntilSleeping()
            manual.advance(by: .seconds(1))
            try await waiter.value
        }
        let priorities = clock.sleepPriorities.withLock { $0 }
        #expect(priorities.count == 2)
        #expect(priorities.allSatisfy { $0 >= .high })
    }

    @Test func `task local values of a finished waiter are released while others wait`() async throws {
        let clock = ManualClock()
        let limiter = RateLimiter(rate: 1, per: .seconds(1), burst: 1, clock: clock)
        try await limiter.acquire()
        weak var released: RequestContext?
        var second: Task<Void, any Error>?
        defer { second?.cancel() }
        do {
            let context = RequestContext()
            released = context
            let first = RequestContext.$current.withValue(context) { Task { try await limiter.acquire() } }
            try await waitForWaitingCount(1, on: limiter)
            second = Task { try await limiter.acquire() }
            try await waitForWaitingCount(2, on: limiter)
            first.cancel()
            _ = await first.result
        }
        #expect(await limiter.waitingCount == 1)
        // The first task's own storage may be freed just after its result is available.
        for _ in 0 ..< 10000 where released != nil {
            await Task.yield()
        }
        #expect(released == nil)
    }

    @Test func `token returned after a time jump does not exceed burst`() async throws {
        let manual = ManualClock()
        let clock = ReadHookClock(base: manual)
        let limiter = RateLimiter(rate: 1, per: .seconds(1), burst: 1, clock: clock)
        try await limiter.acquire()
        var waiters: [Task<Void, any Error>] = []
        for index in 1 ... 4 {
            waiters.append(Task { try await limiter.acquire() })
            try await waitForWaitingCount(index, on: limiter)
        }
        try await manual.waitUntilSleeping()
        let head = waiters[0]
        clock.onNextReads([
            // The limiter is about to serve the first waiter.
            { head.cancel() },
            // The device sleeps before that waiter resumes and returns its token.
            { manual.advance(by: .seconds(10)) }
        ])
        manual.advance(by: .seconds(1))
        await #expect(throws: CancellationError.self) { try await head.value }
        try await waiters[1].value
        try await manual.waitUntilSleeping()
        #expect(await limiter.waitingCount == 2)
        for waiter in waiters {
            waiter.cancel()
        }
    }

    @Test func `token returned after later ones were used does not exceed burst`() async throws {
        for _ in 0 ..< 50 {
            let clock = ManualClock()
            let limiter = RateLimiter(rate: 1, per: .seconds(1), burst: 1, clock: clock)
            try await limiter.acquire()
            // At this priority, the first waiter usually resumes after the second one was served.
            let first = Task.detached(priority: .background) { try await limiter.acquire() }
            try await waitForWaitingCount(1, on: limiter)
            let others = [Task { try await limiter.acquire() }, Task { try await limiter.acquire() }]
            try await waitForWaitingCount(3, on: limiter)
            try await clock.waitUntilSleeping()
            clock.advance(by: .seconds(1))
            try await waitForWaitingCount(2, on: limiter)
            try await clock.waitUntilSleeping()
            // Cancelling first would let the first waiter return its token in time for the second one.
            clock.advance(by: .seconds(1))
            first.cancel()
            _ = await first.result
            while await limiter.waitingCount == 2 {
                try Task.checkCancellation()
                await Task.yield()
            }
            // The third caller needs the token of the next second.
            #expect(await limiter.waitingCount == 1)
            others.forEach { $0.cancel() }
        }
    }

    @Test func `limited operation cancelled before it starts returns its token`() async throws {
        let manual = ManualClock()
        let clock = ReadHookClock(base: manual)
        let limiter = RateLimiter(rate: 1, per: .seconds(1), burst: 1, clock: clock)
        // The limiter reads the time in the caller's task, just before it hands out the token.
        clock.onNextReads([{ withUnsafeCurrentTask { $0?.cancel() } }])
        let task = Task {
            try await AsyncOperation { Issue.record("The cancelled operation ran") }.limited(by: limiter).execute()
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        // Would wait for a refill, on a clock that never advances, if the token were lost.
        try await limiter.acquire()
        #expect(manual.sleepingCount == 0)
    }

    @Test func `unlimited burst and rate can be used`() async throws {
        let clock = ManualClock()
        let unlimitedBurst = RateLimiter(rate: 1, per: .seconds(60), burst: .max, clock: clock)
        let unlimitedRate = RateLimiter(rate: .max, per: .seconds(1), burst: 100, clock: clock)
        for limiter in [unlimitedBurst, unlimitedRate] {
            for _ in 0 ..< 50 {
                try await limiter.acquire()
            }
        }
        clock.advance(by: .seconds(20))
        for limiter in [unlimitedBurst, unlimitedRate] {
            for _ in 0 ..< 100 {
                try await limiter.acquire()
            }
        }
        #expect(clock.sleepingCount == 0)
    }

    @Test(arguments: [Duration.seconds(Int64.max), Duration(attoseconds: .max)])
    func `longest period can be waited for and cancelled`(period: Duration) async throws {
        let limiter = RateLimiter(rate: 1, per: period, burst: 2)
        try await limiter.acquire()
        try await limiter.acquire()
        let waiter = Task { try await limiter.acquire() }
        try await waitForWaitingCount(1, on: limiter)
        // Gives the limiter time to start sleeping on the real clock.
        for _ in 0 ..< 100 {
            await Task.yield()
        }
        waiter.cancel()
        await #expect(throws: CancellationError.self) { try await waiter.value }
    }

    @Test func `random cancellation never exceeds burst plus refill`() async throws {
        for _ in 0 ..< 20 {
            let clock = ManualClock()
            let burst = Int.random(in: 1 ... 4)
            let rate = Int.random(in: 1 ... 5)
            let limiter = RateLimiter(rate: rate, per: .seconds(1), burst: burst, clock: clock)
            let starts = Mutex<[Duration]>([])
            let finished = Atomic(0)
            let callers = (0 ..< 40).map { _ in
                Task {
                    defer { finished.add(1, ordering: .sequentiallyConsistent) }
                    try await limiter.acquire()
                    starts.withLock { $0.append(clock.now.offset) }
                }
            }
            while finished.load(ordering: .sequentiallyConsistent) < callers.count {
                // Moves the clock only once every served caller has recorded its start. The order matters: nobody
                // is served while the limiter sleeps, so the counts cannot change after the first check.
                guard clock.sleepingCount > 0,
                      await limiter.waitingCount + finished.load(ordering: .sequentiallyConsistent) == callers.count else {
                    try Task.checkCancellation()
                    await Task.yield()
                    continue
                }
                let cancelled = Bool.random() ? callers.randomElement() : nil
                cancelled?.cancel()
                clock.advance(by: .milliseconds(Int.random(in: 1 ... 900)))
                // A token it gives back may serve another caller.
                _ = await cancelled?.result
            }
            let times = starts.withLock { $0 }.sorted()
            for first in times.indices {
                for last in times.indices[first...] {
                    let refilled = (times[last] - times[first]) * rate / .seconds(1)
                    #expect(Double(last - first + 1) <= Double(burst) + refilled + 1e-9, "burst \(burst), rate \(rate)")
                }
            }
        }
    }

    private func waitForWaitingCount(_ count: Int, on limiter: RateLimiter) async throws {
        while await limiter.waitingCount != count {
            try Task.checkCancellation()
            await Task.yield()
        }
    }
}

/// Reads time from a `ManualClock` but wakes sleepers late, so a token can fall due while its waiter is still queued.
private struct LateWakingClock: Clock {
    static let lag = Duration.seconds(3600)
    let base: ManualClock

    var now: ManualClock.Instant {
        base.now
    }

    var minimumResolution: Duration {
        base.minimumResolution
    }

    func sleep(until deadline: ManualClock.Instant, tolerance: Duration? = nil) async throws {
        try await base.sleep(until: deadline.advanced(by: Self.lag))
    }
}

/// Stands for a value, such as a trace context, that a caller carries in its task-local storage.
private final class RequestContext: Sendable {
    @TaskLocal static var current: RequestContext?
}

/// Records the priority of each task that sleeps on it.
private struct PriorityRecordingClock: Clock {
    let base: ManualClock
    let sleepPriorities = PriorityLog()

    final class PriorityLog: Sendable {
        private let priorities = Mutex<[TaskPriority]>([])

        func withLock<Value: Sendable>(_ body: (inout [TaskPriority]) -> Value) -> Value {
            priorities.withLock { body(&$0) }
        }
    }

    var now: ManualClock.Instant {
        base.now
    }

    var minimumResolution: Duration {
        base.minimumResolution
    }

    func sleep(until deadline: ManualClock.Instant, tolerance: Duration? = nil) async throws {
        sleepPriorities.withLock { $0.append(Task.currentPriority) }
        try await base.sleep(until: deadline)
    }
}

/// Reads time from a `ManualClock` and runs a closure on each of the next reads, to force an interleaving.
private struct ReadHookClock: Clock {
    let base: ManualClock
    private let hooks = Hooks()

    private final class Hooks: Sendable {
        let pending = Mutex<[@Sendable () -> Void]>([])
    }

    /// Runs one closure per read, just before the time is read.
    func onNextReads(_ closures: [@Sendable () -> Void]) {
        hooks.pending.withLock { $0 = closures }
    }

    var now: ManualClock.Instant {
        let hook = hooks.pending.withLock { $0.isEmpty ? nil : $0.removeFirst() }
        hook?()
        return base.now
    }

    var minimumResolution: Duration {
        base.minimumResolution
    }

    func sleep(until deadline: ManualClock.Instant, tolerance: Duration? = nil) async throws {
        try await base.sleep(until: deadline)
    }
}
