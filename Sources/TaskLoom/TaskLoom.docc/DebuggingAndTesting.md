# Debugging and testing

Name operations, inspect their lifecycle, and advance time explicitly in tests.

## Trace an execution

The samples on this page use these names from an app. `loadUser` fails on its first call:

```swift
import TaskLoom
import TaskLoomTesting

struct Unavailable: Error {}

actor UserServer {
    private var calls = 0

    func loadUser() throws -> String {
        calls += 1
        if calls == 1 {
            throw Unavailable()
        }
        return "Ada"
    }
}
```

```swift
let server = UserServer()
let recorder = OperationTraceRecorder(recordsEvents: true)
let value = try await AsyncOperation { try await server.loadUser() }
    .retry(3)
    .traced("Load user", recorder: recorder)
    .execute()
let events = await recorder.events()
print(value, events.map(\.kind))
```

Each execution has a distinct ID, source location, and elapsed duration. Nested traced operations inherit a parent ID and recorder through task-local context. Place `traced` after retry and concurrency policies to include their events within that execution. The free function `withOperationTrace(name:operation:)` also wraps ordinary async code.

Tracing emits SwiftLog metadata without recording result values or error messages. Events describe start, retry, permit waiting/acquisition/cancelled waits, cancellation requests, and success or failure. A failure event leaves the original thrown error unchanged. Waits for a permit or token are reported by `limited(by:)` and `withPermit`, not by direct calls to `AsyncSemaphore.wait()` or `RateLimiter.acquire()`.

Events are listed in the order the recorder receives them. A cancellation request is delivered separately and can follow an event it caused; compare `elapsed` to order them. Its log entry carries the metadata of the traced operation, not of the code that cancelled it.

`activeOperations()` returns snapshots of explicitly traced work, including its elapsed time, permit wait state, and whether cancellation was requested. It does not enumerate every Swift task. Cancellation requests do not remove work from the snapshot: an operation stays active until it actually finishes, even if it ignores cancellation.

History retention is disabled by default. Enable it for a scoped debugging session or a test; retained history is unbounded. `waitForEvent(matching:)` waits for a retained or future milestone and supports cancellation. Without retained history, it only observes future events.

## Control time in tests

Add the `TaskLoomTesting` product to your test target and import it to use `ManualClock`.

<!-- separate example -->

```swift
let server = UserServer()
let clock = ManualClock()
let task = Task {
    try await AsyncOperation { try await server.loadUser() }
        .retry(3, backoff: .constant(.seconds(5)), clock: clock)
        .execute()
}

try await clock.waitUntilSleeping() // The first attempt failed.
clock.advance(by: .seconds(5))
let user = try await task.value
print(user)
```

Advancing time resumes registered sleepers whose deadlines have passed. It does not wait for resumed work to finish or schedule another sleep. Wait for each expected milestone before advancing again. Clock waits and milestone waits respond to cancellation. Tracing elapsed durations use `ContinuousClock`, independently of the injected scheduling clock.
