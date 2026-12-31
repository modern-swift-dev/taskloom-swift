# Contributing to TaskLoom

Bug reports should include the Swift/Xcode version, platform, a minimal reproduction, and the expected cancellation or scheduling behavior.

## Development

Use Swift 6.4 or newer, as specified in `Package.swift`. Apple-only Combine APIs need an Apple SDK. Linux validates the portable concurrency, serial-queue, and Dispatch surface.

```sh
swift build
swift test
```

CI runs on Linux only, so it never compiles the Combine code (see [ADR 0008](docs/adr/0008-ci-runs-on-linux-only.md)). Run `swift test` on macOS before merging a change to anything behind `#if canImport(Combine)`, and say so in the pull request.

Keep changes focused. Add Swift Testing coverage for behavior changes, particularly cancellation, early completion, retry counts, and actor isolation. Prefer controlled continuations or synchronization over timing-sensitive sleeps. Never silence concurrency warnings or disable failing tests to get a green build.

## Documentation

Public APIs should explain their actor isolation, cancellation behavior, and ownership requirements.

The guides are Markdown files in [Documentation/Site](Documentation/Site), and the conceptual articles are in `Sources/TaskLoom/TaskLoom.docc`. The [central documentation repository](https://github.com/modern-swift-dev/docs) builds both, with the API reference, into the website. Its README explains how guides are organized and how to preview them. A change appears on the website after the next release of this package. Do not commit generated HTML to this repository.

The README of this repository only introduces the package. Put everything else in a guide.

Run `make test-documentation-samples` after changing a page or an API. It compiles and runs every Swift sample of the README, the guides, and the DocC articles. Each page is one test target. A sample with a type or a function stays at the top level. The other samples of a page form one test, in order, so a sample can use what the page showed before it. Put `<!-- separate example -->` above a sample that starts over, and `<!-- not compiled: reason -->` above one that is not code to run. Samples titled `Package.swift` are skipped. CI runs on Linux, which has no Combine. Put a sample that needs Combine inside `#if canImport(Combine)`, and run the check on macOS.

`make documentation` creates a zipped TaskLoom archive for release automation. Run it on macOS with Xcode selected to include Apple-only APIs.

## Pull requests

Explain the problem, resulting behavior, and validation performed. Highlight changes to public API or task lifetimes. Keep SwiftLibs compatibility changes separate from additional API design. Contributions are provided under the repository's MIT license.
