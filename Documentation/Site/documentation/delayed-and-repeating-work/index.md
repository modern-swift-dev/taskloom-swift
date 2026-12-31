---
title: "Run delayed and repeating work"
description: "Start main-actor work now, after a delay, or again and again until you stop it."
group: Guides
order: 7
---

# Run delayed and repeating work

Use these functions to start work on the main actor from code that is not async, such as a button action or an object that polls.

Each function returns a `Task`, and runs its handler on the main actor. Keep work that uses much CPU out of the handler.

The samples share this model:

```swift
import TaskLoom
import Testing

@MainActor
final class Status {
    var text = "idle"
    var checks = 0
}
```

## Start on the main actor

```swift
let status = Status()

await UITask {
    status.text = "loading"
}.value

#expect(await status.text == "loading")
```

## Start after a delay

The delay is in seconds, and counts from the call. Cancel the task to stop the handler before it starts.

```swift
let cancelled = DelayedTask(delay: 60) {
    status.text = "too late"
}
cancelled.cancel()
await cancelled.value

await DelayedTask(delay: 0.05) {
    status.text = "ready"
}.value

#expect(await status.text == "ready")
```

A handler can throw. Then the task keeps the error, and cancellation during the delay throws `CancellationError`.

## Repeat until the handler says stop

`RepeatingTask` waits for the interval, runs the handler, and repeats while the handler returns `true`.

```swift
let polling = RepeatingTask(interval: 0.01) {
    status.checks += 1
    return status.checks < 3
}
await polling.value

#expect(await status.checks == 3)
```

The interval of the next run counts from the end of the handler.

## Stop with the owner

A task does not stop when its owner goes away. Keep the task and cancel it. If the handler uses its owner, capture it with `[weak self]`.

```swift
@MainActor
final class Poller {
    private let status: Status
    private var polling: Task<Void, Never>?

    init(status: Status) {
        self.status = status
    }

    func start() {
        polling?.cancel()
        polling = RepeatingTask(interval: 30) { [status] in
            status.checks += 1
            return true
        }
    }

    func stop() {
        polling?.cancel()
    }
}
```

To test delays without waiting, pass a `Duration` and a `clock:`. See [test with a manual clock](/docs/taskloom-swift/documentation/testing-with-manual-clock/).

## Related pages

- [Task lifetimes](/docs/taskloom-swift/api/taskloom/documentation/taskloom/tasklifetimes/): ownership and intervals of zero.
- [`UITask`](/docs/taskloom-swift/api/taskloom/documentation/taskloom/uitask(_:_:)/): the priority comes first, as in `UITask(.high) { … }`. `DelayedTask` and `RepeatingTask` take `priority:`.
