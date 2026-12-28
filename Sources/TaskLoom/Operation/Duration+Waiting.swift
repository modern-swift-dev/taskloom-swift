extension Duration {
    /// The longest time TaskLoom waits, about 146 billion years. Clocks sleep until an instant, and the standard
    /// clocks stop the process when that instant, now plus the duration, has too many seconds for an `Int64`.
    static let longestWait = Duration.seconds(Int64.max / 2)

    /// This duration, or ``longestWait`` if it is longer than a clock can sleep.
    var limitedToLongestWait: Duration {
        min(self, .longestWait)
    }

    /// Converts a delay in seconds. Values that are too long to wait for, including infinity, become
    /// ``longestWait``, and negative ones become zero.
    static func delay(seconds: Double, parameterName: String) -> Duration {
        precondition(!seconds.isNaN, "\(parameterName) must be a number of seconds, not NaN")
        guard seconds < Double(longestWait.components.seconds) else {
            return .longestWait
        }
        return seconds > 0 ? .seconds(seconds) : .zero
    }
}
