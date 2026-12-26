import Foundation
@testable import TaskLoom
import Testing

struct CancellationPolicyTests {
    private enum Failure: Error { case transient, permanent }
    private actor Counter {
        var value = 0
        func increment() -> Int {
            value += 1; return value
        }
    }

    @Test func `cancelled semaphore wait does not need permit`() async throws {
        let semaphore = AsyncSemaphore(limit: 1)
        try await semaphore.wait()
        let waiting = Task { try await semaphore.wait() }
        while await semaphore.waitingCount == 0 {
            await Task.yield()
        }
        waiting.cancel()
        do { try await waiting.value; Issue.record("Expected cancellation") } catch { #expect(error is CancellationError) }
        #expect(await semaphore.waitingCount == 0)
        #expect(await semaphore.availablePermits == 0)
        await semaphore.signal()
        #expect(await semaphore.availablePermits == 1)
    }

    @Test func `cancelled acquisition never runs work`() async {
        let semaphore = AsyncSemaphore(limit: 1)
        let ready = TestSignal()
        let counter = Counter()
        let task = Task {
            await ready.wait()
            return try await semaphore.withPermit { await counter.increment() }
        }
        task.cancel()
        await ready.signal()
        do { _ = try await task.value; Issue.record("Expected cancellation") } catch { #expect(error is CancellationError) }
        #expect(await counter.value == 0)
        #expect(await semaphore.availablePermits == 1)
    }

    @Test func `cancellation racing release does not leak permit`() async throws {
        for _ in 0 ..< 100 {
            let semaphore = AsyncSemaphore(limit: 1)
            try await semaphore.wait()
            let task = Task { try await semaphore.withPermit { 1 } }
            while await semaphore.waitingCount == 0 {
                await Task.yield()
            }
            task.cancel()
            await semaphore.signal()
            _ = await task.result
            #expect(await semaphore.availablePermits == 1)
            #expect(await semaphore.waitingCount == 0)
        }
    }

    @Test func `retry rejects permanent errors`() async {
        let counter = Counter()
        let operation = AsyncOperation<Int> {
            _ = await counter.increment()
            throw Failure.permanent
        }.retry(4, decide: { ($0 as? Failure) == .transient ? .retry : .stop })
        do { _ = try await operation.execute(); Issue.record("Expected failure") } catch { #expect((error as? Failure) == .permanent) }
        #expect(await counter.value == 1)
    }

    @Test func `cancellation error does not retry or recover`() async {
        let counter = Counter()
        let operation = AsyncOperation<Int> {
            _ = await counter.increment()
            throw CancellationError()
        }.retry(4).recover { _ in
            Issue.record("Cancellation must not recover")
            return 0
        }.fallback(10)
        do { _ = try await operation.execute(); Issue.record("Expected cancellation") } catch { #expect(error is CancellationError) }
        #expect(await counter.value == 1)
    }

    @Test func `retry does not retry after cancellation error`() async {
        let counter = Counter()
        let operation = AsyncOperation<Int> {
            _ = await counter.increment()
            throw CancellationError()
        }.retry(4)
        await #expect(throws: CancellationError.self) { try await operation.execute() }
        #expect(await counter.value == 1)
    }

    @Test func `fallback propagates cancellation error`() async {
        let counter = Counter()
        let operation = AsyncOperation<Int> { throw CancellationError() }
            .fallback {
                _ = await counter.increment()
                return 10
            }
        await #expect(throws: CancellationError.self) { try await operation.execute() }
        #expect(await counter.value == 0)
    }

    @Test func `recover propagates cancellation error`() async {
        let counter = Counter()
        let operation = AsyncOperation<Int> { throw CancellationError() }
            .recover { _ in
                _ = await counter.increment()
                return 10
            }
        await #expect(throws: CancellationError.self) { try await operation.execute() }
        #expect(await counter.value == 0)
    }

    @Test func `recovery receives ordinary failure`() async throws {
        let value = try await AsyncOperation<Int> { throw Failure.permanent }
            .recover { error in
                #expect((error as? Failure) == .permanent)
                return 42
            }.execute()
        #expect(value == 42)
    }

    @Test func `all settled preserves optional success and child cancellation`() async throws {
        let results = try await AsyncOperation<Int?>.allSettled([
            AsyncOperation { nil },
            AsyncOperation { throw CancellationError() },
            AsyncOperation { 3 }
        ]).execute()
        #expect(results.count == 3)
        #expect(try results[0].get() == nil)
        if case let .failure(error) = results[1] {
            #expect(error is CancellationError)
        } else {
            Issue.record("Expected cancellation result")
        }
        #expect(try results[2].get() == 3)
    }
}
