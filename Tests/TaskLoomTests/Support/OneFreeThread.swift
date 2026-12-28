#if os(macOS) || os(Linux)
    import Dispatch
    import Foundation
    import Synchronization

    /// Runs `body` with one free thread for concurrent tasks, so tasks of equal priority start in creation order.
    /// Only for exit tests, whose process has no other work.
    func withOneFreeThread(_ body: @Sendable () async -> Void) async {
        let release = DispatchSemaphore(value: 0)
        let blockedCount = Atomic(0)
        let blockers = ProcessInfo.processInfo.activeProcessorCount - 1
        for _ in 0 ..< blockers {
            Task.detached {
                blockedCount.add(1, ordering: .relaxed)
                block(on: release)
            }
        }
        while blockedCount.load(ordering: .relaxed) < blockers {
            await Task.yield()
        }
        await body()
        for _ in 0 ..< blockers {
            release.signal()
        }
    }

    /// Semaphores cannot be waited on directly in an asynchronous function.
    private func block(on semaphore: DispatchSemaphore) {
        semaphore.wait()
    }
#endif
