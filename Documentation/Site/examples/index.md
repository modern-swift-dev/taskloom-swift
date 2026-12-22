---
title: "Examples · TaskLoom"
description: "Short TaskLoom examples for retries, concurrency limits, shared requests, task lifetimes, and testing."
---

Examples

# Common tasks.

Each example starts from a problem you are likely to have. The snippets use placeholder functions, such as `fetchUser(_:)`, for your own code. Add `import TaskLoom` to each file.

## Retry only what can succeed

A missing record will still be missing on the next attempt. Pass `decide` to stop early, or to wait as long as the server asks:

```swift
struct NotFound: Error {}
struct RateLimited: Error { let retryAfter: Duration }

func user(id: Int) async throws -> User {
    try await AsyncOperation { try await fetchUser(id) }
        .retry(4, backoff: .exponentialDefault(), decide: { error in
            switch error {
                case is NotFound: .stop
                case let error as RateLimited: .retry(after: error.retryAfter)
                default: .retry
            }
        })
        .execute()
}
```

`.stop` rethrows your error unchanged. See [cancellation and retries](/docs/taskloom-swift/api/taskloom/documentation/taskloom/cancellationandretries/) for policy order.

## Fall back to a default

```swift
func greeting() async throws -> String {
    try await AsyncOperation { try await fetchGreeting() }
        .timeout(.seconds(2))
        .fallback("Hello")
        .execute()
}
```

The function can still throw `CancellationError`: a fallback never hides cancellation. If you want a value in every case, use `toTask(default:)`.

## Process a list, a few at a time

```swift
func users(ids: [Int]) async throws -> [User] {
    try await ids.concurrentMap(maxConcurrency: 4) { id in
        try await fetchUser(id)
    }
}
```

The results are in the same order as `ids`. The first failure cancels the rest. Use `concurrentForEach(maxConcurrency:_:)` when there is nothing to return.

## Stay within an API limit

Create one limiter and share it between every request that counts against the same quota:

```swift
let apiLimiter = RateLimiter(rate: 10, per: .seconds(1), burst: 5)

func limitedUser(id: Int) async throws -> User {
    try await AsyncOperation { try await fetchUser(id) }
        .limited(by: apiLimiter)
        .execute()
}
```

A [`RateLimiter`](/docs/taskloom-swift/api/taskloom/documentation/taskloom/ratelimiter/) limits how often work starts. An [`AsyncSemaphore`](/docs/taskloom-swift/api/taskloom/documentation/taskloom/asyncsemaphore/) limits how much runs at once.

## Share duplicate requests

When two callers ask for the same user at the same time, fetch it once:

```swift
let userRequests = SingleFlight<Int, User>()

func sharedUser(id: Int) async throws -> User {
    try await userRequests.run(key: id) {
        try await fetchUser(id)
    }
}
```

This is not a cache. Once the request finishes, the next call fetches again. See [concurrent work](/docs/taskloom-swift/api/taskloom/documentation/taskloom/concurrentwork/).

## Keep only the newest search

A slow old search must not overwrite the results of a newer one. `LatestTask` cancels the old request and ignores its result:

```swift
@MainActor
final class SearchModel {
    private let latest = LatestTask()
    private(set) var results: [String] = []

    func search(_ query: String) {
        latest.submit(operation: {
            try await searchServer(query)
        }, onCompletion: { [weak self] result in
            if case let .success(names) = result {
                self?.results = names
            }
        })
    }
}
```

## Run writes one at a time

```swift
let writes = AsyncOperationSerialQueue(name: "writes")

func save(_ text: String) async throws {
    try await writes.enqueue {
        try await writeToDisk(text)
    }
}
```

Each call waits for the calls before it, then returns its own result or error.

## Repeat work until you stop it

`RepeatingTask` waits for the interval, runs the handler on the main actor, and repeats while the handler returns `true`:

```swift
@MainActor
final class StatusPoller {
    private var polling: Task<Void, Never>?

    func start() {
        polling?.cancel()
        polling = RepeatingTask(interval: .seconds(30), clock: ContinuousClock()) {
            await refreshStatus()
            return true
        }
    }

    func stop() {
        polling?.cancel()
    }
}
```

The task does not stop by itself when its owner goes away. Cancel it. See [task lifetimes](/docs/taskloom-swift/api/taskloom/documentation/taskloom/tasklifetimes/).

## See what an operation did

Name an operation and give it a recorder:

```swift
func tracedUser(id: Int) async throws -> User {
    let recorder = OperationTraceRecorder(recordsEvents: true)
    let user = try await AsyncOperation { try await fetchUser(id) }
        .retry(3)
        .traced("Load user", recorder: recorder)
        .execute()

    for event in await recorder.events() {
        print(event.name, event.kind, event.elapsed)
    }
    return user
}
```

This prints the events only when the operation succeeds. The recorder keeps every event, so use it in tests and debugging sessions. See [debugging and testing](/docs/taskloom-swift/api/taskloom/documentation/taskloom/debuggingandtesting/).

## Test retries without waiting

Add `.product(name: "TaskLoomTesting", package: "taskloom-swift")` to your test target. Let the code under test accept a clock, and pass a `ManualClock` in tests:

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

@Test func retriesAfterFiveSeconds() async throws {
    let clock = ManualClock()
    let server = FlakyServer()
    let work = Task {
        try await AsyncOperation { try await server.load() }
            .retry(3, backoff: .constant(.seconds(5)), clock: clock)
            .execute()
    }

    try await clock.waitUntilSleeping() // The first attempt failed.
    clock.advance(by: .seconds(5))

    #expect(try await work.value == "ready")
}
```

Always wait for the sleep before you advance the clock. Otherwise the clock can move before the code starts waiting, and the test hangs.

`timeout`, `retry`, `DelayedTask`, `RepeatingTask`, and `RateLimiter` all accept a clock. See the [`ManualClock` reference](/docs/taskloom-swift/api/taskloom-testing/documentation/taskloomtesting/manualclock/).
