import AppIntents
import Combine
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import ETOSCore

@Suite("聊天快捷指令")
struct SystemChatShortcutsTests {
    @Test("通用数据类型的录音仍按文件扩展名识别", arguments: ["m4a", "wav", "mp3", "aac", "caf", "flac", "ogg", "opus", "amr"])
    func audioFileExtensions(format: String) throws {
        let file = IntentFile(data: Data([0xff, 0, 0xfe]), filename: "录音.\(format.uppercased())", type: .data)
        let input = try ShortcutChatInput("", attachments: [file])
        let audio = try #require(input.audio)
        #expect(audio.format == format)
        #expect(audio.data == file.data)
        #expect(input.files.isEmpty && input.images.isEmpty)
    }

    @Test("视频容器不会因音频 MIME 转成录音，图片和文档各自保留")
    func mixedAttachments() throws {
        let data = Data([1, 2, 3])
        let input = try ShortcutChatInput("", attachments: [
            IntentFile(data: data, filename: "相片.png", type: .data),
            IntentFile(data: data, filename: "影片.mov", type: .quickTimeMovie),
            IntentFile(data: data, filename: "影片.mp4", type: .mpeg4Audio),
            IntentFile(data: data, filename: "说明.txt", type: .plainText)
        ])
        #expect(input.audio == nil)
        #expect(input.images.map(\.fileName) == ["相片.png"])
        #expect(input.files.map(\.fileName) == ["影片.mov", "影片.mp4", "说明.txt"])
    }

    @Test("无扩展名录音使用具体音频类型或录音容器标记")
    func extensionlessRecordings() throws {
        let typed = IntentFile(data: Data([0xff, 0]), filename: "备忘", type: .mpeg4Audio)
        let m4a = try #require(try ShortcutChatInput("", attachments: [typed]).audio)
        #expect(m4a.format == "m4a" && m4a.mimeType == "audio/m4a")
        let generic = IntentFile(data: Data("caff".utf8), filename: "录音", type: .audio)
        let caf = try #require(try ShortcutChatInput("", attachments: [generic]).audio)
        #expect(caf.format == "caf" && caf.mimeType == "audio/x-caf")
    }

    @Test("明确要求朗读时等到声音完成，静音或沿用全局配置时保留原有的文本交接时机", arguments: [false, true])
    func spokenFollowUpWaitsForPlayback(waitForResult: Bool) {
        #expect(ShortcutChatCompletionPoint(waitForResult: waitForResult, readAloud: true) == .speech)
        let textCompletion: ShortcutChatCompletionPoint = waitForResult ? .reply : .acceptance
        #expect(ShortcutChatCompletionPoint(waitForResult: waitForResult, readAloud: false) == textCompletion)
        #expect(ShortcutChatCompletionPoint(waitForResult: waitForResult, readAloud: nil) == textCompletion)
    }

    @Test("读取用户选中的回复版本")
    func selectedReply() throws {
        let chosen = UUID()
        let question = ChatMessage(role: .user, content: "问题", selectedResponseAttemptID: chosen)
        let answer = ChatMessage(role: .assistant, content: "选中的答案", responseGroupID: question.id,
                                 responseAttemptID: chosen, responseAttemptIndex: 0)
        let hidden = ChatMessage(role: .assistant, content: "另一版本", responseGroupID: question.id,
                                 responseAttemptID: UUID(), responseAttemptIndex: 1)
        #expect(try SystemChatShortcuts.replyText(in: [question, answer, hidden], excluding: nil) == answer.content)
    }

    @Test("当前轮次没有文本结果时不会误用旧答案、工具输出或流式草稿")
    func unavailableReply() {
        let history = [ChatMessage(role: .assistant, content: "先前答案"), ChatMessage(role: .user, content: "追问")]
        let tool = InternalToolCall(id: "1", toolName: "tool", arguments: "{}")
        let drafts = [
            ChatMessage(role: .error, content: "失败"),
            ChatMessage(role: .assistant, content: "", reasoningContent: "思考"),
            ChatMessage(role: .assistant, content: "正在查找", toolCalls: [tool]),
            ChatMessage(role: .tool, content: "工具结果")
        ]
        for messages in [history] + drafts.map({ history + [$0] }) {
            #expect(throws: ETOSSystemEntryError.noTextReply) {
                try SystemChatShortcuts.replyText(in: messages, excluding: nil)
            }
        }
        let loading = ChatMessage(role: .assistant, content: "部分答案")
        #expect(throws: ETOSSystemEntryError.noTextReply) {
            try SystemChatShortcuts.replyText(in: history + [loading], excluding: loading.id)
        }
    }

    @Test("空白提问不会启动模型请求")
    func emptyQuestion() async {
        await #expect(throws: ETOSSystemEntryError.emptyPrompt) {
            try await SystemChatShortcuts.ask(" \n ")
        }
    }
}

