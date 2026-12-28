import Foundation

/// An actor-based token bucket that limits how often work may start.
///
/// Use `RateLimiter` for "N per period" limits, such as an API quota of ten requests per second.
/// The bucket holds at most `burst` tokens and starts full. Tokens refill continuously at
/// `rate / period`, and each ``acquire()`` takes one, waiting when none is available.
/// Unlike an ``AsyncSemaphore`` permit, a token is consumed rather than released, so the limiter
/// bounds how often work starts, not how much runs at once.
///
/// ```swift
/// let limiter = RateLimiter(rate: 10, per: .seconds(1), burst: 10)
///
/// let user = try await AsyncOperation { try await api.fetchUser(id) }
///     .limited(by: limiter)
///     .execute()
/// ```
///
/// Waiters are served in arrival order: a later caller never takes a token ahead of an earlier
/// waiter, even when a token is available when it calls. A caller cancelled while waiting throws
/// `CancellationError` and consumes no token.
///
/// The bucket never holds more than `burst` tokens, even while callers are queued. If the limiter
/// wakes up late, for example after the device sleeps, at most `burst` waiters start at once and the
/// rest wait for new tokens. With a `burst` of 1, every late wake-up therefore delays later starts;
/// use a larger `burst` to absorb it.
public actor RateLimiter {

    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, any Error>
    }

    /// A token handed to a caller that may still turn out to be cancelled before it starts its work.
    private struct UnconfirmedToken {
        let id: UUID
        /// What the bucket gets back if the caller is cancelled.
        var credit: Int128
    }

    private static let largestCapacity = Int128.max / 2

    /// Credit accrues `rate` units per attosecond, so one token costs the period in attoseconds.
    /// Integer arithmetic keeps fractional tokens exact, so refills never drift.
    private let tokenCost: Int128
    private let capacity: Int128
    private let rate: Int128
    /// The injected clock, erased to offsets from the instant the limiter was created.
    private let now: @Sendable () -> Duration
    private let sleep: @Sendable (_ until: Duration) async throws -> Void

    private var credit: Int128
    private var lastRefill: Duration = .zero
    private var waiters: [Waiter] = []
    /// Oldest first. Their credit and the bucket's together never exceed the capacity.
    private var unconfirmedTokens: [UnconfirmedToken] = []
    /// The only task that serves waiters after they have queued.
    private var drainer: Task<Void, Never>?
    private var drainGeneration = 0

    /// Creates a full token bucket that refills on the given clock.
    /// - Parameters:
    ///   - rate: The number of tokens added per period. Must be greater than 0.
    ///   - period: The time over which `rate` tokens are added. Must be greater than zero.
    ///   - burst: The maximum number of tokens the bucket holds, and the number it starts with. Must be greater than 0.
    ///   - clock: The clock used to measure refills and to wait for tokens. Its `sleep` must throw only when the
    ///     sleeping task is cancelled: the limiter tries again after any other error, without a pause.
    public init<C: Clock>(rate: Int, per period: Duration, burst: Int, clock: C) where C.Duration == Duration {
        precondition(rate > 0, "Rate must be greater than 0")
        precondition(burst > 0, "Burst must be greater than 0")
        precondition(period > .zero, "Period must be greater than zero")
        let origin = clock.now
        self.rate = Int128(rate)
        // Limiting both leaves room to add a token, or a refill, without overflow. A burst too large for the
        // capacity is unlimited in practice.
        self.tokenCost = period.limitedToLongestWait.attoseconds
        let (fullCapacity, overflow) = tokenCost.multipliedReportingOverflow(by: Int128(burst))
        self.capacity = overflow ? Self.largestCapacity : min(fullCapacity, Self.largestCapacity)
        self.credit = capacity
        self.now = { origin.duration(to: clock.now) }
        self.sleep = { offset in
            // Waking early is harmless: the limiter checks the time again and goes back to sleep.
            try await clock.sleep(until: origin.advanced(by: offset.limitedToLongestWait), tolerance: nil)
        }
    }

    /// Creates a full token bucket that refills on the continuous clock.
    /// - Parameters:
    ///   - rate: The number of tokens added per period. Must be greater than 0.
    ///   - period: The time over which `rate` tokens are added. Must be greater than zero.
    ///   - burst: The maximum number of tokens the bucket holds, and the number it starts with. Must be greater than 0.
    public init(rate: Int, per period: Duration, burst: Int) {
        self.init(rate: rate, per: period, burst: burst, clock: ContinuousClock())
    }

    /// Takes one token, waiting in line until one is available.
    ///
    /// A caller that is already cancelled throws without taking a token. Cancellation while
    /// waiting throws `CancellationError` promptly, consumes no token, and leaves the remaining
    /// waiters in order. A cancellation racing with acquisition returns the token before throwing.
    /// The bucket still never holds more than `burst` tokens.
    public func acquire() async throws {
        confirmToken(try await takeToken())
    }

    /// Waits for a token, which the caller must confirm when its work starts or give back if it never does.
    private func takeToken() async throws -> UUID {
        try Task.checkCancellation()
        refill()
        let id = UUID()
        if waiters.isEmpty, credit >= tokenCost {
            handOutToken(id)
            return id
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiters.append(Waiter(id: id, continuation: continuation))
                startDraining()
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
        if Task.isCancelled {
            // Cancellation raced with being served.
            giveBackToken(id)
            throw CancellationError()
        }
        return id
    }

    private func cancelWaiter(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else {
            return
        }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
        serveReadyWaiters()
        stopDrainingIfIdle()
    }

    /// Returns the number of callers currently waiting for a token.
    public var waitingCount: Int {
        waiters.count
    }

    /// Takes a token for `limited(by:)`, observing cancellation before the limited work starts.
    /// Reports the wait to an enclosing trace exactly as `AsyncSemaphore.withPermit` does.
    func acquireForLimitedWork() async throws {
        await recordOperationTraceEvent(.waitingForPermit)
        let token: UUID
        do {
            token = try await takeToken()
        } catch {
            await recordOperationTraceEvent(.permitWaitCancelled)
            throw error
        }
        await recordOperationTraceEvent(.acquiredPermit)
        if Task.isCancelled {
            // The work never starts.
            giveBackToken(token)
            throw CancellationError()
        }
        confirmToken(token)
    }

    private func refill() {
        let current = now()
        let elapsed = (current - lastRefill).attoseconds
        guard elapsed > 0 else {
            return
        }
        lastRefill = current
        // Comparing times first avoids overflow after long idle periods and for high rates.
        if elapsed >= refillTime(for: capacity - credit) {
            credit = capacity
        } else {
            credit += elapsed * rate
        }
        // An unconfirmed token counts as if it were still in the bucket. What no longer fits is lost, as it
        // would be in a full bucket, so giving the token back cannot let more than `burst` callers start.
        var excess = unconfirmedTokens.reduce(credit - capacity) { $0 + $1.credit }
        for index in unconfirmedTokens.indices {
            guard excess > 0 else {
                break
            }
            let lost = min(excess, unconfirmedTokens[index].credit)
            unconfirmedTokens[index].credit -= lost
            excess -= lost
        }
    }

    /// The attoseconds until `missing` credit has been refilled, rounded up.
    private func refillTime(for missing: Int128) -> Int128 {
        (missing + rate - 1) / rate
    }

    private func handOutToken(_ id: UUID) {
        credit -= tokenCost
        unconfirmedTokens.append(UnconfirmedToken(id: id, credit: tokenCost))
    }

    private func confirmToken(_ id: UUID) {
        unconfirmedTokens.removeAll { $0.id == id }
    }

    /// Gives back a token whose caller was cancelled before it could use it, or what is left of its credit.
    private func giveBackToken(_ id: UUID) {
        refill()
        if let index = unconfirmedTokens.firstIndex(where: { $0.id == id }) {
            credit += unconfirmedTokens.remove(at: index).credit
        }
        serveReadyWaiters()
        stopDrainingIfIdle()
    }

    private func serveReadyWaiters() {
        refill()
        while !waiters.isEmpty, credit >= tokenCost {
            let waiter = waiters.removeFirst()
            handOutToken(waiter.id)
            waiter.continuation.resume()
        }
    }

    private func startDraining() {
        guard drainer == nil else {
            return
        }
        drainGeneration += 1
        let generation = drainGeneration
        // This task serves every waiter, so it must not take on the priority or keep the task-local values
        // of the one that happened to queue first.
        drainer = Task.detached(priority: .high) { await self.drain(generation) }
    }

    /// Keeps a drainer only while waiters are queued, so a new head always starts a drainer with a fresh due time.
    private func stopDrainingIfIdle() {
        guard waiters.isEmpty else {
            return
        }
        drainer?.cancel()
        drainer = nil
    }

    /// Serves waiters in order, sleeping on the clock until the next token is due.
    /// Serving happens synchronously on the actor, so wake-ups after reentrant changes cannot double-serve.
    private func drain(_ generation: Int) async {
        while !Task.isCancelled {
            serveReadyWaiters()
            if waiters.isEmpty {
                break
            }
            // Round up so the sleeper never wakes before the token is complete.
            try? await sleep(lastRefill + Duration(attoseconds: refillTime(for: tokenCost - credit)))
        }
        // A drainer stopped by cancellation may finish after its replacement has started.
        if generation == drainGeneration {
            drainer = nil
        }
    }
}
