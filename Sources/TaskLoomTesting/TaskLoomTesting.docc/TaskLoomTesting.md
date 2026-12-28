# ``TaskLoomTesting``

Test retries, timeouts, delays, and rate limits without waiting for real time.

## Overview

``ManualClock`` is a `Clock` whose time moves only when your test advances it. Pass it to any TaskLoom API that takes a `clock:` argument. Add the `TaskLoomTesting` product to your test target, not to your app.

```swift
import TaskLoom
import TaskLoomTesting

let clock = ManualClock()
let work = DelayedTask(delay: .seconds(60), clock: clock) {
    print("A minute later")
}

try await clock.waitUntilSleeping()  // The task is now waiting on the clock.
clock.advance(by: .seconds(60))      // Its sleep ends without real waiting.
await work.value
```

Wait for the sleep before you advance. ``ManualClock/advance(by:)`` resumes only sleeps that are already registered, and it does not wait for the resumed work to run.

Sleeps resume in deadline order, and those with equal deadlines in the order they started. The resumed tasks may still run in another order. When a test needs a strict order, advance to one deadline at a time and wait for each result.

See [Debugging and testing](https://modern-swift-dev.github.io/docs/taskloom-swift/api/taskloom/documentation/taskloom/debuggingandtesting/) for tracing and milestone waits.

## Topics

### Controlling time

- ``ManualClock``
