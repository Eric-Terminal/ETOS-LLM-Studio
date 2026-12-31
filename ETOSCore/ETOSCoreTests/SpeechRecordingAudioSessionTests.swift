import Foundation
import Testing
@testable import ETOSCore

@Suite("录音音频会话后台启停")
struct SpeechRecordingAudioSessionTests {
    @Test("未录音时清理不触碰音频会话，启停按顺序离开主线程执行")
    @MainActor
    func sessionOperationsAreBackgroundAndOrdered() async throws {
        let events = SessionEvents()
        let session = SpeechRecordingAudioSession { active in
            #expect(!Thread.isMainThread)
            events.append(active)
        }
        session.deactivate()
        try await session.activate()
        #expect(events.snapshot == [true])
        session.deactivate()
        try await session.activate()
        #expect(events.snapshot == [true, false, true])
        session.deactivate()
    }

    @Test("激活失败会传播错误，后续清理不会停用未取得的会话")
    func activationFailureDoesNotDeactivateAnotherSession() async throws {
        enum ExpectedFailure: Error { case activation }
        let events = SessionEvents()
        let session = SpeechRecordingAudioSession { active in
            events.append(active)
            if active { throw ExpectedFailure.activation }
        }
        await #expect(throws: ExpectedFailure.self) { try await session.activate() }
        session.deactivate()
        // 第二次激活是队列屏障，确保前一次清理已经执行。
        await #expect(throws: ExpectedFailure.self) { try await session.activate() }
        #expect(events.snapshot == [true, true])
    }

    @Test("未显式停用而再次激活时，会先停用旧会话再重新激活")
    @MainActor
    func reactivatingWithoutExplicitDeactivateResetsSessionFirst() async throws {
        let events = SessionEvents()
        let session = SpeechRecordingAudioSession { active in
            events.append(active)
        }
        try await session.activate()
        try await session.activate()
        #expect(events.snapshot == [true, false, true])
        session.deactivate()
        try await session.activate()
        #expect(events.snapshot == [true, false, true, false, true])
        session.deactivate()
    }

    @Test("重入激活失败后不会保留激活标记，后续清理不再额外停用")
    @MainActor
    func failedReactivationClearsActiveFlag() async throws {
        enum ExpectedFailure: Error { case secondActivation }
        let events = SessionEvents()
        let counter = ActivationCounter()
        let session = SpeechRecordingAudioSession { active in
            events.append(active)
            if active, counter.next() == 2 {
                throw ExpectedFailure.secondActivation
            }
        }
        try await session.activate()
        await #expect(throws: ExpectedFailure.self) { try await session.activate() }
        session.deactivate()
        // 第三次激活成功，作为串行队列屏障确认上一行 deactivate 未再次触发 false。
        try await session.activate()
        #expect(events.snapshot == [true, false, true, true])
        session.deactivate()
    }
}

private final class ActivationCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func next() -> Int {
        lock.withLock {
            count += 1
            return count
        }
    }
}

private final class SessionEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Bool] = []

    func append(_ value: Bool) {
        lock.withLock { values.append(value) }
    }

    var snapshot: [Bool] {
        lock.withLock { values }
    }
}
