import Foundation

/// Defines strategies for calculating delay between retry attempts.
public enum BackoffStrategy: Sendable {
    /// No delay between retries.
    case none
    /// Constant delay between each retry.
    case constant(Duration)
    /// Linearly increasing delay: base * (attempt + 1).
    case linear(base: Duration)
    /// Exponentially increasing delay: base * 2^attempt, with optional maximum cap.
    case exponential(base: Duration, max: Duration? = nil)
    /// Exponential backoff with random jitter to prevent thundering herd.
    case exponentialWithJitter(base: Duration, max: Duration? = nil)
    /// Custom delay calculation based on attempt number (0-indexed).
    case custom(@Sendable (Int) -> Duration)

    /// Calculates the delay duration for a given retry attempt.
    ///
    /// Delays that grow beyond what a clock can sleep stay at that limit.
    ///
    /// - Parameter attempt: The zero-indexed attempt number (0 = first retry). Except for ``custom(_:)``,
    ///   which receives it unchanged, a negative number counts as 0.
    /// - Returns: The duration to wait before the next attempt.
    public func delay(for attempt: Int) -> Duration {
        let retry = max(attempt, 0)
        switch self {
            case .none:
                return .zero

            case let .constant(duration):
                return duration

            case let .linear(base):
                return base.multiplied(by: Int128(retry) + 1)

            case let .exponential(base, max):
                let delay = base.doubled(times: retry)
                if let max {
                    return min(delay, max)
                }
                return delay

            case let .exponentialWithJitter(base, max):
                let baseDelay = base.doubled(times: retry)
                let cappedDelay = max.map { min(baseDelay, $0) } ?? baseDelay
                // Add random jitter between 0% and 100% of the delay
                let jitterFactor = Double.random(in: 0.0 ... 1.0)
                return Duration(attoseconds: Int128(Double(cappedDelay.attoseconds) * jitterFactor))

            case let .custom(calculator):
                return calculator(attempt)
        }
    }
}

// MARK: - Convenience Initializers

public extension BackoffStrategy {
    /// Creates an exponential backoff strategy with common defaults.
    /// - Parameters:
    ///   - base: Base delay duration. Defaults to 100 milliseconds.
    ///   - max: Maximum delay cap. Defaults to 30 seconds.
    /// - Returns: An exponential backoff strategy.
    static func exponentialDefault(
        base: Duration = .milliseconds(100),
        max: Duration = .seconds(30)
    ) -> BackoffStrategy {
        .exponential(base: base, max: max)
    }

    /// Creates a backoff strategy with fixed delays for each attempt.
    /// - Parameter delays: Array of delays for each attempt. Last delay is reused for additional attempts.
    /// - Returns: A custom backoff strategy.
    static func fixed(_ delays: [Duration]) -> BackoffStrategy {
        guard !delays.isEmpty else {
            return .none
        }
        return .custom { attempt in
            delays[min(max(attempt, 0), delays.count - 1)]
        }
    }
}

// MARK: - Duration Arithmetic

private extension Duration {
    /// Returns this duration doubled `exponent` times, saturating instead of overflowing.
    func doubled(times exponent: Int) -> Duration {
        multiplied(by: 1 << Int128(Swift.min(exponent, Int.bitWidth - 2)))
    }

    /// Returns this duration times `factor`, saturating instead of overflowing.
    func multiplied(by factor: Int128) -> Duration {
        let (product, overflow) = attoseconds.multipliedReportingOverflow(by: factor)
        guard !overflow else {
            return self < .zero ? .zero - .longestWait : .longestWait
        }
        return Duration(attoseconds: product).limitedToLongestWait
    }
}
