#if canImport(Combine)
    import Combine
    import Foundation
    @testable import TaskLoom
    import Testing

    @Suite(.serialized) struct PublisherAsyncTests {

        // MARK: - iterate() for Non-Throwing Publishers

        @Test func `iterate processes all values`() async {
            let values = [1, 2, 3, 4, 5]
            let publisher = values.publisher
            var collected: [Int] = []

            await publisher.iterate { value in
                collected.append(value)
                return true
            }

            #expect(collected == values)
        }

        @Test func `iterate stops early when returning false`() async {
            let values = [1, 2, 3, 4, 5]
            let publisher = values.publisher
            var collected: [Int] = []

            await publisher.iterate { value in
                collected.append(value)
                return value < 3 // Stop after collecting 3
            }

            #expect(collected == [1, 2, 3])
        }

        @Test func `iterate handles empty publisher`() async {
            let publisher = Empty<Int, Never>()
            var iterationCount = 0

            await publisher.iterate { _ in
                iterationCount += 1
                return true
            }

            #expect(iterationCount == 0)
        }

        @Test func `iterate works with deferred sequence`() async {
            // Use a deferred sequence publisher
            let publisher = Deferred {
                [1, 2, 3].publisher
            }

            var collected: [Int] = []
            await publisher.iterate { value in
                collected.append(value)
                return true
            }

            #expect(collected == [1, 2, 3])
        }

        // MARK: - iterate() for Throwing Publishers

        @Test func `iterate throwing processes all values`() async throws {
            let values = [1, 2, 3]
            let publisher = values.publisher
                .setFailureType(to: Error.self)
            var collected: [Int] = []

            try await publisher.iterate { value in
                collected.append(value)
                return true
            }

            #expect(collected == values)
        }

        @Test func `iterate throwing stops early when returning false`() async throws {
            let values = [1, 2, 3, 4, 5]
            let publisher = values.publisher
                .setFailureType(to: Error.self)
            var collected: [Int] = []

            try await publisher.iterate { value in
                collected.append(value)
                return value < 2
            }

            #expect(collected == [1, 2])
        }

        @Test func `iterate throwing propagates error`() async {
            struct StreamError: Error {}

            // Use a publisher that emits values then fails
            let publisher = [1, 2].publisher
                .setFailureType(to: StreamError.self)
                .append(Fail(error: StreamError()))

            var collected: [Int] = []
            do {
                try await publisher.iterate { value in
                    collected.append(value)
                    return true
                }
                Issue.record("Expected error to be thrown")
            } catch is StreamError {
                // Expected - error was propagated
                #expect(collected == [1, 2])
            } catch {
                Issue.record("Expected StreamError but got \(error)")
            }
        }

        // MARK: - Schedulers

        @Test func `receive on helpers preserve order`() async {
            let source = (0 ..< 2000).publisher
            let expected = Array(0 ..< 2000)
            for await values in source.receiveOnBackground().collect().values {
                #expect(values == expected)
            }
            for await values in source.receiveOnLow().collect().values {
                #expect(values == expected)
            }
            for await values in source.receiveOnNormal().collect().values {
                #expect(values == expected)
            }
            for await values in source.receiveOnHigh().collect().values {
                #expect(values == expected)
            }
        }

        // MARK: - Future.asynchronous()

        @Test
        @MainActor func `future asynchronous returns result`() async {
            let publisher = Future<Int, Error>.asynchronous {
                42
            }

            var result: Int?
            var cancellable: AnyCancellable?

            await withCheckedContinuation { continuation in
                cancellable = publisher.sink(
                    receiveCompletion: { _ in continuation.resume() },
                    receiveValue: { result = $0 }
                )
            }

            _ = cancellable // Keep alive

            #expect(result == 42)
        }

        @Test
        @MainActor func `future asynchronous propagates error`() async {
            struct AsyncError: Error {}

            let publisher = Future<Int, AsyncError>.asynchronous {
                throw AsyncError()
            }

            var didReceiveError = false
            var cancellable: AnyCancellable?

            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                cancellable = publisher.sink(
                    receiveCompletion: { completion in
                        if case .failure = completion {
                            didReceiveError = true
                        }
                        continuation.resume()
                    },
                    receiveValue: { _ in }
                )
            }

            _ = cancellable

            #expect(didReceiveError)
        }

        @Test
        @MainActor func `future asynchronous executes async code`() async {
            let publisher = Future<String, Error>.asynchronous {
                try? await Task.sleep(for: .milliseconds(10))
                return "async result"
            }

            var result: String?
            var cancellable: AnyCancellable?

            await withCheckedContinuation { continuation in
                cancellable = publisher.sink(
                    receiveCompletion: { _ in continuation.resume() },
                    receiveValue: { result = $0 }
                )
            }

            _ = cancellable

            #expect(result == "async result")
        }

        @Test(.timeLimit(.minutes(1)))
        @MainActor func `future asynchronous is cancelled with its last subscriber`() async {
            let started = TestSignal()
            let cancelled = TestSignal()
            let publisher = Future<Int, Never>.asynchronous { () async -> Int in
                await started.signal()
                try? await Task.sleep(for: .seconds(3600))
                if Task.isCancelled {
                    await cancelled.signal()
                }
                return 1
            }

            let subscription = publisher.sink { _ in }
            await started.wait()
            subscription.cancel()
            await cancelled.wait()
        }

        @Test(.timeLimit(.minutes(1)))
        @MainActor func `future asynchronous keeps running for remaining subscribers`() async {
            let release = TestSignal()
            let publisher = Future<Bool, Never>.asynchronous { () async -> Bool in
                await release.wait()
                return Task.isCancelled
            }

            let leaving = publisher.sink { _ in }
            var remaining: AnyCancellable?
            let wasCancelled = await withCheckedContinuation { continuation in
                remaining = publisher.sink { continuation.resume(returning: $0) }
                leaving.cancel()
                Task { await release.signal() }
            }

            _ = remaining // Keep alive
            #expect(!wasCancelled)
        }
    }

#endif
