---
title: "TaskLoom"
description: "Add retries, time limits, concurrency limits, and shared requests to async Swift code."
---

<a id="give-asynchronous-work"></a>

A call to a server can fail, or never answer. Many calls at once can exceed what the server allows. Two parts of an app can ask for the same thing at the same moment. Swift concurrency has the tools to handle each case, but you write the loops, task groups, and actors yourself. It is easy to get cancellation wrong.

TaskLoom has these pieces ready. You describe the work as an operation, add the policies that it needs, and run it.

```swift
import TaskLoom

let greeting = AsyncOperation {
    try await Task.sleep(for: .milliseconds(100)) // Your request goes here.
    return "Hello"
}
.timeout(.seconds(5))
.retry(3, backoff: .exponential(base: .milliseconds(100)))

let text = try await greeting.execute()
print(text)
```

Nothing runs until `execute()`, and each call starts again. Here each of at most three attempts has five seconds. Write `timeout` after `retry` to give all attempts five seconds together. [The order of policies](/docs/taskloom-swift/documentation/policy-order/) explains why.

<a id="cancellation-stays-cooperative"></a>

## When not to use it

- **One `await` is enough.** A call with no retry, limit, or fallback needs no operation around it.
- **You start a few different tasks and wait for all of them.** `async let` does that without a library.
- **A time limit must stop code that ignores cancellation.** A TaskLoom timeout asks the work to cancel and then waits for it. No Swift task can be stopped by force.
- **You need a cache.** A shared request keeps no result after it ends.
- **Work must survive the end of the process**, or a limit must hold across processes. TaskLoom keeps everything in memory.

## Compared with TaskGroup and Task.sleep

| Task | By hand | TaskLoom |
| --- | --- | --- |
| A time limit | A task group with a sleeping child, and code to cancel the loser | `timeout` |
| Retries with growing waits | A loop with `Task.sleep` and cancellation checks | `retry` |
| A few items of a list at a time | Add one child to the group each time one ends | `concurrentMap` |
| A number of starts each second | Your own actor that counts time | `RateLimiter` |
| One request for many callers | Your own actor with a dictionary of tasks | `SingleFlight` |
| Tests of waits | Real time, or a clock that you write | `ManualClock` |
| Work that ignores cancellation | The group waits for it | The same: TaskLoom waits for it |
| Setup | None | A package, which depends on SwiftLog |

<a id="compose-work"></a>
<a id="own-the-lifetime"></a>
<a id="bridge-your-code"></a>
<a id="ready-to-use"></a>

## Next steps

- [Get started](/docs/taskloom-swift/documentation/getting-started/): add the package and run a first operation.
- [The order of policies](/docs/taskloom-swift/documentation/policy-order/): what changes when you move `timeout`.
- [Retry and time out an operation](/docs/taskloom-swift/documentation/retries-and-timeouts/): the task you will do most.
- [Combine and Dispatch](/docs/taskloom-swift/api/taskloom/documentation/taskloom/combineanddispatch/): connect code that uses publishers or queues.
