import Dispatch
import Foundation
import Synchronization
@testable import TaskLoom
import Testing

@Suite(.timeLimit(.minutes(1))) struct AsyncOperationSerialQueueTests {
    @Test func `returns the value and rethrows the error`() async throws {
        let queue = AsyncOperationSerialQueue(name: "Results")
        #expect(try await queue.enqueue { 42 } == 42)
        await #expect(throws: Failure(id: 1)) {
            try await queue.enqueue { throw Failure(id: 1) }
        }
    }

    @Test func `runs one operation at a time`() async throws {
        let queue = AsyncOperationSerialQueue(name: "Serial")
        let events = EventLog()
        let firstStarted = TestSignal()
        let releaseFirst = TestSignal()
        let first = Task {
            try await queue.enqueue {
                await events.append("first started")
                await firstStarted.signal()
                await releaseFirst.wait()
                await events.append("first finished")
            }
        }
        await firstStarted.wait()
        let second = Task {
            try await queue.enqueue { await events.append("second started") }
        }
        try await waitUntil { await queue.waitingCount == 1 }
        #expect(await events.entries == ["first started"])

        await releaseFirst.signal()
        try await first.value
        try await second.value
        #expect(await events.entries == ["first started", "first finished", "second started"])
    }

    @Test func `runs sequential enqueues from one task in order`() async throws {
        let queue = AsyncOperationSerialQueue(name: "Sequential FIFO")
        let events = EventLog()
        for index in 0 ..< 5 {
            try await queue.enqueue { await events.append("\(index)") }
        }
        #expect(await events.entries == ["0", "1", "2", "3", "4"])
    }

    @Test @MainActor func `runs calls from one isolation context in call order`() async throws {
        let queue = AsyncOperationSerialQueue(name: "MainActor FIFO")
        let events = EventLog()
        let releaseBlocker = TestSignal()
        let blocker = Task { try await queue.enqueue { await releaseBlocker.wait() } }
        try await waitUntil { await queue.isBusy }
        // Each task starts on the main actor in creation order and reaches the queue in that order.
        let callers = (0 ..< 10).map { index in
            Task { try await queue.enqueue { await events.append("\(index)") } }
        }
        try await waitUntil { await queue.waitingCount == 10 }

        await releaseBlocker.signal()
        try await blocker.value
        for caller in callers {
            try await caller.value
        }
        #expect(await events.entries == (0 ..< 10).map { "\($0)" })
    }

    @Test func `cancelled queued caller is skipped and leaves promptly`() async throws {
        let queue = AsyncOperationSerialQueue(name: "Skip on cancel")
        let events = EventLog()
        let releaseFirst = TestSignal()
        let first = Task { try await queue.enqueue { await releaseFirst.wait() } }
        try await waitUntil { await queue.isBusy }
        let second = Task {
            try await queue.enqueue { await events.append("second ran") }
        }
        try await waitUntil { await queue.waitingCount == 1 }

        second.cancel()
        // The first operation is still suspended, so this returning proves the caller left promptly.
        await #expect(throws: CancellationError.self) { try await second.value }
        #expect(await queue.waitingCount == 0)

        await releaseFirst.signal()
        try await first.value
        try await queue.enqueue { await events.append("third ran") }
        #expect(await events.entries == ["third ran"])
    }

    @Test func `already cancelled caller does not run its operation`() async {
        let queue = AsyncOperationSerialQueue(name: "Already cancelled")
        let events = EventLog()
        let caller = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await queue.enqueue { await events.append("ran") }
        }
        await #expect(throws: CancellationError.self) { try await caller.value }
        #expect(await events.entries.isEmpty)
        #expect(await queue.isBusy == false)
    }

    @Test func `cancelling the caller cancels its running operation`() async throws {
        let queue = AsyncOperationSerialQueue(name: "Cancel running")
        let events = EventLog()
        let started = TestSignal()
        let caller = Task {
            try await queue.enqueue {
                await started.signal()
                await suspendUntilCancelled()
                await events.append("cancelled: \(Task.isCancelled)")
                try Task.checkCancellation()
            }
        }
        await started.wait()

        caller.cancel()
        await #expect(throws: CancellationError.self) { try await caller.value }
        #expect(await events.entries == ["cancelled: true"])
        #expect(try await queue.enqueue { 1 } == 1)
    }

    @Test func `failing operation does not stop the next one`() async throws {
        let queue = AsyncOperationSerialQueue(name: "Failure")
        let releaseFirst = TestSignal()
        let first = Task {
            try await queue.enqueue {
                await releaseFirst.wait()
                throw Failure(id: 1)
            }
        }
        try await waitUntil { await queue.isBusy }
        let second = Task { try await queue.enqueue { 2 } }
        try await waitUntil { await queue.waitingCount == 1 }

        await releaseFirst.signal()
        await #expect(throws: Failure(id: 1)) { try await first.value }
        #expect(try await second.value == 2)
    }

    @Test func `cancel all fails waiters cancels the running operation and keeps the queue usable`() async throws {
        let queue = AsyncOperationSerialQueue(name: "Cancel all")
        let events = EventLog()
        let started = TestSignal()
        let running = Task {
            try await queue.enqueue {
                await started.signal()
                await suspendUntilCancelled()
                await events.append("running cancelled: \(Task.isCancelled)")
                try Task.checkCancellation()
            }
        }
        await started.wait()
        let waiting = (0 ..< 2).map { index in
            Task { try await queue.enqueue { await events.append("waiter \(index) ran") } }
        }
        try await waitUntil { await queue.waitingCount == 2 }

        await queue.cancelAll()
        for waiter in waiting {
            await #expect(throws: CancellationError.self) { try await waiter.value }
        }
        await #expect(throws: CancellationError.self) { try await running.value }
        #expect(await events.entries == ["running cancelled: true"])

        #expect(try await queue.enqueue { 3 } == 3)
    }

    @Test func `cancel all on an idle queue is harmless`() async throws {
        let queue = AsyncOperationSerialQueue(name: "Idle cancel all")
        await queue.cancelAll()
        #expect(try await queue.enqueue { 1 } == 1)
    }

    @Test func `operation that ignores cancel all keeps its result and holds the queue`() async throws {
        let queue = AsyncOperationSerialQueue(name: "Uncooperative")
        let events = EventLog()
        let started = TestSignal()
        let releaseRunning = TestSignal()
        let running = Task {
            try await queue.enqueue {
                await started.signal()
                await releaseRunning.wait()
                await events.append("running finished")
                return 1
            }
        }
        await started.wait()

        await queue.cancelAll()
        let later = Task {
            try await queue.enqueue {
                await events.append("later ran")
                return 2
            }
        }
        try await waitUntil { await queue.waitingCount == 1 }
        #expect(await events.entries.isEmpty)

        await releaseRunning.signal()
        #expect(try await running.value == 1)
        #expect(try await later.value == 2)
        #expect(await events.entries == ["running finished", "later ran"])
    }

    @Test func `operation can enqueue onto another queue`() async throws {
        let outer = AsyncOperationSerialQueue(name: "Outer")
        let inner = AsyncOperationSerialQueue(name: "Inner")
        let value = try await outer.enqueue {
            try await inner.enqueue { 1 } + 1
        }
        #expect(value == 2)
    }

    @Test func `task that outlives its queue can enqueue onto a queue at the same address`() async throws {
        let release = TestSignal()
        let target = Mutex<AsyncOperationSerialQueue?>(nil)
        let (address, followUp) = try await {
            let old = AsyncOperationSerialQueue(name: "Old")
            let followUp = try await old.enqueue {
                Task {
                    await release.wait()
                    return try await target.withLock { $0 }?.enqueue { 1 }
                }
            }
            return (ObjectIdentifier(old), followUp)
        }()
        // The allocator usually hands out the freed address at once. If it never does, any queue must still work.
        for _ in 0 ..< 10000 {
            let new = AsyncOperationSerialQueue(name: "New")
            target.withLock { $0 = new }
            if ObjectIdentifier(new) == address {
                break
            }
        }
        await release.signal()
        #expect(try await followUp.value == 1)
    }

    #if os(macOS) || os(Linux)
        @Test func `caller cancelled between getting its turn and starting skips its operation`() async {
            await #expect(processExitsWith: .success) {
                await withOneFreeThread {
                    for _ in 0 ..< 20 {
                        let queue = AsyncOperationSerialQueue(name: "Cancel caller before start")
                        let caller = Mutex<Task<Void, any Error>?>(nil)
                        let task = Task.detached {
                            // Created before the operation's own task, so it runs between the turn and the start.
                            Task.detached {
                                while caller.withLock({ $0 }) == nil {}
                                caller.withLock { $0 }?.cancel()
                            }
                            try await queue.enqueue { precondition(!Task.isCancelled, "Started after cancellation") }
                        }
                        caller.withLock { $0 = task }
                        _ = await task.result
                    }
                }
            }
        }

        @Test func `cancel all between getting a turn and starting skips the operation`() async {
            await #expect(processExitsWith: .success) {
                await withOneFreeThread {
                    for _ in 0 ..< 20 {
                        let queue = AsyncOperationSerialQueue(name: "Cancel all before start")
                        let task = Task.detached {
                            try await queue.enqueueThenCancelAll { precondition(!Task.isCancelled, "Started after cancellation") }
                        }
                        _ = await task.result
                    }
                }
            }
        }

        @Test func `enqueuing onto the same queue through a nested queue stops the process`() async {
            await #expect(processExitsWith: .failure) {
                let outer = AsyncOperationSerialQueue(name: "Outer")
                let inner = AsyncOperationSerialQueue(name: "Inner")
                _ = try? await outer.enqueue {
                    try await inner.enqueue {
                        try await outer.enqueue { 1 }
                    }
                }
            }
        }

        @Test func `enqueuing onto the same queue from its operation stops the process`() async {
            await #expect(processExitsWith: .failure) {
                let queue = AsyncOperationSerialQueue(name: "Reentrant")
                _ = try? await queue.enqueue {
                    try await queue.enqueue { 1 }
                }
            }
        }
    #endif

    @Test func `accepts main actor operations`() async throws {
        let queue = AsyncOperationSerialQueue(name: "MainActor operation")
        let value = try await queue.enqueue { @MainActor in
            MainActor.assertIsolated()
            return 1
        }
        #expect(value == 1)
    }
}

