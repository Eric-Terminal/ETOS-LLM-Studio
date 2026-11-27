import Foundation
import os.log
#if os(iOS) || os(watchOS)
import AVFAudio
import CoreAudioTypes
#endif

enum ShortcutReplySpeech {
    struct Preference: Codable, Hashable, Sendable {
        let runID: UUID
        let readAloud: Bool
        var managesNotifications: Bool? = nil
    }

    struct Part: Equatable, Sendable {
        enum Kind: Equatable, Sendable { case reply, tool }
        let text: String
        let kind: Kind
    }

    @MainActor
    final class Invocation {
        let configuration: TTSConfigurationSnapshot
        var error: Error?
        private var pendingChunks = 0
        private var completion: CheckedContinuation<Void, Never>?

        init(configuration: TTSConfigurationSnapshot) {
            self.configuration = configuration
        }

        func append(_ count: Int) { pendingChunks += count }

        func finishChunk() {
            pendingChunks -= 1
            if pendingChunks == 0 {
                completion?.resume()
                completion = nil
            }
        }

        func waitForSpeech() async throws {
            if pendingChunks > 0 {
                await withCheckedContinuation { completion = $0 }
            }
            if let error { throw error }
        }
    }

    @TaskLocal static var invocation: Invocation?
    @MainActor private static var acceptedInvocations: [UUID: Invocation] = [:]

    @MainActor
    static func didAccept(requestID: UUID) {
        // 排队任务恢复时会进入新的 Task。只为已接收的运行登记，重复请求不能替换其朗读所有者。
        if let invocation { acceptedInvocations[requestID] = invocation }
    }

    /// 冷启动时直接读取持久化音色。在听写动作移交音频时申请混播，并持有到最后一段播完。
    @MainActor
    static func withPlayback<T: Sendable>(
        enabled: Bool, requestID: UUID? = nil, operation: @MainActor () async throws -> T
    ) async throws -> T {
        guard enabled else { return try await Self.$invocation.withValue(nil) { try await operation() } }
        let configuration = try await TTSConfigurationLibrary.shared.snapshot()
        let invocation = Invocation(configuration: configuration)
        defer {
            if let requestID, acceptedInvocations[requestID] === invocation {
                acceptedInvocations.removeValue(forKey: requestID)
            }
        }
#if os(iOS) || os(watchOS)
        let owner = UUID()
        let audioSession = TTSPlaybackAudioSession.shared
        // 系统听写有时仍在交还麦克风。预激活失败不丢弃消息，到真正播放时再请求一次。
        do {
            try await audioSession.acquire(owner, profile: .shortcut)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            TTSManager.shared.logger.info("快捷指令尚未取得音频会话，将在播报时重新申请。")
        }
        let waitingAudio = BackgroundGenerationAudioKeepAliveManager.shared
        waitingAudio.setShortcutActive(owner, active: true)
        defer {
            waitingAudio.setShortcutActive(owner, active: false)
            audioSession.release(owner)
        }
#endif
        return try await withTaskCancellationHandler {
            try await Self.$invocation.withValue(invocation) {
                try Task.checkCancellation()
                let result = try await operation()
                try await invocation.waitForSpeech()
                try Task.checkCancellation()
                return result
            }
        } onCancel: {
            Task { @MainActor in TTSManager.shared.cancelShortcutSpeech(invocation) }
        }
    }

    @MainActor
    static func enqueue(_ message: ChatMessage, messageID: UUID, runID: UUID?, invocation liveInvocation: Invocation?) async {
        let invocation = liveInvocation ?? runID.flatMap { acceptedInvocations[$0] }
        let player = TTSManager.shared
        guard invocation?.error == nil else { return }
        do {
            let configuration: TTSConfigurationSnapshot
            if let invocation {
                configuration = invocation.configuration
            } else {
                // 排队输入或等待子会话的任务可能在原快捷指令返回后才恢复。
                configuration = try await TTSConfigurationLibrary.shared.snapshot()
            }
            let parts = await Self.parts(for: message)
            try Task.checkCancellation()
            try AppLockManager.shared.requireUnlockedForShortcut()
            for part in parts {
                player.speak(part.text, messageID: messageID, flush: false,
                             serviceOverride: configuration.selectedService, settingsOverride: configuration.settings,
                             shortcutPart: part.kind, invocation: invocation)
            }
            // 等到分段已登记即可继续执行工具；仅快捷指令返回前才等待本轮声音播完。
            if !parts.isEmpty { await player.preparationTask?.value }
        } catch is CancellationError {
            return
        } catch {
            invocation?.error = error
            player.playbackState.errorMessage = error.localizedDescription
            player.playbackState.status = .error
        }
    }

    @concurrent
    static func parts(for message: ChatMessage) async -> [Part] {
        guard message.role == .assistant, !message.isReceivingStream else { return [] }
        let reply = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = reply.isEmpty ? [] : [Part(text: reply, kind: .reply)]
        var tools: [Part] = []
        for call in message.toolCalls ?? [] {
            let name = call.toolName
            let label: String?
            if MCPManager.isMCPToolName(name) {
                if let title = MCPToolCallTitleMetadata.parse(argumentsJSON: call.arguments).title {
                    label = title
                } else {
                    label = await MCPManager.shared.displayLabel(for: name)
                }
            } else if ShortcutToolManager.isShortcutToolName(name) {
                label = await ShortcutToolManager.shared.displayLabel(for: name)
            } else if AppToolManager.isAppToolName(name) {
                label = await AppToolManager.shared.displayLabel(for: name)
            } else {
                label = name.replacingOccurrences(of: "_", with: " ")
            }
            let format = NSLocalizedString("正在处理：%@", value: "Processing: %@", comment: "快捷指令工具进度")
            // 已移除的工具可能只剩内部标识，避免把路由编号逐字念给用户。
            let spokenLabel = label ?? NSLocalizedString("工具调用", value: "Tool call", comment: "")
            tools.append(Part(text: String(format: format, spokenLabel), kind: .tool))
        }
        return message.toolCallsPlacement == .afterReasoning ? tools + body : body + tools
    }

    static func playbackError(_ error: Error) -> Error {
        let detail: String
#if os(iOS) || os(watchOS)
        let systemError = error as NSError
        if systemError.domain == NSOSStatusErrorDomain,
           systemError.code == AVAudioSession.ErrorCode.cannotInterruptOthers.rawValue {
            detail = NSLocalizedString("系统暂时不允许播放语音。", value: "Audio playback is temporarily unavailable.", comment: "后台音频会话被拒绝")
        } else {
            detail = error.localizedDescription
        }
#else
        detail = error.localizedDescription
#endif
        let format = NSLocalizedString("消息已发送，朗读失败：%@", value: "Message sent. Read-aloud failed: %@", comment: "快捷指令播报失败")
        return NSError(domain: "TTS", code: -22, userInfo: [NSLocalizedDescriptionKey: String(format: format, detail)])
    }
}
