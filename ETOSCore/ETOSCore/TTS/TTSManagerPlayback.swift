// ============================================================================
// TTSManagerPlayback.swift
// ============================================================================
// ETOS LLM Studio
//
// TTS 管理器的队列调度、云端合成与系统朗读控制逻辑。
// ============================================================================

import Foundation
import os.log
#if canImport(AVFoundation)
import AVFoundation
#endif

extension TTSManager {
    func processQueue(generation: Int) async {
        while !Task.isCancelled, generation == workerGeneration {
            if isPausedByUser {
                try? await Task.sleep(nanoseconds: 80_000_000)
                continue
            }

            guard !queue.isEmpty else { break }
            let item = queue.removeFirst()
            activeShortcutInvocation = item.shortcutInvocation
            defer {
                if generation == workerGeneration { activeShortcutInvocation = nil }
                item.shortcutInvocation?.finishChunk()
            }
            currentSpeakingMessageID = item.messageID
            isSpeaking = true

            logger.info("TTS 开始朗读分段：剩余分段=\(self.queue.count, privacy: .public)")

            playbackState.currentChunkIndex += 1
            playbackState.totalChunks = max(playbackState.currentChunkIndex, playbackState.currentChunkIndex + queue.count)
            playbackState.status = .buffering
            playbackState.errorMessage = nil

            let settings = item.settingsOverride ?? self.settings

            do {
                try await activateTTSAudioSessionIfNeeded()
                try Task.checkCancellation()
                if item.shortcutInvocation?.error is CancellationError { continue }
                let effectiveMode = item.playbackModeOverride ?? resolvePlaybackMode(settings.playbackMode)
                if effectiveMode != .cloud {
                    clearPrefetchState()
                }
                switch effectiveMode {
                case .system, .auto:
                    do {
                        try await speakBySystem(item.text, settings: settings)
                    } catch {
                        try Task.checkCancellation()
                        if error is CancellationError { throw error }
                        if item.playbackModeOverride == nil, settings.playbackMode == .auto {
                            try await speakByCloud(item, settings: settings)
                        } else {
                            throw error
                        }
                    }
                case .cloud:
                    try await speakByCloud(item, settings: settings)
                }
            } catch {
                if Task.isCancelled || (!isShortcutPlayback && error is CancellationError) {
                    break
                }
                if item.shortcutInvocation?.error is CancellationError { continue }
                let playbackError = isShortcutPlayback ? ShortcutReplySpeech.playbackError(error) : error
                item.shortcutInvocation?.error = playbackError
                logger.error("TTS 处理失败: \(error.localizedDescription, privacy: .public)")
                playbackState.status = .error
                playbackState.errorMessage = playbackError.localizedDescription
                if let invocation = item.shortcutInvocation {
                    queue.removeAll { pending in
                        guard pending.shortcutInvocation === invocation else { return false }
                        invocation.finishChunk()
                        return true
                    }
                    if !queue.isEmpty { continue }
                } else {
                    for pending in queue {
                        pending.shortcutInvocation?.error = error
                        pending.shortcutInvocation?.finishChunk()
                    }
                    queue.removeAll()
                }
                break
            }
        }

        // 被新朗读替换的旧任务不能清空新任务的状态或关闭它刚激活的音频会话。
        guard generation == workerGeneration else { return }

        if !Task.isCancelled && playbackState.status != .error {
            playbackState.status = .ended
            playbackState.position = 0
            playbackState.duration = 0
        }

        deactivateTTSAudioSessionIfNeeded()
        isSpeaking = false
        currentSpeakingMessageID = nil
        activeBackend = .none
        clearPrefetchState()
        workerTask = nil
    }

    private func resolvePlaybackMode(_ mode: TTSPlaybackMode) -> TTSPlaybackMode {
#if os(iOS) || os(watchOS) || os(macOS)
        if mode == .auto {
            return .system
        }
        return mode
#else
        if mode == .system {
            return .cloud
        }
        if mode == .auto {
            return .cloud
        }
        return mode
#endif
    }

    private func speakByCloud(_ item: QueueItem, settings: TTSSettingsSnapshot) async throws {
        let candidates = [item] + Array(queue.prefix(prefetchWindowSize))
        scheduleCloudPrefetch(for: candidates, settings: settings)
        let clip = try await resolveCloudClip(for: item, settings: settings)
        try Task.checkCancellation()
        if item.shortcutInvocation?.error is CancellationError { throw CancellationError() }
        recordNetworkAudioClip(clip, for: item.id)
        try await playAudio(clip: clip, speed: settings.playbackSpeed)
    }

