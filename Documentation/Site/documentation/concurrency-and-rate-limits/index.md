---
title: "Limit concurrency and request rate"
description: "Run a few items at a time, share a limit between operations, and stay within an API quota."
group: Guides
order: 2
---

# Limit concurrency and request rate

Use these tools when too much work at once, or too many requests in a short time, would cause a problem.

The samples share this function and this counter:

```swift
import TaskLoom
import Testing

func fetchUser(_ id: Int) async throws -> String {
    try await Task.sleep(for: .milliseconds(20))
    return "User \(id)"
}

actor Gauge {
    private var running = 0
    private(set) var highest = 0

    func enter() {
        running += 1
        highest = max(highest, running)
    }

    func leave() {
        running -= 1
    }
}
```

## Process a list, a few at a time

`concurrentMap` runs at most `maxConcurrency` child tasks. The results are in the order of the input.

```swift
let users = try await [1, 2, 3, 4, 5].concurrentMap(maxConcurrency: 2) { id in
    try await fetchUser(id)
}
#expect(users == ["User 1", "User 2", "User 3", "User 4", "User 5"])
```

Use `concurrentForEach(maxConcurrency:_:)` when there is nothing to return. For both, a failure cancels the other child tasks and is thrown after they end. See [concurrent work](/docs/taskloom-swift/api/taskloom/documentation/taskloom/concurrentwork/).

## Limit how much runs at once

An `AsyncSemaphore` holds a number of permits. Share one between all the operations that use the same resource, such as a database. `limited(by:)` takes a permit before the work and returns it after.

<!-- separate example -->

```swift
let downloads = AsyncSemaphore(limit: 2)
let gauge = Gauge()

let operations = (1 ... 6).map { id in
    AsyncOperation {
        await gauge.enter()
        let user = try await fetchUser(id)
        await gauge.leave()
        return user
    }
    .limited(by: downloads)
}
_ = try await AsyncOperation.all(operations).execute()

#expect(await gauge.highest <= 2)
```

For code that is not an operation, use `withPermit`:

```swift
let user = try await downloads.withPermit {
    try await fetchUser(7)
}
#expect(user == "User 7")
```

## Limit how often work starts

A `RateLimiter` allows a number of starts in a period, and a burst after a quiet time. This one adds 10 starts each second, and saves up to 5:

<!-- separate example -->

```swift
let apiLimiter = RateLimiter(rate: 10, per: .seconds(1), burst: 5)

let user = try await AsyncOperation { try await fetchUser(1) }
    .limited(by: apiLimiter)
    .execute()
#expect(user == "User 1")
```

The limiter is a bucket of tokens. It starts full with `burst` tokens and gets new ones at `rate / period`. Each execution takes one token and does not return it. The first second after a quiet time can therefore hold 15 starts here: the 5 saved ones and 10 new ones. If a server has a hard quota, keep `rate` and `burst` together within it. When the bucket is empty, callers wait and are served in the order of arrival. Create one limiter and share it between all requests that count against the same quota.

For code that is not an operation, call `try await apiLimiter.acquire()`.

## Use both limits

Add the rate limit first and the semaphore second:

<!-- separate example -->

```swift
let connections = AsyncSemaphore(limit: 4)
let quota = RateLimiter(rate: 10, per: .seconds(1), burst: 5)

let user = try await AsyncOperation { try await fetchUser(2) }
    .limited(by: quota)
    .limited(by: connections)
    .execute()
#expect(user == "User 2")
```

The outer limit is the semaphore. The operation gets a permit, and then a token just before the work starts. In the other order, operations could take tokens and then wait for permits, so more work than the rate allows can start in one second. This order has a cost too: an operation holds its permit while it waits for a token.

## Cancel a waiting caller

A caller that is cancelled while it waits for a permit or a token gets `CancellationError`. It takes nothing, and its work does not start.

`limited(by:)` also works on an `AsyncTask`. The result is an `AsyncOperation`, because the wait can throw.

The `limit`, `rate`, `burst`, `period`, and `maxConcurrency` values must be greater than zero.

## Related pages

- [The order of policies](/docs/taskloom-swift/documentation/policy-order/): where `limited(by:)` goes with `retry` and `timeout`.
- [`AsyncSemaphore`](/docs/taskloom-swift/api/taskloom/documentation/taskloom/asyncsemaphore/) and [`RateLimiter`](/docs/taskloom-swift/api/taskloom/documentation/taskloom/ratelimiter/)
