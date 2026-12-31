# Combine and Dispatch

Use the platform bridges alongside the portable concurrency APIs.

## Availability

Combine helpers are guarded by `canImport(Combine)` and are not available on Linux. Dispatch helpers are guarded by `canImport(Dispatch)`. Keep platform-specific call sites behind matching conditional compilation checks when sharing application code.

## Publishers and tasks

The publisher extensions include asynchronous iteration with `iterate`, `Future.asynchronous` for wrapping async work, and receive/subscribe scheduler conveniences. Choose the overload matching the publisher's failure type, and retain any returned cancellation token for as long as the subscription is needed.

To read values from an asynchronous publisher, use its `values` sequence directly: `for try await value in publisher.values { ... }`, or `for await value in publisher.values { ... }` when `Failure == Never`. `publisher.values` is Combine's API, not a TaskLoom extension.

`iterate` hands every value to your handler in order and stops when it returns `false`. The handler runs in the caller's isolation, so a main-actor class or an actor can iterate a publisher it owns. Values that arrive while the handler runs are buffered without a limit, so memory grows if the handler stays slower than the publisher. Combine's `values` requests one value at a time instead, which suits endless on-demand publishers, but subjects and notifications drop what they send between requests.

`Future.asynchronous` starts its task when the future is created. Subscribers share its result, and the task is cancelled once every subscriber has cancelled.

`Publishers.timer` fires on the main run loop unless you pass another one. A run loop you pass must be running, or the timer never fires.

Task cancellation can be stored with other Combine subscriptions through `eraseToAnyCancellable()`. Releasing the token requests cancellation of the wrapped task; the task still needs to cooperate. Task groups have no such token, because it could outlive the group; call `cancelAll()` inside the group's closure instead.

Scheduler helpers such as `receiveOnMain()` select a Dispatch queue. Helpers other than the main-queue ones create a serial queue with the named quality of service, so values arrive in order. Each call creates its own queue; subscribers of the same returned publisher share it, so a slow one delays the others. Scheduler selection does not provide a compiler-checked main-actor guarantee. Use an explicit actor hop when crossing into actor-isolated code.

`Notification.Name` conveniences include posting through `NotificationCenter.default` and creating a publisher. Both are available only where Combine is. These preserve NotificationCenter's delivery behavior; they do not add actor isolation or automatically move notifications to another queue.

## Dispatch conveniences

`DispatchQueue.background`, `.low`, `.normal`, `.high`, and `.animation` map to global queues with background, utility, default, user-initiated, and user-interactive quality of service. They do not create private queues or change the isolation of Swift tasks. Use these conveniences when integrating an existing Dispatch-based API.
