---
title: "Getting started \u00b7 TaskLoom"
description: "Composable task orchestration for Swift concurrency, with Combine and Dispatch utilities."
---

Installation

# Your first operation.

TaskLoom requires Swift 6.3. Apple deployment targets start at iOS 18, macOS 15, tvOS 18, watchOS 11, and visionOS 2. The portable concurrency surface also supports Linux.

## Add the package

Add this dependency to your Swift package, or enter the repository URL in Xcode's package dependency dialog.

```swift
.package(url: "https://github.com/modern-swift-dev/taskloom-swift.git", from: "{{version}}")
```

Add the library product to your target's dependencies:

```swift
.product(name: "TaskLoom", package: "taskloom-swift")
```

## Compose and execute

```swift
import TaskLoom

let value = try await AsyncOperation.just(21)
    .map { $0 * 2 }
    .execute()
```

The operation is lazy. `map` transforms its result, and `execute` starts it. Use `AsyncTask` for closures that cannot throw.

## Retry and time out

Most real work can fail or hang. Wrap it in an operation, then add the policies you need:

```swift
import Foundation
import TaskLoom

func loadPage(_ url: URL) -> AsyncOperation<Data> {
    AsyncOperation { try await URLSession.shared.data(from: url).0 }
        .retry(3, backoff: .exponential(base: .milliseconds(200)))
        .timeout(.seconds(10))
}
```

On Linux, also `import FoundationNetworking` to use `URLSession`.

`retry(3)` means three attempts in total, including the first. The waits here are 200 ms and then 400 ms.

Order matters, because each modifier wraps what comes before it. Here one 10-second timeout covers all attempts and waits. Put `timeout` before `retry` to give each attempt its own limit instead.

## Handle the result

`execute()` returns the value or throws. TaskLoom adds its own errors in [`AsyncOperationError`](/docs/taskloom-swift/api/taskloom/documentation/taskloom/asyncoperationerror/):

```swift
do {
    let data = try await loadPage(url).execute()
    print("Loaded \(data.count) bytes")
} catch AsyncOperationError.timedOut {
    print("The server took too long")
} catch let AsyncOperationError.maxRetriesExceeded(attempts, lastError) {
    print("Gave up after \(attempts) attempts: \(lastError)")
}
```

This snippet belongs in a throwing function: an error that matches neither case, such as `CancellationError`, passes to the caller.

A timeout asks the work to cancel and then waits for it to stop. Code that ignores cancellation can run past the limit.

## Choose the next guide

See [examples](/docs/taskloom-swift/examples/) for bounded concurrency, rate limits, shared requests, and tests that control time.

Learn about [retry and timeout ordering](/docs/taskloom-swift/api/taskloom/documentation/taskloom/cancellationandretries/), or explore [task ownership and lifetimes](/docs/taskloom-swift/api/taskloom/documentation/taskloom/tasklifetimes/). Combine helpers are available only where Combine can be imported.
