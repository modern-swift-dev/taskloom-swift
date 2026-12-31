---
title: "Test with a manual clock"
description: "Test retries, timeouts, rate limits, and delays without waiting for real time."
group: Guides
order: 9
---

# Test with a manual clock

Use `ManualClock` when a test would have to wait for a backoff, a timeout, or a delay. Its time moves only when the test advances it.

Add the `TaskLoomTesting` product to your test target, not to your app:

```swift title="Package.swift"
.product(name: "TaskLoomTesting", package: "taskloom-swift")
```

`retry`, `timeout`, `RateLimiter`, `DelayedTask`, and `RepeatingTask` all accept a clock. Let your code take one as a parameter:

```swift
import TaskLoom
import TaskLoomTesting
import Testing

struct Unavailable: Error {}

actor FlakyServer {
    private var calls = 0

    func load() throws -> String {
        calls += 1
        if calls == 1 {
            throw Unavailable()
        }
        return "ready"
    }
}

func status(from server: FlakyServer, clock: some Clock<Duration>) -> AsyncOperation<String> {
    AsyncOperation { try await server.load() }
        .retry(3, backoff: .constant(.seconds(5)), clock: clock)
}
```

## Test a retry

```swift
let clock = ManualClock()
let server = FlakyServer()
let work = Task {
    try await status(from: server, clock: clock).execute()
}

try await clock.waitUntilSleeping() // The first attempt failed.
clock.advance(by: .seconds(5))

#expect(try await work.value == "ready")
```

Always wait for the sleep before you advance the clock. `advance(by:)` ends only the sleeps that already exist. Without the wait, the clock can move before the code starts to sleep, and the test can hang.

## Test a timeout

A timeout on a manual clock is a sleep too. Count it. Here the clock has two sleeps: the work and the time limit.

<!-- separate example -->

```swift
let clock = ManualClock()
let work = Task {
    try await AsyncOperation {
        try await clock.sleep(for: .seconds(60))
        return "late"
    }
    .timeout(.seconds(10), clock: clock)
    .execute()
}

try await clock.waitUntilSleeping(count: 2)
clock.advance(by: .seconds(10))

await #expect(throws: AsyncOperationError.self) {
    try await work.value
}
```

## Test a rate limit

<!-- separate example -->

```swift
let clock = ManualClock()
let limiter = RateLimiter(rate: 1, per: .seconds(1), burst: 1, clock: clock)
try await limiter.acquire() // Takes the only token.

let second = Task {
    try await limiter.acquire()
}
try await clock.waitUntilSleeping()
clock.advance(by: .seconds(1))

try await second.value
```

## Test repeating work

`advance(by:)` does not wait for the resumed code. Advance one interval at a time, and wait for the next sleep.

```swift
@MainActor
final class Counter {
    var value = 0
}
```

<!-- separate example -->

```swift
let clock = ManualClock()
let counter = Counter()
let ticking = RepeatingTask(interval: .seconds(60), clock: clock) {
    counter.value += 1
    return counter.value < 2
}

try await clock.waitUntilSleeping()
clock.advance(by: .seconds(60))
try await clock.waitUntilSleeping() // The first run ended.
clock.advance(by: .seconds(60))
await ticking.value

#expect(await counter.value == 2)
```

## Related pages

- [`ManualClock`](/docs/taskloom-swift/api/taskloom-testing/documentation/taskloomtesting/manualclock/): equal deadlines and cancellation.
- [Debugging and testing](/docs/taskloom-swift/api/taskloom/documentation/taskloom/debuggingandtesting/): wait for trace events.
