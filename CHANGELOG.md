# Changelog

All notable changes to TaskLoom are documented here. TaskLoom follows [Semantic Versioning](https://semver.org): breaking changes ship only in major releases, with 1.1.0 as the one exception noted below. Each is listed under **Breaking** with its replacement. Decisions behind breaking changes are recorded in [`docs/adr/`](docs/adr/).

## 3.0.0 - 2026-12-30

### Breaking

- `Publisher.iterate` buffers values that arrive while its handler is running, without a limit. It now asks the publisher for unlimited demand; an endless publisher that sends its values while being subscribed to, such as `(0...).publisher`, never returns, even if the handler returns `false`. Use Combine's `values` for those.
- `Publishers.timer` fires on the main run loop by default instead of the run loop of the thread that creates it. If you run your own background run loop, pass it explicitly as `runLoop:`.

### Changed

- `SingleFlight` stops with a precondition failure when flights of one instance would wait for each other in a cycle, such as two operations that run each other's keys. Previously they hung and their keys stayed blocked, even after every caller had cancelled. A self-join that passes through a second `SingleFlight` instance is no longer detected.

### Fixed

- Fixed a crash when the publisher returned by `Future.asynchronous` was subscribed to or cancelled off the main actor, including through `subscribeOnHigh()` and its siblings.
- Fixed `Publisher.iterate` losing values that subjects and notifications sent while the handler was running.
- Fixed `Publisher.iterate` not compiling when a main-actor class or an actor called it on its own publisher. The handler now runs in the caller's isolation.
- Fixed `Publishers.timer` never firing when it was created off the main thread with default arguments.
- Fixed `receiveOnNormal()` and `subscribeOnNormal()` running at the sender's quality of service instead of the default one.
- Fixed `AsyncOperationSerialQueue` sometimes running an operation that was cancelled, by its caller or by `cancelAll()`, just before it started.
- Fixed `AsyncOperationSerialQueue` stopping with a re-entrancy failure on an unrelated queue, when a task created inside an operation outlived its queue and a new queue reused its memory address.
- Corrected the documented ordering of `AsyncOperationSerialQueue`: call order is kept only between calls of equal priority.
- Fixed `LatestTask` losing track of a request submitted from the cancelled operation's cancellation handler.
- Fixed `SingleFlight` stopping with a self-join failure when a flight joined the flight that had started it but no longer waited for it.
- Fixed `SingleFlight` using more time and memory for each flight in a long chain of operations that start the next one.
- Fixed `SingleFlight` starting a flight at its caller's original priority when that priority had been raised.
- `SingleFlight` stops with a precondition failure for a key that is not equal to itself, such as NaN. Previously the caller hung and could not be cancelled.
- Fixed `RateLimiter` serving every waiter at the priority of the first one, which slowed down high-priority callers queued behind a low-priority one. It also no longer keeps the first waiter's task-local values alive.
- Fixed a crash for very long timeouts and retry delays, such as `.timeout(.seconds(Int64.max))` or an uncapped exponential backoff at its maximum. They are limited to what a clock can sleep, about 146 billion years.
- Fixed `BackoffStrategy` crashing for the highest attempt number with `.linear` and for negative ones with `.fixed`, and returning a long delay for a negative exponential base.
- Fixed `RateLimiter` starting `burst + 1` waiters at once when a cancelled waiter returned its token after time had already refilled it.
- Fixed `limited(by:)` wasting a rate limiter token when the caller was cancelled just before the work started.
- Fixed `RateLimiter` crashing for very large `burst`, `rate`, or period values, such as a `burst` of `.max`.
- Fixed `AsyncOperation.timeout` sometimes replacing the operation's own value or error with `CancellationError` when the caller was cancelled before the deadline.
- Fixed `AsyncTask.timeout` returning the task's own result instead of the default when the caller was cancelled just after the deadline.
- Fixed `AsyncOperation.fallback` returning a function passed to it instead of calling it when `Success` is `any Sendable`.
- Fixed `DelayedTask` and the first iteration of `RepeatingTask` starting late when the main actor was busy after the call. The delay now counts from the call.
- Fixed a crash in `DelayedTask` and `RepeatingTask` for infinite and very large delays, which now wait until cancelled. NaN stops with a precondition failure that names the parameter.
- Fixed `ManualClock` resuming sleepers with equal deadlines in random order. They now resume in the order they started sleeping.
- Fixed traced cancellations being logged with the metadata of the code that cancelled, such as another request's ID, instead of the traced operation's.
- Fixed traced cancellations being timed when a helper task ran instead of when they were requested. A snapshot taken right after cancelling now reports the request.
- Corrected the tracing documentation: only `limited(by:)` and `withPermit` report permit and token waits.

## 2.1.0 - 2026-12-24

### Changed

- TaskLoom requires Swift 6.4.

## 2.0.0 - 2026-12-21

### Breaking

- `RepeatingTask` no longer defaults `interval` to zero, which made it easy to start a busy loop by accident. Pass the interval explicitly, for example `RepeatingTask(interval: 0) { ... }` for the old behavior.
- Removed the `Cancellable` conformance, `cancel()`, and `eraseToAnyCancellable()` from `TaskGroup` and `ThrowingTaskGroup`. A stored token could outlive its group, which is unsafe. Call `group.cancelAll()` inside the group's closure instead.
- Removed the unused `file`, `functionName`, and `line` parameters from `UITask`, `DelayedTask`, and `RepeatingTask`. Drop them if you passed them explicitly.

### Changed

- `SingleFlight` stops with a precondition failure when an operation calls `run(key:_:)` for its own flight's key. Previously that call never returned and could not be cancelled.
- A higher-priority caller that joins a `SingleFlight` now raises the flight's priority, on Linux and on Apple platforms version 26 and later.
- The publisher returned by `Future.asynchronous` now cancels its work once every subscriber has cancelled. Previously the work always ran to completion. If you rely on that, keep a subscription alive or start the work in your own `Task`.

### Fixed

- Fixed a deadlock in `ManualClock` when a sleeping task was cancelled while another thread advanced the clock. `advance(by:)` now also resumes sleepers in deadline order.
- Fixed exponential backoff at high attempt numbers. Around the 63rd retry the delay overflowed before `max` was applied, which removed the delay or crashed. It now stays at `max`.
- Fixed `RateLimiter` starting more than `burst` waiters at once after a late wake-up, such as after device sleep. Time that passes while callers are queued no longer accrues more than `burst` tokens.
- Fixed `RepeatingTask` blocking the main actor when its interval was zero and its handler never suspended. It now yields between iterations.
- Fixed `receiveOnBackground()`, `receiveOnLow()`, `receiveOnNormal()`, and `receiveOnHigh()` delivering values out of order. These and the matching `subscribeOn` helpers now use a serial queue at the same quality of service.
- Fixed `AsyncTask.timeout` returning its default when the caller was cancelled before the deadline. It now returns the task's own result.

## 1.1.0 - 2026-10-31

This release contains breaking changes that should have shipped as a new major version. If you depend on `from: "1.0.0"` and are not ready to migrate, pin `.upToNextMinor(from: "1.0.1")`.

### Breaking

- Removed the unused `swift-async-algorithms` and `swift-collections` dependencies. If you relied on them transitively, add them to your own package.
- Removed `Publisher.single()`. Replace it with `for try await value in publisher.values { ... }`, or `for await value in publisher.values { ... }` when `Failure == Never`.
- Removed `AsyncOperationError.cancelled`. Cancellation is always reported as Swift's `CancellationError`; remove any `case .cancelled` matches.
- `AsyncOperationError` no longer conforms to `Equatable`. Match with `if case`, for example `if case .timedOut = error as? AsyncOperationError { ... }`.
- Replaced `retry(_:backoff:when:)` with `retry(_:backoff:decide:)`, whose closure returns a `RetryDecision` (`.stop`, `.retry`, `.retry(after:)`) so a failure can choose the delay. Before: `.retry(3, when: { isTransient($0) })`. After: `.retry(3, decide: { isTransient($0) ? .retry : .stop })`.
- Replaced `AsyncOperationError.timeout(Duration)` with the payload-free `AsyncOperationError.timedOut`, thrown by both the duration and deadline forms. Before: `if case let .timeout(duration) = error { ... }`. After: `if case .timedOut = error { ... }`. See [ADR 0006](docs/adr/0006-timeouts-throw-timedout.md).
- Redesigned `AsyncOperationSerialQueue` as an actor available on every platform, including Linux. `enqueue(_:)` now suspends until the operation finishes and returns its value or rethrows its error; operations are no longer forced onto the main actor. Fire-and-forget callers use `Task { try await queue.enqueue { ... } }`. A caller cancelled before its turn is skipped, cancellation of a running operation is forwarded to it, and the new `cancelAll()` does both for every caller while keeping the queue usable. Enqueuing onto the same queue from inside one of its operations stops with a precondition failure. Removed `progress`, `completedTaskCount`, `remainingTaskCount`, `fractionCompleted`, `totalTaskCount`, `refreshCount()`, `static let global`, the `priority` and `applyTestRestriction` initializer parameters, the `file`, `function`, and `line` parameters of `enqueue`, the `Cancellable` conformance with `cancel()` and `store(in:)`, the `enqueueCancellable` variants, and `flush()` (await `enqueue` instead). See [ADR 0007](docs/adr/0007-serial-queue-redesign.md).

### Added

- Added `AsyncOperation.firstSuccess(_:)`, which returns the first operation to succeed and cancels the rest. If every operation fails it throws the new `AsyncOperationError.allFailed([any Error])`, with errors in input order.
- Added deadline timeouts: `AsyncOperation.timeout(until:clock:)` and a `ContinuousClock` convenience `timeout(until:)`, so several steps can share one cut-off, plus the matching `AsyncTask.timeout(until:clock:default:)`. A deadline that has already passed times out immediately without starting the work.
- Added `Collection.concurrentForEach(maxConcurrency:_:)`, which runs a throwing body for every element with the same concurrency limit, failure, and cancellation rules as `concurrentMap`, without collecting results.
- Added `SingleFlight`, an actor that deduplicates concurrent work by key: callers that arrive while a flight is running share its value or error instead of starting their own. A cancelled caller stops waiting immediately; the work is cancelled only when every caller has cancelled. Nothing is cached once the flight finishes.
- Added `RateLimiter`, an actor-based token bucket for "N per period" limits, with `AsyncOperation.limited(by:)` and `AsyncTask.limited(by:)` overloads that take a token before each execution. The bucket starts full with `burst` tokens and refills continuously at `rate / period`. Waiters are served in arrival order; a cancelled waiter throws `CancellationError` without consuming a token. Inject a clock with `init(rate:per:burst:clock:)`; `waitingCount` reports queued callers. Traced operations report the wait as `waitingForPermit`.

## 1.0.1 - 2026-09-06

### Changed

- The package now requires Swift 6.3 instead of 6.2.

### Fixed

- `AsyncOperationSerialQueue` now runs operations in the order they were submitted. Each `enqueue` buffers its operation before it returns.
- `AsyncOperationSerialQueue` is now compiled only where Combine is available, since it depends on Combine's `Cancellable`.

## 1.0.0 - 2026-09-06

First release: the asynchronous utilities from SwiftLibs as a standalone package, with lazy operations, retries, timeouts, concurrency limits, task helpers, Combine bridges, and tracing.
