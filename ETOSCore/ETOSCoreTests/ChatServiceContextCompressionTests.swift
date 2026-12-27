// ============================================================================
// ChatServiceContextCompressionTests.swift
// ============================================================================
// ETOS LLM Studio
//
// 验证压缩成功后的会话创建、原会话保留与固定请求注入。
// ============================================================================

import Foundation
import Testing
import Combine
@testable import ETOSCore

extension ChatServiceTests {
    @Test("手动压缩模型使用所选提供商与凭据，不被同名主模型替换")
    func compressionUsesExplicitProviderAndModel() async throws {
        await cleanup()
        setupMockResponsesForChatAndTitle()
        let automatic = try #require(dummyModel)
        let provider = Provider(
            name: "手动压缩提供商", baseURL: "https://explicit.example/v1",
            apiKeys: ["explicit-test-key"], apiFormat: "openai-compatible",
            models: [Model(modelName: automatic.model.modelName, displayName: automatic.model.displayName, isActivated: true)]
        )
        ConfigLoader.saveProvider(provider)
        chatService.reloadProviders()
        chatService.setSelectedModel(automatic)
        let selected = RunnableModel(provider: provider, model: provider.models[0])
        let source = chatService.createSavedSession(
            name: "手动选择压缩来源",
            initialMessages: [ChatMessage(role: .user, content: "需要生成摘要")],
            preferredModelIdentifier: automatic.id
        )
        defer { chatService.deleteSessions([source]) }

        let child = try await chatService.createCompressedContinuation(
            from: source.id,
            options: ContextCompressionOptions(retainedRoundCount: 0, compressionModelIdentifier: selected.id)
        )
        defer { chatService.deleteSessions([child]) }
        let requested = try #require(mockAdapter.receivedContextCompressionModel)
        #expect(requested.id == selected.id)
        #expect(requested.provider.baseURL == provider.baseURL)
        #expect(requested.provider.apiKeys == provider.apiKeys)
        #expect(requested.model.modelName == automatic.model.modelName)
        #expect(requested.provider.id != automatic.provider.id)
        let context = try #require(try Persistence.loadConversationContinuationContext(for: child.id))
        #expect(context.compressionModelIdentifier == selected.id)
    }

    @Test("自动压缩优先使用来源会话的首选模型而不是全局主模型")
    func automaticCompressionUsesSourceSessionModel() async throws {
        await cleanup()
        setupMockResponsesForChatAndTitle()
        let selected = try #require(chatService.activatedChatModels.first { $0.id != dummyModel.id })
        let source = chatService.createSavedSession(
            name: "会话首选模型压缩来源",
            initialMessages: [ChatMessage(role: .user, content: "沿用这个会话的模型")],
            preferredModelIdentifier: selected.id
        )
        defer { chatService.deleteSessions([source]) }
        let child = try await chatService.createCompressedContinuation(
            from: source.id, options: ContextCompressionOptions(retainedRoundCount: 0)
        )
        defer { chatService.deleteSessions([child]) }
        #expect(mockAdapter.receivedContextCompressionModel?.id == selected.id)
        #expect(mockAdapter.receivedContextCompressionModel?.provider.id != dummyModel.provider.id)
    }

    @Test("手动指定的压缩模型丢失或停用时不发送其他模型请求")
    func unavailableExplicitCompressionModelDoesNotFallback() async throws {
        await cleanup()
        setupMockResponsesForChatAndTitle()
        let disabledProvider = Provider(
            name: "停用的压缩提供商", baseURL: "https://disabled.example/v1",
            apiKeys: ["disabled-test-key"], apiFormat: "openai-compatible",
            models: [Model(modelName: "disabled", isActivated: false)]
        )
        ConfigLoader.saveProvider(disabledProvider)
        chatService.reloadProviders()
        let disabled = RunnableModel(provider: disabledProvider, model: disabledProvider.models[0])
        let source = chatService.createSavedSession(
            name: "禁止回退压缩来源",
            initialMessages: [ChatMessage(role: .user, content: "不允许发送到另一个账户")]
        )
        defer { chatService.deleteSessions([source]) }
        let originalSessionIDs = Set(chatService.chatSessionsSubject.value.map(\.id))
        for identifier in ["missing-provider-model", disabled.id] {
            do {
                _ = try await chatService.createCompressedContinuation(
                    from: source.id,
                    options: ContextCompressionOptions(retainedRoundCount: 0, compressionModelIdentifier: identifier)
                )
                Issue.record("失效的手动选择不应生成续聊会话")
            } catch ContextCompressionError.selectedCompressionModelUnavailable {
                // 明确失败，不能触发自动选择，也不能留下部分会话。
            }
        }
        #expect(mockAdapter.contextCompressionRequestCount == 0)
        #expect(mockAdapter.receivedContextCompressionModel == nil)
        #expect(Set(chatService.chatSessionsSubject.value.map(\.id)) == originalSessionIDs)
    }

