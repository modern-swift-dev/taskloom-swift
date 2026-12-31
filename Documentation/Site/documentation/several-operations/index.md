---
title: "Run several operations at once"
description: "Collect all results, or take the first one that arrives or succeeds."
group: Guides
order: 5
---

# Run several operations at once

Use these functions when you have a list of operations with the same result type.

The samples use this function. It returns a name, or fails, after a delay:

```swift
import TaskLoom
import Testing

struct Offline: Error {}

func mirror(_ name: String, after delay: Int, fails: Bool = false) -> AsyncOperation<String> {
    AsyncOperation {
        try await Task.sleep(for: .milliseconds(delay))
        if fails {
            throw Offline()
        }
        return name
    }
}
```

| Function | Result | When an operation fails |
| --- | --- | --- |
| `all` | All values, in the order of the input | Cancels the others and throws |
| `allSettled` | One `Result` for each, in the order of the input | Keeps the failure as a `Result` |
| `race` | The first operation to end | A failure can win |
| `firstSuccess` | The first value | Ignored, unless all fail |

Each function waits until the cancelled operations end.

## Collect every value

```swift
let names = try await AsyncOperation.all([
    mirror("a", after: 30),
    mirror("b", after: 10),
]).execute()

#expect(names == ["a", "b"])
```

## Keep the failures

```swift
let results = try await AsyncOperation.allSettled([
    mirror("a", after: 10, fails: true),
    mirror("b", after: 10),
]).execute()

#expect((try? results[0].get()) == nil)
#expect((try? results[1].get()) == "b")
```

## Take the first to end

```swift
await #expect(throws: Offline.self) {
    try await AsyncOperation.race([
        mirror("broken", after: 10, fails: true),
        mirror("slow", after: 5_000),
    ]).execute()
}
```

`first.race(against: second)` is the same for two operations.

## Take the first to succeed

```swift
let winner = try await AsyncOperation.firstSuccess([
    mirror("broken", after: 10, fails: true),
    mirror("backup", after: 100),
]).execute()

#expect(winner == "backup")
```

If every operation fails, `firstSuccess` throws `AsyncOperationError.allFailed` with the errors in the order of the input.

`race` and `firstSuccess` need at least one operation. `AsyncTask` has `all` and `race` for work that cannot fail.

## Related pages

- [Cancellation and retries](/docs/taskloom-swift/api/taskloom/documentation/taskloom/cancellationandretries/): what these functions do when the caller is cancelled.
- [Limit concurrency and request rate](/docs/taskloom-swift/documentation/concurrency-and-rate-limits/): run only a few at a time.
