// ============================================================================
// ChatServiceRewriteFlow.swift
// ============================================================================
// ETOS LLM Studio
//
// 负责 ChatService 的单条助手回复重写请求与版本写回。
// ============================================================================

import Foundation
import Combine
import os.log

extension ChatService {
    public enum MessageRewriteError: LocalizedError {
        case currentSessionMissing
        case messageNotFound
        case unsupportedMessageRole
        case emptyInstruction
        case emptyOriginalContent
        case emptyRewriteResult
        case selectionOutdated

        public var errorDescription: String? {
            switch self {
            case .currentSessionMissing:
                return NSLocalizedString("当前没有可用会话，无法重写消息。", comment: "Rewrite message error")
            case .messageNotFound:
                return NSLocalizedString("找不到要重写的消息。", comment: "Rewrite message error")
            case .unsupportedMessageRole:
                return NSLocalizedString("只能重写 AI 回复。", comment: "Rewrite message error")
            case .emptyInstruction:
                return NSLocalizedString("请填写重写要求。", comment: "Rewrite message error")
            case .emptyOriginalContent:
                return NSLocalizedString("这条回复没有可重写的正文。", comment: "Rewrite message error")
            case .emptyRewriteResult:
                return NSLocalizedString("AI 返回了空内容，请调整重写要求后重试。", comment: "Rewrite message error")
            case .selectionOutdated:
                return NSLocalizedString("原回复已发生变化，请重新选择要重写的文字。", comment: "Partial rewrite stale selection error")
            }
        }
    }

    public func rewriteMessage(
        _ message: ChatMessage,
        instruction: String,
        aiTemperature: Double,
        sessionID: UUID? = nil,
        referenceVersions: [MessageRewriteReferenceVersion] = [],
        selectionTarget: MessageRewriteSelectionTarget? = nil,
        runnableModel: RunnableModel? = nil,
        expectedMessage: ChatMessage? = nil
    ) async throws {
        guard CloudOverwriteAccess.shared.admitMutation() else { throw CancellationError() }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        // 初始化和取消旧请求都会挂起，先固定用户提交时的来源与模型。
        let requestedSessionID = sessionID ?? currentSessionSubject.value?.id
        let requestedModel = runnableModel ?? detachedChatCompletionFallbackModel()
        await waitForInitialPersistenceStateIfNeeded()
        try Task.checkCancellation()

        let trimmedInstruction = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedInstruction.isEmpty else {
            throw MessageRewriteError.emptyInstruction
        }

        let resolvedSessionID: UUID
        if let sessionID = requestedSessionID {
            resolvedSessionID = sessionID
        } else if let currentSessionID = currentSessionSubject.value?.id {
            resolvedSessionID = currentSessionID
        } else {
            throw MessageRewriteError.currentSessionMissing
        }

        guard message.role == .assistant else {
            throw MessageRewriteError.unsupportedMessageRole
        }

        let messages = messagesSnapshot(for: resolvedSessionID)
        guard let messageIndex = messages.firstIndex(where: { $0.id == message.id }) else {
            throw MessageRewriteError.messageNotFound
        }

        let originalMessage = messages[messageIndex]
        if let expectedMessage, originalMessage != expectedMessage { throw MessageToolCallEditingError.messageChanged }
        guard !originalMessage.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MessageRewriteError.emptyOriginalContent
        }

        guard let targetModel = requestedModel ?? detachedChatCompletionFallbackModel() else { throw DetachedCompletionError.noAvailableModel }
        await cancelRequest(for: resolvedSessionID)
        try Task.checkCancellation()

