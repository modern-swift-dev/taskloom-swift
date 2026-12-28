import Foundation
import Logging
import Synchronization
@testable import TaskLoom
import Testing

struct OperationTracingTests {
    @Test func `nested traces correlate and preserve values`() async throws {
        let recorder = OperationTraceRecorder(recordsEvents: true)
        let value = try await withOperationTrace(name: "Parent", recorder: recorder) {
            try await withOperationTrace(name: "Child", file: "Example.swift", function: "load", line: 42) {
                await recordOperationTraceEvent(.retrying(attempt: 2, delay: .seconds(1)))
                return 7
            }
        }
        #expect(value == 7)
        let events = await recorder.events()
        #expect(events.map(\.kind) == [.started, .started, .retrying(attempt: 2, delay: .seconds(1)), .succeeded, .succeeded])
        #expect(events[1].parentID == events[0].id)
        #expect(events[1].id != events[0].id)
        #expect(events[1].source.file == "Example.swift")
        #expect(events[1].source.function == "load")
        #expect(events[1].source.line == 42)
        #expect(events.allSatisfy { $0.elapsed >= .zero })
        #expect(await recorder.activeOperations().isEmpty)
    }

    @Test func `cancellation remains active until cooperative completion`() async throws {
        let recorder = OperationTraceRecorder(recordsEvents: true)
        let release = TestSignal()
        let task = Task {
            try await withOperationTrace(name: "Ignores cancellation", recorder: recorder) {
                await release.wait()
                return 1
            }
        }
        _ = try await recorder.waitForEvent { $0.kind == .started }
        task.cancel()
        _ = try await recorder.waitForEvent { $0.kind == .cancellationRequested }
        let active = await recorder.activeOperations()
        #expect(active.count == 1)
        #expect(active.first?.cancellationRequested == true)
        await release.signal()
        #expect(try await task.value == 1)
        #expect(await recorder.events().map(\.kind) == [.started, .cancellationRequested, .succeeded])
        #expect(await recorder.activeOperations().isEmpty)
    }

    @Test func `cancellation is visible in a snapshot as soon as it is requested`() async throws {
        let recorder = OperationTraceRecorder(recordsEvents: true)
        let started = TestSignal()
        let release = TestSignal()
        let task = Task {
            try await withOperationTrace(name: "Cancelled", recorder: recorder) {
                await started.signal()
                await release.wait()
            }
        }
        await started.wait()
        let snapshot = try #require(await recorder.snapshotAfterCancelling(task))
        #expect(snapshot.cancellationRequested)
        await release.signal()
        try await task.value
        #expect(await recorder.events().map(\.kind) == [.started, .cancellationRequested, .succeeded])
    }

