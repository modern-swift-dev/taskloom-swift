---
title: "Move from SwiftLibs"
description: "Replace the SLAsync product of SwiftLibs with TaskLoom."
group: Guides
order: 10
---

# Move from SwiftLibs

Read this guide if your app uses the `SLAsync` product of SwiftLibs. TaskLoom has the same async utilities, as a package of its own.

## Change the dependency

Replace the `SLAsync` product and `import SLAsync` with `TaskLoom`.

Most names are the same, but later versions removed or changed some of them. The **Breaking** sections of the [changelog](https://github.com/modern-swift-dev/taskloom-swift/blob/main/CHANGELOG.md) list each one with its replacement.

## Check the notification helpers

TaskLoom includes the `Notification.Name` helpers to post and to publish, which were in `SLFoundation`. Do not import both modules in one file, because the extensions overlap. These helpers need Combine.

## Know what changed underneath

- Diagnostics use SwiftLog with the label `TaskLoom` and your app's logging backend.
- Elapsed times use `ContinuousClock`, not the synchronized clock of SwiftLibs.

## Related pages

- [Getting started](/docs/taskloom-swift/documentation/getting-started/)
