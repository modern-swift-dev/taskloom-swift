---
title: "Getting started"
description: "Add TaskLoom to a package and run a first operation."
group: Start
order: 1
---

<a id="your-first-operation"></a>

# Getting started

Add the package, run an operation, and handle its errors.

## Add the package

Add this dependency to your package, or enter the repository URL in Xcode's package dependency dialog:

```swift title="Package.swift"
.package(url: "https://github.com/modern-swift-dev/taskloom-swift.git", from: "{{version}}")
```

Add the product to your target:

```swift title="Package.swift"
.product(name: "TaskLoom", package: "taskloom-swift")
```

The package has a second product, `TaskLoomTesting`, for your [test target](/docs/taskloom-swift/documentation/testing-with-manual-clock/).

## Compose and execute

An `AsyncOperation` holds work that can fail. It is lazy: nothing runs until you call `execute()`. Each call runs the work again. `map` changes the result.

```swift
import TaskLoom
import Testing

let answer = try await AsyncOperation.just(21)
    .map { $0 * 2 }
    .execute()
#expect(answer == 42)
```

For work that cannot fail, use [`AsyncTask`](/docs/taskloom-swift/api/taskloom/documentation/taskloom/asynctask/).

## Retry and time out

Most real work can fail or hang. This server fails on the first call:

```swift
import TaskLoom

struct Unavailable: Error {}

actor Server {
    private var calls = 0

    func greeting() throws -> String {
        calls += 1
        if calls == 1 {
            throw Unavailable()
        }
        return "Hello"
    }
}
```

Wrap the call in an operation and add the policies that you need:

```swift
let server = Server()
let greeting = AsyncOperation { try await server.greeting() }
    .timeout(.seconds(10))
    .retry(3, backoff: .exponential(base: .milliseconds(200)))
```

`retry(3)` means at most three attempts, including the first. The waits between them are 200 ms and then 400 ms. Each attempt has 10 seconds, because `timeout` comes before `retry`. The [order of policies](/docs/taskloom-swift/documentation/policy-order/) decides this.

## Handle the result

`execute()` returns the value or throws. TaskLoom adds its own errors in [`AsyncOperationError`](/docs/taskloom-swift/api/taskloom/documentation/taskloom/asyncoperationerror/):

```swift
do {
    print(try await greeting.execute())
} catch let AsyncOperationError.maxRetriesExceeded(attempts, lastError) {
    print("Gave up after \(attempts) attempts: \(lastError)")
}
```

If the last attempt ran out of time, `lastError` is `AsyncOperationError.timedOut`. Other errors, such as `CancellationError`, go to the caller.

## Wrap your own call

A function can return an operation, so every caller gets the same policies. This one uses `URLSession`, which needs `FoundationNetworking` on Linux:

```swift
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import TaskLoom

func download(_ url: URL) -> AsyncOperation<Data> {
    AsyncOperation { try await URLSession.shared.data(from: url).0 }
        .timeout(.seconds(10))
        .retry(3, backoff: .exponential(base: .milliseconds(200)))
}
```

<a id="choose-the-next-guide"></a>

## Next steps

- [The order of policies](/docs/taskloom-swift/documentation/policy-order/)
- [Retry and time out an operation](/docs/taskloom-swift/documentation/retries-and-timeouts/)
- [Limit concurrency and request rate](/docs/taskloom-swift/documentation/concurrency-and-rate-limits/)
- [Share duplicate requests](/docs/taskloom-swift/documentation/shared-requests/)