extension ChatServiceTests {
    @MainActor
    @Test("连续发送和单次多选同名截图时，磁盘、历史消息和模型输入逐张对应")
    func shortcutScreenshotsKeepDistinctBytes() async throws {
        await cleanup()
        setupMockResponsesForChatAndTitle()
        let config = AppConfigStore.shared
        await config.waitForPersistentStoreLoaded()
        let streaming = config.enableStreaming, history = config.maxChatHistory
        config.enableStreaming = false
        config.maxChatHistory = 20
        defer {
            config.enableStreaming = streaming
            config.maxChatHistory = history
        }
        let vision = Model(modelName: "screenshot-vision", isActivated: true, inputModalities: [.text, .image])
        chatService.setSelectedModel(RunnableModel(provider: dummyModel.provider, model: vision))
        let entry = SystemEntryCoordinator(chatService: chatService, memoryManager: memoryManager)
        let name = "屏幕快照.png"
        // 三张可解码的单像素 PNG 分别为红、绿、蓝，文件名模拟快捷指令的固定输出。
        let files = try [
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC",
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNg+M8AAAICAQB7CYF4AAAAAElFTkSuQmCC",
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNgYPgPAAEDAQAIicLsAAAAAElFTkSuQmCC"
        ].map { encoded in
            IntentFile(data: try #require(Data(base64Encoded: encoded)), filename: name, type: .png)
        }
        let first = try await ShortcutChatInput("", attachments: [files[0]]).send(
            using: entry, sessionID: nil, mode: .chat, title: nil, readAloud: false,
            submission: ShortcutChatSubmission(id: UUID(), modelID: nil) { _ in })
        defer {
            if let session = Persistence.loadChatSession(id: first.sessionID) { chatService.deleteSessions([session]) }
        }
        let firstMessage = try #require(Persistence.loadMessages(for: first.sessionID).first { $0.imageFileNames != nil })
        #expect(mockAdapter.receivedImageAttachments?[firstMessage.id]?.first?.data == files[0].data)

        _ = try await ShortcutChatInput("比较截图", attachments: Array(files.dropFirst())).send(
            using: entry, sessionID: first.sessionID, mode: .chat, title: nil, readAloud: false,
            submission: ShortcutChatSubmission(id: UUID(), modelID: nil) { _ in })
        let images = Persistence.loadMessages(for: first.sessionID).filter { $0.imageFileNames != nil }
        #expect(images.count == files.count)
        #expect(images.first?.id == firstMessage.id)
        let names = images.flatMap { $0.imageFileNames ?? [] }
        #expect(Set(names).count == files.count)
        #expect(names.first == firstMessage.imageFileNames?.first)
        for (message, file) in zip(images, files) {
            let storedName = try #require(message.imageFileNames?.first)
            #expect(Persistence.loadImage(fileName: storedName) == file.data)
            let received = try #require(mockAdapter.receivedImageAttachments?[message.id])
            #expect(received.map(\.fileName) == [storedName])
            #expect(received.map(\.data) == [file.data])
        }
    }

    @MainActor
    @Test("仅传 M4A 可新建聊天和 Agent 任务，跟进时可带提示词或仅传 WAV", arguments: [LocalAgentMode.chat, .agent])
    func shortcutRecordingRoundTrip(mode: LocalAgentMode) async throws {
        await cleanup()
        setupMockResponsesForChatAndTitle()
        let config = AppConfigStore.shared
        await config.waitForPersistentStoreLoaded()
        let streaming = config.enableStreaming
        let localLinux = config.localLinuxEnabled
        config.enableStreaming = false
        config.localLinuxEnabled = false
        defer {
            config.enableStreaming = streaming
            config.localLinuxEnabled = localLinux
        }
        let entry = SystemEntryCoordinator(chatService: chatService, memoryManager: memoryManager)
        let m4a = IntentFile(data: Data([0xff, 0, 1]), filename: "会议录音.m4a", type: .data)
        let wav = IntentFile(data: Data([0xff, 0, 2]), filename: "追问.wav", type: .wav)

        let start = try await ShortcutChatInput("", attachments: [m4a]).send(
            using: entry, sessionID: nil, mode: mode, title: nil, readAloud: false,
            submission: ShortcutChatSubmission(id: UUID(), modelID: nil) { _ in })
        #expect(Persistence.localAgentMode(sessionID: start.sessionID) == mode)
        #expect(Persistence.loadChatSession(id: start.sessionID)?.name == m4a.filename)
        let first = try #require(chatService.messagesSnapshot(for: start.sessionID).first { $0.role == .user })
        #expect(first.audioFileName != nil && first.fileFileNames == nil)
        let firstAudio = try #require(mockAdapter.receivedAudioAttachments?[first.id])
        #expect(firstAudio.data == m4a.data && firstAudio.format == "m4a" && firstAudio.mimeType == "audio/m4a")

        for prompt in ["", "请比较两段录音"] {
            let continued = try await ShortcutChatInput(prompt, attachments: [wav]).send(
                using: entry, sessionID: start.sessionID, mode: .chat, title: nil, readAloud: false,
                submission: ShortcutChatSubmission(id: UUID(), modelID: nil) { _ in })
            #expect(continued.sessionID == start.sessionID)
            let messages = chatService.messagesSnapshot(for: start.sessionID)
            let latestAudio = try #require(messages.last { $0.role == .user && $0.audioFileName != nil })
            #expect(latestAudio.id != first.id && latestAudio.fileFileNames == nil)
            let audio = try #require(mockAdapter.receivedAudioAttachments?[latestAudio.id])
            #expect(audio.data == wav.data && audio.format == "wav" && audio.mimeType == "audio/wav")
            #expect(mockAdapter.receivedFileAttachments?.isEmpty == true)
            #expect(messages.last?.content == "聊天回复")
            if !prompt.isEmpty {
                #expect(mockAdapter.receivedMessages?.contains { $0.role == .user && $0.content == prompt } == true)
            }
        }
    }

    @MainActor
    @Test("快捷指令在新的 Chat 会话中发送，保留前台会话并可继续追问")
    func shortcutChatRoundTrip() async throws {
        await cleanup()
        setupMockResponsesForChatAndTitle()
        let config = AppConfigStore.shared
        await config.waitForPersistentStoreLoaded()
        let streaming = config.enableStreaming
        config.enableStreaming = false
        defer { config.enableStreaming = streaming }

        let foreground = chatService.createSavedSession(name: "当前会话")
        let entry = SystemEntryCoordinator(chatService: chatService, memoryManager: memoryManager)
        let result = try await entry.startTask(prompt: "快捷指令问题", mode: .chat, requestID: UUID(), activate: false)
        let id = result.sessionID
        #expect(id != foreground.id)
        #expect(Persistence.localAgentMode(sessionID: id) == .chat)
        let requestID = UUID()
        let (accepted, acceptance) = AsyncStream<UUID>.makeStream()
        let submission = ShortcutChatSubmission(id: requestID, modelID: nil) { session in
            acceptance.yield(session.id)
        }
        _ = try await entry.continueTask(sessionID: id, prompt: "再问一次", requestID: requestID, shortcutReadAloud: false,
                                         shortcutSubmission: submission)
        acceptance.finish()
        var iterator = accepted.makeAsyncIterator()
        #expect(await iterator.next() == id)
        let store = try #require(Persistence.activeGRDBStore())
        let replyID = try await store.shortcutReplyID(for: requestID)
        #expect(chatService.messagesSnapshot(for: id).first(where: { $0.id == replyID })?.content == "聊天回复")
        #expect(Persistence.loadConversationRun(id: requestID)?.shortcutManagesNotifications == true)
        #expect(Persistence.loadLatestConversationRun(sessionID: id)?.shortcutReadAloud == false)
        let repeated = try await entry.continueTask(sessionID: id, prompt: "再问一次", requestID: requestID, shortcutReadAloud: true)
        #expect(repeated.wasAlreadyHandled)
        let messages = chatService.messagesSnapshot(for: id)
        #expect(messages.filter { $0.role == .user }.map(\.content) == ["快捷指令问题", "再问一次"])
        #expect(try SystemChatShortcuts.replyText(in: messages, excluding: nil) == "聊天回复")
        #expect(chatService.currentSessionSubject.value?.id == foreground.id)
        #expect(chatService.messagesSnapshot(for: foreground.id).isEmpty)
        let matches = try await SystemChatShortcuts.sessions(matching: " 快捷指令 ")
        #expect(matches.map(\.id) == [id])
        let restored = try await SystemChatShortcuts.sessions(identifiers: [foreground.id, UUID(), id])
        #expect(restored.map(\.id) == [foreground.id, id])
    }

    @MainActor
    @Test("同时等待同一会话的两次运行时，返回各自最终的回复编号")
    func shortcutWaitsForItsOwnRun() async throws {
        await cleanup()
        let session = chatService.createSavedSession(name: "并发快捷指令")
        let first = ConversationRun(sessionID: session.id, status: .queued, requestConfiguration: .init())
        let second = ConversationRun(sessionID: session.id, status: .running, requestConfiguration: .init())
        #expect(Persistence.saveConversationRun(first))
        #expect(Persistence.saveConversationRun(second))
        let store = try #require(Persistence.activeGRDBStore())
        async let firstReply = store.shortcutReplyID(for: first.id)
        async let secondReply = store.shortcutReplyID(for: second.id)
        let firstID = UUID(), secondID = UUID()
        #expect(Persistence.updateConversationRunStatus(id: second.id, status: .completed, loadingMessageID: secondID))
        let receivedSecond = try await secondReply
        #expect(receivedSecond == secondID)
        #expect(Persistence.updateConversationRunStatus(id: first.id, status: .completed, loadingMessageID: firstID))
        let receivedFirst = try await firstReply
        #expect(receivedFirst == firstID)
    }
}
