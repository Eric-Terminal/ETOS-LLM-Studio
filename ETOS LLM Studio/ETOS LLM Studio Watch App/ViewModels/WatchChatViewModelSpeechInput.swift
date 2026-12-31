// ============================================================================
// WatchChatViewModelSpeechInput.swift
// ============================================================================
// ETOS LLM Studio
//
// 本文件负责 watchOS ChatViewModel 的语音输入流程、录音控制和输入补充。
// ============================================================================

import Foundation
import ETOSCore
import AVFoundation
import AVFAudio

extension ChatViewModel {
    func appendTranscribedText(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if userInput.isEmpty {
            userInput = trimmed
        } else {
            let needsSpace = !(userInput.last?.isWhitespace ?? true)
            userInput += (needsSpace ? " " : "") + trimmed
        }
    }

    func appendCodeBlockContentToInput(_ content: String) {
        guard let mergedInput = Self.inputByAppendingCodeBlockContent(content, to: userInput) else { return }
        userInput = mergedInput
    }

    func clearUserInput() {
        userInput = ""
    }

    func beginSpeechInputFlow() {
        guard enableSpeechInput else {
            presentSpeechError(NSLocalizedString("请先在高级设置中开启语言输入功能。", comment: ""))
            return
        }
        if !sendSpeechAsAudio {
            guard !speechModels.isEmpty else {
                presentSpeechError(NSLocalizedString("暂无可用的模型，请先在模型设置中启用。", comment: ""))
                return
            }
            guard selectedSpeechModel != nil else {
                presentSpeechError(NSLocalizedString("请选择一个语音转文字模型。", comment: ""))
                return
            }
        }
        speechErrorMessage = nil
        showSpeechErrorAlert = false
        isSpeechRecordingPreparing = true
        isSpeechRecorderPresented = true
    }

    func startSpeechRecording() async {
        guard !isRecordingSpeech,
              !speechTranscriptionInProgress,
              speechRecordingURL == nil,
              speechStreamingTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            isSpeechRecordingPreparing = false
            return
        }
        guard enableSpeechInput else {
            presentSpeechError(NSLocalizedString("语言输入已被关闭。", comment: ""))
            isSpeechRecordingPreparing = false
            isSpeechRecorderPresented = false
            return
        }
        if !sendSpeechAsAudio {
            guard selectedSpeechModel != nil else {
                presentSpeechError(NSLocalizedString("尚未选择语音转文字模型。", comment: ""))
                isSpeechRecordingPreparing = false
                isSpeechRecorderPresented = false
                return
            }
        }

        let requestID = UUID()
        speechRecordingRequestID = requestID
        if ttsManager.isSpeaking {
            await ttsManager.stopAndWait()
            guard speechRecordingRequestID == requestID else { return }
        }
        let permissionGranted = await requestMicrophonePermission()
        guard speechRecordingRequestID == requestID else { return }
        guard permissionGranted else {
            presentSpeechError(NSLocalizedString("麦克风权限被拒绝，请到设置中开启。", comment: ""))
            isSpeechRecordingPreparing = false
            isSpeechRecorderPresented = false
            return
        }
        speechStreamingTranscript = ""

        var createdRecordingURL: URL?
        do {
            audioRecorder?.stop()
            audioRecorder = nil
            try await recordingAudioSession.activate()
            guard speechRecordingRequestID == requestID else {
                // 等待激活期间若已被取消且没有新请求接替，立即归还刚激活的会话。
                if speechRecordingRequestID == nil {
                    recordingAudioSession.deactivate()
                }
                return
            }

            if let existingURL = speechRecordingURL {
                try? FileManager.default.removeItem(at: existingURL)
                speechRecordingURL = nil
            }
            let targetURL = FileManager.default.temporaryDirectory.appendingPathComponent("speech-\(UUID().uuidString).\(audioRecordingFormat.fileExtension)")
            createdRecordingURL = targetURL

            let settings: [String: Any]
            switch audioRecordingFormat {
            case .aac:
                settings = [
                    AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                    AVSampleRateKey: 44100,
                    AVNumberOfChannelsKey: 1,
                    AVEncoderBitRateKey: 64000
                ]
            case .wav:
                settings = [
                    AVFormatIDKey: Int(kAudioFormatLinearPCM),
                    AVSampleRateKey: 44100,
                    AVNumberOfChannelsKey: 1,
                    AVLinearPCMBitDepthKey: 16,
                    AVLinearPCMIsFloatKey: false,
                    AVLinearPCMIsBigEndianKey: false
                ]
            @unknown default:
                settings = [
                    AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                    AVSampleRateKey: 44100,
                    AVNumberOfChannelsKey: 1,
                    AVEncoderBitRateKey: 64000
                ]
            }

            let recorder = try AVAudioRecorder(url: targetURL, settings: settings)
            recorder.isMeteringEnabled = true
            guard recorder.prepareToRecord(), recorder.record() else {
                recorder.stop()
                throw NSError(domain: "SpeechRecorder", code: -1, userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("录音启动失败。", comment: "")])
            }
            audioRecorder = recorder