private struct Failure: Error, Equatable {
    let id: Int
}

private actor EventLog {
    private(set) var entries: [String] = []

    func append(_ entry: String) {
        entries.append(entry)
    }
}

#if os(macOS) || os(Linux)
    /// Runs `body` with one free thread for concurrent tasks, so tasks of equal priority start in creation order.
    /// Only for exit tests, whose process has no other work.
    private func withOneFreeThread(_ body: @Sendable () async -> Void) async {
        let release = DispatchSemaphore(value: 0)
        let blockedCount = Atomic(0)
        let blockers = ProcessInfo.processInfo.activeProcessorCount - 1
        for _ in 0 ..< blockers {
            Task.detached {
                blockedCount.add(1, ordering: .relaxed)
                block(on: release)
            }
        }
        while blockedCount.load(ordering: .relaxed) < blockers {
            await Task.yield()
        }
        await body()
        for _ in 0 ..< blockers {
            release.signal()
        }
    }

    private extension AsyncOperationSerialQueue {
        /// Queues `cancelAll()` on this actor, where it can run once `enqueue` has its turn and suspends.
        func enqueueThenCancelAll(_ operation: @escaping @Sendable () async throws -> Void) async throws {
            Task { self.cancelAll() }
            try await enqueue(operation)
        }
    }

    /// Semaphores cannot be waited on directly in an asynchronous function.
    private func block(on semaphore: DispatchSemaphore) {
        semaphore.wait()
    }
#endif

/// Suspends until the current task is cancelled.
private func suspendUntilCancelled() async {
    let (stream, continuation) = AsyncStream<Never>.makeStream()
    await withTaskCancellationHandler {
        for await _ in stream {}
    } onCancel: {
        continuation.finish()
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
