---
title: "Composable task orchestration \u00b7 TaskLoom"
description: "Composable task orchestration for Swift concurrency, with Combine and Dispatch utilities."
---

Swift 6.3 · Open source

# Give asynchronous work
a little structure.

Compose operations, control concurrency, and connect existing Combine and Dispatch code. TaskLoom brings the asynchronous utilities from SwiftLibs into one focused Swift package.

[Get started](/docs/taskloom-swift/documentation/getting-started/)[Explore the API](/docs/taskloom-swift/api/taskloom/documentation/taskloom/)

```swift
import TaskLoom

let operation = AsyncOperation {
    try Task.checkCancellation()
    return 42
}
.retry(3, backoff: .exponential(base: .milliseconds(100)))
.timeout(.seconds(5))

let value = try await operation.execute()
```

Nothing runs until `execute()`. Each execution starts fresh. Here, the timeout surrounds the entire retry sequence.

## Compose work

Lazy operations, result transformations, retry and backoff, fallback, races, and ordered concurrent results.

See [examples](/docs/taskloom-swift/examples/) for common tasks, including testing.

## Own the lifetime

Concurrency limits and main-actor task helpers make task ownership explicit.

## Bridge your code

Combine iteration and scheduler helpers, cancellation tokens, and Dispatch conveniences.

## Cancellation stays cooperative

A timeout requests cancellation; task groups wait for their children to finish. Operations should use cancellation-aware suspension points and checks. Read the [cancellation guide](/docs/taskloom-swift/api/taskloom/documentation/taskloom/cancellationandretries/) before composing policies.

## Ready to use

Install a tagged release with Swift Package Manager. The concurrency core, including the serial queue, supports Apple platforms and Linux; Combine utilities require Combine.