            speechRecordingURL = targetURL
            isRecordingSpeech = true
            isSpeechRecordingPreparing = false
            resetRecordingVisuals()
            startRecordingTimer()
        } catch {
            if let createdRecordingURL {
                try? FileManager.default.removeItem(at: createdRecordingURL)
            }
            guard speechRecordingRequestID == requestID else {
                if speechRecordingRequestID == nil {
                    releaseActiveAudioRecorderAndSession()
                }
                return
            }
            speechRecordingRequestID = nil
            releaseActiveAudioRecorderAndSession()
            presentSpeechError(
                String(
                    format: NSLocalizedString("开始录音失败: %@", comment: ""),
                    error.localizedDescription
                )
            )
            isSpeechRecordingPreparing = false
            isSpeechRecorderPresented = false
            stopRecordingTimer(resetVisuals: true)
            speechRecordingURL = nil
            speechStreamingTranscript = ""
        }
    }

    func stopSpeechRecordingForPreview() {
        guard isRecordingSpeech else { return }
        speechRecordingRequestID = nil
        isSpeechRecordingPreparing = false
        isRecordingSpeech = false
        stopRecordingTimer()

        // watchOS 预览阶段无需回放刚录制的临时文件；停止录音后立即销毁录音器并归还音频会话，
        // 避免激活态会话泄漏到后续转写、附件试听或下一次语音输入。
        releaseActiveAudioRecorderAndSession()
    }

    func finishSpeechRecording() {
        if isRecordingSpeech {
            if sendSpeechAsAudio {
                stopSpeechRecordingForPreview()
            } else {
                prepareSpeechTranscriptPreview()
                return
            }
        }

        if !sendSpeechAsAudio,
           speechRecordingURL == nil {
            speechRecordingRequestID = nil
            releaseActiveAudioRecorderAndSession()
            let transcript = speechStreamingTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !transcript.isEmpty else {
                presentSpeechError(NSLocalizedString("未识别到有效语音内容。", comment: ""))
                isSpeechRecordingPreparing = false
                isSpeechRecorderPresented = false
                resetRecordingVisuals()
                return
            }
            appendTranscribedText(transcript)
            speechStreamingTranscript = ""
            speechTranscriptionInProgress = false
            isSpeechRecorderPresented = false
            resetRecordingVisuals()
            return
        }

        guard let url = speechRecordingURL else {
            speechRecordingRequestID = nil
            releaseActiveAudioRecorderAndSession()
            speechRecordingURL = nil
            isSpeechRecordingPreparing = false
            isSpeechRecorderPresented = false
            presentSpeechError(NSLocalizedString("录音文件未找到，无法处理。", comment: ""))
            resetRecordingVisuals()
            return
        }

        if !sendSpeechAsAudio {
            prepareSpeechTranscriptPreview()
            return
        }

        speechRecordingRequestID = nil
        releaseActiveAudioRecorderAndSession()
        speechTranscriptionInProgress = true
        isSpeechRecorderPresented = false
        Task {
            defer {
                speechTranscriptionInProgress = false
                isSpeechRecordingPreparing = false
                releaseActiveAudioRecorderAndSession()
                speechRecordingURL = nil
                try? FileManager.default.removeItem(at: url)
                resetRecordingVisuals()
            }
            do {
                let data = try Data(contentsOf: url)
                let attachment = AudioAttachment(
                    data: data,
                    mimeType: audioRecordingFormat.mimeType,
                    format: audioRecordingFormat.fileExtension,
                    fileName: url.lastPathComponent
                )
                await MainActor.run {
                    pendingAudioAttachment = attachment
                    isSpeechRecorderPresented = false
                }
            } catch {
                presentSpeechError(error.localizedDescription)
                isSpeechRecorderPresented = false
            }
        }
    }

    func prepareSpeechTranscriptPreview() {
        guard !sendSpeechAsAudio,
              !speechTranscriptionInProgress else { return }
        if isRecordingSpeech {
            stopSpeechRecordingForPreview()
        }

        if speechRecordingURL == nil {
            speechRecordingRequestID = nil
            releaseActiveAudioRecorderAndSession()
            let transcript = speechStreamingTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !transcript.isEmpty else {
                presentSpeechError(NSLocalizedString("未识别到有效语音内容。", comment: ""))
                isSpeechRecordingPreparing = false
                isSpeechRecorderPresented = false
                resetRecordingVisuals()
                return
            }
            speechStreamingTranscript = transcript
            return
        }

        transcribeRecordedSpeechForPreview()
    }

    func cancelSpeechRecording() {
        speechRecordingRequestID = nil
        isRecordingSpeech = false
        speechTranscriptionInProgress = false
        isSpeechRecordingPreparing = false
        releaseActiveAudioRecorderAndSession()
        if let url = speechRecordingURL {
            try? FileManager.default.removeItem(at: url)
        }
        speechRecordingURL = nil
        isSpeechRecorderPresented = false
        speechStreamingTranscript = ""
        stopRecordingTimer(resetVisuals: true)
    }

    /// 先同步停止并释放录音器 I/O，再在后台串行停用音频会话，符合 AVAudioSession 停用前置约束。
    private func releaseActiveAudioRecorderAndSession() {
        if let recorder = audioRecorder {
            recorder.stop()
            audioRecorder = nil
        }
        recordingAudioSession.deactivate()
    }

    func applyToolInputDraftRequest(_ request: AppToolInputDraftRequest) {
        let content = request.text
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

        switch request.mode {
        case .replace:
            userInput = content
        case .append:
            if userInput.isEmpty {
                userInput = content
            } else if userInput.hasSuffix("\n") || userInput.last?.isWhitespace == true {
                userInput += content
            } else {
                userInput += "\n" + content
            }
        }
    }

    private func resetRecordingVisuals() {
        recordingDuration = 0
        waveformSamples = Array(repeating: 0, count: waveformSampleCount)
    }

    private func transcribeRecordedSpeechForPreview() {
        guard let url = speechRecordingURL else { return }
        speechRecordingRequestID = nil
        releaseActiveAudioRecorderAndSession()
        speechTranscriptionInProgress = true
        Task {
            var preparedSuccessfully = false
            defer {
                speechTranscriptionInProgress = false
                isSpeechRecordingPreparing = false
                releaseActiveAudioRecorderAndSession()
                speechRecordingURL = nil
                try? FileManager.default.removeItem(at: url)
                if !preparedSuccessfully {
                    resetRecordingVisuals()
                }
            }
            do {
                let data = try Data(contentsOf: url)
                guard let speechModel = selectedSpeechModel else {
                    throw NSError(domain: "SpeechRecorder", code: -2, userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("尚未选择语音转文字模型。", comment: "")])
                }
                let transcript = try await chatService.transcribeAudio(
                    using: speechModel,
                    audioData: data,
                    fileName: url.lastPathComponent,
                    mimeType: audioRecordingFormat.mimeType
                )
                let trimmedTranscript = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedTranscript.isEmpty else {
                    throw NSError(domain: "SpeechRecorder", code: -3, userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("未识别到有效语音内容。", comment: "")])
                }
                speechStreamingTranscript = trimmedTranscript
                preparedSuccessfully = true
            } catch {
                presentSpeechError(error.localizedDescription)
                isSpeechRecorderPresented = false
                speechStreamingTranscript = ""
            }
        }
    }

    private func startRecordingTimer() {
        stopRecordingTimer()
        recordingStartDate = Date()
        recordingTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateRecordingMetrics()
            }
        }
        if let timer = recordingTimer {
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    private func stopRecordingTimer(resetVisuals: Bool = false) {
        recordingTimer?.invalidate()
        recordingTimer = nil
        recordingStartDate = nil
        if resetVisuals {
            resetRecordingVisuals()
        }
    }

    @MainActor
    private func updateRecordingMetrics() {
        recordingDuration = Date().timeIntervalSince(recordingStartDate ?? Date())
        guard let recorder = audioRecorder else { return }
        recorder.updateMeters()
        let power = recorder.averagePower(forChannel: 0)
        let normalizedLevel = max(0, min(1, (power + 60) / 60))
        appendWaveformSample(CGFloat(normalizedLevel))
    }

    @MainActor
    private func appendWaveformSample(_ level: CGFloat) {
        var samples = waveformSamples
        samples.append(level)
        if samples.count > waveformSampleCount {
            samples.removeFirst(samples.count - waveformSampleCount)
        }
        waveformSamples = samples
    }

    private func requestMicrophonePermission() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            return true
        case .denied:
            return false
        case .undetermined:
            return await AVAudioApplication.requestRecordPermission()
        @unknown default:
            return false
        }
    }

    private func presentSpeechError(_ message: String) {
        speechErrorMessage = message
        showSpeechErrorAlert = true
    }
}
