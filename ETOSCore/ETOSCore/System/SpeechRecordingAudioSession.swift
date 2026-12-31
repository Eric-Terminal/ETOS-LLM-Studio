// ============================================================================
// SpeechRecordingAudioSession.swift
// ETOS LLM Studio
//
// 录音会话的配置与启停按提交顺序在后台完成，避免主线程等待音频路由切换。
// ============================================================================

import AVFoundation
import Foundation

public final class SpeechRecordingAudioSession: @unchecked Sendable {
    private static let queue = DispatchQueue(label: "com.etos.speech.audio-session", qos: .userInitiated)
    private let setActive: @Sendable (Bool) throws -> Void
    // 仅由 queue 访问；串行顺序确保旧录音的停用不会迟到并关闭下一次录音。
    private var isActive = false

    public convenience init() {
        self.init { active in
#if os(iOS) || os(watchOS) || os(visionOS)
            let session = AVAudioSession.sharedInstance()
            if active {
                let configureAndActivate = {
#if os(watchOS)
                    // watchOS 录音胶囊不提供边录边播或预览外放，仅申请输入路由并显式恢复默认路由策略，
                    // 避免被等待音/快捷指令设置的 longFormAudio 粘性策略阻断同步激活。
                    try session.setCategory(.record, mode: .default, policy: .default, options: [])
#else
                    // iOS/visionOS 内嵌胶囊在停用会话前支持预览回放，需同时保留输入与输出路由并重置默认策略。
                    try session.setCategory(.playAndRecord, mode: .spokenAudio, policy: .default, options: [.duckOthers])
#endif
                    try session.setActive(true)
                }
                do {
                    try configureAndActivate()
                } catch {
                    // 短音频播放器停止后可能未失活全局会话，导致 watchOS 拒绝在激活态下切换输入路由；
                    // 先释放本进程残留的激活态再重试一次，若仍受系统高优先级音频占用则原样抛出错误。
                    try? session.setActive(false, options: .notifyOthersOnDeactivation)
                    try configureAndActivate()
                }
            } else {
                try session.setActive(false, options: .notifyOthersOnDeactivation)
            }
#endif
            // macOS 的录音设备由 AVAudioRecorder/AVAudioEngine 管理，没有移动端音频会话。
        }
    }

    public init(setActive: @escaping @Sendable (Bool) throws -> Void) {
        self.setActive = setActive
    }

    // 与界面的取消操作在同一 actor 上提交，避免激活尚未入队时取消已先执行。
    @MainActor
    public func activate() async throws {
#if os(iOS) || os(watchOS)
        // 等待朗读或等待音挂起的异步释放先落地，避免其迟到的 setActive(false) 关掉新开启的录音会话。
        await TTSPlaybackAudioSession.shared.waitForPendingChanges()
#endif
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            Self.queue.async { [self] in
                do {
                    if isActive {
                        // 上一轮录音若因异常路径漏调 deactivate，重入激活前先干净停用旧会话。
                        try? setActive(false)
                        isActive = false
                    }
                    try setActive(true)
                    isActive = true
                    continuation.resume()
                } catch {
                    isActive = false
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func deactivate() {
        Self.queue.async { [self] in
            // 视图消失也会清理录音；没有取得过会话时不能打断其他音频功能。
            guard isActive else { return }
            try? setActive(false)
            isActive = false
        }
    }
}
