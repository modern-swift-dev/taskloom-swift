import Foundation
import Logging
import Synchronization

/// A lifecycle event for an explicitly traced operation. Values and error messages are never captured.
public struct OperationTraceEvent: Sendable, Equatable {
    /// The lifecycle milestone an event reports.
    public enum Kind: Sendable, Equatable {
        /// The traced operation is about to run. This is the first event of an execution.
        case started
        /// The one-based number of the next attempt and its preceding delay.
        case retrying(attempt: Int, delay: Duration)
        /// The operation is about to take a semaphore permit or a rate limiter token. It is reported even
        /// when one is available immediately, but only by `limited(by:)` and ``AsyncSemaphore/withPermit(_:)``.
        /// Direct calls to ``AsyncSemaphore/wait()`` and ``RateLimiter/acquire()`` are not reported.
        case waitingForPermit
        /// The operation got the permit or token it was waiting for.
        case acquiredPermit
        /// The wait for a permit or token was cancelled, so none was taken.
        case permitWaitCancelled
        /// The task running the operation was cancelled before the operation finished. It is reported at most
        /// once per execution. The operation stays active until it actually finishes.
        case cancellationRequested
        /// The operation returned a value, even if cancellation was requested. This is the last event of an execution.
        case succeeded
        /// The operation threw an error, including `CancellationError`. This is the last event of an execution.
        case failed
    }

    /// The call site of ``withOperationTrace(name:file:function:line:recorder:operation:)`` or
    /// ``AsyncOperation/traced(_:file:function:line:recorder:)``.
    public struct Source: Sendable, Equatable {
        /// The `#fileID` of the call site, in `Module/File.swift` form.
        public let file: String
        /// The `#function` of the call site.
        public let function: String
        /// The `#line` of the call site.
        public let line: UInt
    }

    /// Identifies one execution of a traced operation. All events of that execution share this value.
    public let id: UUID
    /// The ``id`` of the enclosing traced execution, or `nil` when there is none.
    public let parentID: UUID?
    /// The name given when tracing was added.
    public let name: String
    /// Where tracing was added.
    public let source: Source
    /// The milestone this event reports.
    public let kind: Kind
    /// The time from the start of the execution to this event, measured on `ContinuousClock`.
    /// Clocks injected into policies such as retry do not affect it.
    public let elapsed: Duration
}

/// A currently running, explicitly traced operation, including operations still cooperating with cancellation.
public struct OperationTraceSnapshot: Sendable, Equatable {
    /// The execution ID, matching ``OperationTraceEvent/id``.
    public let id: UUID
    /// The ``id`` of the enclosing traced execution, or `nil` when there is none.
    public let parentID: UUID?
    /// The name given when tracing was added.
    public let name: String
    /// Where tracing was added.
    public let source: OperationTraceEvent.Source
    /// How long the execution had been running when the snapshot was taken, measured on `ContinuousClock`.
    public let elapsed: Duration
    /// Whether the task running the operation has been cancelled.
    public let cancellationRequested: Bool
    /// Whether the execution is waiting for at least one semaphore permit or rate limiter token through
    /// `limited(by:)` or ``AsyncSemaphore/withPermit(_:)``. Direct calls to ``AsyncSemaphore/wait()`` and
    /// ``RateLimiter/acquire()`` are not included.
    public let waitingForPermit: Bool
}

