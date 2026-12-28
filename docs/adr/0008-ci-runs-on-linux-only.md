# CI runs on Linux only

CI builds and tests TaskLoom in a `swift:6.4` container on Linux, for pull requests and for every push to `main`. There is no macOS job. GitHub's macOS runners were too limited for the Apple jobs: in December 2026, jobs waited up to 80 minutes for one and the iOS job was cancelled before it finished, while the Linux job took about two minutes.

## Consequences

The Combine bridges and everything else behind `#if canImport(Combine)` are never compiled in CI, so a green check says nothing about them. Whoever changes that code runs `swift test` on macOS before merging, as the contributing guide asks.
