#if canImport(Combine)
    import Combine
    import Foundation
    import TaskLoom
    import Testing

    /// Covers `iterate` with publishers that drop values sent without demand, and calls from actor-isolated owners.
    @Suite(.timeLimit(.minutes(1))) @MainActor struct PublisherIterateTests {
        @Test func `values sent while the handler is suspended are delivered in order`() async {
            let model = Model()
            let release = TestSignal()
            let started = TestSignal()
            let iteration = Task {
                await model.collect {
                    await started.signal()
                    await release.wait()
                }
            }
            await model.waitUntilSubscribed()
            model.subject.send(0)
            await started.wait()
            for value in 1 ..< 1000 {
                model.subject.send(value)
            }
            model.subject.send(completion: .finished)
            await release.signal()
            await iteration.value
            #expect(model.received == Array(0 ..< 1000))
        }

        @Test func `throwing iterate delivers values sent while the handler is suspended`() async throws {
            let subject = PassthroughSubject<Int, any Error>()
            let release = TestSignal()
            let started = TestSignal()
            var received: [Int] = []
            var isSubscribed = false
            let iteration = Task {
                try await subject.handleEvents(receiveSubscription: { _ in isSubscribed = true }).iterate { value in
                    if value == 0 {
                        await started.signal()
                        await release.wait()
                    }
                    received.append(value)
                    return true
                }
            }
            while !isSubscribed {
                await Task.yield()
            }
            subject.send(0)
            await started.wait()
            for value in 1 ..< 100 {
                subject.send(value)
            }
            subject.send(completion: .finished)
            await release.signal()
            try await iteration.value
            #expect(received == Array(0 ..< 100))
        }

        @Test func `notifications posted while the handler is suspended are delivered in order`() async {
            let name = Notification.Name("PublisherIterateTests.\(UUID())")
            let release = TestSignal()
            let started = TestSignal()
            var received: [Int] = []
            var isSubscribed = false
            let iteration = Task {
                await name.publisher()
                    .handleEvents(receiveSubscription: { _ in isSubscribed = true })
                    .compactMap { $0.userInfo?["value"] as? Int }
                    .iterate { value in
                        if value == 0 {
                            await started.signal()
                            await release.wait()
                        }
                        received.append(value)
                        return value < 5
                    }
            }
            while !isSubscribed {
                await Task.yield()
            }
            name.post(userInfo: ["value": 0])
            await started.wait()
            for value in 1 ... 5 {
                name.post(userInfo: ["value": value])
            }
            await release.signal()
            await iteration.value
            #expect(received == [0, 1, 2, 3, 4, 5])
        }

        @Test func `values sent before a failure are delivered before it is thrown`() async {
            struct Failure: Error {}
            let subject = PassthroughSubject<Int, any Error>()
            var received: [Int] = []
            var isSubscribed = false
            let iteration = Task {
                try await subject.handleEvents(receiveSubscription: { _ in isSubscribed = true }).iterate { value in
                    received.append(value)
                    return true
                }
            }
            while !isSubscribed {
                await Task.yield()
            }
            for value in 0 ..< 10 {
                subject.send(value)
            }
            subject.send(completion: .failure(Failure()))
            await #expect(throws: Failure.self) { try await iteration.value }
            #expect(received == Array(0 ..< 10))
        }

        @Test func `cancellation skips buffered values`() async {
            var received: [Int] = []
            let iteration = Task {
                await (0 ..< 10).publisher.iterate { value in
                    received.append(value)
                    withUnsafeCurrentTask { $0?.cancel() }
                    return true
                }
            }
            await iteration.value
            #expect(received == [0])
        }

        @Test func `published property can be iterated by its owner`() async {
            let model = Model()
            var received: [Int] = []
            await model.$count.iterate { value in
                received.append(value)
                model.count = value + 1
                return value < 3
            }
            #expect(received == [0, 1, 2, 3])
        }

        @Test func `actor can iterate its own subject`() async {
            let owner = SubjectOwner()
            #expect(await owner.collect() == [1, 2])
        }

        @Test func `actors can iterate their own publishers that may fail`() async throws {
            let owner = SubjectOwner()
            #expect(try await owner.collectThrowing() == [1, 2])
            let model = Model()
            #expect(try await model.collectThrowing() == [1, 2])
        }

        @Test func `stopping cancels the upstream subscription once`() async {
            struct Failure: Error {}
            var cancellations = 0
            await CurrentValueSubject<Int, Never>(1)
                .handleEvents(receiveCancel: { cancellations += 1 })
                .iterate { _ in false }
            #expect(cancellations == 1)

            cancellations = 0
            let subject = CurrentValueSubject<Int, any Error>(1)
            let publisher = subject.handleEvents(receiveCancel: { cancellations += 1 })

            try? await publisher.iterate { _ in false }
            #expect(cancellations == 1)

            await #expect(throws: Failure.self) {
                try await publisher.iterate { _ in throw Failure() }
            }
            #expect(cancellations == 2)

            let started = TestSignal()
            let iteration = Task {
                try await publisher.iterate { _ in
                    await started.signal()
                    return true
                }
            }
            await started.wait()
            iteration.cancel()
            _ = await iteration.result
            #expect(cancellations == 3)
        }
    }

    @MainActor private final class Model {
        let subject = PassthroughSubject<Int, Never>()
        @Published var count = 0
        private(set) var received: [Int] = []
        private var isSubscribed = false

        /// Runs `onFirst` for the first value, and records every value.
        func collect(onFirst: () async -> Void) async {
            isSubscribed = true
            await subject.iterate { value in
                if value == 0 {
                    await onFirst()
                }
                self.received.append(value)
                return true
            }
        }

        func collectThrowing() async throws -> [Int] {
            let subject = CurrentValueSubject<Int, any Error>(1)
            try await subject.iterate { value in
                self.received.append(value)
                subject.send(value + 1)
                return value < 2
            }
            return received
        }

        func waitUntilSubscribed() async {
            // `collect` subscribes before it first suspends.
            while !isSubscribed {
                await Task.yield()
            }
        }
    }

    private actor SubjectOwner {
        private let subject = CurrentValueSubject<Int, Never>(1)
        private let failingSubject = CurrentValueSubject<Int, any Error>(1)
        private var received: [Int] = []

        func collect() async -> [Int] {
            await subject.iterate { value in
                self.received.append(value)
                self.subject.send(value + 1)
                return value < 2
            }
            return received
        }

        func collectThrowing() async throws -> [Int] {
            try await failingSubject.iterate { value in
                self.received.append(value)
                self.failingSubject.send(value + 1)
                return value < 2
            }
            return received
        }
    }

#endif
