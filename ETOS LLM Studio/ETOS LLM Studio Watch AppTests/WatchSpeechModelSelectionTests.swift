import ETOSCore
import Foundation
import Testing
@testable import ETOS_LLM_Studio_Watch_App

@MainActor
@Suite("手表语音模型选择", .serialized)
struct WatchSpeechModelSelectionTests {
    @Test("手表目录不提供无法调用的系统语音模型")
    func excludesSystemSpeechRecognizer() {
        let service = ChatService(adapters: [:])
        #expect(!service.activatedSpeechModels.contains { ChatService.isSystemSpeechRecognizerModel($0) })
    }

    @Test("旧系统模型或失效选择在目录就绪后改用首项并保存", arguments: [true, false])
    func invalidSelectionUsesFirstModel(wasSystemModel: Bool) async {
        let config = AppConfigStore.shared
        let previousIdentifier = config.speechModelIdentifier
        let viewModel = ChatViewModel(chatService: ChatService(adapters: [:]))
        viewModel.cancellables.removeAll()
        let provider = Provider(name: "转写服务", baseURL: "https://example.com/v1", apiKeys: [], apiFormat: "openai-compatible")
        let first = RunnableModel(provider: provider, model: Model(modelName: "first-transcriber"))
        let second = RunnableModel(provider: provider, model: Model(modelName: "second-transcriber"))
        let oldIdentifier = wasSystemModel ? ChatService.systemSpeechRecognizerRunnableModel.id : "removed-transcriber"
        viewModel.speechModelIdentifier = oldIdentifier
        viewModel.selectedSpeechModel = ChatService.systemSpeechRecognizerRunnableModel
        viewModel.speechModels = []

        // 初始目录尚未发布时，不丢失待替换的已存 ID，也不保留不可用的 UI 选择。
        viewModel.syncSpeechModelSelection()
        #expect(viewModel.selectedSpeechModel == nil)
        #expect(viewModel.speechModelIdentifier == oldIdentifier)

        viewModel.speechModels = [first, second]
        viewModel.syncSpeechModelSelection()
        #expect(viewModel.selectedSpeechModel?.id == first.id)
        #expect(viewModel.speechModelIdentifier == first.id)
        #expect(Persistence.readAppConfigText(key: AppConfigKey.speechModelIdentifier.rawValue) == first.id)

        config.speechModelIdentifier = previousIdentifier
        await config.flushPendingWrites()
    }

    @Test("有效选择与主动未选择不被首项覆盖", arguments: [true, false])
    func preservesCurrentChoice(hasSelection: Bool) async {
        let config = AppConfigStore.shared
        let previousIdentifier = config.speechModelIdentifier
        let viewModel = ChatViewModel(chatService: ChatService(adapters: [:]))
        viewModel.cancellables.removeAll()
        let provider = Provider(name: "转写服务", baseURL: "https://example.com/v1", apiKeys: [], apiFormat: "openai-compatible")
        let first = RunnableModel(provider: provider, model: Model(modelName: "first-transcriber"))
        let second = RunnableModel(provider: provider, model: Model(modelName: "second-transcriber"))
        viewModel.speechModels = [first, second]
        viewModel.speechModelIdentifier = hasSelection ? second.id : ""

        viewModel.syncSpeechModelSelection()
        #expect(viewModel.selectedSpeechModel?.id == (hasSelection ? second.id : nil))
        #expect(viewModel.speechModelIdentifier == (hasSelection ? second.id : ""))

        config.speechModelIdentifier = previousIdentifier
        await config.flushPendingWrites()
    }

    @Test("停止录音进入预览后立即归还音频会话，允许后续再次激活语音输入")
    func stoppingRecordingForPreviewDeactivatesAudioSessionBeforeNextTurn() async throws {
        let events = WatchSpeechAudioSessionEvents()
        let audioSession = SpeechRecordingAudioSession { active in
            events.append(active)
        }
        let viewModel = ChatViewModel(
            chatService: ChatService(adapters: [:]),
            recordingAudioSession: audioSession
        )
        viewModel.cancellables.removeAll()

        try await audioSession.activate()
        viewModel.isSpeechRecorderPresented = true
        viewModel.isRecordingSpeech = true

        viewModel.stopSpeechRecordingForPreview()
        #expect(!viewModel.isRecordingSpeech)

        // 第二次激活作为串行队列屏障，验证第一次停止预览时已执行停用。
        try await audioSession.activate()
        #expect(events.snapshot == [true, false, true])

        viewModel.cancelSpeechRecording()
    }

    @Test("转写确认完成与切换会话时均会兜底释放录音音频会话")
    func finishingTranscriptAndSwitchingSessionDeactivateAudioSession() async throws {
        let config = AppConfigStore.shared
        let previousDraft = config.chatComposerDraft
        let previousSendSpeechAsAudio = config.sendSpeechAsAudio

        let events = WatchSpeechAudioSessionEvents()
        let audioSession = SpeechRecordingAudioSession { active in
            events.append(active)
        }
        let service = ChatService(adapters: [:])
        let viewModel = ChatViewModel(
            chatService: service,
            recordingAudioSession: audioSession
        )
        config.chatComposerDraft = ""

        // 模拟转写文本预览确认完成路径
        try await audioSession.activate()
        viewModel.sendSpeechAsAudio = false
        viewModel.isSpeechRecorderPresented = true
        viewModel.speechStreamingTranscript = "第一句语音输入"
        viewModel.finishSpeechRecording()
        #expect(viewModel.userInput == "第一句语音输入")
        #expect(!viewModel.isSpeechRecorderPresented)

        // 模拟下一轮语音输入中途切换会话路径
        let sessionA = ChatSession(id: UUID(), name: "会话 A")
        let sessionB = ChatSession(id: UUID(), name: "会话 B")
        service.currentSessionSubject.send(sessionA)
        await drainMainQueue()

        try await audioSession.activate()
        viewModel.isSpeechRecorderPresented = true
        viewModel.isRecordingSpeech = true
        service.currentSessionSubject.send(sessionB)
        await drainMainQueue()
        #expect(!viewModel.isRecordingSpeech)
        #expect(!viewModel.isSpeechRecorderPresented)

        // 再次激活作为串行队列屏障，验证前两次流程均已停用会话。
        try await audioSession.activate()
        #expect(events.snapshot == [true, false, true, false, true])

        viewModel.cancelSpeechRecording()
        viewModel.cancellables.removeAll()
        config.chatComposerDraft = previousDraft
        config.sendSpeechAsAudio = previousSendSpeechAsAudio
        await config.flushPendingWrites()
    }

    private func drainMainQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                continuation.resume()
            }
        }
    }
}

private final class WatchSpeechAudioSessionEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Bool] = []

    func append(_ value: Bool) {
        lock.withLock { values.append(value) }
    }

    var snapshot: [Bool] {
        lock.withLock { values }
    }
}
