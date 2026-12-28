# Task lifetimes

Keep ownership explicit when creating and retaining asynchronous work.

## Main-actor helpers

`UITask` starts a main-actor task. `DelayedTask` waits before invoking a main-actor handler, counting from the moment you call it. `RepeatingTask` waits the interval from the call to its first iteration and from the end of each iteration to the next, and continues while its handler returns `true`; returning `false` ends the loop. The interval is required; with a zero interval it only yields between iterations, which keeps the main actor responsive but busy. All return a Swift task handle that the owner can retain and cancel.

These helpers create unstructured tasks. Their lifetime is not automatically tied to the calling function or view. Avoid unintended strong captures in long-lived closures. Cancellation cannot forcibly stop a handler that has already begun.

## Serial work

`AsyncOperationSerialQueue` runs operations one at a time, in the order their `enqueue` calls reach the queue. `enqueue` suspends until the operation has run and returns its value or rethrows its error. For fire-and-forget work, wrap the call in a task: `Task { try await queue.enqueue { ... } }`. Calls of equal priority made one after another from the same isolation context keep their order. Calls of different priorities can overtake each other, and calls from different isolation contexts race.

Operations are not forced onto the main actor; pass a `@MainActor` closure when the work needs it. If a caller is cancelled before its operation starts, the operation is skipped and the caller throws `CancellationError` right away. An operation isolated to an actor, such as a `@MainActor` closure, may still begin if it is cancelled while it waits for that actor; check `Task.isCancelled` first if it must not do anything. If the operation is already running, it is cancelled cooperatively, and the next operation starts only after it returns. `cancelAll()` does both for every caller and leaves the queue usable for later work.

An operation must not enqueue onto the queue that is running it: that call would wait for itself, so it stops with a precondition failure. Unstructured tasks created inside an operation, by you or by a library type such as `LatestTask`, inherit the same restriction and keep it after the operation has finished; use `Task.detached` for follow-up work on the same queue.

Enqueuing onto a different queue is fine. Two queues whose operations enqueue onto each other can deadlock without being detected, so always nest queues in the same order. The queue does not interrupt synchronous code inside a running operation.
