#if canImport(Combine)
    import Combine
    import Foundation
    import TaskLoom
    import Testing

    @Suite(.timeLimit(.minutes(1))) struct PublisherSchedulerTests {
        @Test func `timer created in a nonisolated async function ticks`() async {
            let ticks = AsyncStream<Void>.makeStream()
            let timer = Publishers.timer(0.01).sink { _ in ticks.continuation.yield() }
            var received = 0
            for await _ in ticks.stream {
                received += 1
                if received == 2 {
                    break
                }
            }
            timer.cancel()
            #expect(received == 2)
        }

        @Test @MainActor func `timer created on the main thread ticks until cancelled`() async {
            var ticks = 0
            let timer = Publishers.timer(0.01).sink { _ in ticks += 1 }
            while ticks < 2 {
                await Task.yield()
            }
            timer.cancel()
            let ticksWhenCancelled = ticks
            // A second timer shows that the run loop kept firing timers.
            for await _ in Publishers.timer(0.01).prefix(3).values {}
            #expect(ticks == ticksWhenCancelled)
        }

        @Test func `timer created on a dispatch queue ticks`() async {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue(label: "timer").async {
                    let subscription = SubscriptionBox()
                    subscription.value = Publishers.timer(0.01).first().sink { _ in
                        withExtendedLifetime(subscription) {
                            continuation.resume()
                        }
                    }
                }
            }
        }

        @Test(arguments: [DispatchQoS.background, .userInteractive])
        func `normal helpers use the default quality of service`(sender: DispatchQoS) async {
            let received = await qualityOfService(sentFrom: sender) { $0.receiveOnNormal().eraseToAnyPublisher() }
            #expect(received == .default)
            let subscribed = await qualityOfService(sentFrom: sender) { _ in
                Deferred { Just(()) }.subscribeOnNormal().eraseToAnyPublisher()
            }
            #expect(subscribed == .default)
        }

        /// The quality of service a value arrives with when the subscription starts on a queue with `sender`.
        private func qualityOfService(
            sentFrom sender: DispatchQoS,
            through schedule: @escaping @Sendable (Just<Void>) -> AnyPublisher<Void, Never>
        ) async -> DispatchQoS.QoSClass? {
            await withCheckedContinuation { continuation in
                DispatchQueue(label: "sender", qos: sender).async {
                    let subscription = SubscriptionBox()
                    subscription.value = schedule(Just(())).sink { _ in
                        withExtendedLifetime(subscription) {
                            continuation.resume(returning: DispatchQoS.QoSClass(rawValue: qos_class_self()))
                        }
                    }
                }
            }
        }
    }

    /// Keeps a subscription alive until its first value has arrived.
    /// Safe to share because `value` is set once and never read: the closure of the subscription only retains the box.
    private final class SubscriptionBox: @unchecked Sendable {
        var value: AnyCancellable?
    }

#endif