    func resolveCloudClip(for item: QueueItem, settings: TTSSettingsSnapshot) async throws -> AudioClip {
        if let cachedClip = item.cachedClip {
            // 重播缓存已完成解码和平滑，不能再次淡化首尾。
            return cachedClip
        }
        if let task = prefetchTasks[item.id] {
            prefetchTasks.removeValue(forKey: item.id)
            return try await withTaskCancellationHandler {
                try await task.value
            } onCancel: { task.cancel() }
        }

        let service = try resolveCloudService(item.serviceOverride)
        let clip = try await synthesizeCloudAudio(text: item.text, settings: settings, service: service)
        return try await TTSCloudAudioPreparation.prepare(clip)
    }

    func scheduleCloudPrefetch(for candidates: [QueueItem], settings: TTSSettingsSnapshot) {
        guard !candidates.isEmpty else { return }

        for item in candidates {
            if item.cachedClip != nil {
                continue
            }
            if prefetchTasks[item.id] != nil {
                continue
            }

            let text = item.text, effectiveSettings = item.settingsOverride ?? settings
            let service = Result { try resolveCloudService(item.serviceOverride) }
            prefetchTasks[item.id] = Task.detached { [weak self] in
                try Task.checkCancellation()
                guard let self else { throw CancellationError() }
                let clip = try await self.synthesizeCloudAudio(text: text, settings: effectiveSettings, service: service.get())
                return try await TTSCloudAudioPreparation.prepare(clip)
            }
        }
    }

    func clearPrefetchState() {
        let tasks = Array(prefetchTasks.values)
        for task in tasks { task.cancel() }
        prefetchTasks.removeAll()
        guard !tasks.isEmpty else { return }
        let previous = retiringTask
        retiringTask = Task {
            await previous?.value
            for task in tasks { _ = await task.result }
        }
    }

    private func resolveCloudService(_ serviceOverride: TTSServiceConfiguration? = nil) throws -> TTSServiceConfiguration {
        guard let service = serviceOverride ?? serviceProvider() else {
            throw NSError(domain: "TTS", code: -1, userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("未选择可用的 TTS 服务。", comment: "")])
        }
        return service
    }

    private func speakBySystem(_ text: String, settings: TTSSettingsSnapshot) async throws {
#if os(iOS) || os(watchOS) || os(macOS)
        activeBackend = .system
        playbackState.status = .playing
        playbackState.speed = settings.playbackSpeed
        playbackState.duration = estimateDuration(for: text, speechRate: settings.speechRate)
        playbackState.position = 0

        logger.info("系统 TTS 开始：文本长度=\(text.count, privacy: .public)")

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            speechContinuation = continuation
            speechDidStart = false
            let utterance = AVSpeechUtterance(string: text)
            utterance.rate = settings.speechRate.ttsClamped(to: 0.1...0.6)
            utterance.pitchMultiplier = settings.pitch.ttsClamped(to: 0.5...2.0)
            if !settings.voice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if let exact = AVSpeechSynthesisVoice(identifier: settings.voice) {
                    utterance.voice = exact
                }
            }
            activeSpeechUtterance = utterance
            speechSynthesizer.speak(utterance)
#if os(iOS) || os(watchOS)
            startSpeechCompletionMonitor(estimatedDuration: playbackState.duration)
#elseif os(macOS)
            startSpeechStartupTimeout()
#endif
        }
#else
        throw NSError(domain: "TTS", code: -2, userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("当前平台不支持系统 TTS。", comment: "")])
#endif
    }

#if os(iOS) || os(watchOS) || os(macOS)
#if os(macOS)
    /// macOS 只等待一次启动回调；正常朗读由代理结束，不持续轮询系统语音状态。
    private func startSpeechStartupTimeout() {
        stopSpeechMonitor(resetDidStart: false)
        speechMonitorTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 5_000_000_000) } catch { return }
            guard !Task.isCancelled, let self, !speechDidStart, let continuation = speechContinuation else { return }
            activeSpeechUtterance = nil; speechContinuation = nil; speechMonitorTask = nil
            speechSynthesizer.stopSpeaking(at: .immediate)
            continuation.resume(throwing: NSError(domain: "TTS", code: -13,
                userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("系统朗读未能启动，请重试或切换云端。", comment: "")]))
        }
    }
#endif

