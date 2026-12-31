---
title: "The order of policies"
description: "A timeout for each attempt or for all of them: the order of modifiers decides."
group: Learn
order: 1
---

# The order of policies

A modifier such as `timeout` or `retry` wraps the operation that you built before it. The last modifier is the outer layer. Read this before you use two modifiers together.

| You write | The limit of the timeout covers |
| --- | --- |
| `.timeout(t).retry(3)` | Each attempt. Every attempt gets a new limit. |
| `.retry(3).timeout(t)` | All attempts and the waits between them, together. |

The samples below use a call that never answers in time, and a function that says how an operation ended. The `#expect` lines come from Swift Testing. They state what happens.

```swift
import TaskLoom
import Testing

actor Attempts {
    private(set) var count = 0

    func add() {
        count += 1
    }
}

func stalledCall(_ attempts: Attempts) -> AsyncOperation<String> {
    AsyncOperation {
        await attempts.add()
        try await Task.sleep(for: .seconds(60))
        return "response"
    }
}

func outcome(of operation: AsyncOperation<String>) async -> String {
    do {
        return try await operation.execute()
    } catch AsyncOperationError.timedOut {
        return "timed out"
    } catch let AsyncOperationError.maxRetriesExceeded(attempts, lastError) {
        return "gave up after \(attempts) attempts, last error: \(lastError)"
    } catch {
        return "\(error)"
    }
}
```

## A timeout for each attempt

Put `timeout` before `retry`. An attempt that runs out of time fails with `AsyncOperationError.timedOut`, and `retry` treats it like any other failure.

```swift
let attempts = Attempts()
let result = await outcome(of: stalledCall(attempts)
    .timeout(.milliseconds(200))
    .retry(3))

#expect(result == "gave up after 3 attempts, last error: timedOut")
#expect(await attempts.count == 3)
```

The caller does not get `timedOut` directly. It gets `maxRetriesExceeded`, with `timedOut` as the last error. A `catch AsyncOperationError.timedOut` alone misses this case.

## One timeout for all attempts

Put `timeout` after `retry`. When the time is over, the retries stop and the caller gets `timedOut`.

<!-- separate example -->

```swift
let attempts = Attempts()
let result = await outcome(of: stalledCall(attempts)
    .retry(3)
    .timeout(.milliseconds(200)))

#expect(result == "timed out")
#expect(await attempts.count == 1)
```

The first attempt used all the time, so there was no second one. When the attempts fail fast and are used up before the limit, the caller gets `maxRetriesExceeded`.

## Both limits

Add `timeout` twice to limit each attempt and the whole call:

<!-- separate example -->

```swift
let attempts = Attempts()
let result = await outcome(of: stalledCall(attempts)
    .timeout(.milliseconds(50))
    .retry(100)
    .timeout(.seconds(1)))

#expect(result == "timed out")
#expect(await attempts.count > 1)
```

## A fallback

`fallback` follows the same rule. It covers only what is inside it.

<!-- separate example -->

```swift
let slow = AsyncOperation<String> {
    try await Task.sleep(for: .seconds(60))
    return "response"
}
```

```swift
let covered = await outcome(of: slow
    .timeout(.milliseconds(200))
    .fallback("saved copy"))
#expect(covered == "saved copy")

let notCovered = await outcome(of: slow
    .fallback("saved copy")
    .timeout(.milliseconds(200)))
#expect(notCovered == "timed out")
```

In the second case, the timeout cancels everything inside it. A fallback never replaces cancellation.

## Other modifiers

| You write | Effect |
| --- | --- |
| `.retry(3).fallback(v)` | The fallback applies after the last attempt. |
| `.fallback(v).retry(3)` | There is no second attempt, because the fallback makes the first one succeed. |
| `.limited(by: limiter).retry(3)` | Each attempt takes a rate limiter token. |
| `.retry(3).limited(by: limiter)` | All attempts share one token. |
| `.limited(by: semaphore).retry(3)` | The permit is free during the waits between attempts. |
| `.retry(3).limited(by: semaphore)` | The permit is held until the last attempt ends. |
| `.timeout(t).limited(by: semaphore)` | The time starts when the operation has the permit. |
| `.limited(by: semaphore).timeout(t)` | The wait for the permit counts too. |
| `.onFailure(h).retry(3)` | The handler runs after each failed attempt. |
| `.retry(3).onFailure(h)` | The handler runs once, if the whole sequence fails. |
| `.retry(3).traced("Load")` | One trace holds all attempts and their retry events. |
| `.traced("Load").retry(3)` | Each attempt is a trace of its own, without retry events. |

A rate limiter works like a semaphore in the two `timeout` rows.

## Related pages

- [Retry and time out an operation](/docs/taskloom-swift/documentation/retries-and-timeouts/)
- [Cancellation and retries](/docs/taskloom-swift/api/taskloom/documentation/taskloom/cancellationandretries/): what a timeout does with cancellation.