    @Test("后台压缩保存续聊但不替桌面窗口切换当前会话")
    func compressionCanSaveWithoutActivation() async throws {
        await cleanup()
        setupMockResponsesForChatAndTitle()
        mockAdapter.responseToReturn = ChatMessage(role: .assistant, content: "后台生成的摘要")
        let original = [ChatMessage(role: .user, content: "原会话正文")]
        let source = chatService.createSavedSession(name: "桌面来源", initialMessages: original)
        let child = try await chatService.createCompressedContinuation(from: source.id,
            options: ContextCompressionOptions(retainedRoundCount: 0), activate: false)
        #expect(mockAdapter.receivedContextCompressionModel?.id == dummyModel.id)
        #expect(chatService.currentSessionSubject.value?.id == source.id)
        #expect(chatService.messagesForSessionSubject.value == original)
        #expect(chatService.chatSessionsSubject.value.contains { $0.id == child.id })
        let context = try #require(try Persistence.loadConversationContinuationContext(for: child.id))
        #expect(context.summary == "后台生成的摘要")
        #expect(context.sourceSessionID == source.id)
        #expect(Persistence.loadMessages(for: source.id) == original)
        await chatService.selectSession(child, isSelectionAllowed: { false })
        #expect(chatService.currentSessionSubject.value?.id == source.id)
        #expect(chatService.messagesForSessionSubject.value == original)
        chatService.deleteSessions([child, source])
    }

    @Test("超长历史只发起一次完整摘要请求")
    func longContextCompressionUsesOneCompleteRequest() async throws {
        await cleanup()
        setupMockResponsesForChatAndTitle()
        mockAdapter.responseToReturn = ChatMessage(role: .assistant, content: "一次生成的完整摘要")
        let beginning = "开头唯一事实-" + String(repeating: "甲", count: 8_000)
        let ending = "结尾唯一约定-" + String(repeating: "乙", count: 8_000)
        let source = chatService.createSavedSession(
            name: "单次摘要来源",
            initialMessages: [
                ChatMessage(role: .user, content: beginning),
                ChatMessage(role: .assistant, content: "中间回答"),
                ChatMessage(role: .user, content: ending)
            ]
        )

        let child = try await chatService.createCompressedContinuation(
            from: source.id,
            options: ContextCompressionOptions(retainedRoundCount: 0)
        )

        let request = try #require(mockAdapter.receivedContextCompressionMessages)
        let userPrompt = try #require(request.last(where: { $0.role == .user }))
        #expect(mockAdapter.contextCompressionRequestCount == 1)
        #expect(userPrompt.content.contains("开头唯一事实"))
        #expect(userPrompt.content.contains("结尾唯一约定"))

        chatService.deleteSessions([child, source])
    }

    @Test("转写失败和附件缺失不阻止摘要，同条消息的可读文件仍参与压缩")
    func attachmentFailuresDoNotBlockSummary() async throws {
        await cleanup()
        setupMockResponsesForChatAndTitle()
        let audioName = "\(UUID()).m4a"
        let documentName = "\(UUID()).txt"
        let audioData = Data([1, 2, 3])
        try #require(Persistence.saveAudio(audioData, fileName: audioName) != nil)
        try #require(Persistence.saveFile(Data("附件里的约定".utf8), fileName: documentName) != nil)
        // 模拟已选转写模型不支持语音端点，避免调用系统听写。
        let speechKey = AppConfigKey.speechModelIdentifier.rawValue
        try #require(Persistence.writeAppConfig(key: speechKey, text: dummyModel.id))
        defer { Persistence.deleteAppConfig(key: speechKey) }
        let messages = [
            ChatMessage(role: .user, content: "[Voice message]", audioFileName: audioName),
            ChatMessage(role: .assistant, content: "录音后的回复"),
            ChatMessage(role: .user, content: "检查文档", imageFileNames: ["\(UUID()).png"],
                        fileFileNames: ["\(UUID()).pdf", documentName])
        ]
        let source = chatService.createSavedSession(name: "附件压缩来源", initialMessages: messages)
        defer { chatService.deleteSessions([source]) }

        let child = try await chatService.createCompressedContinuation(
            from: source.id, options: ContextCompressionOptions(retainedRoundCount: 0), activate: false
        )
        defer { chatService.deleteSessions([child]) }
        #expect(mockAdapter.receivedTranscriptionModel?.id == dummyModel.id)
        #expect(mockAdapter.contextCompressionRequestCount == 1)
        let prompt = try #require(mockAdapter.receivedContextCompressionMessages?.last?.content)
        #expect(prompt.contains("录音后的回复"))
        #expect(prompt.contains("检查文档"))
        #expect(prompt.contains("附件里的约定"))
        #expect(!prompt.contains(audioName))
        #expect(!prompt.contains("[Voice message]"))
        let context = try #require(try Persistence.loadConversationContinuationContext(for: child.id))
        #expect(context.summarizedMessageCount == messages.count)
        #expect(chatService.messagesForSessionSubject.value == messages)
        #expect(Persistence.loadAudio(fileName: audioName) == audioData)
    }

