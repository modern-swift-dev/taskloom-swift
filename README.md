# TaskLoom

TaskLoom adds retries, time limits, concurrency limits, and shared requests to async Swift code. It also connects Swift concurrency with Combine and Dispatch.

**[Read the documentation](https://modern-swift-dev.github.io/docs/taskloom-swift/)** for the guides and the API reference.

## Install

TaskLoom requires Swift 6.4 or newer, and supports iOS 18, macOS 15, tvOS 18, watchOS 11, visionOS 2, and Linux. Combine helpers are available only where Combine is.

Add the package:

```swift title="Package.swift"
.package(url: "https://github.com/modern-swift-dev/taskloom-swift.git", from: "3.0.0")
```

Add the product to your target:

```swift title="Package.swift"
.product(name: "TaskLoom", package: "taskloom-swift")
```

## Use

```swift
import TaskLoom

let greeting = AsyncOperation {
    try await Task.sleep(for: .milliseconds(100)) // Your request goes here.
    return "Hello"
}
.retry(3, backoff: .exponential(base: .milliseconds(100)))
.timeout(.seconds(5))

let text = try await greeting.execute()
print(text)
```

Nothing runs until `execute()`. Here one timeout of five seconds covers all three attempts. [The order of policies](https://modern-swift-dev.github.io/docs/taskloom-swift/documentation/policy-order/) explains how to give each attempt its own limit.

## Versions

TaskLoom follows [Semantic Versioning](https://semver.org). The [changelog](CHANGELOG.md) lists breaking changes and their replacements.

## Contribute

See [CONTRIBUTING.md](CONTRIBUTING.md). TaskLoom is available under the [MIT license](LICENSE).
