---
title: "Run writes one at a time"
description: "Put async work in a queue that runs one operation at a time and returns its result."
group: Guides
order: 6
---

# Run writes one at a time

Use `AsyncOperationSerialQueue` when two pieces of async work must not overlap, such as writes to one file. An actor alone does not do this: other calls can enter it while a method waits.

The samples use a disk that records its writes:

```swift
import TaskLoom
import Testing

actor Disk {
    private var writing = 0
    private(set) var overlapped = false
    private(set) var lines: [String] = []

    func write(_ line: String) async throws -> Int {
        writing += 1
        overlapped = overlapped || writing > 1
        defer { writing -= 1 }
        try await Task.sleep(for: .milliseconds(20))
        lines.append(line)
        return lines.count
    }
}
```

## Enqueue work and get its result

`enqueue` waits for the operations before it, runs yours, and returns its value or throws its error.

```swift
let disk = Disk()
let writes = AsyncOperationSerialQueue(name: "writes")

async let first = writes.enqueue { try await disk.write("one") }
async let second = writes.enqueue { try await disk.write("two") }
_ = try await (first, second)

#expect(await disk.overlapped == false)
#expect(await disk.lines.count == 2)
```

The two calls in this sample start at the same time, so their order is not fixed. Calls of equal priority that you make one after another, from the same actor, keep their order.

## Do not wait for the result

Start a task around the call:

```swift
let background = Task {
    try await writes.enqueue { try await disk.write("three") }
}
#expect(try await background.value == 3)
```

## Cancel work

When you cancel a caller before its operation starts, the operation is skipped. [Closures that run on an actor](/docs/taskloom-swift/api/taskloom/documentation/taskloom/tasklifetimes/) can be an exception. An operation that already runs is asked to cancel. `cancelAll()` does both for every caller, and the queue stays usable.

```swift
await writes.cancelAll()
let count = try await writes.enqueue { try await disk.write("four") }
#expect(count == 4)
```

## Do not enqueue from inside

An operation must not enqueue onto its own queue. The call would wait for itself, so it stops the app with a precondition failure. [Task lifetimes](/docs/taskloom-swift/api/taskloom/documentation/taskloom/tasklifetimes/) explains the rules for nested queues, unstructured tasks, and `@MainActor` closures.

## Related pages

- [`AsyncOperationSerialQueue`](/docs/taskloom-swift/api/taskloom/documentation/taskloom/asyncoperationserialqueue/)
- [Limit concurrency and request rate](/docs/taskloom-swift/documentation/concurrency-and-rate-limits/): allow more than one at a time.
