// ============================================================================
// ChatServiceContextCompression.swift
// ============================================================================
// ETOS LLM Studio
//
// 执行附件语义提取、单次完整摘要与续聊会话创建。
// ============================================================================

import Foundation
import Combine
import os

extension ChatService {
    @discardableResult
    @concurrent
    public func createCompressedContinuation(
        from sourceSessionID: UUID,
        options: ContextCompressionOptions = ContextCompressionOptions(),
        activate: Bool = true,
        progress: @escaping @MainActor @Sendable (ContextCompressionProgress) -> Void = { _ in }
    ) async throws -> ChatSession {
        await progress(ContextCompressionProgress(phase: .preparing))
        try Task.checkCancellation()

        guard let sourceSession = chatSessionsSubject.value.first(where: { $0.id == sourceSessionID }) else {
            throw ContextCompressionError.sourceSessionNotFound
        }
        let candidates = activatedChatModels
        let compressionModel: RunnableModel
        if let identifier = options.compressionModelIdentifier, !identifier.isEmpty {
            // 用户指定的提供商与模型是本次请求的边界，失效时不能悄悄改用其他账户。
            guard let selected = candidates.first(where: { $0.id == identifier }) else {
                throw ContextCompressionError.selectedCompressionModelUnavailable
            }
            compressionModel = selected
        } else {
            let sessionModel = candidates.first { $0.id == sourceSession.preferredModelIdentifier }
            let mainModel = candidates.first { $0.id == selectedModelSubject.value?.id }
            guard let automatic = sessionModel ?? mainModel ?? candidates.first else {
                throw ContextCompressionError.compressionModelNotFound
            }
            compressionModel = automatic
        }

        let sourceMessages = await contextCompressionSourceMessagesSnapshot(for: sourceSessionID)
        let inheritedContext = try await Task.detached(priority: .userInitiated) {
            try Persistence.loadConversationContinuationContext(for: sourceSessionID)
        }.value
        let effectiveMessages = inheritedContext.map {
            ContextCompressionPromptBuilder.continuationSourceMessages($0)
        } ?? []
        let preparedSourceMessages = try await prepareContextCompressionSourceMessages(
            effectiveMessages + sourceMessages,
            compressionModel: compressionModel,
            sourceSessionID: sourceSessionID
        )
        let plan = try ContextCompressionPlanner.makePlan(
            sourceMessages: preparedSourceMessages,
            retainedRoundCount: options.retainedRoundCount
        )
        let finalSummary = try await generateContextCompressionSummary(
            plan: plan,
            options: options,
            compressionModel: compressionModel,
            sourceSessionID: sourceSessionID,
            progress: progress
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !finalSummary.isEmpty else {
            throw ContextCompressionError.emptySummary
        }

        try Task.checkCancellation()
        await progress(ContextCompressionProgress(phase: .saving))

        let childSession = ChatSession(
            id: UUID(),
            name: String(
                format: NSLocalizedString("%@ · 续聊", comment: "Compressed continuation session name"),
                sourceSession.name
            ),
            topicPrompt: sourceSession.topicPrompt,
            enhancedPrompt: sourceSession.enhancedPrompt,
            lorebookIDs: sourceSession.lorebookIDs,
            tagIDs: sourceSession.tagIDs,
            memoryContextIsolationEnabled: sourceSession.memoryContextIsolationEnabled,
            toolContextIsolationEnabled: sourceSession.toolContextIsolationEnabled,
            globalSystemPromptIsolationEnabled: sourceSession.globalSystemPromptIsolationEnabled,
            folderID: sourceSession.folderID,
            isTemporary: false
        )
        let context = ConversationContinuationContext(
            childSessionID: childSession.id,
            sourceSessionID: sourceSession.id,
            sourceSessionNameSnapshot: sourceSession.name,
            sourceThroughMessageID: plan.sourceThroughMessageID,
            summary: finalSummary,
            retainedMessages: plan.retainedMessages,
            retainedRoundCount: plan.retainedRoundCount,
            compressionModelIdentifier: compressionModel.id,
            sourceMessageCount: plan.sourceMessageCount,
            summarizedMessageCount: plan.summarizedMessageCount,
            estimatedSourceTokens: plan.estimatedSourceTokens,
            estimatedResultTokens: ContextCompressionReminderEstimator.estimate(text: finalSummary)
        )

        try await Task.detached(priority: .userInitiated) {
            try Persistence.createConversationContinuationSession(
                session: childSession,
                context: context
            )
            _ = Persistence.saveLocalAgentMode(
                Persistence.localAgentMode(sessionID: sourceSession.id),
                sessionID: childSession.id
            )
            _ = Persistence.saveSessionToolApprovalMode(
                Persistence.sessionToolApprovalMode(sessionID: sourceSession.id),
                sessionID: childSession.id
            )
        }.value

        storeRuntimeMessagesSnapshot([], for: childSession.id)
        await MainActor.run {
            var sessions = self.chatSessionsSubject.value
            sessions.removeAll { $0.id == childSession.id }
            sessions.insert(childSession, at: 0)
            self.chatSessionsSubject.send(sessions)
            // 桌面窗口须在持久化结束后核对锁定与来源，再决定是否切换。
            if activate {
                self.currentSessionSubject.send(childSession)
                self.publishMessagesIfCurrentSession([], for: childSession.id)
            }
            self.logger.info("已创建上下文压缩续聊会话: \(childSession.id.uuidString)")
        }
        return childSession
    }

    private func prepareContextCompressionSourceMessages(
        _ messages: [ChatMessage],
        compressionModel: RunnableModel,
        sourceSessionID: UUID
    ) async throws -> [ContextCompressionSourceMessage] {
        let visibleMessages = ChatResponseAttemptSupport.visibleMessages(from: messages)
            .filter { $0.role != .error }
        var attachmentCache: [String: ContextCompressionAttachmentContent?] = [:]
        var preparedMessages: [ContextCompressionSourceMessage] = []

        for message in visibleMessages {
            try Task.checkCancellation()
            let attachmentContents = try await contextCompressionAttachmentContents(
                for: message,
                compressionModel: compressionModel,
                sourceSessionID: sourceSessionID,
                cache: &attachmentCache
            )
            let prepared = ContextCompressionSourceMessage(
                message: message,
                attachmentContents: attachmentContents
            )
            if !prepared.semanticContent.isEmpty {
                preparedMessages.append(prepared)
            }
        }
        return preparedMessages
    }

    private func contextCompressionAttachmentContents(
        for message: ChatMessage,
        compressionModel: RunnableModel,
        sourceSessionID: UUID,
        cache: inout [String: ContextCompressionAttachmentContent?]
    ) async throws -> [ContextCompressionAttachmentContent] {
        var contents: [ContextCompressionAttachmentContent] = []

        func collect(
            _ identifier: String,
            kind: ContextCompressionAttachmentKind,
            load: () async throws -> String?
        ) async throws {
            try Task.checkCancellation()
            // 同名文件可以来自不同的存储目录。失败也只尝试一次，避免重复请求识别模型。
            let key = "\(kind.rawValue):\(identifier)"
            if let cached = cache[key] {
                if let cached { contents.append(cached) }
                return
            }
            let text: String?
            do {
                text = try await load()
            } catch {
                try Task.checkCancellation()
                if isCancellationError(error) { throw error }
                text = nil
            }
            try Task.checkCancellation()
            let result = text.map {
                ContextCompressionAttachmentContent(identifier: identifier, kind: kind, content: $0)
            }
            cache.updateValue(result, forKey: key)
            if let result { contents.append(result) }
        }

        // 独立语音消息的正文就是已保存的转写，避免重复上传录音和重复注入转写文本。
        let hasTranscript = ChatMessageAtomicContentSupport.isStandaloneUserAudio(message)
            && ChatMessageAtomicContentSupport.hasSubstantiveContent(message.content)
        if let audioFileName = message.audioFileName, !audioFileName.isEmpty, !hasTranscript {
            try await collect(audioFileName, kind: .audio) {
                guard let speechModel = self.resolveSelectedSpeechModel(),
                      let audioData = await Task.detached(priority: .utility, operation: {
                          Persistence.loadAudio(fileName: audioFileName)
                      }).value else { return nil }
                let fileExtension = (audioFileName as NSString).pathExtension.lowercased()
                return try await self.transcribeAudio(
                    using: speechModel,
                    audioData: audioData,
                    fileName: audioFileName,
                    mimeType: "audio/\(fileExtension.isEmpty ? "m4a" : fileExtension)"
                )
            }
        }

        for imageFileName in message.modelVisibleImageFileNames {
            try await collect(imageFileName, kind: .image) {
                guard let imageData = await Task.detached(priority: .utility, operation: {
                    Persistence.loadImage(fileName: imageFileName)
                }).value,
                let visionModel = self.contextCompressionVisionModel(preferred: compressionModel) else { return nil }
                let fileExtension = (imageFileName as NSString).pathExtension.lowercased()
                let mimeType = fileExtension == "png" ? "image/png" : "image/jpeg"
                let attachment = ImageAttachment(
                    data: imageData,
                    mimeType: mimeType,
                    fileName: imageFileName
                )
                let promptMessage = ChatMessage(
                    role: .user,
                    content: BuiltInPromptStore.render(.contextCompressionImageDescription)
                )
                return try await self.generateDetachedChatCompletion(
                    messages: [promptMessage],
                    temperature: 0,
                    runnableModel: visionModel,
                    requestSource: .contextCompression,
                    sessionID: sourceSessionID,
                    imageAttachments: [promptMessage.id: [attachment]]
                )
            }
        }

        for fileName in message.fileFileNames ?? [] {
            if VideoAttachmentSupport.isVideo(fileName: fileName) {
                if let saved = message.videoAnalysisResult(for: fileName) {
                    contents.append(ContextCompressionAttachmentContent(
                        identifier: fileName, kind: .video, content: saved.content
                    ))
                    continue
                }
                try await collect(fileName, kind: .video) {
                    let enabled = await MainActor.run {
                        AppConfigStore.shared.enableVideoAnalysisForNonNativeModels
                    }
                    guard enabled else { return nil }
                    return try await self.analyzeStoredVideo(fileName: fileName, sessionID: sourceSessionID).content
                }
                continue
            }

            try await collect(fileName, kind: .file) {
                try await Task.detached(priority: .utility) { () throws -> String? in
                    guard let data = Persistence.loadFile(fileName: fileName) else { return nil }
                    let attachment = FileAttachment(
                        data: data,
                        mimeType: "application/octet-stream",
                        fileName: fileName
                    )
                    return try FileAttachmentTextExtractor()
                        .extractTextPreservingLayout(from: attachment)
                }.value
            }
        }
        return contents
    }

    private func contextCompressionSourceMessagesSnapshot(
        for sessionID: UUID
    ) async -> [ChatMessage] {
        if currentSessionSubject.value?.id == sessionID {
            return messagesForSessionSubject.value
        }
        if let cachedMessages = runtimeMessagesSnapshot(for: sessionID) {
            return cachedMessages
        }
        return await Task.detached(priority: .userInitiated) {
            Persistence.loadMessages(for: sessionID)
        }.value
    }

    private func contextCompressionVisionModel(preferred: RunnableModel) -> RunnableModel? {
        let candidates = [preferred] + activatedOCRModels
        return candidates.first {
            $0.model.supportsVisionInput
                && !LocalModelProviderBridge.isLocalRunnableModel($0)
        }
    }

    private func generateContextCompressionSummary(
        plan: ContextCompressionPlan,
        options: ContextCompressionOptions,
        compressionModel: RunnableModel,
        sourceSessionID: UUID,
        progress: @escaping @MainActor @Sendable (ContextCompressionProgress) -> Void
    ) async throws -> String {
        guard !plan.summaryMessages.isEmpty else {
            return NSLocalizedString("较早历史无需摘要；最近对话已按原文保留。", comment: "Continuation context with retained messages only")
        }

        try Task.checkCancellation()
        await progress(ContextCompressionProgress(phase: .summarizing))
        return try await generateContextCompressionCompletion(
            userPrompt: ContextCompressionPromptBuilder.summaryUserPrompt(
                plan.summaryMessages,
                focusInstruction: options.focusInstruction
            ),
            compressionModel: compressionModel,
            sourceSessionID: sourceSessionID
        )
    }

    private func generateContextCompressionCompletion(
        userPrompt: String,
        compressionModel: RunnableModel,
        sourceSessionID: UUID
    ) async throws -> String {
        let summary = try await generateDetachedChatCompletion(
            systemPrompt: ContextCompressionPromptBuilder.systemPrompt,
            userPrompt: userPrompt,
            temperature: 0.2,
            runnableModel: compressionModel,
            requestSource: .contextCompression,
            sessionID: sourceSessionID
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !summary.isEmpty else {
            throw ContextCompressionError.emptySummary
        }
        return summary
    }

}
