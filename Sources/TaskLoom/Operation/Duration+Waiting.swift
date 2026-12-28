extension Duration {
    /// The longest time TaskLoom waits, about 146 billion years. Clocks sleep until an instant, and the standard
    /// clocks stop the process when that instant, now plus the duration, has too many seconds for an `Int64`.
    static let longestWait = Duration.seconds(Int64.max / 2)

    /// This duration, or ``longestWait`` if it is longer than a clock can sleep.
    var limitedToLongestWait: Duration {
        min(self, .longestWait)
    }
}
