---
title: "Trace what an operation did"
description: "Name an operation and read its attempts, waits, result, and duration."
group: Guides
order: 8
---

# Trace what an operation did

Use tracing when you need to know why an operation was slow or failed: how many attempts it made, and where it waited.

The samples use a server that fails on the first call:

```swift
import TaskLoom
import Testing

struct Unavailable: Error {}

actor Server {
    private var calls = 0

    func load() throws -> String {
        calls += 1
        if calls == 1 {
            throw Unavailable()
        }
        return "ready"
    }
}
```

## Record the events

Add `traced` after the other modifiers, so one trace holds their events. Create the recorder with `recordsEvents: true` to keep the events.

```swift
let server = Server()
let recorder = OperationTraceRecorder(recordsEvents: true)

let value = try await AsyncOperation { try await server.load() }
    .retry(3)
    .traced("Load status", recorder: recorder)
    .execute()

let events = await recorder.events()
for event in events {
    print(event.name, event.kind, event.elapsed)
}

#expect(value == "ready")
#expect(events.map(\.kind) == [.started, .retrying(attempt: 2, delay: .zero), .succeeded])
```

When the operation fails, `execute()` throws. Read the events in a `catch` block then. The last event is `failed`.

The recorder keeps every event without a limit. Use it in tests and debugging sessions.

## The events

| Event | Meaning |
| --- | --- |
| `started` | The operation is about to run |
| `retrying(attempt:delay:)` | The next attempt, and the wait before it |
| `waitingForPermit` | The operation is about to take a permit or a token, even when one is free |
| `acquiredPermit` | The operation got it |
| `permitWaitCancelled` | The wait was cancelled |
| `cancellationRequested` | The task was cancelled. The operation can still be running. |
| `succeeded` or `failed` | The last event of an execution |

Only `limited(by:)` and `withPermit` report the permit events. Events do not contain your results or error messages.

## Read the log

Each event also goes to [SwiftLog](https://github.com/apple/swift-log), with the label `TaskLoom` and the level `debug`. Set your logging backend to show debug messages to see them.

## Look at running operations and wait for events

`activeOperations()` lists the traced operations that have not ended. `waitForEvent(matching:)` waits for one event, which is useful in tests. [Debugging and testing](/docs/taskloom-swift/api/taskloom/documentation/taskloom/debuggingandtesting/) explains both, and the order of events.

To trace async code that is not an operation, use `withOperationTrace(name:operation:)`. A traced operation inside another one records the other one as its parent.

## Related pages

- [`OperationTraceRecorder`](/docs/taskloom-swift/api/taskloom/documentation/taskloom/operationtracerecorder/)
- [The order of policies](/docs/taskloom-swift/documentation/policy-order/): where to put `traced`.