    #if os(macOS) || os(Linux)
        @Test func `cancellation is timed when it is requested even if reported later`() async {
            await #expect(processExitsWith: .success) {
                await withOneFreeThread {
                    let recorder = OperationTraceRecorder(recordsEvents: true)
                    let task = Task {
                        try await withOperationTrace(name: "Cancelled", recorder: recorder) {
                            try await Task.sleep(for: .seconds(3600))
                        }
                    }
                    _ = try? await recorder.waitForEvent { $0.kind == .started }
                    let snapshot = await recorder.snapshotAfterCancelling(task, thenBlockingFor: .milliseconds(50))
                    let event = try? await recorder.waitForEvent { $0.kind == .cancellationRequested }
                    guard let snapshot, let event else {
                        preconditionFailure("The cancellation was not recorded")
                    }
                    precondition(event.elapsed < snapshot.elapsed + .milliseconds(50))
                }
            }
        }

        @Test func `cancellation is logged with the metadata of the traced operation`() async {
            await #expect(processExitsWith: .success) {
                let log = RequestLog()
                LoggingSystem.bootstrap(
                    { _, provider in RequestLogHandler(log: log, metadataProvider: provider) },
                    metadataProvider: .init { RequestContext.id.map { ["request": .string($0)] } ?? [:] }
                )
                let started = TestSignal()
                let task = RequestContext.$id.withValue("traced") {
                    Task {
                        try await withOperationTrace(name: "Load") {
                            await started.signal()
                            try await Task.sleep(for: .seconds(3600))
                        }
                    }
                }
                await started.wait()
                RequestContext.$id.withValue("canceller") { task.cancel() }
                _ = await task.result
                let entries = log.entries.withLock { $0 }
                precondition(entries.map(\.event) == ["started", "cancellationRequested", "failed"])
                precondition(entries.allSatisfy { $0.request == "traced" })
            }
        }
    #endif

    @Test func `failure is rethrown and values are not recorded`() async {
        enum Failure: Error { case expected }
        let recorder = OperationTraceRecorder(recordsEvents: true)
        do {
            try await withOperationTrace(name: "Failure", recorder: recorder) {
                throw Failure.expected
            }
            Issue.record("Expected failure")
        } catch {
            #expect(error is Failure)
        }
        #expect(await recorder.events().map(\.kind) == [.started, .failed])
        #expect(await recorder.activeOperations().isEmpty)
    }

    @Test func `snapshots track permit waits without retaining events`() async throws {
        let recorder = OperationTraceRecorder()
        try await withOperationTrace(name: "Limited", recorder: recorder) {
            await recordOperationTraceEvent(.waitingForPermit)
            #expect(await recorder.activeOperations().first?.waitingForPermit == true)
            await recordOperationTraceEvent(.acquiredPermit)
            #expect(await recorder.activeOperations().first?.waitingForPermit == false)
        }
        #expect(await recorder.events().isEmpty)
    }

    @Test func `cancellation is visible as soon as the operation is reported as started`() async throws {
        let recorder = OperationTraceRecorder(recordsEvents: true)
        let snapshot = Mutex<OperationTraceSnapshot?>(nil)
        let task = Task {
            try await withOperationTrace(name: "Cancelled at start", recorder: recorder) {}
        }
        // The predicate runs in the traced task, while the recorder handles the event.
        _ = try await recorder.waitForEvent { event in
            guard event.kind == .started else {
                return false
            }
            withUnsafeCurrentTask { $0?.cancel() }
            snapshot.withLock { $0 = recorder.assumeIsolated { $0.activeOperations().first } }
            return true
        }
        try await task.value
        #expect(snapshot.withLock { $0?.cancellationRequested } == true)
        #expect(await recorder.events().map(\.kind) == [.started, .cancellationRequested, .succeeded])
    }

    @Test func `cancelled milestone wait does not hang`() async {
        let recorder = OperationTraceRecorder()
        let task = Task {
            try await recorder.waitForEvent { $0.kind == .succeeded }
        }
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("Expected cancellation")
        } catch {
            #expect(error is CancellationError)
        }
    }

    @Test func `repeated executions get unique IDs`() async throws {
        let recorder = OperationTraceRecorder(recordsEvents: true)
        for _ in 0 ..< 2 {
            _ = try await withOperationTrace(name: "Repeated", recorder: recorder) { 0 }
        }
        let starts = await recorder.events().filter { $0.kind == .started }
        #expect(starts.count == 2)
        #expect(starts[0].id != starts[1].id)
    }

    @Test func `overlapping child permit waits remain visible`() async throws {
        let recorder = OperationTraceRecorder(recordsEvents: true)
        let semaphore = AsyncSemaphore(limit: 1)
        let entered = TestSignal()
        let release = TestSignal()
        try await semaphore.wait()
        try await withOperationTrace(name: "Parallel permits", recorder: recorder) {
            let first = Task {
                try await semaphore.withPermit {
                    await entered.signal()
                    await release.wait()
                }
            }
            while await semaphore.waitingCount < 1 {
                await Task.yield()
            }
            let second = Task { try await semaphore.withPermit {} }
            while await semaphore.waitingCount < 2 {
                await Task.yield()
            }
            await semaphore.signal()
            await entered.wait()
            #expect(await recorder.activeOperations().first?.waitingForPermit == true)
            await release.signal()
            try await first.value
            try await second.value
            #expect(await recorder.activeOperations().first?.waitingForPermit == false)
        }
        #expect(await semaphore.availablePermits == 1)
    }

    @Test func `recovered child wait cancellation clears snapshot`() async throws {
        let recorder = OperationTraceRecorder(recordsEvents: true)
        let semaphore = AsyncSemaphore(limit: 1)
        try await semaphore.wait()
        try await withOperationTrace(name: "Recovers child cancellation", recorder: recorder) {
            let child = Task { try await semaphore.withPermit {} }
            while await semaphore.waitingCount < 1 {
                await Task.yield()
            }
            child.cancel()
            do {
                try await child.value
                Issue.record("Expected cancellation")
            } catch {
                #expect(error is CancellationError)
            }
            #expect(await recorder.activeOperations().first?.waitingForPermit == false)
            #expect(await recorder.activeOperations().first?.cancellationRequested == false)
        }
        await semaphore.signal()
        #expect(await semaphore.availablePermits == 1)
        #expect(await recorder.events().map(\.kind) == [.started, .waitingForPermit, .permitWaitCancelled, .succeeded])
    }

}

private extension OperationTraceRecorder {
    /// Cancels `task` and takes a snapshot before the recorder can receive any event about it.
    /// Then keeps the thread busy for `duration`, which delays the report if no other thread is free.
    func snapshotAfterCancelling(
        _ task: Task<Void, any Error>,
        thenBlockingFor duration: Duration = .zero
    ) -> OperationTraceSnapshot? {
        task.cancel()
        let snapshot = activeOperations().first
        let end = ContinuousClock.now + duration
        while ContinuousClock.now < end {}
        return snapshot
    }
}

private enum RequestContext {
    @TaskLocal static var id: String?
}

private final class RequestLog: Sendable {
    let entries = Mutex<[(event: String, request: String?)]>([])
}

private struct RequestLogHandler: LogHandler {
    let log: RequestLog
    var metadataProvider: Logger.MetadataProvider?
    var metadata: Logger.Metadata = [:]
    var logLevel = Logger.Level.trace

    subscript(metadataKey key: String) -> Logger.Metadata.Value? {
        get { metadata[key] }
        set { metadata[key] = newValue }
    }

    func log(event: LogEvent) {
        // Metadata passed with the message takes precedence over the provider's, as in SwiftLog's own handlers.
        let merged = (metadataProvider?.get() ?? [:]).merging(event.metadata ?? [:]) { $1 }
        log.entries.withLock { $0.append((merged["event"]?.description ?? "", merged["request"]?.description)) }
    }
}
