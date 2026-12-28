#if canImport(Combine)
    import Combine
    import Foundation

    private extension DispatchQueue {
        /// Creates a serial queue that runs on a global queue. Combine schedules each value separately,
        /// so using a global queue directly, which is concurrent, would deliver values out of order.
        ///
        /// The quality of service is set explicitly because the default global queue does not specify one:
        /// it would adopt that of the code sending the value.
        static func serial(targeting queue: DispatchQueue, qos: DispatchQoS) -> DispatchQueue {
            DispatchQueue(label: "TaskLoom.\(queue.label)", qos: qos, target: queue)
        }
    }

    /// Every call creates its own serial queue, so values are delivered one at a time and in order.
    /// Publishers returned by separate calls run concurrently. Subscribers of the same returned publisher
    /// share its queue, so a slow one delays the others.
    public extension Publisher {

        /// short-hand method to receiving on main thread
        func receiveOnMain() -> Publishers.ReceiveOn<Self, DispatchQueue> {
            receive(on: DispatchQueue.main)
        }

        /// short-hand method to receiving on a serial background dispatch queue
        func receiveOnBackground() -> Publishers.ReceiveOn<Self, DispatchQueue> {
            receive(on: .serial(targeting: .background, qos: .background))
        }

        /// short-hand method to receiving on a serial low-priority dispatch queue
        func receiveOnLow() -> Publishers.ReceiveOn<Self, DispatchQueue> {
            receive(on: .serial(targeting: .low, qos: .utility))
        }

        /// short-hand method to receiving on a serial normal-priority dispatch queue
        func receiveOnNormal() -> Publishers.ReceiveOn<Self, DispatchQueue> {
            receive(on: .serial(targeting: .normal, qos: .default))
        }

        /// short-hand method to receiving on a serial high-priority dispatch queue
        func receiveOnHigh() -> Publishers.ReceiveOn<Self, DispatchQueue> {
            receive(on: .serial(targeting: .high, qos: .userInitiated))
        }

        /// short-hand method to processing on main thread
        func subscribeOnMain() -> Publishers.SubscribeOn<Self, DispatchQueue> {
            subscribe(on: DispatchQueue.main)
        }

        /// short-hand method to processing on a serial background-priority dispatch queue
        func subscribeOnBackground() -> Publishers.SubscribeOn<Self, DispatchQueue> {
            subscribe(on: .serial(targeting: .background, qos: .background))
        }

        /// short-hand method to processing on a serial low-priority dispatch queue
        func subscribeOnLow() -> Publishers.SubscribeOn<Self, DispatchQueue> {
            subscribe(on: .serial(targeting: .low, qos: .utility))
        }

        /// short-hand method to processing on a serial normal-priority dispatch queue
        func subscribeOnNormal() -> Publishers.SubscribeOn<Self, DispatchQueue> {
            subscribe(on: .serial(targeting: .normal, qos: .default))
        }

        /// short-hand method to processing on a serial high-priority dispatch queue
        func subscribeOnHigh() -> Publishers.SubscribeOn<Self, DispatchQueue> {
            subscribe(on: .serial(targeting: .high, qos: .userInitiated))
        }
    }

#endif
