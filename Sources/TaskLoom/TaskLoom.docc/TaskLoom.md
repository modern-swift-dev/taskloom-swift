# ``TaskLoom``

Compose asynchronous work, manage task lifetimes, and bridge Swift concurrency with Combine.

## Overview

TaskLoom contains the asynchronous utilities extracted from SwiftLibs. Its operation types are lazy: configuration creates a value, and execution starts the work. Combine conveniences are available only on platforms that provide Combine.

[Getting started](https://modern-swift-dev.github.io/docs/taskloom-swift/documentation/getting-started/) shows how to add the package and run a first operation.

## Topics

### Guides

- <doc:CancellationAndRetries>
- <doc:TaskLifetimes>
- <doc:CombineAndDispatch>
- <doc:DebuggingAndTesting>
- <doc:ConcurrentWork>

### Composable work

- ``AsyncOperation``
- ``AsyncTask``
- ``AsyncOperationError``
- ``BackoffStrategy``
- ``AsyncSemaphore``
- ``RateLimiter``
- ``LatestTask``
- ``SingleFlight``
- ``AsyncOperationSerialQueue``
- ``OperationTraceRecorder``
- ``OperationTraceEvent``
- ``OperationTraceSnapshot``
