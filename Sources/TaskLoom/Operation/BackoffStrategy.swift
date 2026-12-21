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
    /// - Parameter attempt: The zero-indexed attempt number (0 = first retry).
    /// - Returns: The duration to wait before the next attempt.
    public func delay(for attempt: Int) -> Duration {
        switch self {
            case .none:
                return .zero

            case let .constant(duration):
                return duration

            case let .linear(base):
                return base * (attempt + 1)

            case let .exponential(base, max):
                let delay = base.doubled(times: attempt)
                if let max {
                    return min(delay, max)
                }
                return delay

            case let .exponentialWithJitter(base, max):
                let baseDelay = base.doubled(times: attempt)
                let cappedDelay = max.map { min(baseDelay, $0) } ?? baseDelay
                // Add random jitter between 0% and 100% of the delay
                let jitterFactor = Double.random(in: 0.0 ... 1.0)
                return cappedDelay * jitterFactor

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
            delays[min(attempt, delays.count - 1)]
        }
    }
}

// MARK: - Duration Arithmetic

private extension Duration {
    /// The longest delay a strategy produces. Its whole seconds still fit in `Duration.components`.
    static let longestDelay = Duration.seconds(Int64.max)

    /// Returns this duration doubled `exponent` times, saturating instead of overflowing.
    func doubled(times exponent: Int) -> Duration {
        self * (1 << Swift.min(exponent, Int.bitWidth - 2))
    }

    static func * (lhs: Duration, rhs: Int) -> Duration {
        let (product, overflow) = lhs.attoseconds.multipliedReportingOverflow(by: Int128(rhs))
        return overflow ? longestDelay : min(Duration(attoseconds: product), longestDelay)
    }

    static func * (lhs: Duration, rhs: Double) -> Duration {
        Duration(attoseconds: Int128(Double(lhs.attoseconds) * rhs))
    }
}
