#if canImport(Combine)
    import Combine
    import Foundation

    public extension Publisher where Failure == Never {

        /// Passes each value to an asynchronous handler, one at a time and in order.
        ///
        /// The method returns when the publisher finishes, the handler returns `false`, or the task is
        /// cancelled, and the subscription ends with it. The handler runs in the caller's isolation, so an
        /// actor can iterate its own publisher and update its own state.
        ///
        /// Values that arrive while the handler is running are buffered without a limit, so none are lost.
        /// Memory use grows for as long as the handler is slower than the publisher. For the same reason the
        /// publisher receives unlimited demand. An endless publisher that sends its values while being subscribed
        /// to, such as `(0...).publisher`, never returns. Use Combine's `values` sequence for those, or when only
        /// the values requested one by one should be produced.
        ///
        /// - Parameter over: Receives each value. Return `false` to stop.
        nonisolated(nonsending) func iterate(_ over: nonisolated(nonsending) (Self.Output) async -> Bool) async {
            let (values, continuation) = AsyncStream<ReceivedValue<Output>>.makeStream(bufferingPolicy: .unbounded)
            let subscription = sink(
                receiveCompletion: { _ in continuation.finish() },
                receiveValue: { continuation.yield(ReceivedValue(value: $0)) }
            )
            defer { subscription.cancel() }
            for await received in values {
                // The stream still hands out buffered values after cancellation.
                guard !Task.isCancelled, await over(received.value) else {
                    break
                }
            }
        }
    }

    public extension Publisher {

        /// Passes each value to an asynchronous throwing handler, one at a time and in order.
        ///
        /// The method returns when the publisher finishes, the handler returns `false`, or the task is
        /// cancelled, and the subscription ends with it. The handler runs in the caller's isolation, so an
        /// actor can iterate its own publisher and update its own state.
        ///
        /// Values that arrive while the handler is running are buffered without a limit, so none are lost.
        /// Memory use grows for as long as the handler is slower than the publisher. For the same reason the
        /// publisher receives unlimited demand. An endless publisher that sends its values while being subscribed
        /// to, such as `(0...).publisher`, never returns. Use Combine's `values` sequence for those, or when only
        /// the values requested one by one should be produced.
        ///
        /// - Parameter over: Receives each value. Return `false` to stop.
        /// - Throws: The publisher's failure, or any error thrown by the handler.
        nonisolated(nonsending) func iterate(_ over: nonisolated(nonsending) (Self.Output) async throws -> Bool) async throws {
            let (values, continuation) = AsyncThrowingStream<ReceivedValue<Output>, any Error>.makeStream(bufferingPolicy: .unbounded)
            let subscription = sink(
                receiveCompletion: { completion in
                    switch completion {
                        case .finished: continuation.finish()
                        case let .failure(error): continuation.finish(throwing: error)
                    }
                },
                receiveValue: { continuation.yield(ReceivedValue(value: $0)) }
            )
            defer { subscription.cancel() }
            for try await received in values {
                // The stream still hands out buffered values after cancellation.
                guard !Task.isCancelled, try await over(received.value) else {
                    break
                }
            }
        }
    }

    /// Moves a value from the publisher to the handler. Combine does not require outputs to be sendable, and
    /// each value is handed to exactly one handler call, as with Combine's own `values` sequence.
    private struct ReceivedValue<Value>: @unchecked Sendable {
        let value: Value
    }

#endif
