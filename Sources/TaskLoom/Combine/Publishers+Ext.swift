#if canImport(Combine)
    import Combine
    import Foundation

    /// Extension for publishers, hadding easier integration
    public extension Publishers {

        /// Returns a publisher that emits the current date repeatedly while it has a subscriber.
        ///
        /// - Parameters:
        ///   - interval: Time in seconds between values.
        ///   - runLoop: The run loop that fires the timer. Defaults to the main run loop, so the timer works
        ///     wherever it is created. Another run loop must be kept running by its thread, or the timer never fires.
        ///   - mode: The run loop mode in which the timer fires.
        static func timer(_ interval: TimeInterval, runLoop: RunLoop = .main, mode: RunLoop.Mode = .default) -> Autoconnect<Timer.TimerPublisher> {
            Timer.publish(every: interval, on: runLoop, in: mode).autoconnect()
        }
    }

#endif