        var updatedMessages = messagesSnapshot(for: resolvedSessionID)
        guard let refreshedMessageIndex = updatedMessages.firstIndex(where: { $0.id == message.id }) else {
            throw MessageRewriteError.messageNotFound
        }
        let refreshedMessage = updatedMessages[refreshedMessageIndex]
        if let expectedMessage, refreshedMessage != expectedMessage { throw MessageToolCallEditingError.messageChanged }
        guard refreshedMessage.role == .assistant else {
            throw MessageRewriteError.unsupportedMessageRole
        }
        let originalContent = refreshedMessage.content
        guard !originalContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MessageRewriteError.emptyOriginalContent
        }
        if let selectionTarget,
           selectionTarget.replacingSelection(
                in: originalContent,
                with: selectionTarget.sourceText
           ) == nil {
            throw MessageRewriteError.selectionOutdated
        }

        let attemptMetadata = prepareRewriteAttemptMetadata(
            in: &updatedMessages,
            targetIndex: refreshedMessageIndex
        )

        var loadingMessage = ChatMessage(
            role: .assistant,
            content: "",
            requestedAt: Date(),
            responseGroupID: attemptMetadata.groupID,
            responseAttemptID: attemptMetadata.attemptID,
            responseAttemptIndex: attemptMetadata.attemptIndex,
            selectedResponseAttemptID: attemptMetadata.attemptID
        )
        loadingMessage.modelReference = refreshedMessage.modelReference
        loadingMessage.costEstimate = refreshedMessage.costEstimate
        loadingMessage.sentSystemPromptSnapshot = BuiltInPromptStore.render(
            selectionTarget == nil ? .messageRewriteSystem : .messagePartialRewriteSystem
        )

        let loadingMessageID = loadingMessage.id
        let loadingRequestedAt = loadingMessage.requestedAt

        let requestToken = UUID()
        guard setRequestContext(
            RequestExecutionContext(
                token: requestToken,
                task: nil,
                loadingMessageID: loadingMessageID,
                imageGenerationContext: nil
            ),
            for: resolvedSessionID
        ) else { throw CancellationError() }

        let insertionIndex = rewriteInsertionIndex(
            in: updatedMessages,
            targetIndex: refreshedMessageIndex,
            attemptID: refreshedMessage.responseAttemptID
        )
        updatedMessages.insert(loadingMessage, at: insertionIndex)
        persistAndPublishMessages(updatedMessages, for: resolvedSessionID)
        emitSessionRequestStatus(.started, sessionID: resolvedSessionID)

        let requestTask = Task<Void, Error> { [weak self] in
            guard let self else { return }
            try Task.checkCancellation()
            await self.prepareThinkingSweepAppearance(
                for: targetModel, messageID: loadingMessageID, sessionID: resolvedSessionID
            )
            let sanitizedContent: String
            if let selectionTarget {
                let replacement = try await self.generatePartialRewriteReplacement(
                    originalContent: originalContent,
                    selectionTarget: selectionTarget,
                    instruction: trimmedInstruction,
                    aiTemperature: aiTemperature,
                    sessionID: resolvedSessionID,
                    runnableModel: targetModel
                ).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !replacement.isEmpty else {
                    throw MessageRewriteError.emptyRewriteResult
                }
                guard let reconstructed = selectionTarget.replacingSelection(
                    in: originalContent,
                    with: replacement
                ) else {
                    throw MessageRewriteError.selectionOutdated
                }
                sanitizedContent = reconstructed
            } else {
                let rewrittenContent = try await self.generateRewriteContent(
                    originalContent: originalContent.trimmingCharacters(in: .whitespacesAndNewlines),
                    instruction: trimmedInstruction,
                    referenceVersions: referenceVersions,
                    aiTemperature: aiTemperature,
                    sessionID: resolvedSessionID,
                    runnableModel: targetModel
                )
                sanitizedContent = rewrittenContent.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !sanitizedContent.isEmpty else {
                    throw MessageRewriteError.emptyRewriteResult
                }
            }
            try Task.checkCancellation()
            let modelReference = MessageModelReference(
                providerID: targetModel.provider.id,
                providerName: targetModel.provider.name,
                modelUUID: targetModel.model.id,
                modelName: targetModel.model.modelName,
                modelDisplayName: targetModel.model.displayName
            )
            var rewrittenMessage = ChatMessage(
                role: .assistant,
                content: sanitizedContent,
                requestedAt: loadingRequestedAt,
                responseGroupID: attemptMetadata.groupID,
                responseAttemptID: attemptMetadata.attemptID,
                responseAttemptIndex: attemptMetadata.attemptIndex,
                selectedResponseAttemptID: attemptMetadata.attemptID
            )
            rewrittenMessage.modelReference = modelReference
            await self.applyRewriteResult(
                rewrittenMessage,
                loadingMessageID: loadingMessageID,
                sessionID: resolvedSessionID
            )
        }
        updateRequestTask(requestTask, for: resolvedSessionID, token: requestToken)

        defer {
            clearRequestContextIfNeeded(for: resolvedSessionID, token: requestToken)
        }

        do {
            // 外层编辑器/窗口取消后，也必须等待真正的网络任务退出再清理占位版本。
            try await withTaskCancellationHandler { try await requestTask.value } onCancel: { requestTask.cancel() }
            emitSessionRequestStatus(.finished, sessionID: resolvedSessionID)
        } catch {
            if isCancellationError(error) {
                await removeMessage(withID: loadingMessageID, in: resolvedSessionID)
                if self.loadingMessageID(for: resolvedSessionID) == loadingMessageID {
                    emitSessionRequestStatus(.cancelled, sessionID: resolvedSessionID)
                }
                throw CancellationError()
            }
            await removeMessage(withID: loadingMessageID, in: resolvedSessionID)
            emitSessionRequestStatus(.error, sessionID: resolvedSessionID)
            throw error
        }
    }

    private func generateRewriteContent(
        originalContent: String,
        instruction: String,
        referenceVersions: [MessageRewriteReferenceVersion],
        aiTemperature: Double,
        sessionID: UUID,
        runnableModel: RunnableModel?
    ) async throws -> String {
        let systemPrompt = BuiltInPromptStore.render(.messageRewriteSystem)
        let userPrompt: String
        let referenceVersionBlock = makeReferenceVersionPromptBlock(referenceVersions)
        if referenceVersionBlock.isEmpty {
            userPrompt = BuiltInPromptStore.render(
                .messageRewriteUser,
                variables: [
                    "instruction": markdownSeparatedContent(instruction),
                    "original": originalContent
                ]
            )
        } else {
            userPrompt = BuiltInPromptStore.render(
                .messageRewriteUserWithReferences,
                variables: [
                    "instruction": markdownSeparatedContent(instruction),
                    "reference_versions": markdownSeparatedContent(referenceVersionBlock),
                    "original": originalContent
                ]
            )
        }

        return try await generateDetachedChatCompletion(
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            temperature: aiTemperature,
            runnableModel: runnableModel,
            requestSource: .messageRewrite,
            sessionID: sessionID
        )
    }

    private func generatePartialRewriteReplacement(
        originalContent: String,
        selectionTarget: MessageRewriteSelectionTarget,
        instruction: String,
        aiTemperature: Double,
        sessionID: UUID,
        runnableModel: RunnableModel?
    ) async throws -> String {
        let systemPrompt = BuiltInPromptStore.render(.messagePartialRewriteSystem)
        let userPrompt = BuiltInPromptStore.render(
            .messagePartialRewriteUser,
            variables: [
                "instruction": instruction,
                "selection": selectionTarget.sourceText,
                "original": originalContent
            ]
        )

        return try await generateDetachedChatCompletion(
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            temperature: aiTemperature,
            runnableModel: runnableModel,
            requestSource: .messageRewrite,
            sessionID: sessionID
        )
    }

    private func markdownSeparatedContent(_ content: String) -> String {
        "\(content)\n\n---"
    }

    private func makeReferenceVersionPromptBlock(
        _ referenceVersions: [MessageRewriteReferenceVersion]
    ) -> String {
        referenceVersions
            .sorted { $0.versionNumber < $1.versionNumber }
            .map { version in
                String(
                    format: NSLocalizedString("版本 %d：\n%@", comment: "Message rewrite reference version prompt item"),
                    version.versionNumber,
                    version.content
                )
            }
            .joined(separator: "\n\n")
    }

    private func prepareRewriteAttemptMetadata(
        in messages: inout [ChatMessage],
        targetIndex: Int
    ) -> ResponseAttemptMetadata {
        if let groupID = messages[targetIndex].responseGroupID {
            return prepareRewriteAttemptMetadataForExistingGroup(
                groupID: groupID,
                in: &messages
            )
        }

        let groupID = previousUserMessageID(before: targetIndex, in: messages) ?? messages[targetIndex].id
        let legacyAttemptID = UUID()
        messages[targetIndex].responseGroupID = groupID
        messages[targetIndex].responseAttemptID = legacyAttemptID
        messages[targetIndex].responseAttemptIndex = 0
        messages[targetIndex].selectedResponseAttemptID = legacyAttemptID
        if let anchorIndex = messages.firstIndex(where: { $0.id == groupID && $0.role == .user }) {
            messages[anchorIndex].selectedResponseAttemptID = legacyAttemptID
        }

        return ResponseAttemptMetadata(
            groupID: groupID,
            attemptID: UUID(),
            attemptIndex: 1
        )
    }

    private func prepareRewriteAttemptMetadataForExistingGroup(
        groupID: UUID,
        in messages: inout [ChatMessage]
    ) -> ResponseAttemptMetadata {
        let attempts = ChatResponseAttemptSupport.orderedAttemptIDs(for: groupID, in: messages)
        let nextAttemptIndex = messages
            .filter { $0.responseGroupID == groupID }
            .compactMap(\.responseAttemptIndex)
            .max()
            .map { $0 + 1 } ?? attempts.count
        let newAttempt = ResponseAttemptMetadata(
            groupID: groupID,
            attemptID: UUID(),
            attemptIndex: nextAttemptIndex
        )
        if let anchorIndex = messages.firstIndex(where: { $0.id == groupID && $0.role == .user }) {
            messages[anchorIndex].selectedResponseAttemptID = newAttempt.attemptID
        }
        for index in messages.indices where messages[index].responseGroupID == groupID {
            messages[index].selectedResponseAttemptID = newAttempt.attemptID
        }
        return newAttempt
    }

    private func previousUserMessageID(before targetIndex: Int, in messages: [ChatMessage]) -> UUID? {
        guard targetIndex > messages.startIndex else { return nil }
        return messages[..<targetIndex].last(where: { $0.role == .user })?.id
    }

    private func rewriteInsertionIndex(
        in messages: [ChatMessage],
        targetIndex: Int,
        attemptID: UUID?
    ) -> Int {
        if let attemptID,
           let lastAttemptIndex = messages.lastIndex(where: { $0.responseAttemptID == attemptID }) {
            return messages.index(after: lastAttemptIndex)
        }
        return messages.index(after: targetIndex)
    }

    private func applyRewriteResult(
        _ rewrittenMessage: ChatMessage,
        loadingMessageID: UUID,
        sessionID: UUID
    ) async {
        let messageRegexRules = MessageRegexRuleStore.currentRules()
        let rewrittenMessage = messageRegexRules.isEmpty
            ? rewrittenMessage
            : applyMessageRegexRules(to: rewrittenMessage, rules: messageRegexRules, mode: .persist)
        guard let existingMessage = messagesSnapshot(for: sessionID).first(where: { $0.id == loadingMessageID }) else { return }
        let updatedMessage = ChatMessage(
            id: loadingMessageID,
            role: .assistant,
            content: rewrittenMessage.content,
            requestedAt: existingMessage.requestedAt ?? rewrittenMessage.requestedAt,
            reasoningContent: nil,
            reasoningProviderSpecificFields: nil,
            toolCalls: nil,
            toolCallsPlacement: nil,
            tokenUsage: rewrittenMessage.tokenUsage ?? existingMessage.tokenUsage,
            modelReference: rewrittenMessage.modelReference ?? existingMessage.modelReference,
            costEstimate: rewrittenMessage.costEstimate ?? existingMessage.costEstimate,
            sentSystemPromptSnapshot: existingMessage.sentSystemPromptSnapshot,
            responseMetrics: rewrittenMessage.responseMetrics ?? existingMessage.responseMetrics,
            responseGroupID: rewrittenMessage.responseGroupID,
            responseAttemptID: rewrittenMessage.responseAttemptID,
            responseAttemptIndex: rewrittenMessage.responseAttemptIndex,
            selectedResponseAttemptID: rewrittenMessage.selectedResponseAttemptID
        )
        do {
            _ = try await upsertConversationMessage(updatedMessage, to: sessionID)
        } catch {
            logger.error("原子保存消息重写结果失败：\(error.localizedDescription)")
            return
        }
        logger.info("已完成消息重写并保存为新版本: \(loadingMessageID.uuidString)")
    }
}
