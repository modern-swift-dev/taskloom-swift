---
title: "Show only the newest result"
description: "Cancel an old search when a new one starts, and never show its result."
group: Guides
order: 4
---

# Show only the newest result

Use `LatestTask` when a new request makes the previous one useless, such as a search that runs while the user types. A slow old request must not overwrite a newer result.

In this sample, a short query takes longer than a long one:

```swift
import TaskLoom
import Testing

func searchServer(_ query: String) async throws -> [String] {
    try await Task.sleep(for: .milliseconds(query.count < 4 ? 300 : 10))
    return ["Result for \(query)"]
}

@MainActor
final class SearchModel {
    private let latest = LatestTask()
    private(set) var results: [String] = []

    @discardableResult
    func search(_ query: String) -> Task<Void, Never> {
        latest.submit(operation: {
            try await searchServer(query)
        }, onCompletion: { [weak self] result in
            if case let .success(found) = result {
                self?.results = found
            }
        })
    }

    func clear() {
        latest.cancel()
        results = []
    }
}
```

## Submit each request

`submit` cancels the previous request and starts the new one. Only the newest request calls `onCompletion`, on the main actor.

```swift
let model = await SearchModel()

let old = await model.search("sw")
let new = await model.search("swift")
await old.value
await new.value

#expect(await model.results == ["Result for swift"])
```

`submit` returns a task. Await it when you need to know that the work ended, for example in a test.

## Cancel the request

`cancel()` cancels the current request, and no result arrives for it.

```swift
let pending = await model.search("sw")
await model.clear()
await pending.value

#expect(await model.results.isEmpty)
```

`isRunning` is `true` while the current request runs.

## Related pages

- [Concurrent work](/docs/taskloom-swift/api/taskloom/documentation/taskloom/concurrentwork/): delivery, cancellation, and lifetime rules.
- [Share duplicate requests](/docs/taskloom-swift/documentation/shared-requests/): when all callers want the same result.
