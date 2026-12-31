---
title: "Retry and time out an operation"
description: "Try failed work again, limit how long it takes, and use a saved value when it fails."
group: Guides
order: 1
---

# Retry and time out an operation

Use these modifiers when work can fail for a moment or can take too long, such as a call to a server.

The samples use a server that fails with the errors that you give it, and then answers:

```swift
import TaskLoom
import Testing

struct Unavailable: Error {}
struct NotFound: Error {}
struct Busy: Error { let retryAfter: Duration }

actor Server {
    private var failures: [any Error]
    private(set) var calls = 0

    init(failing failures: [any Error] = []) {
        self.failures = failures
    }

    func greeting() throws -> String {
        calls += 1
        if !failures.isEmpty {
            throw failures.removeFirst()
        }
        return "Hello"
    }
}
```

## Try again after a failure

The number is the maximum number of attempts, including the first. It must be greater than 0.

```swift
let server = Server(failing: [Unavailable(), Unavailable()])
let greeting = try await AsyncOperation { try await server.greeting() }
    .retry(3, backoff: .exponential(base: .milliseconds(100)))
    .execute()

#expect(greeting == "Hello")
#expect(await server.calls == 3)
```

## Choose the wait between attempts

| [`BackoffStrategy`](/docs/taskloom-swift/api/taskloom/documentation/taskloom/backoffstrategy/) | Waits before attempts 2, 3, and 4 |
| --- | --- |
| `.none`, the default | No wait |
| `.constant(.milliseconds(100))` | 100, 100, 100 ms |
| `.linear(base: .milliseconds(100))` | 100, 200, 300 ms |
| `.exponential(base: .milliseconds(100))` | 100, 200, 400 ms |
| `.exponential(base: .seconds(1), max: .seconds(2))` | 1, 2, 2 s |
| `.exponentialWithJitter(base: .milliseconds(100))` | A random time from zero to the exponential wait |
| `.fixed([.seconds(1), .seconds(5)])` | 1, 5, 5 s. The last one repeats. |
| `.custom { attempt in … }` | What your closure returns. The first wait is attempt 0. |

`.exponentialDefault()` starts at 100 ms and never waits more than 30 seconds.

## Retry only what can succeed

A missing record is still missing on the next attempt. Pass `decide` to choose for each error:

- `.retry` waits as the backoff says.
- `.retry(after:)` waits exactly that long, for example as long as the server asks.
- `.stop` throws your error unchanged, on any attempt.

<!-- separate example -->

```swift
let server = Server(failing: [Busy(retryAfter: .milliseconds(50)), NotFound()])

await #expect(throws: NotFound.self) {
    try await AsyncOperation { try await server.greeting() }
        .retry(4, backoff: .exponentialDefault(), decide: { error in
            switch error {
                case is NotFound: .stop
                case let error as Busy: .retry(after: error.retryAfter)
                default: .retry
            }
        })
        .execute()
}
#expect(await server.calls == 2)
```

A `CancellationError` is never retried, and `decide` does not see it.

## Handle the errors

| What happens | What `execute()` throws |
| --- | --- |
| Every attempt fails | `AsyncOperationError.maxRetriesExceeded`, with the last error |
| `decide` returns `.stop` | Your error |
| A timeout ends | `AsyncOperationError.timedOut`, unless a `retry` or `fallback` around it handles it |
| The caller is cancelled, and the running attempt does not return a value | `CancellationError` |

<!-- separate example -->

```swift
let server = Server(failing: [Unavailable(), Unavailable()])

do {
    _ = try await AsyncOperation { try await server.greeting() }
        .retry(2)
        .execute()
} catch let AsyncOperationError.maxRetriesExceeded(attempts, lastError) {
    #expect(attempts == 2)
    #expect(lastError is Unavailable)
}
```

## Limit the time

`timeout` cancels the work when the time is over, and throws `AsyncOperationError.timedOut`.

<!-- separate example -->

```swift
let slow = AsyncOperation<String> {
    try await Task.sleep(for: .seconds(60))
    return "late"
}
```

```swift
await #expect(throws: AsyncOperationError.self) {
    try await slow.timeout(.milliseconds(50)).execute()
}
```

The limit is a request to cancel, not a hard stop. `execute()` returns only after the work ends. Work that ignores cancellation can run past the limit, and the call still throws `timedOut`, even if the work returned a value. Call `Task.checkCancellation()` in long loops.

With `retry`, the position of `timeout` decides if each attempt has its own limit. See [the order of policies](/docs/taskloom-swift/documentation/policy-order/).

## Share one deadline between steps

`timeout(until:)` takes an instant instead of a duration. Give the same instant to several steps, and they share one limit.

<!-- separate example -->

```swift
let server = Server()
let call = AsyncOperation { try await server.greeting() }
let deadline = ContinuousClock.now + .seconds(10)

let first = try await call.timeout(until: deadline).execute()
let second = try await call.timeout(until: deadline).execute()
#expect(first == second)
```

A deadline that has passed throws `timedOut` without starting the work. So do not put `timeout(until:)` before `retry`: after the deadline, each further attempt fails at once, but `retry` still waits between them.

## Use a saved value when it fails

`fallback` takes a value, or a closure that provides one:

<!-- separate example -->

```swift
let server = Server(failing: [Unavailable()])
let greeting = try await AsyncOperation { try await server.greeting() }
    .fallback("Welcome")
    .execute()
#expect(greeting == "Welcome")
```

`recover` also gives you the error:

<!-- separate example -->

```swift
let server = Server(failing: [Unavailable()])
let greeting = try await AsyncOperation { try await server.greeting() }
    .recover { error in
        error is Unavailable ? "Welcome back" : "Welcome"
    }
    .execute()
#expect(greeting == "Welcome back")
```

Neither one replaces cancellation: `execute()` can still throw `CancellationError`. If you need a value in every case, convert the operation with `toTask(default:)`. The task cannot throw.

<!-- separate example -->

```swift
let server = Server(failing: [Unavailable()])
let greeting = await AsyncOperation { try await server.greeting() }
    .toTask(default: "Welcome")
    .execute()
#expect(greeting == "Welcome")
```

## Related pages

- [The order of policies](/docs/taskloom-swift/documentation/policy-order/)
- [Cancellation and retries](/docs/taskloom-swift/api/taskloom/documentation/taskloom/cancellationandretries/): the exact cancellation rules.
- [Test with a manual clock](/docs/taskloom-swift/documentation/testing-with-manual-clock/): test retries without waiting.
