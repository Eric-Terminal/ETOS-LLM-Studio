#if os(iOS) || os(watchOS)
import AVFAudio
import Foundation

/// 等待音、快捷指令和朗读队列共用同一个系统会话。最后一个使用者离开时才交还音频。
@MainActor
final class TTSPlaybackAudioSession {
    static let shared = TTSPlaybackAudioSession()

    enum Profile: Int, Sendable {
        case waiting
        case shortcut
        case speech
    }

    private let driver = Driver()
    private var pending: Task<Void, Error>?

    func acquire(_ owner: UUID, profile: Profile) async throws {
        try await schedule(owner, profile: profile).value
    }

    func release(_ owner: UUID) {
        _ = schedule(owner, profile: nil)
    }

    func waitForPendingChanges() async {
        _ = await pending?.result
    }

    // 手表可能等待用户选择输出设备。激活、替换和释放必须按提交顺序完成。
    private func schedule(_ owner: UUID, profile: Profile?) -> Task<Void, Error> {
        let previous = pending
        let change = Task { [driver] in
            _ = await previous?.result
            try await driver.update(owner, profile: profile)
        }
        pending = change
        return change
    }

    private actor Driver {
        private var owners: [UUID: Profile] = [:]
        private var activeProfile: Profile?

        func update(_ owner: UUID, profile: Profile?) async throws {
            let previous = owners[owner]
            guard profile != nil || previous != nil else { return }
            owners[owner] = profile
            let desired = owners.values.max { $0.rawValue < $1.rawValue }
            guard desired == nil || desired != activeProfile || previous == nil else { return }
            do {
                try await apply(desired)
                activeProfile = desired
            } catch {
                // 释放失败也不应保留已结束的任务。下次使用时重新确认系统会话。
                if profile != nil { owners[owner] = previous }
                activeProfile = nil
                throw error
            }
        }

        private func apply(_ profile: Profile?) async throws {
            let session = AVAudioSession.sharedInstance()
            switch profile {
            case .speech:
                try session.setCategory(.playback, mode: .spokenAudio, policy: .default, options: [.duckOthers])
            case .shortcut, .waiting:
#if os(watchOS)
                try session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
                guard try await session.activate() else { throw CancellationError() }
                return
#else
                // 听写刚结束时系统可能仍持有音频焦点，后台播报使用混播。
                try session.setCategory(.playback, mode: .default, policy: .default, options: [.mixWithOthers])
#endif
            case nil:
                try session.setActive(false, options: .notifyOthersOnDeactivation)
#if os(watchOS)
                // longFormAudio 路由策略在 setActive(false) 后仍会粘性保留，停用后立即恢复为 default，
                // 防止后续录音或普通短音频调用同步 setActive(true) 时被系统拒绝。
                try? session.setCategory(.playback, mode: .default, policy: .default, options: [])
#endif
                return
            }
            try session.setActive(true)
        }
    }
}
#endif