    @Test("最近轮次复用语音转写和视频解析，续聊与再次压缩均不依赖原文件")
    func retainedAttachmentsBecomeTextOnly() async throws {
        await cleanup()
        setupMockResponsesForChatAndTitle()
        let audioName = "\(UUID()).m4a"
        try #require(Persistence.saveAudio(Data([1, 2, 3]), fileName: audioName) != nil)
        let speechKey = AppConfigKey.speechModelIdentifier.rawValue
        try #require(Persistence.writeAppConfig(key: speechKey, text: dummyModel.id))
        defer { Persistence.deleteAppConfig(key: speechKey) }
        let analysis = VideoAnalysisResult(
            fileName: "\(UUID()).mp4", content: "视频解析文字", modelIdentifier: "vision", modelDisplayName: "视觉"
        )
        let messages = [
            ChatMessage(role: .user, content: "原有转写文字", audioFileName: audioName),
            ChatMessage(role: .assistant, content: "语音回复"),
            ChatMessage(role: .user, content: "[视频]", fileFileNames: [analysis.fileName], videoAnalysisResults: [analysis]),
            ChatMessage(role: .assistant, content: "视频回复"),
            ChatMessage(role: .user, content: "", audioFileName: "\(UUID()).m4a")
        ]
        let source = chatService.createSavedSession(name: "保留最近轮次", initialMessages: messages)
        defer { chatService.deleteSessions([source]) }
        let child = try await chatService.createCompressedContinuation(from: source.id)
        defer { chatService.deleteSessions([child]) }
        let context = try #require(try Persistence.loadConversationContinuationContext(for: child.id))
        #expect(mockAdapter.contextCompressionRequestCount == 0)
        #expect(mockAdapter.receivedTranscriptionModel == nil)
        #expect(context.retainedMessages.map(\.id) == messages.map(\.id))
        #expect(context.retainedMessages.first?.content == "原有转写文字")
        #expect(context.retainedMessages.contains { $0.content.contains("视频解析文字") })
        #expect(context.retainedMessages.last?.content.isEmpty == false)
        #expect(context.sourceThroughMessageID == messages.last?.id)
        #expect(context.retainedMessages.allSatisfy {
            $0.audioFileName == nil && $0.fileFileNames == nil && $0.videoAnalysisResults == nil
        })
        let projected = ContextCompressionPromptBuilder.continuationRequestMessages(context)
        #expect(projected.allSatisfy { $0.audioFileName == nil && $0.fileFileNames == nil })
        #expect(Persistence.loadMessages(for: source.id).first?.audioFileName == audioName)

        let grandchild = try await chatService.createCompressedContinuation(
            from: child.id, options: ContextCompressionOptions(retainedRoundCount: 0)
        )
        defer { chatService.deleteSessions([grandchild]) }
        let prompt = try #require(mockAdapter.receivedContextCompressionMessages?.last?.content)
        #expect(prompt.contains("原有转写文字"))
        #expect(prompt.contains("视频解析文字"))
        #expect(mockAdapter.receivedTranscriptionModel == nil)
    }

    @Test("取消语音转写时终止压缩，不提交摘要或创建续聊")
    func cancelledTranscriptionStopsCompression() async throws {
        await cleanup()
        setupMockResponsesForChatAndTitle()
        let speechKey = AppConfigKey.speechModelIdentifier.rawValue
        try #require(Persistence.writeAppConfig(key: speechKey, text: dummyModel.id))
        defer { Persistence.deleteAppConfig(key: speechKey) }
        let url = try #require(URL(string: "https://fake.url/audio/transcriptions"))
        mockAdapter.transcriptionRequestURL = url
        MockURLProtocol.mockResponses[url] = .failure(URLError(.cancelled))
        defer { MockURLProtocol.mockResponses[url] = nil }
        let audioName = "\(UUID()).m4a"
        try #require(Persistence.saveAudio(Data([1, 2, 3]), fileName: audioName) != nil)
        let source = chatService.createSavedSession(
            name: "转写取消", initialMessages: [ChatMessage(role: .user, content: "[语音消息]", audioFileName: audioName)]
        )
        defer { chatService.deleteSessions([source]) }
        let sessions = chatService.chatSessionsSubject.value.map(\.id)
        do {
            _ = try await chatService.createCompressedContinuation(
                from: source.id, options: ContextCompressionOptions(retainedRoundCount: 0)
            )
            Issue.record("取消附件识别后仍然创建了续聊会话")
        } catch {
            #expect(chatService.isCancellationError(error))
        }
        #expect(mockAdapter.contextCompressionRequestCount == 0)
        #expect(chatService.chatSessionsSubject.value.map(\.id) == sessions)
    }

    @Test("上下文压缩创建独立续聊会话并保留原会话")
    func contextCompressionCreatesIndependentContinuationSession() async throws {
        await cleanup()
        setupMockResponsesForChatAndTitle()
        mockAdapter.responseToReturn = ChatMessage(role: .assistant, content: "结构化续聊摘要")

        let originalMessages = [
            ChatMessage(role: .user, content: "第一轮问题"),
            ChatMessage(role: .assistant, content: "第一轮回答"),
            ChatMessage(role: .user, content: "第二轮问题"),
            ChatMessage(role: .assistant, content: "第二轮回答")
        ]
        let source = chatService.createSavedSession(
            name: "压缩来源",
            initialMessages: originalMessages,
            topicPrompt: "保留话题",
            enhancedPrompt: "保留增强提示词",
            lorebookIDs: [UUID()],
            memoryContextIsolationEnabled: true,
            toolContextIsolationEnabled: true,
            globalSystemPromptIsolationEnabled: true
        )
        #expect(Persistence.saveLocalAgentMode(.agent, sessionID: source.id))

        let child = try await chatService.createCompressedContinuation(
            from: source.id,
            options: ContextCompressionOptions(retainedRoundCount: 1)
        )
        let context = try #require(
            try Persistence.loadConversationContinuationContext(for: child.id)
        )

        #expect(chatService.currentSessionSubject.value?.id == child.id)
        #expect(Persistence.loadMessages(for: source.id) == originalMessages)
        #expect(Persistence.loadMessages(for: child.id).isEmpty)
        #expect(context.sourceSessionID == source.id)
        #expect(context.summary == "结构化续聊摘要")
        #expect(context.retainedMessages.map(\.content) == ["第二轮问题", "第二轮回答"])
        #expect(child.topicPrompt == source.topicPrompt)
        #expect(child.enhancedPrompt == source.enhancedPrompt)
        #expect(child.lorebookIDs == source.lorebookIDs)
        #expect(child.memoryContextIsolationEnabled)
        #expect(child.toolContextIsolationEnabled)
        #expect(child.globalSystemPromptIsolationEnabled)
        #expect(Persistence.localAgentMode(sessionID: child.id) == .agent)

        chatService.deleteSessions([child, source])
    }

    @Test("续聊上下文不受普通消息历史上限裁剪")
    func continuationContextBypassesNormalHistoryLimit() async throws {
        await cleanup()
        setupMockResponsesForChatAndTitle()
        mockAdapter.responseToReturn = ChatMessage(role: .assistant, content: "压缩摘要")
        let source = chatService.createSavedSession(
            name: "请求注入来源",
            initialMessages: [
                ChatMessage(role: .user, content: "应被摘要的旧问题"),
                ChatMessage(role: .assistant, content: "应被摘要的旧回答"),
                ChatMessage(role: .user, content: "必须保留的最近问题"),
                ChatMessage(role: .assistant, content: "必须保留的最近回答")
            ]
        )
        let child = try await chatService.createCompressedContinuation(
            from: source.id,
            options: ContextCompressionOptions(retainedRoundCount: 1)
        )

        mockAdapter.receivedMessages = nil
        mockAdapter.responseToReturn = ChatMessage(role: .assistant, content: "新会话回答")
        await chatService.sendAndProcessMessage(
            content: "继续聊",
            aiTemperature: 0.2,
            aiTopP: 1,
            systemPrompt: "固定系统提示",
            maxChatHistory: 1,
            enableStreaming: false,
            enhancedPrompt: nil,
            enableMemory: false,
            enableMemoryWrite: false,
            includeSystemTime: false
        )

        let sentMessages = try #require(mockAdapter.receivedMessages)
        let systemIndex = try #require(sentMessages.firstIndex {
            $0.role == .system && $0.content.contains("固定系统提示")
        })
        let continuationIndex = try #require(sentMessages.firstIndex {
            $0.content.contains("<conversation_continuation")
        })
        let retainedUserIndex = try #require(sentMessages.firstIndex {
            $0.content == "必须保留的最近问题"
        })
        let currentUserIndex = try #require(sentMessages.firstIndex {
            $0.content == "继续聊"
        })
        #expect(systemIndex < continuationIndex)
        #expect(continuationIndex < retainedUserIndex)
        #expect(retainedUserIndex < currentUserIndex)
        #expect(sentMessages.contains { $0.content.contains("压缩摘要") })
        #expect(sentMessages.contains { $0.content == "必须保留的最近问题" })
        #expect(sentMessages.contains { $0.content == "必须保留的最近回答" })
        #expect(sentMessages.contains { $0.content == "继续聊" })

        chatService.deleteSessions([child, source])
    }

    @Test("空摘要不会创建残缺续聊会话")
    func emptyCompressionSummaryDoesNotCreateSession() async throws {
        await cleanup()
        setupMockResponsesForChatAndTitle()
        mockAdapter.responseToReturn = ChatMessage(role: .assistant, content: "  \n")
        let source = chatService.createSavedSession(
            name: "空摘要来源",
            initialMessages: [ChatMessage(role: .user, content: "需要摘要的内容")]
        )
        let sessionIDsBeforeCompression = Set(chatService.chatSessionsSubject.value.map(\.id))

        await #expect(throws: ContextCompressionError.emptySummary) {
            _ = try await chatService.createCompressedContinuation(
                from: source.id,
                options: ContextCompressionOptions(retainedRoundCount: 0)
            )
        }

        #expect(Set(chatService.chatSessionsSubject.value.map(\.id)) == sessionIDsBeforeCompression)
        chatService.deleteSessions([source])
    }

    @Test("已取消的压缩不会创建新会话")
    func cancelledCompressionDoesNotCreateSession() async {
        await cleanup()
        setupMockResponsesForChatAndTitle()
        let source = chatService.createSavedSession(
            name: "取消压缩来源",
            initialMessages: [ChatMessage(role: .user, content: "不会被部分保存")]
        )
        let sessionIDsBeforeCompression = Set(chatService.chatSessionsSubject.value.map(\.id))

        let error = await Task { () -> Error? in
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                _ = try await chatService.createCompressedContinuation(
                    from: source.id,
                    options: ContextCompressionOptions(retainedRoundCount: 0)
                )
                return nil
            } catch {
                return error
            }
        }.value

        #expect(error is CancellationError)
        #expect(Set(chatService.chatSessionsSubject.value.map(\.id)) == sessionIDsBeforeCompression)
        chatService.deleteSessions([source])
    }

    @Test("续聊会话可以再次压缩并形成来源链")
    func continuationSessionCanBeCompressedAgain() async throws {
        await cleanup()
        setupMockResponsesForChatAndTitle()
        mockAdapter.responseToReturn = ChatMessage(role: .assistant, content: "链式续聊摘要")
        let source = chatService.createSavedSession(
            name: "链式来源",
            initialMessages: [
                ChatMessage(role: .user, content: "第一轮问题"),
                ChatMessage(role: .assistant, content: "第一轮回答"),
                ChatMessage(role: .user, content: "第二轮问题"),
                ChatMessage(role: .assistant, content: "第二轮回答")
            ]
        )
        let child = try await chatService.createCompressedContinuation(
            from: source.id,
            options: ContextCompressionOptions(retainedRoundCount: 1)
        )
        let firstContext = try #require(
            try Persistence.loadConversationContinuationContext(for: child.id)
        )
        let grandchild = try await chatService.createCompressedContinuation(
            from: child.id,
            options: ContextCompressionOptions(retainedRoundCount: 1)
        )
        let secondContext = try #require(
            try Persistence.loadConversationContinuationContext(for: grandchild.id)
        )

        #expect(secondContext.sourceSessionID == child.id)
        #expect(try Persistence.loadConversationContinuationContext(for: child.id) == firstContext)
        #expect(Persistence.loadMessages(for: source.id).count == 4)

        chatService.deleteSessions([grandchild, child, source])
    }
}
