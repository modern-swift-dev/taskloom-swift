---
title: "Share duplicate requests"
description: "Fetch something once when several callers ask for it at the same time."
group: Guides
order: 3
---

# Share duplicate requests

Use `SingleFlight` when several parts of your app can ask for the same thing at the same moment, such as one profile on two screens.

The samples use a server that counts its calls:

```swift
import TaskLoom
import Testing

actor ProfileServer {
    private(set) var calls = 0

    func profile(_ id: Int) async throws -> String {
        calls += 1
        try await Task.sleep(for: .milliseconds(500))
        return "Profile \(id)"
    }
}
```

## Fetch once for all callers

Create one `SingleFlight` for each kind of request. The first caller for a key starts a *flight*. Callers that arrive while it runs wait for its result, and their closures do not run.

```swift
let server = ProfileServer()
let profiles = SingleFlight<Int, String>()

async let header = profiles.run(key: 7) { try await server.profile(7) }
async let sidebar = profiles.run(key: 7) { try await server.profile(7) }

#expect(try await header == "Profile 7")
#expect(try await sidebar == "Profile 7")
#expect(await server.calls == 1)
```

All callers of a flight get the same value, or the same error.

## Fetch again later

This is not a cache. When the flight ends, the next call for the key starts a new one.

```swift
_ = try await profiles.run(key: 7) { try await server.profile(7) }
#expect(await server.calls == 2)
```

## Give one caller a time limit

Put the timeout around `run`. A caller that runs out of time stops waiting, and the flight continues for the others.

<!-- separate example -->

```swift
let server = ProfileServer()
let profiles = SingleFlight<Int, String>()

async let patient = profiles.run(key: 1) { try await server.profile(1) }

await #expect(throws: AsyncOperationError.self) {
    try await AsyncOperation {
        try await profiles.run(key: 1) { try await server.profile(1) }
    }
    .timeout(.milliseconds(100))
    .execute()
}

#expect(try await patient == "Profile 1")
```

The same rule applies when you cancel a caller. It gets `CancellationError` at once. The work is cancelled only when every caller has cancelled.

A timeout inside the closure is different. It limits the flight, so every caller gets its `timedOut` error.

## Avoid flights that wait for each other

A closure can run another key. Flights of one `SingleFlight` must not wait for each other in a cycle, such as a closure that runs its own key. The call that completes a cycle stops the app with a precondition failure. [Concurrent work](/docs/taskloom-swift/api/taskloom/documentation/taskloom/concurrentwork/) has the exact rules, also for cycles that are not detected.

## Related pages

- [Show only the newest result](/docs/taskloom-swift/documentation/latest-request/): when a new request replaces the old one.
- [`SingleFlight`](/docs/taskloom-swift/api/taskloom/documentation/taskloom/singleflight/): task priority and keys.