/// Records diagnostics for operations that opt into tracing. Event retention is opt-in and unbounded.
/// Keep recording scoped to tests or a bounded debugging session.
public actor OperationTraceRecorder {
    private struct Active {
        let context: OperationTraceContext
        var pendingPermitWaits = 0
    }

    private struct Waiter {
        let predicate: @Sendable (OperationTraceEvent) -> Bool
        let continuation: CheckedContinuation<OperationTraceEvent, any Error>
    }

    private let recordsEvents: Bool
    private var history: [OperationTraceEvent] = []
    private var active: [UUID: Active] = [:]
    private var waiters: [UUID: Waiter] = [:]

    /// Creates an empty recorder.
    ///
    /// - Parameter recordsEvents: Whether to keep every event for ``events()``. The history is never
    ///   trimmed. When `false`, ``activeOperations()`` still works and
    ///   ``waitForEvent(matching:)`` sees only future events.
    public init(recordsEvents: Bool = false) {
        self.recordsEvents = recordsEvents
    }

    /// Returns the retained events in the order the recorder received them. Always empty unless the
    /// recorder was created with `recordsEvents` set to `true`.
    ///
    /// A cancellation request is delivered separately, so it can follow an event it caused, such as
    /// ``OperationTraceEvent/Kind/permitWaitCancelled``. Compare ``OperationTraceEvent/elapsed`` to order them.
    public func events() -> [OperationTraceEvent] {
        history
    }

    /// Returns a snapshot of each traced execution that has started and not finished.
    ///
    /// The array is sorted by the string form of ``OperationTraceSnapshot/id``, not by start time.
    public func activeOperations() -> [OperationTraceSnapshot] {
        active.values.map {
            OperationTraceSnapshot(
                id: $0.context.id, parentID: $0.context.parentID, name: $0.context.name,
                source: $0.context.source, elapsed: $0.context.elapsed,
                cancellationRequested: $0.context.isCancellationRequested, waitingForPermit: $0.pendingPermitWaits > 0
            )
        }.sorted { $0.id.uuidString < $1.id.uuidString }
    }

    /// Waits for a matching retained or future event. Cancellation removes the waiter.
    /// Enable `recordsEvents` to observe milestones that may already have happened.
    public func waitForEvent(
        matching predicate: @escaping @Sendable (OperationTraceEvent) -> Bool
    ) async throws -> OperationTraceEvent {
        try Task.checkCancellation()
        if let event = history.first(where: predicate) {
            return event
        }
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiters[id] = Waiter(predicate: predicate, continuation: continuation)
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    private func cancelWaiter(_ id: UUID) {
        waiters.removeValue(forKey: id)?.continuation.resume(throwing: CancellationError())
    }

    /// Records and logs an event. `metadata` is added to the log entry.
    fileprivate func record(_ event: OperationTraceEvent, of context: OperationTraceContext, metadata: Logger.Metadata) {
        if event.kind == .started {
            active[event.id] = Active(context: context)
        } else {
            // Inherited task-local context may outlive its originating operation.
            guard active[event.id] != nil else {
                return
            }
            switch event.kind {
                case .waitingForPermit: active[event.id]?.pendingPermitWaits += 1
                case .acquiredPermit,
                     .permitWaitCancelled:
                    if let count = active[event.id]?.pendingPermitWaits {
                        active[event.id]?.pendingPermitWaits = max(0, count - 1)
                    }
                case .succeeded,
                     .failed: active.removeValue(forKey: event.id)
                default: break
            }
        }
        if recordsEvents {
            history.append(event)
        }
        let matching = waiters.filter { $0.value.predicate(event) }.map(\.key)
        for id in matching {
            waiters.removeValue(forKey: id)?.continuation.resume(returning: event)
        }
        taskLoomLogger.debug("Operation lifecycle", metadata: metadata.merging([
            "operation": .string(event.name), "execution_id": .string(event.id.uuidString),
            "parent_id": .string(event.parentID?.uuidString ?? ""),
            "event": .string(String(describing: event.kind)),
            "elapsed": .string(String(describing: event.elapsed)),
            "file": .string(event.source.file), "function": .string(event.source.function),
            "line": .string(String(event.source.line))
        ]) { $1 })
    }
}

private final class OperationTraceContext: Sendable {
    private struct State: Sendable {
        var started = false
        var finished = false
        var cancellation: OperationTraceEvent?
        var cancellationReport: Task<Void, Never>?
    }

    private let state = Mutex(State())
    let id = UUID()
    let parentID: UUID?
    let name: String
    let source: OperationTraceEvent.Source
    let recorder: OperationTraceRecorder
    private let start = ContinuousClock.now
    /// What the logging backend's metadata provider reports where the operation was started.
    private let loggingMetadata = taskLoomLogger.metadataProvider?.get() ?? [:]

    var elapsed: Duration {
        start.duration(to: .now)
    }

    var isCancellationRequested: Bool {
        state.withLock { $0.cancellation != nil }
    }

    init(name: String, source: OperationTraceEvent.Source, recorder: OperationTraceRecorder, parentID: UUID?) {
        self.name = name
        self.source = source
        self.recorder = recorder
        self.parentID = parentID
    }

    /// Reports the start, and then a cancellation that was requested before it.
    func start() async {
        await emit(.started)
        state.withLock { state in
            state.started = true
            state.cancellationReport = state.cancellation.map(reportCancellation)
        }
    }

    func emit(_ kind: OperationTraceEvent.Kind) async {
        await recorder.record(event(kind), of: self, metadata: [:])
    }

    private func event(_ kind: OperationTraceEvent.Kind) -> OperationTraceEvent {
        OperationTraceEvent(id: id, parentID: parentID, name: name, source: source, kind: kind, elapsed: elapsed)
    }

    func cancel() {
        state.withLock { state in
            guard !state.finished, state.cancellation == nil else {
                return
            }
            // Take the time now. The recorder ignores events of an operation it has not seen start.
            let event = event(.cancellationRequested)
            state.cancellation = event
            if state.started {
                state.cancellationReport = reportCancellation(event)
            }
        }
    }

    /// Cancellation is requested in any task, so this logs with the operation's metadata rather than the
    /// canceller's task-local values.
    private func reportCancellation(_ event: OperationTraceEvent) -> Task<Void, Never> {
        Task.detached {
            await self.recorder.record(event, of: self, metadata: self.loggingMetadata)
        }
    }

    func finish(_ kind: OperationTraceEvent.Kind) async {
        let cancellationReport = state.withLock { state in
            state.finished = true
            return state.cancellationReport
        }
        await cancellationReport?.value
        await emit(kind)
    }
}

private enum OperationTracing {
    @TaskLocal static var context: OperationTraceContext?
}

/// Executes an operation with a unique execution ID and inherited parent correlation.
/// Cancellation requests are reported separately from completion; tracing does not alter the result.
public func withOperationTrace<Success: Sendable>(
    name: String,
    file: String = #fileID,
    function: String = #function,
    line: UInt = #line,
    recorder: OperationTraceRecorder? = nil,
    operation: @Sendable () async throws -> Success
) async throws -> Success {
    let parent = OperationTracing.context
    let context = OperationTraceContext(
        name: name, source: .init(file: file, function: function, line: line),
        recorder: recorder ?? parent?.recorder ?? OperationTraceRecorder(), parentID: parent?.id
    )
    return try await OperationTracing.$context.withValue(context) {
        try await withTaskCancellationHandler {
            // Cancellation may be requested as soon as the start is visible.
            await context.start()
            do {
                let result = try await operation()
                await context.finish(.succeeded)
                return result
            } catch {
                await context.finish(.failed)
                throw error
            }
        } onCancel: {
            context.cancel()
        }
    }
}

/// Emits policy diagnostics only when called inside an explicitly traced operation.
func recordOperationTraceEvent(_ kind: OperationTraceEvent.Kind) async {
    await OperationTracing.context?.emit(kind)
}
