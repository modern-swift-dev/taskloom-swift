#if canImport(Dispatch)
    import Dispatch
    import Foundation
    @testable import TaskLoom
    import Testing

    @Suite(.serialized) struct DispatchQueueExtTests {

        // MARK: - Queue Identity Tests

        @Test func `background queue is global background`() {
            #if os(Linux)
                #expect(!DispatchQueue.background.label.isEmpty)
            #else
                #expect(DispatchQueue.background === DispatchQueue.global(qos: .background))
            #endif
        }

        @Test func `low queue is global utility`() {
            #if os(Linux)
                #expect(!DispatchQueue.low.label.isEmpty)
            #else
                #expect(DispatchQueue.low === DispatchQueue.global(qos: .utility))
            #endif
        }

        @Test func `high queue is global user initiated`() {
            #if os(Linux)
                #expect(!DispatchQueue.high.label.isEmpty)
            #else
                #expect(DispatchQueue.high === DispatchQueue.global(qos: .userInitiated))
            #endif
        }

        @Test func `animation queue is global user interactive`() {
            #if os(Linux)
                #expect(!DispatchQueue.animation.label.isEmpty)
            #else
                #expect(DispatchQueue.animation === DispatchQueue.global(qos: .userInteractive))
            #endif
        }

        @Test func `normal queue is global default`() {
            #if os(Linux)
                #expect(!DispatchQueue.normal.label.isEmpty)
            #else
                #expect(DispatchQueue.normal === DispatchQueue.global(qos: .default))
            #endif
        }

        // MARK: - Convenience Naming

        @Test func `queue naming convenience`() {
            #if os(Linux)
                #expect(!DispatchQueue.background.label.isEmpty)
                #expect(!DispatchQueue.low.label.isEmpty)
                #expect(!DispatchQueue.high.label.isEmpty)
                #expect(!DispatchQueue.animation.label.isEmpty)
                #expect(!DispatchQueue.normal.label.isEmpty)
            #else
                // Verify all convenience properties return proper global queues
                #expect(DispatchQueue.background.label == "com.apple.root.background-qos")
                #expect(DispatchQueue.low.label == "com.apple.root.utility-qos")
                #expect(DispatchQueue.high.label == "com.apple.root.user-initiated-qos")
                #expect(DispatchQueue.animation.label == "com.apple.root.user-interactive-qos")
                #expect(DispatchQueue.normal.label == "com.apple.root.default-qos")
            #endif
        }
    }
#endif
