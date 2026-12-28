@testable import TaskLoom
import Testing

@Suite(.timeLimit(.minutes(1))) struct SingleFlightTests {
    @Test func `concurrent callers share one execution`() async throws {
        let flight = SingleFlight<String, Int>()
        let runs = Counter()
        let release = TestSignal()
        let callers = (0 ..< 5).map { _ in
            Task {
                try await flight.run(key: "a") {
                    await runs.increment()
                    await release.wait()
                    return 42
                }
            }
        }
        try await waitUntil { await flight.waiterCount(for: "a") == 5 }
        await release.signal()
        for caller in callers {
            #expect(try await caller.value == 42)
        }
        #expect(await runs.value == 1)
        #expect(await flight.waiterCount(for: "a") == nil)
    }

    @Test func `all waiters receive the same error`() async throws {
        let flight = SingleFlight<String, Int>()
        let runs = Counter()
        let release = TestSignal()
        let callers = (0 ..< 3).map { _ in
            Task {
                try await flight.run(key: "a") {
                    let run = await runs.increment()
                    await release.wait()
                    throw Failure(run: run)
                }
            }
        }
        try await waitUntil { await flight.waiterCount(for: "a") == 3 }
        await release.signal()
        for caller in callers {
            await #expect(throws: Failure(run: 1)) { try await caller.value }
        }
        #expect(await flight.waiterCount(for: "a") == nil)
    }

    @Test func `finished success is not cached`() async throws {
        let flight = SingleFlight<String, Int>()
        let runs = Counter()
        let first = try await flight.run(key: "a") { await runs.increment() }
        let second = try await flight.run(key: "a") { await runs.increment() }
        #expect(first == 1)
        #expect(second == 2)
    }

    @Test func `finished failure is not cached`() async throws {
        let flight = SingleFlight<String, Int>()
        await #expect(throws: Failure(run: 1)) {
            try await flight.run(key: "a") { throw Failure(run: 1) }
        }
        #expect(try await flight.run(key: "a") { 2 } == 2)
    }

    @Test func `different keys run independently`() async throws {
        let flight = SingleFlight<String, Int>()
        let releaseA = TestSignal()
        let callerA = Task {
            try await flight.run(key: "a") {
                await releaseA.wait()
                return 1
            }
        }
        try await waitUntil { await flight.waiterCount(for: "a") == 1 }
        #expect(try await flight.run(key: "b") { 2 } == 2)
        #expect(await flight.waiterCount(for: "a") == 1)
        await releaseA.signal()
        #expect(try await callerA.value == 1)
    }

    @Test func `cancelled waiter leaves promptly while others get the value`() async throws {
        let flight = SingleFlight<String, Int>()
        let release = TestSignal()
        let operationCancelled = Recorder()
        let first = Task {
            try await flight.run(key: "a") {
                await release.wait()
                await operationCancelled.record(Task.isCancelled)
                return 42
            }
        }
        try await waitUntil { await flight.waiterCount(for: "a") == 1 }
        let second = Task { try await flight.run(key: "a") { 0 } }
        try await waitUntil { await flight.waiterCount(for: "a") == 2 }

        second.cancel()
        // The shared operation is still suspended, so this returning proves the waiter left promptly.
        await #expect(throws: CancellationError.self) { try await second.value }
        #expect(await flight.waiterCount(for: "a") == 1)

        await release.signal()
        #expect(try await first.value == 42)
        #expect(await operationCancelled.value == false)
    }

    @Test func `cancelling every waiter cancels the flight and clears the key`() async throws {
        let flight = SingleFlight<String, Int>()
        let release = TestSignal()
        let operationCancelled = Recorder()
        let callers = (0 ..< 2).map { _ in
            Task {
                try await flight.run(key: "a") {
                    await release.wait()
                    await operationCancelled.record(Task.isCancelled)
                    return 1
                }
            }
        }
        try await waitUntil { await flight.waiterCount(for: "a") == 2 }

        for caller in callers {
            caller.cancel()
            await #expect(throws: CancellationError.self) { try await caller.value }
        }
        #expect(await flight.waiterCount(for: "a") == nil)
        // The cancelled operation is still suspended, so this value comes from a new flight.
        #expect(try await flight.run(key: "a") { 2 } == 2)

        await release.signal()
        try await waitUntil { await operationCancelled.value != nil }
        #expect(await operationCancelled.value == true)
    }

    @Test func `already cancelled caller does not start a flight`() async {
        let flight = SingleFlight<String, Int>()
        let runs = Counter()
        let caller = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await flight.run(key: "a") { await runs.increment() }
        }
        await #expect(throws: CancellationError.self) { try await caller.value }
        #expect(await runs.value == 0)
        #expect(await flight.waiterCount(for: "a") == nil)
    }

    @Test func `stale completion does not evict a newer flight`() async throws {
        let flight = SingleFlight<String, Int>()
        let releaseOld = TestSignal()
        let oldReturned = TestSignal()
        let releaseNew = TestSignal()
        let old = Task {
            try await flight.run(key: "a") {
                await releaseOld.wait()
                await oldReturned.signal()
                return 1
            }
        }
        try await waitUntil { await flight.waiterCount(for: "a") == 1 }
        old.cancel()
        await #expect(throws: CancellationError.self) { try await old.value }

        let newer = Task {
            try await flight.run(key: "a") {
                await releaseNew.wait()
                return 2
            }
        }
        try await waitUntil { await flight.waiterCount(for: "a") == 1 }
        await releaseOld.signal()
        await oldReturned.wait()

        let joiner = Task { try await flight.run(key: "a") { 3 } }
        try await waitUntil { await flight.waiterCount(for: "a") == 2 }
        await releaseNew.signal()
        #expect(try await newer.value == 2)
        #expect(try await joiner.value == 2)
        #expect(await flight.waiterCount(for: "a") == nil)
    }

    @Test func `higher priority caller raises the flights priority`() async throws {
        guard #available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *) else {
            return
        }
        let flight = SingleFlight<String, TaskPriority>()
        let release = TestSignal()
        let low = Task(priority: .background) {
            try await flight.run(key: "a") {
                await release.wait()
                return Task.currentPriority
            }
        }
        try await waitUntil { await flight.waiterCount(for: "a") == 1 }
        let high = Task(priority: .high) { try await flight.run(key: "a") { .background } }
        try await waitUntil { await flight.waiterCount(for: "a") == 2 }
        await release.signal()
        #expect(try await high.value >= .high)
        _ = try await low.value
    }

    @Test func `flight starts at the raised priority of its caller`() async throws {
        guard #available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *) else {
            return
        }
        let flight = SingleFlight<String, TaskPriority>()
        let release = TestSignal()
        let caller = Task(priority: .background) {
            await release.wait()
            return try await flight.run(key: "a") { Task.currentPriority }
        }
        caller.escalatePriority(to: .high)
        await release.signal()
        #expect(try await caller.value >= .high)
    }

    @Test func `operation may run a different key`() async throws {
        let flight = SingleFlight<String, Int>()
        let value = try await flight.run(key: "a") {
            try await flight.run(key: "b") { 1 } + 1
        }
        #expect(value == 2)
    }

    @Test func `flight can join another that stopped waiting for it`() async throws {
        let flight = SingleFlight<String, Int>()
        let innerStarted = TestSignal()
        let outerLeft = TestSignal()
        let innerJoined = TestSignal()
        let outer = Task {
            try await flight.run(key: "outer") {
                let nested = Task {
                    try await flight.run(key: "inner") {
                        await innerStarted.signal()
                        await outerLeft.wait()
                        return try await flight.run(key: "outer") { -1 } + 1
                    }
                }
                await innerJoined.wait()
                nested.cancel()
                _ = await nested.result
                await outerLeft.signal()
                // Stays in progress until the inner operation has joined.
                try await waitUntil { await flight.waiterCount(for: "outer") == 2 }
                return 10
            }
        }
        await innerStarted.wait()
        let inner = Task { try await flight.run(key: "inner") { 0 } }
        try await waitUntil { await flight.waiterCount(for: "inner") == 2 }
        await innerJoined.signal()
        #expect(try await outer.value == 10)
        #expect(try await inner.value == 11)
    }

    @Test func `flight can join another right after that one cancelled its call`() async throws {
        for _ in 0 ..< 50 {
            let flight = SingleFlight<String, Int>()
            let outerLeft = TestSignal()
            let innerJoined = TestSignal()
            // The priorities let the inner operation continue before the cancelled call is cleaned up.
            let outer = Task.detached(priority: .background) {
                try await flight.run(key: "outer") {
                    let nested = Task(priority: .high) {
                        try await flight.run(key: "inner") {
                            await outerLeft.wait()
                            return try await flight.run(key: "outer") { -1 } + 1
                        }
                    }
                    await innerJoined.wait()
                    nested.cancel()
                    await outerLeft.signal()
                    // Stays in progress until the inner operation has joined.
                    try await waitUntil { await flight.waiterCount(for: "outer") == 2 }
                    return 10
                }
            }
            try await waitUntil { await flight.waiterCount(for: "inner") == 1 }
            let inner = Task { try await flight.run(key: "inner") { 0 } }
            try await waitUntil { await flight.waiterCount(for: "inner") == 2 }
            await innerJoined.signal()
            #expect(try await inner.value == 11)
            #expect(try await outer.value == 10)
        }
    }

    @Test func `independent flights can wait for one shared flight`() async throws {
        let flight = SingleFlight<String, Int>()
        let release = TestSignal()
        let shared = Task {
            try await flight.run(key: "shared") {
                await release.wait()
                return 1
            }
        }
        try await waitUntil { await flight.waiterCount(for: "shared") == 1 }
        let callers = ["a", "b"].map { key in
            Task { try await flight.run(key: key) { try await flight.run(key: "shared") { 0 } + 1 } }
        }
        try await waitUntil { await flight.waiterCount(for: "shared") == 3 }
        await release.signal()
        #expect(try await shared.value == 1)
        for caller in callers {
            #expect(try await caller.value == 2)
        }
    }

    #if os(macOS) || os(Linux)
        @Test func `independent flights waiting for each other stop with precondition failure`() async {
            await #expect(processExitsWith: .failure) {
                let flight = SingleFlight<String, Int>()
                let aStarted = TestSignal()
                let bStarted = TestSignal()
                async let a = flight.run(key: "a") {
                    await aStarted.signal()
                    await bStarted.wait()
                    return try await flight.run(key: "b") { 1 }
                }
                async let b = flight.run(key: "b") {
                    await bStarted.signal()
                    await aStarted.wait()
                    return try await flight.run(key: "a") { 2 }
                }
                _ = try? await (a, b)
            }
        }

        @Test func `longer cycle stops with precondition failure`() async {
            await #expect(processExitsWith: .failure) {
                let flight = SingleFlight<Int, Int>()
                await withTaskGroup { group in
                    for key in 0 ..< 3 {
                        group.addTask {
                            _ = try? await flight.run(key: key) {
                                try await waitUntil { await flight.waiterCount(for: (key + 1) % 3) != nil }
                                return try await flight.run(key: (key + 1) % 3) { 0 }
                            }
                        }
                    }
                }
            }
        }

        @Test func `key that is not equal to itself stops with precondition failure`() async {
            await #expect(processExitsWith: .failure) {
                _ = try? await SingleFlight<Double, Int>().run(key: .nan) { 1 }
            }
        }

        @Test func `joining own flight stops with precondition failure`() async {
            await #expect(processExitsWith: .failure) {
                let flight = SingleFlight<String, Int>()
                _ = try? await flight.run(key: "a") {
                    try await flight.run(key: "b") {
                        try await flight.run(key: "a") { 1 }
                    }
                }
            }
        }
    #endif
}

private struct Failure: Error, Equatable {
    let run: Int
}

private actor Counter {
    private(set) var value = 0

    @discardableResult
    func increment() -> Int {
        value += 1
        return value
    }
}

private actor Recorder {
    private(set) var value: Bool?

    func record(_ value: Bool) {
        self.value = value
    }
}

/// Yields until `condition` holds; ordering comes from actor state, not elapsed time.
/// Throws on cancellation so the suite's time limit can end a test that would never satisfy it.
private func waitUntil(_ condition: @Sendable () async -> Bool) async throws {
    while await !condition() {
        try Task.checkCancellation()
        await Task.yield()
    }
}