#if os(iOS) || os(watchOS)
    /// 兜底监控系统 TTS 的回调，避免在 watchOS 上出现无回调导致队列永久卡住。
    private func startSpeechCompletionMonitor(estimatedDuration: TimeInterval) {
        stopSpeechMonitor(resetDidStart: false)
        let startupGrace: TimeInterval = 5
        let hardDeadline = min(75, max(30, estimatedDuration * 2.2 + 8))

        speechMonitorTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let startedAt = Date()
            var speechBeganAt: Date?

            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
                guard !Task.isCancelled else { return }

                guard let continuation = self.speechContinuation else { break }
                let elapsed = Date().timeIntervalSince(startedAt)
                let isSpeakingNow = self.speechSynthesizer.isSpeaking
                let isPausedNow = self.speechSynthesizer.isPaused

                if elapsed >= hardDeadline {
                    self.logger.error("系统 TTS 长时间无回调，自动恢复播放队列。")
                    if isSpeakingNow {
                        self.activeSpeechUtterance = nil
                        self.speechSynthesizer.stopSpeaking(at: .immediate)
                    }
                    self.speechContinuation = nil
                    self.stopSpeechMonitor()
                    continuation.resume(throwing: NSError(
                        domain: "TTS",
                        code: -14,
                        userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("系统朗读长时间无响应，已自动恢复。", comment: "")]
                    ))
                    break
                }

                if isSpeakingNow {
                    self.speechDidStart = true
                    if speechBeganAt == nil {
                        speechBeganAt = Date()
                    }
                    if let speechBeganAt, self.playbackState.duration > 0 {
                        let speakingElapsed = Date().timeIntervalSince(speechBeganAt)
                        self.playbackState.position = min(self.playbackState.duration, speakingElapsed)
                    }
                    continue
                }

                if isPausedNow {
                    continue
                }

                if self.speechDidStart {
                    self.logger.warning("系统 TTS 未收到 didFinish 回调，已通过状态轮询自动收尾。")
                    self.playbackState.status = .ended
                    self.playbackState.position = self.playbackState.duration
                    self.speechContinuation = nil
                    self.activeSpeechUtterance = nil
                    self.stopSpeechMonitor()
                    continuation.resume()
                    break
                }

                if elapsed >= startupGrace {
                    self.logger.error("系统 TTS 启动失败，自动恢复播放流程。")
                    self.speechContinuation = nil
                    self.activeSpeechUtterance = nil
                    self.stopSpeechMonitor()
                    continuation.resume(throwing: NSError(
                        domain: "TTS",
                        code: -13,
                        userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("系统朗读未能启动，请重试或切换云端。", comment: "")]
                    ))
                    break
                }
            }
        }
    }
#endif

    func stopSpeechMonitor(resetDidStart: Bool = true) {
        let monitor = speechMonitorTask
        monitor?.cancel()
        speechMonitorTask = nil
        if let monitor {
            let previous = retiringTask
            retiringTask = Task { await previous?.value; await monitor.value }
        }
        if resetDidStart {
            speechDidStart = false
        }
    }
#endif

}

#if os(iOS) || os(watchOS) || os(macOS)
extension TTSManager {
    nonisolated public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        let utteranceID = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self,
                  self.activeSpeechUtterance.map(ObjectIdentifier.init) == utteranceID else { return }
            self.speechDidStart = true
#if os(macOS)
            self.stopSpeechMonitor(resetDidStart: false)
#endif
        }
    }

    nonisolated public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let utteranceID = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            self?.handleSpeechSynthesizerDidFinish(utteranceID: utteranceID)
        }
    }

    nonisolated public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let utteranceID = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            self?.handleSpeechSynthesizerDidCancel(utteranceID: utteranceID)
        }
    }

    @MainActor
    private func handleSpeechSynthesizerDidFinish(utteranceID: ObjectIdentifier) {
        guard activeSpeechUtterance.map(ObjectIdentifier.init) == utteranceID else { return }
        activeSpeechUtterance = nil
        stopSpeechMonitor()
        playbackState.status = .ended
        playbackState.position = playbackState.duration
        if let continuation = speechContinuation {
            speechContinuation = nil
            continuation.resume()
        }
    }

    @MainActor
    private func handleSpeechSynthesizerDidCancel(utteranceID: ObjectIdentifier) {
        guard activeSpeechUtterance.map(ObjectIdentifier.init) == utteranceID else { return }
        activeSpeechUtterance = nil
        stopSpeechMonitor()
        if let continuation = speechContinuation {
            speechContinuation = nil
            continuation.resume(throwing: CancellationError())
        }
    }
}
#endif

extension Float {
    func ttsClamped(to range: ClosedRange<Float>) -> Float {
        min(max(self, range.lowerBound), range.upperBound)
    }
}

private extension UInt16 {
    var littleEndianData: Data {
        var value = self.littleEndian
        return Data(bytes: &value, count: MemoryLayout<UInt16>.size)
    }
}

private extension UInt32 {
    var littleEndianData: Data {
        var value = self.littleEndian
        return Data(bytes: &value, count: MemoryLayout<UInt32>.size)
    }
}
