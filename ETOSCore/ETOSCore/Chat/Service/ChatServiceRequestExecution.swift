// ============================================================================
// ChatServiceRequestExecution.swift
// ============================================================================
// ETOS LLM Studio
//
// 负责 ChatService 的聊天请求组装、附件预处理、OCR 降级与请求分发。
// ============================================================================

import Foundation
import Combine
import os.log
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif

extension ChatService {
    /// 在请求真正进入本地或远程执行器前，将当次发送的全部 system 消息保存到对应回复。
    func persistSentSystemPromptSnapshot(
        from messagesToSend: [ChatMessage],
        loadingMessageID: UUID,
        sessionID: UUID
    ) async {
        let snapshot = messagesToSend
            .filter { $0.role == .system }
            .map(\.content)
            .joined(separator: "\n\n")
        guard var loadingMessage = messagesSnapshot(for: sessionID).first(where: { $0.id == loadingMessageID }) else {
            logger.warning("无法记录系统提示词快照：未找到回复占位消息 \(loadingMessageID)。")
            return
        }
        loadingMessage.sentSystemPromptSnapshot = snapshot
        do {
            _ = try await upsertConversationMessage(loadingMessage, to: sessionID)
        } catch {
            logger.error("原子保存系统提示词快照失败：\(error.localizedDescription)")
        }
    }

    func openAIReasoningContentEchoModeControlValue() async -> String {
        await MainActor.run {
            ReasoningContentEchoMode.normalized(AppConfigStore.shared.reasoningContentEchoMode).rawValue
        }
    }

    func executeMessageRequest(
        messages: [ChatMessage],
        loadingMessageID: UUID,
        currentSessionID: UUID,
        userMessage: ChatMessage?,
        wasTemporarySession: Bool,
        aiTemperature: Double,
        aiTopP: Double,
        systemPrompt: String,
        maxChatHistory: Int,
        enableStreaming: Bool,
        enhancedPrompt: String?,
        tools: [InternalToolDefinition]?,
        localAgentPrompt: String?,
        enableMemory: Bool,
        enableMemoryWrite: Bool,
        enableMemoryActiveRetrieval: Bool,
        includeSystemTime: Bool,
        systemTimeInjectionPosition: SystemTimeInjectionPosition,
        enablePeriodicTimeLandmark: Bool,
        periodicTimeLandmarkIntervalMinutes: Int,
        enableResponseSpeedMetrics: Bool,
        currentAudioAttachment: AudioAttachment?,
        currentImageAttachments: [ImageAttachment],
        currentFileAttachments: [FileAttachment],
        assistantPrefill: ChatMessage? = nil
    ) async {
        let currentSessionSnapshot = currentSessionSubject.value
        let sessionForRequest = currentSessionSnapshot?.id == currentSessionID
            ? currentSessionSnapshot
            : conversationSession(withID: currentSessionID)
        let resolvedEnhancedPrompt = sessionForRequest?.enhancedPrompt ?? enhancedPrompt
        let linkedConversations = await Task.detached(priority: .utility) {
            Persistence.loadLinkedConversationContacts(sourceSessionID: currentSessionID)
        }.value
        let continuationMessages: [ChatMessage]
        do {
            continuationMessages = try await Task.detached(priority: .userInitiated) {
                try Persistence.loadConversationContinuationContext(for: currentSessionID)
            }.value.map(ContextCompressionPromptBuilder.continuationRequestMessages) ?? []
        } catch {
            addErrorMessage(
                String(
                    format: NSLocalizedString("错误: 无法读取续聊上下文：%@", comment: "Continuation context load error"),
                    error.localizedDescription
                ),
                sessionID: currentSessionID
            )
            emitSessionRequestStatus(.error, sessionID: currentSessionID)
            return
        }
        let preparedRequestMessages = preparedMessagesForRequest(
            from: messages,
            loadingMessageID: loadingMessageID,
            session: sessionForRequest
        )
        let sessionPreferredModel = sessionForRequest?.preferredModelIdentifier.flatMap { identifier in
            activatedConversationModels.first(where: { $0.id == identifier })
        }
        let runConfiguredModelIdentifier = conversationRunIDs(for: currentSessionID).flatMap { runIDs in
            Persistence.loadConversationRun(id: runIDs.runID)?.requestConfiguration.modelIdentifier
        }
        let runConfiguredModel = runConfiguredModelIdentifier.flatMap { identifier in
            activatedConversationModels.first(where: { $0.id == identifier })
                ?? selectedModelSubject.value.flatMap { $0.id == identifier ? $0 : nil }
        }
        if runConfiguredModelIdentifier != nil, runConfiguredModel == nil {
            addErrorMessage(
                NSLocalizedString("错误: 没有选中的可用模型。请在设置中激活一个模型。", comment: "No active model error"),
                sessionID: currentSessionID
            )
            emitSessionRequestStatus(.error, sessionID: currentSessionID)
            return
        }
        guard let runnableModel = runConfiguredModel ?? sessionPreferredModel ?? selectedModelSubject.value else {
            addErrorMessage(
                NSLocalizedString("错误: 没有选中的可用模型。请在设置中激活一个模型。", comment: "No active model error"),
                sessionID: currentSessionID
            )
            emitSessionRequestStatus(.error, sessionID: currentSessionID)
            return
        }

        let usesRainbowThinkingSweep = await prepareThinkingSweepAppearance(
            for: runnableModel, messageID: loadingMessageID, sessionID: currentSessionID
        )

        // 先按实际模型展开发送副本，并保护字面宏，再交给角色与脚本模板处理。
        let requestStartedAt = Date()
        let activeCharacterID = messages.first { $0.id == loadingMessageID }?.roleplayCharacterID
        let promptMacroRequest = await PromptMacroRenderer.render(
            PromptMacroTemplates(
                global: sessionForRequest?.isGlobalSystemPromptIsolationActive == true ? nil : systemPrompt,
                conversation: sessionForRequest?.systemPrompt,
                topic: sessionForRequest?.topicPrompt,
                enhanced: resolvedEnhancedPrompt
            ),
            model: runnableModel,
            sessionID: currentSessionID,
            session: sessionForRequest,
            messages: preparedRequestMessages,
            now: requestStartedAt,
            roleplayStore: roleplayStore,
            activeCharacterID: activeCharacterID
        )
        let promptTemplates = promptMacroRequest.templates
        var resolvedRoleplay = RoleplayRuntime.resolve(
            sessionID: currentSessionID,
            messages: promptMacroRequest.messages,
            store: roleplayStore,
            activeCharacterID: activeCharacterID
        )
        var requestMessages = promptMacroRequest.messages
        if var resolved = resolvedRoleplay {
            requestMessages = RoleplayRuntime.transformedRequestMessages(
                promptMacroRequest.messages,
                resolved: &resolved
            )
            if resolved.variables != roleplayStore.variableSnapshot(sessionID: currentSessionID) {
                roleplayStore.saveVariableSnapshot(resolved.variables, sessionID: currentSessionID)
            }
            resolvedRoleplay = resolved
        }
        let helperScriptIDs = resolvedRoleplay.map { resolved -> [UUID] in
            guard resolved.binding.helperScriptsEnabled else { return [] }
            return resolved.characters.flatMap { character in
                character.helperScripts.filter(\.enabled).map(\.id)
            }
        } ?? []
        if !helperScriptIDs.isEmpty {
            for index in requestMessages.indices where requestMessages[index].content.contains("{{") {
                requestMessages[index].content = await RoleplayMacroExpansionBridge.shared.expand(
                    requestMessages[index].content,
                    sessionID: currentSessionID,
                    scriptIDs: helperScriptIDs
                )
            }
        }

        var memories: [MemoryItem] = []
        if enableMemory {
            let topK = resolvedMemoryTopK()
            if topK == 0 {
                memories = await self.memoryManager.getActiveMemories()
            } else {
                // 检索使用可读文本，字面宏的临时保护标记只留在模板处理链路内。
                let messagesBeforeMemoryQuery = requestMessages
                let memoryQueryMessages = await Task.detached(priority: .userInitiated) {
                    promptMacroRequest.restoringLiterals(in: messagesBeforeMemoryQuery)
                }.value
                let queryText = buildMemoryQueryContext(from: memoryQueryMessages, fallbackUserMessage: userMessage)
                let queryImages = await memoryQueryImageAttachments(
                    currentImages: currentImageAttachments,
                    currentFiles: currentFileAttachments
                )
                if queryText != nil || !queryImages.isEmpty {
                    memories = await self.memoryManager.searchMemoriesHybrid(
                        query: queryText ?? "",
                        imageAttachments: queryImages,
                        topK: topK
                    )
                }
            }
            if !memories.isEmpty {
                logger.info("已检索到 \(memories.count) 条相关记忆。")
            }
        }

        let isMemoryIsolationActive = sessionForRequest?.isMemoryContextIsolationActive ?? false
        let conversationMemoryEnabled = enableMemory && isConversationMemoryEnabled() && !isMemoryIsolationActive
        let recentConversationSummaries: [ConversationSessionSummary]
        let conversationUserProfile: ConversationUserProfile?
        if conversationMemoryEnabled {
            await deduplicateConversationUserProfileIfNeeded(sessionID: currentSessionID)
            recentConversationSummaries = ConversationMemoryManager.loadRecentSessionSummaries(
                limit: resolvedConversationMemoryRecentLimit(),
                excludingSessionID: currentSessionID
            )
            conversationUserProfile = ConversationMemoryManager.loadUserProfile()
        } else {
            recentConversationSummaries = []
            conversationUserProfile = nil
        }

        let effectiveStreaming = resolvedRequestStreamingEnabled(
            preference: enableStreaming,
            overrides: runnableModel.effectiveOverrideParameters
        )

        let modelReference = MessageModelReference(
            providerID: runnableModel.provider.id,
            providerName: runnableModel.provider.name,
            modelUUID: runnableModel.model.id,
            modelName: runnableModel.model.modelName,
            modelDisplayName: runnableModel.model.displayName
        )
        let requestLogContext = RequestLogContext(
            requestID: UUID(),
            sessionID: currentSessionID,
            providerID: runnableModel.provider.id,
            providerName: runnableModel.provider.name,
            modelID: runnableModel.model.modelName,
            requestSource: .chat,
            isStreaming: effectiveStreaming,
            requestedAt: requestStartedAt,
            modelReference: modelReference,
            modelPricing: runnableModel.model.pricing
        )

        var boundWorldbookIDs = sessionForRequest?.lorebookIDs ?? []
        if let resolvedRoleplay {
            boundWorldbookIDs.append(contentsOf: resolvedRoleplay.worldbookIDs)
        }
        var seenWorldbookIDs = Set<UUID>()
        boundWorldbookIDs = boundWorldbookIDs.filter { seenWorldbookIDs.insert($0).inserted }
        var boundWorldbooks = worldbookStore.resolveWorldbooks(ids: boundWorldbookIDs)
        if let resolvedRoleplay {
            boundWorldbooks = RoleplayRuntime.resolvedWorldbooks(boundWorldbooks, session: resolvedRoleplay)
        }
        var promptTemplateMacroContext = resolvedRoleplay?.macroContext ?? RoleplayMacroContext(
            variables: roleplayStore.variableSnapshot(sessionID: currentSessionID),
            lastMessage: requestMessages.last?.content ?? "",
            lastUserMessage: requestMessages.last(where: { $0.role == .user })?.content ?? "",
            lastCharacterMessage: requestMessages.last(where: { $0.role == .assistant })?.content ?? "",
            messageCount: requestMessages.count,
            chatSeed: currentSessionID.uuidString
        )
        boundWorldbooks = await RoleplayPromptTemplateRenderer.preprocessWorldbooks(
            boundWorldbooks,
            messages: requestMessages,
            regexRules: resolvedRoleplay?.regexRules ?? [],
            macroContext: &promptTemplateMacroContext
        )
        let messagesForWorldbookScan = requestMessages
        // 关键词扫描复用本轮提示词宏快照；只还原扫描副本，后续模板链路仍保留字面宏保护。
        let worldbookScanInput = await Task.detached(priority: .userInitiated) {
            (
                messages: promptMacroRequest.restoringLiterals(in: messagesForWorldbookScan),
                topic: promptTemplates.topic.map { promptMacroRequest.restoringLiterals(in: $0) },
                enhanced: promptTemplates.enhanced.map { promptMacroRequest.restoringLiterals(in: $0) }
            )
        }.value
        var worldbookResult = await worldbookEngine.evaluateAsync(
            .init(
                sessionID: currentSessionID,
                worldbooks: boundWorldbooks,
                messages: worldbookScanInput.messages,
                topicPrompt: worldbookScanInput.topic,
                enhancedPrompt: worldbookScanInput.enhanced,
                personaDescription: resolvedRoleplay?.persona?.description,
                characterDescription: resolvedRoleplay?.cardField(\.description, name: "Description"),
                characterPersonality: resolvedRoleplay?.cardField(\.personality, name: "Personality"),
                characterDepthPrompt: resolvedRoleplay?.macroContext.character?.depthPrompt.prompt,
                scenario: resolvedRoleplay.map { $0.cardField(\.scenario, name: "Scenario", override: $0.binding.groupSettings.scenarioOverride) },
                creatorNotes: resolvedRoleplay?.macroContext.character?.creatorNotes
            )
        )
        worldbookResult = await RoleplayPromptTemplateRenderer.renderWorldbookEvaluation(
            worldbookResult,
            worldbooks: boundWorldbooks,
            chatHistory: requestMessages,
            regexRules: resolvedRoleplay?.regexRules ?? [],
            macroContext: &promptTemplateMacroContext
        )

        var messagesToSend: [ChatMessage] = []
        let includesConversationTools = runnableModel.model.supportsToolCalling
            && (tools?.contains { ConversationToolDefinitions.containsExposedName($0.name) } == true)
        let includesLocalLinuxInstructions = shouldIncludeLocalLinuxInstructions(
            tools: tools,
            modelSupportsToolCalling: runnableModel.model.supportsToolCalling,
            localLinuxToolsEnabled: activeRequestIncludesLocalLinuxTools(sessionID: currentSessionID)
        )
        var finalSystemPrompt = buildFinalSystemPrompt(
            global: promptTemplates.global,
            conversationSystem: promptTemplates.conversation,
            topic: promptTemplates.topic,
            includeConversationRuntime: includesConversationTools,
            linkedConversations: linkedConversations,
            memories: memories,
            recentConversationSummaries: recentConversationSummaries,
            conversationProfile: conversationUserProfile,
            includeSystemTime: includeSystemTime && systemTimeInjectionPosition == .front,
            worldbookBefore: worldbookResult.before,
            worldbookAfter: worldbookResult.after,
            worldbookANTop: worldbookResult.anTop,
            worldbookANBottom: worldbookResult.anBottom,
            roleplayPrompt: resolvedRoleplay.map(RoleplayRuntime.roleplaySystemPrompt),
            includeLocalLinuxInstructions: includesLocalLinuxInstructions,
            localAgentPrompt: localAgentPrompt
        )
        if !helperScriptIDs.isEmpty, finalSystemPrompt.contains("{{") {
            finalSystemPrompt = await RoleplayMacroExpansionBridge.shared.expand(
                finalSystemPrompt,
                sessionID: currentSessionID,
                scriptIDs: helperScriptIDs
            )
        }

        if !finalSystemPrompt.isEmpty {
            messagesToSend.append(ChatMessage(role: .system, content: finalSystemPrompt))
        }

        var chatHistory = requestMessages
        if maxChatHistory > 0 && chatHistory.count > maxChatHistory {
            chatHistory = limitedChatHistory(chatHistory, maxMessages: maxChatHistory)
        }

        if enablePeriodicTimeLandmark {
            chatHistory = injectPeriodicTimeLandmarkIfNeeded(
                into: chatHistory,
                sessionID: currentSessionID,
                now: Date(),
                intervalMinutes: periodicTimeLandmarkIntervalMinutes
            )
        } else {
            periodicTimeLandmarkLastInjectedAtBySessionID.removeValue(forKey: currentSessionID)
        }

        if !worldbookResult.atDepth.isEmpty {
            chatHistory = injectAtDepthMessages(worldbookResult.atDepth, into: chatHistory)
        }

        let emTopMessages = makeWorldbookRoleMessages(worldbookResult.emTop, tag: "worldbook_em_top")
        let emBottomMessages = makeWorldbookRoleMessages(worldbookResult.emBottom, tag: "worldbook_em_bottom")

        messagesToSend.append(contentsOf: emTopMessages)
        messagesToSend.append(contentsOf: resolvedRoleplay.map { session in
            RoleplayRuntime.insertingCardPrompts(in: chatHistory, session: session) { self.findSafeInsertIndex($0, in: chatHistory) }
        } ?? chatHistory)
        messagesToSend.append(contentsOf: emBottomMessages)

        if let resolvedRoleplay,
           let postHistoryPrompt = RoleplayRuntime.postHistoryPrompt(resolvedRoleplay) {
            messagesToSend.append(ChatMessage(role: .system, content: postHistoryPrompt))
        }

        let openAIUsesSystemRole = await MainActor.run {
            AppConfigStore.shared.openAITailContextUsesSystemRole
        }
        let apiFormat = runnableModel.effectiveAPIFormat

        if let enhancedPromptMessage = makeEnhancedPromptMessage(
            promptTemplates.enhanced,
            apiFormat: apiFormat,
            openAIUsesSystemRole: openAIUsesSystemRole
        ) {
            appendTailContextMessage(enhancedPromptMessage, to: &messagesToSend, apiFormat: apiFormat)
        }

        if includeSystemTime && systemTimeInjectionPosition == .tail {
            let timeMessage = makeTailSystemTimeMessage(
                apiFormat: apiFormat,
                openAIUsesSystemRole: openAIUsesSystemRole
            )
            appendTailContextMessage(timeMessage, to: &messagesToSend, apiFormat: apiFormat)
        }

        if let resolvedRoleplay, resolvedRoleplay.binding.isGroupChat {
            if let nudge = RoleplayRuntime.groupNudge(resolvedRoleplay) { messagesToSend.append(nudge) }
        }
        messagesToSend = await RoleplayPromptTemplateRenderer.renderMessages(
            messagesToSend,
            worldbooks: boundWorldbooks,
            chatHistory: requestMessages,
            regexRules: resolvedRoleplay?.regexRules ?? [],
            macroContext: &promptTemplateMacroContext
        )
        let storedPromptTemplateVariables = roleplayStore.variableSnapshot(sessionID: currentSessionID)
        if promptTemplateMacroContext.variables != storedPromptTemplateVariables {
            roleplayStore.saveVariableSnapshot(
                promptTemplateMacroContext.variables,
                sessionID: currentSessionID
            )
        }
        let worldbookOutlets = makeWorldbookOutletValues(entries: worldbookResult.outlet)
        for index in messagesToSend.indices {
            messagesToSend[index].content = RoleplayMacroResolver.resolveWorldbookOutlets(
                messagesToSend[index].content,
                outlets: worldbookOutlets
            )
        }
        let messagesBeforeLiteralRestoration = messagesToSend
        messagesToSend = await Task.detached(priority: .userInitiated) {
            promptMacroRequest.restoringLiterals(in: messagesBeforeLiteralRestoration)
        }.value

        // 续聊上下文是已持久化的固定交接，不参与角色模板、正则和宏替换。
        // 将它放在首个系统提示词之后，也确保 maxChatHistory 永远不会裁掉这段上下文。
        if !continuationMessages.isEmpty {
            let insertionIndex = messagesToSend.first?.role == .system ? 1 : 0
            messagesToSend.insert(contentsOf: continuationMessages, at: insertionIndex)
        }

        var audioAttachments: [UUID: AudioAttachment] = [:]
        for msg in messagesToSend {
            if let currentAudio = currentAudioAttachment,
               msg.id == userMessage?.id,
               msg.audioFileName != nil {
                audioAttachments[msg.id] = currentAudio
            } else if let audioFileName = msg.audioFileName,
                      let attachment = loadAudioAttachmentFromStorage(fileName: audioFileName) {
                audioAttachments[msg.id] = attachment
                logger.info("已加载历史音频: \(audioFileName) 用于消息 \(msg.id)")
            }
        }

        var imageAttachments: [UUID: [ImageAttachment]] = [:]
        for msg in messagesToSend {
            let imageFileNames = msg.modelVisibleImageFileNames
            guard !imageFileNames.isEmpty else { continue }
            var attachments: [ImageAttachment] = []
            for fileName in imageFileNames {
                if let attachment = loadImageAttachmentFromStorage(fileName: fileName) {
                    attachments.append(attachment)
                    logger.info("已加载历史图片: \(fileName) 用于消息 \(msg.id)")
                }
            }
            if !attachments.isEmpty {
                imageAttachments[msg.id] = attachments
            }
        }

        var loadedFileAttachments: [UUID: [FileAttachment]] = [:]
        for msg in messagesToSend {
            guard let fileFileNames = msg.fileFileNames, !fileFileNames.isEmpty else { continue }
            var attachments: [FileAttachment] = []
            for fileName in fileFileNames {
                if let attachment = loadFileAttachmentFromStorage(fileName: fileName) {
                    attachments.append(attachment)
                    logger.info("已加载历史文件附件: \(fileName) 用于消息 \(msg.id)")
                }
            }
            if !attachments.isEmpty {
                loadedFileAttachments[msg.id] = attachments
            }
        }

        let videoPreprocessing = await preprocessVideoAttachments(
            messages: messagesToSend,
            imageAttachments: imageAttachments,
            fileAttachments: loadedFileAttachments,
            targetModel: runnableModel,
            sessionID: currentSessionID
        )
        if let errorMessage = videoPreprocessing.errorMessage {
            addErrorMessage(errorMessage, sessionID: currentSessionID)
            emitSessionRequestStatus(.error, sessionID: currentSessionID)
            persistRequestLog(
                context: requestLogContext,
                status: .failed,
                tokenUsage: nil,
                finishedAt: Date(),
                recordUsageEvent: false,
                errorKind: "video_frame_extraction_failed"
            )
            return
        }
        messagesToSend = videoPreprocessing.messages
        imageAttachments = videoPreprocessing.imageAttachments

        let imagePreprocessing = await preprocessImageAttachmentsIfNeeded(
            messages: messagesToSend,
            imageAttachments: imageAttachments,
            targetModel: runnableModel,
            sessionID: currentSessionID
        )
        if let errorMessage = imagePreprocessing.errorMessage {
            addErrorMessage(errorMessage, sessionID: currentSessionID)
            emitSessionRequestStatus(.error, sessionID: currentSessionID)
            persistRequestLog(
                context: requestLogContext,
                status: .failed,
                tokenUsage: nil,
                finishedAt: Date(),
                recordUsageEvent: false,
                errorKind: "ocr_model_missing"
            )
            return
        }
        messagesToSend = imagePreprocessing.messages
        imageAttachments = imagePreprocessing.imageAttachments

        let filePreprocessing = preprocessFileAttachmentsForText(
            messages: messagesToSend,
            fileAttachments: videoPreprocessing.documentAttachments
        )
        if let errorMessage = filePreprocessing.errorMessage {
            addErrorMessage(errorMessage, sessionID: currentSessionID)
            emitSessionRequestStatus(.error, sessionID: currentSessionID)
            persistRequestLog(
                context: requestLogContext,
                status: .failed,
                tokenUsage: nil,
                finishedAt: Date(),
                recordUsageEvent: false,
                errorKind: "file_attachment_text_extraction_failed"
            )
            return
        }
        messagesToSend = filePreprocessing.messages
        var fileAttachments = filePreprocessing.fileAttachments
        for (messageID, attachments) in videoPreprocessing.nativeVideoAttachments {
            fileAttachments[messageID, default: []].append(contentsOf: attachments)
        }

        if !helperScriptIDs.isEmpty {
            if continuationMessages.isEmpty {
                messagesToSend = await RoleplayPromptMutationBridge.shared.mutate(
                    messagesToSend,
                    sessionID: currentSessionID,
                    scriptIDs: helperScriptIDs
                )
            } else {
                let protectedMessageIDs = Set(continuationMessages.map(\.id))
                let firstProtectedIndex = messagesToSend.firstIndex {
                    protectedMessageIDs.contains($0.id)
                }
                let lastProtectedIndex = messagesToSend.lastIndex {
                    protectedMessageIDs.contains($0.id)
                }
                if let firstProtectedIndex, let lastProtectedIndex {
                    let prefixSource = Array(messagesToSend[..<firstProtectedIndex])
                    let prefix = prefixSource.isEmpty
                        ? []
                        : await RoleplayPromptMutationBridge.shared.mutate(
                            prefixSource,
                            sessionID: currentSessionID,
                            scriptIDs: helperScriptIDs
                        )
                    let protectedMessages = Array(messagesToSend[firstProtectedIndex...lastProtectedIndex])
                    let suffixStartIndex = messagesToSend.index(after: lastProtectedIndex)
                    let suffixSource = Array(messagesToSend[suffixStartIndex...])
                    let suffix = suffixSource.isEmpty
                        ? []
                        : await RoleplayPromptMutationBridge.shared.mutate(
                            suffixSource,
                            sessionID: currentSessionID,
                            scriptIDs: helperScriptIDs
                        )
                    messagesToSend = prefix + protectedMessages + suffix
                }
            }
        }

        // 预填充必须位于所有尾部提示之后，且保留原文边界，不经过宏或正则再次改写。
        if let assistantPrefill {
            messagesToSend.append(ChatMessage(
                id: assistantPrefill.id, role: .assistant, content: assistantPrefill.content,
                reasoningContent: assistantPrefill.reasoningContent
            ))
        }

        if LocalModelProviderBridge.isLocalRunnableModel(runnableModel) {
            let localTools = runnableModel.model.supportsToolCalling ? tools : nil
            if tools != nil, localTools == nil {
                logger.info("当前本地模型未启用工具能力，本次请求不会附带工具定义。")
            }
            await persistSentSystemPromptSnapshot(
                from: messagesToSend,
                loadingMessageID: loadingMessageID,
                sessionID: currentSessionID
            )
            await handleLocalLLMResponse(
                runnableModel: runnableModel,
                messagesToSend: messagesToSend,
                loadingMessageID: loadingMessageID,
                currentSessionID: currentSessionID,
                userMessage: userMessage,
                wasTemporarySession: wasTemporarySession,
                aiTemperature: aiTemperature,
                aiTopP: aiTopP,
                systemPrompt: systemPrompt,
                maxChatHistory: maxChatHistory,
                enableMemory: enableMemory,
                enableMemoryWrite: enableMemoryWrite,
                enableMemoryActiveRetrieval: enableMemoryActiveRetrieval,
                includeSystemTime: includeSystemTime,
                systemTimeInjectionPosition: systemTimeInjectionPosition,
                enablePeriodicTimeLandmark: enablePeriodicTimeLandmark,
                periodicTimeLandmarkIntervalMinutes: periodicTimeLandmarkIntervalMinutes,
                enableResponseSpeedMetrics: enableResponseSpeedMetrics,
                requestStartedAt: requestStartedAt,
                requestLogContext: requestLogContext,
                availableTools: localTools,
                imageAttachments: imageAttachments
            )
            return
        }

        guard let adapter = adapters[runnableModel.effectiveAPIFormat] else {
            addErrorMessage(String(
                format: NSLocalizedString("错误: 找不到适用于 '%@' 格式的 API 适配器。", comment: "Missing API adapter error"),
                runnableModel.effectiveAPIFormat
            ), sessionID: currentSessionID)
            emitSessionRequestStatus(.error, sessionID: currentSessionID)
            persistRequestLog(
                context: requestLogContext,
                status: .failed,
                tokenUsage: nil,
                finishedAt: Date(),
                recordUsageEvent: false,
                errorKind: "missing_adapter"
            )
            return
        }

        if let configurationError = providerConfigurationValidationErrorMessage(
            for: runnableModel.provider,
            action: NSLocalizedString("发送聊天请求", comment: "Send chat request action")
        ) {
            addErrorMessage(configurationError, sessionID: currentSessionID)
            emitSessionRequestStatus(.error, sessionID: currentSessionID)
            persistRequestLog(
                context: requestLogContext,
                status: .failed,
                tokenUsage: nil,
                finishedAt: Date(),
                recordUsageEvent: false
            )
            return
        }

        var selectedGeminiAPIKey: String?
        if let geminiAdapter = (adapter as? GeminiAdapter) ?? (adapter as? GeminiInteractionsAdapter)?.geminiAdapter {
            do {
                let preparation = try await prepareGeminiNativeVideoAttachments(
                    fileAttachments,
                    provider: runnableModel.provider,
                    adapter: geminiAdapter
                )
                fileAttachments = preparation.attachments
                selectedGeminiAPIKey = preparation.apiKey
            } catch {
                let errorMessage = String(
                    format: NSLocalizedString("Gemini 原生视频上传失败：%@", comment: "Gemini native video upload failed"),
                    error.localizedDescription
                )
                addErrorMessage(errorMessage, sessionID: currentSessionID)
                emitSessionRequestStatus(.error, sessionID: currentSessionID)
                persistRequestLog(
                    context: requestLogContext,
                    status: .failed,
                    tokenUsage: nil,
                    finishedAt: Date(),
                    recordUsageEvent: false,
                    errorKind: "gemini_video_upload_failed"
                )
                return
            }
        }

        let temperatureEnabled = await MainActor.run { AppConfigStore.shared.aiTemperatureEnabled }
        let topPEnabled = await MainActor.run { AppConfigStore.shared.aiTopPEnabled }
        var commonPayload: [String: Any] = ["stream": effectiveStreaming]
        if let assistantPrefill {
            commonPayload[OpenAIAdapter.responsesForceFullInputControlKey] = true
            commonPayload[OpenAIAdapter.assistantPrefillMessageIDControlKey] = assistantPrefill.id.uuidString
        }
        if temperatureEnabled { commonPayload["temperature"] = aiTemperature }
        if topPEnabled { commonPayload["top_p"] = aiTopP }
        commonPayload[ReasoningContentEchoPayload.key] = await openAIReasoningContentEchoModeControlValue()
        if let selectedGeminiAPIKey {
            commonPayload[GeminiAdapter.apiKeyControlKey] = selectedGeminiAPIKey
        } else if let apiKey = runnableModel.provider.nextAPIKey() {
            // 首次构建、Responses 回退和续写重建属于同一尝试，只消费一次轮换。
            commonPayload[providerAPIKeyControlKey] = apiKey
        }
        if adapter is OpenAIAdapter {
            let includeUsageInStream = await MainActor.run { AppConfigStore.shared.enableOpenAIStreamIncludeUsage }
            commonPayload[OpenAIAdapter.streamIncludeUsageControlKey] = includeUsageInStream
        }
        let providerResolvedTools: [InternalToolDefinition]?
        do {
            providerResolvedTools = try await toolsUsingNativeResponsesShellIfNeeded(
                tools,
                runnableModel: runnableModel,
                sessionID: currentSessionID
            )
        } catch {
            let reason = String(
                format: NSLocalizedString("错误: 无法准备 Responses 本地 Shell：%@", comment: "Prepare Responses local shell failure"),
                error.localizedDescription
            )
            addErrorMessage(reason, sessionID: currentSessionID)
            emitSessionRequestStatus(.error, sessionID: currentSessionID)
            persistRequestLog(
                context: requestLogContext,
                status: .failed,
                tokenUsage: nil,
                finishedAt: Date(),
                recordUsageEvent: false,
                errorKind: "responses_local_shell_preparation_failed"
            )
            return
        }
        let effectiveTools = runnableModel.model.supportsToolCalling ? providerResolvedTools : nil
        if tools != nil, effectiveTools == nil {
            logger.info("当前模型未启用工具能力，本次请求不会附带工具定义。")
        }

        let preparationSignpost = TelemetrySignpost.begin(
            .requestPreparation,
            correlatingWith: requestLogContext.requestID
        )
        let builtRequest = adapter.buildChatRequest(
            for: runnableModel,
            commonPayload: commonPayload,
            messages: messagesToSend,
            tools: effectiveTools,
            audioAttachments: audioAttachments,
            imageAttachments: imageAttachments,
            fileAttachments: fileAttachments
        )
        TelemetrySignpost.end(preparationSignpost)
        guard let request = builtRequest else {
            let reason = providerConfigurationValidationErrorMessage(
                for: runnableModel.provider,
                action: NSLocalizedString("发送聊天请求", comment: "Send chat request action")
            ) ?? NSLocalizedString("错误: 无法构建 API 请求。", comment: "Failed to build API request error")
            addErrorMessage(reason, sessionID: currentSessionID)
            emitSessionRequestStatus(.error, sessionID: currentSessionID)
            persistRequestLog(
                context: requestLogContext,
                status: .failed,
                tokenUsage: nil,
                finishedAt: Date(),
                recordUsageEvent: false
            )
            return
        }
        await persistSentSystemPromptSnapshot(
            from: messagesToSend,
            loadingMessageID: loadingMessageID,
            sessionID: currentSessionID
        )

        let responsesFullInputFallbackRequest: URLRequest? = {
            guard openAIResponsesRequestUsesPreviousResponseID(request) else { return nil }
            var fallbackPayload = commonPayload
            fallbackPayload[OpenAIAdapter.responsesForceFullInputControlKey] = true
            return adapter.buildChatRequest(
                for: runnableModel,
                commonPayload: fallbackPayload,
                messages: messagesToSend,
                tools: effectiveTools,
                audioAttachments: audioAttachments,
                imageAttachments: imageAttachments,
                fileAttachments: fileAttachments
            )
        }()

        // 恢复时沿用已完成的脚本和工具；仅续写前缀及换 Key 后的视频引用需要更新。
        let messagesBeforePrefill = assistantPrefill == nil ? messagesToSend : Array(messagesToSend.dropLast())
        await withAutomaticRequestRetries(
            request: request, provider: runnableModel.provider,
            apiFormat: runnableModel.effectiveAPIFormat, loadingMessageID: loadingMessageID,
            sessionID: currentSessionID, requestLogContext: requestLogContext,
            initialPrefill: assistantPrefill,
            initialAPIKey: selectedGeminiAPIKey ?? (commonPayload[providerAPIKeyControlKey] as? String),
            rebuildRequest: { prefix in
                var recoveryPayload = commonPayload
                recoveryPayload[OpenAIAdapter.responsesForceFullInputControlKey] = true
                recoveryPayload[OpenAIAdapter.assistantPrefillMessageIDControlKey] = prefix.id.uuidString
                return adapter.buildChatRequest(
                    for: runnableModel, commonPayload: recoveryPayload,
                    messages: messagesBeforePrefill + [ChatMessage(
                        id: prefix.id, role: .assistant, content: prefix.content,
                        reasoningContent: prefix.reasoningContent
                    )],
                    tools: effectiveTools, audioAttachments: audioAttachments,
                    imageAttachments: imageAttachments, fileAttachments: fileAttachments
                )
            },
            prepareKeyRetryRequest: { retryRequest in
                guard let previousKey = selectedGeminiAPIKey,
                      let geminiAdapter = (adapter as? GeminiAdapter) ?? (adapter as? GeminiInteractionsAdapter)?.geminiAdapter,
                      let nextKey = retryRequest.value(forHTTPHeaderField: "x-goog-api-key"),
                      nextKey != previousKey else { return retryRequest }
                // Files API 的文件归属随凭据变化；切换 Key 后复用该 Key 的缓存或重新上传。
                let preparation = try await self.prepareGeminiNativeVideoAttachments(
                    fileAttachments, provider: runnableModel.provider,
                    adapter: geminiAdapter, selectedAPIKey: nextKey
                )
                let updated = try GeminiVideoRequestRebinding.replacingFileReferences(
                    in: retryRequest, previous: fileAttachments, updated: preparation.attachments
                )
                fileAttachments = preparation.attachments
                selectedGeminiAPIKey = nextKey
                return updated
            }
        ) { attemptRequest, attemptAPIKey, attemptLoadingID, attemptLogContext, retryHandler in
            // 自动续写可能创建新占位，仍沿用这次请求的档位快照。
            setMessageThinkingSweep(
                usesRainbow: usesRainbowThinkingSweep, messageID: attemptLoadingID, sessionID: currentSessionID
            )
            let fallbackRequest = self.openAIResponsesRequestUsesPreviousResponseID(attemptRequest)
                ? responsesFullInputFallbackRequest.map {
                    runnableModel.provider.preservingAuthentication(from: attemptRequest, in: $0)
                } : nil
            if effectiveStreaming {
                await handleStreamedResponse(
                    request: attemptRequest,
                    provider: runnableModel.provider,
                    selectedAPIKey: attemptAPIKey,
                    adapter: adapter,
                    loadingMessageID: attemptLoadingID,
                    currentSessionID: currentSessionID,
                    userMessage: userMessage,
                    wasTemporarySession: wasTemporarySession,
                    aiTemperature: aiTemperature,
                    aiTopP: aiTopP,
                    systemPrompt: systemPrompt,
                    maxChatHistory: maxChatHistory,
                    availableTools: effectiveTools,
                    enableMemory: enableMemory,
                    enableMemoryWrite: enableMemoryWrite,
                    enableMemoryActiveRetrieval: enableMemoryActiveRetrieval,
                    includeSystemTime: includeSystemTime,
                    systemTimeInjectionPosition: systemTimeInjectionPosition,
                    enablePeriodicTimeLandmark: enablePeriodicTimeLandmark,
                    periodicTimeLandmarkIntervalMinutes: periodicTimeLandmarkIntervalMinutes,
                    enableResponseSpeedMetrics: enableResponseSpeedMetrics,
                    requestStartedAt: attemptLogContext.requestedAt,
                    requestLogContext: attemptLogContext,
                    responsesFullInputFallbackRequest: fallbackRequest,
                    retryHandler: retryHandler
                )
            } else {
                await handleStandardResponse(
                    request: attemptRequest,
                    provider: runnableModel.provider,
                    selectedAPIKey: attemptAPIKey,
                    adapter: adapter,
                    loadingMessageID: attemptLoadingID,
                    currentSessionID: currentSessionID,
                    userMessage: userMessage,
                    wasTemporarySession: wasTemporarySession,
                    availableTools: effectiveTools,
                    aiTemperature: aiTemperature,
                    aiTopP: aiTopP,
                    systemPrompt: systemPrompt,
                    maxChatHistory: maxChatHistory,
                    enableMemory: enableMemory,
                    enableMemoryWrite: enableMemoryWrite,
                    enableMemoryActiveRetrieval: enableMemoryActiveRetrieval,
                    includeSystemTime: includeSystemTime,
                    systemTimeInjectionPosition: systemTimeInjectionPosition,
                    enablePeriodicTimeLandmark: enablePeriodicTimeLandmark,
                    periodicTimeLandmarkIntervalMinutes: periodicTimeLandmarkIntervalMinutes,
                    enableResponseSpeedMetrics: enableResponseSpeedMetrics,
                    requestStartedAt: attemptLogContext.requestedAt,
                    requestLogContext: attemptLogContext,
                    messagesBeforeResponse: messagesToSend,
                    responsesFullInputFallbackRequest: fallbackRequest,
                    retryHandler: retryHandler
                )
            }
        }
    }

    func resolvedMimeType(for fileName: String) -> String {
        let ext = (fileName as NSString).pathExtension.lowercased()
        if ext.isEmpty {
            return "application/octet-stream"
        }
        #if canImport(UniformTypeIdentifiers)
        if let type = UTType(filenameExtension: ext), let mime = type.preferredMIMEType {
            return mime
        }
        #endif
        return "application/octet-stream"
    }

    private func memoryQueryImageAttachments(
        currentImages: [ImageAttachment],
        currentFiles: [FileAttachment]
    ) async -> [ImageAttachment] {
        let videos = currentFiles.filter(VideoAttachmentSupport.isVideo)
        guard !videos.isEmpty else { return currentImages }

        let configuration = await MainActor.run {
            let appConfig = AppConfigStore.shared
            return VideoFrameExtractionConfiguration(
                mode: VideoFrameExtractionMode.normalized(appConfig.videoFrameExtractionMode),
                fixedFPS: appConfig.videoFrameExtractionFPS,
                maximumFrameCount: appConfig.videoFrameMaximumCount
            )
        }
        var images = currentImages
        let extractor = VideoFrameExtractor()
        for video in videos {
            do {
                let result = try await extractor.extractFrames(
                    from: video,
                    configuration: configuration
                )
                images.append(contentsOf: result.frames.map(\.attachment))
            } catch {
                logger.warning("视频帧无法用于多模态记忆检索，将继续使用其他查询信息：\(error.localizedDescription)")
            }
        }
        return images
    }

    func preprocessVideoAttachments(
        messages: [ChatMessage],
        imageAttachments: [UUID: [ImageAttachment]],
        fileAttachments: [UUID: [FileAttachment]],
        targetModel: RunnableModel,
        sessionID: UUID
    ) async -> VideoAttachmentPreprocessingResult {
        guard !fileAttachments.isEmpty else {
            return VideoAttachmentPreprocessingResult(
                messages: messages,
                imageAttachments: imageAttachments,
                nativeVideoAttachments: [:],
                documentAttachments: [:],
                errorMessage: nil
            )
        }

        var videoAttachments: [UUID: [FileAttachment]] = [:]
        var documentAttachments: [UUID: [FileAttachment]] = [:]
        for (messageID, attachments) in fileAttachments {
            for attachment in attachments {
                if VideoAttachmentSupport.isVideo(attachment) {
                    videoAttachments[messageID, default: []].append(attachment)
                } else {
                    documentAttachments[messageID, default: []].append(attachment)
                }
            }
        }

        guard !videoAttachments.isEmpty else {
            return VideoAttachmentPreprocessingResult(
                messages: messages,
                imageAttachments: imageAttachments,
                nativeVideoAttachments: [:],
                documentAttachments: documentAttachments,
                errorMessage: nil
            )
        }

        let usesNativeVideo = VideoAttachmentSupport.usesNativeInput(for: targetModel)
        if usesNativeVideo {
            logger.info("当前 Gemini 模型已启用视频输入，将发送原始视频附件。")
            return VideoAttachmentPreprocessingResult(
                messages: messages,
                imageAttachments: imageAttachments,
                nativeVideoAttachments: videoAttachments,
                documentAttachments: documentAttachments,
                errorMessage: nil
            )
        }

        let usesVideoAnalysis = await MainActor.run {
            AppConfigStore.shared.enableVideoAnalysisForNonNativeModels
        }
        if usesVideoAnalysis {
            guard let analysisModel = resolveSelectedVideoAnalysisModel() else {
                return VideoAttachmentPreprocessingResult(
                    messages: messages,
                    imageAttachments: imageAttachments,
                    nativeVideoAttachments: [:],
                    documentAttachments: documentAttachments,
                    errorMessage: VideoAnalysisError.modelNotConfigured.localizedDescription
                )
            }

            var updatedMessages = messages
            let orderedMessageIDs = updatedMessages.map(\.id)
            let sortedPairs = videoAttachments.sorted { lhs, rhs in
                let lhsIndex = orderedMessageIDs.firstIndex(of: lhs.key) ?? Int.max
                let rhsIndex = orderedMessageIDs.firstIndex(of: rhs.key) ?? Int.max
                return lhsIndex < rhsIndex
            }

            for (messageID, attachments) in sortedPairs {
                guard let messageIndex = updatedMessages.firstIndex(where: { $0.id == messageID }) else {
                    continue
                }
                var analysisResults: [VideoAnalysisResult] = []
                for attachment in attachments {
                    do {
                        let result: VideoAnalysisResult
                        if let cached = updatedMessages[messageIndex].videoAnalysisResult(
                            for: attachment.fileName
                        ) {
                            result = cached
                            logger.info("复用已保存的视频解析结果: \(attachment.fileName)")
                        } else {
                            result = try await analyzeVideoAttachment(
                                attachment,
                                using: analysisModel,
                                sessionID: sessionID
                            )
                            updatedMessages[messageIndex].replaceVideoAnalysisResult(result)
                            await persistVideoAnalysisResult(
                                result,
                                messageID: messageID,
                                sessionID: sessionID
                            )
                        }
                        analysisResults.append(result)
                    } catch {
                        let errorMessage = String(
                            format: NSLocalizedString("视频“%@”解析失败：%@", comment: "Video analysis failed"),
                            attachment.fileName,
                            error.localizedDescription
                        )
                        return VideoAttachmentPreprocessingResult(
                            messages: messages,
                            imageAttachments: imageAttachments,
                            nativeVideoAttachments: [:],
                            documentAttachments: documentAttachments,
                            errorMessage: errorMessage
                        )
                    }
                }

                guard !analysisResults.isEmpty else { continue }
                let appendix = makeVideoAnalysisAppendixText(analysisResults)
                if updatedMessages[messageIndex].content
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .isEmpty {
                    updatedMessages[messageIndex].content = appendix
                } else {
                    updatedMessages[messageIndex].content += "\n\n\(appendix)"
                }
            }

            logger.info("非原生视频已转换为持久化的视频解析上下文。")
            return VideoAttachmentPreprocessingResult(
                messages: updatedMessages,
                imageAttachments: imageAttachments,
                nativeVideoAttachments: [:],
                documentAttachments: documentAttachments,
                errorMessage: nil
            )
        }

        let configuration = await MainActor.run {
            let appConfig = AppConfigStore.shared
            return VideoFrameExtractionConfiguration(
                mode: VideoFrameExtractionMode.normalized(appConfig.videoFrameExtractionMode),
                fixedFPS: appConfig.videoFrameExtractionFPS,
                maximumFrameCount: appConfig.videoFrameMaximumCount
            )
        }
        let extractor = VideoFrameExtractor()
        var updatedMessages = messages
        var updatedImageAttachments = imageAttachments
        let orderedMessageIDs = updatedMessages.map(\.id)
        let sortedPairs = videoAttachments.sorted { lhs, rhs in
            let lhsIndex = orderedMessageIDs.firstIndex(of: lhs.key) ?? Int.max
            let rhsIndex = orderedMessageIDs.firstIndex(of: rhs.key) ?? Int.max
            return lhsIndex < rhsIndex
        }

        for (messageID, attachments) in sortedPairs {
            guard let messageIndex = updatedMessages.firstIndex(where: { $0.id == messageID }) else {
                continue
            }
            for attachment in attachments {
                do {
                    let result = try await extractor.extractFrames(
                        from: attachment,
                        configuration: configuration
                    )
                    updatedImageAttachments[messageID, default: []].append(
                        contentsOf: result.frames.map(\.attachment)
                    )
                    let appendix = makeVideoFrameAppendixText(
                        fileName: attachment.fileName,
                        result: result,
                        mode: configuration.mode
                    )
                    if updatedMessages[messageIndex].content
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .isEmpty {
                        updatedMessages[messageIndex].content = appendix
                    } else {
                        updatedMessages[messageIndex].content += "\n\n\(appendix)"
                    }
                    logger.info(
                        "视频抽帧完成: \(attachment.fileName)，生成 \(result.frames.count) 帧。"
                    )
                } catch {
                    let errorMessage = String(
                        format: NSLocalizedString("视频“%@”处理失败：%@", comment: "Video extraction failed"),
                        attachment.fileName,
                        error.localizedDescription
                    )
                    return VideoAttachmentPreprocessingResult(
                        messages: messages,
                        imageAttachments: imageAttachments,
                        nativeVideoAttachments: [:],
                        documentAttachments: documentAttachments,
                        errorMessage: errorMessage
                    )
                }
            }
        }

        return VideoAttachmentPreprocessingResult(
            messages: updatedMessages,
            imageAttachments: updatedImageAttachments,
            nativeVideoAttachments: [:],
            documentAttachments: documentAttachments,
            errorMessage: nil
        )
    }

    private func makeVideoFrameAppendixText(
        fileName: String,
        result: VideoFrameExtractionResult,
        mode: VideoFrameExtractionMode
    ) -> String {
        let frameLines = result.frames.map { frame in
            String(
                format: "  <frame file=\"%@\" timestamp_seconds=\"%.3f\" />",
                xmlEscapedAttribute(frame.attachment.fileName),
                frame.timestamp
            )
        }.joined(separator: "\n")
        let localizedInstruction = NSLocalizedString(
            "以下图片附件是该视频按时间顺序提取的画面。请结合时间戳分析动作、场景变化和前后关系，不要把相邻画面误认为同时发生。",
            comment: "Video extracted frames prompt"
        )
        return """
        <video_frames name="\(xmlEscapedAttribute(fileName))" duration_seconds="\(String(format: "%.3f", result.duration))" mode="\(mode.rawValue)">
        \(localizedInstruction)
        \(frameLines)
        </video_frames>
        """
    }

    func preprocessFileAttachmentsForText(
        messages: [ChatMessage],
        fileAttachments: [UUID: [FileAttachment]]
    ) -> FileAttachmentTextPreprocessingResult {
        guard !fileAttachments.isEmpty else {
            return FileAttachmentTextPreprocessingResult(messages: messages, fileAttachments: fileAttachments, errorMessage: nil)
        }

        var updatedMessages = messages
        let orderedMessageIDs = updatedMessages.map(\.id)
        let sortedPairs = fileAttachments.sorted { lhs, rhs in
            let lhsIndex = orderedMessageIDs.firstIndex(of: lhs.key) ?? Int.max
            let rhsIndex = orderedMessageIDs.firstIndex(of: rhs.key) ?? Int.max
            return lhsIndex < rhsIndex
        }

        for (messageID, attachments) in sortedPairs {
            guard let messageIndex = updatedMessages.firstIndex(where: { $0.id == messageID }) else { continue }
            var fileBlocks: [(fileName: String, text: String)] = []
            for attachment in attachments {
                do {
                    let text = try fileAttachmentTextExtractor.extractText(from: attachment)
                    fileBlocks.append((fileName: attachment.fileName, text: text))
                } catch {
                    logger.error("文件附件文本提取失败: \(error.localizedDescription)")
                    let reason = localizedFileExtractionErrorDescription(error)
                    let errorMessage = String(
                        format: NSLocalizedString("附件“%@”文本提取失败：%@", comment: "File attachment extraction failed"),
                        attachment.fileName,
                        reason
                    )
                    return FileAttachmentTextPreprocessingResult(messages: messages, fileAttachments: fileAttachments, errorMessage: errorMessage)
                }
            }

            guard !fileBlocks.isEmpty else { continue }
            let appendixText = makeFileAttachmentAppendixText(fileBlocks)
            if updatedMessages[messageIndex].content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                updatedMessages[messageIndex].content = appendixText
            } else {
                updatedMessages[messageIndex].content += "\n\n\(appendixText)"
            }
        }

        logger.info("已将文件附件转换为纯文本并附加到消息正文。")
        return FileAttachmentTextPreprocessingResult(messages: updatedMessages, fileAttachments: [:], errorMessage: nil)
    }

    private func localizedFileExtractionErrorDescription(_ error: Error) -> String {
        if let description = (error as? LocalizedError)?.errorDescription, !description.isEmpty {
            return description
        }
        return error.localizedDescription
    }

    private func makeFileAttachmentAppendixText(_ blocks: [(fileName: String, text: String)]) -> String {
        let joinedBlocks = blocks.map { block in
            """
            <file name="\(xmlEscapedAttribute(block.fileName))">
            \(block.text)
            </file>
            """
        }.joined(separator: "\n\n")
        return BuiltInPromptStore.render(
            .fileAttachmentAppendix,
            variables: ["attachments": joinedBlocks]
        )
    }

    func preprocessImageAttachmentsIfNeeded(
        messages: [ChatMessage],
        imageAttachments: [UUID: [ImageAttachment]],
        targetModel: RunnableModel,
        sessionID: UUID
    ) async -> ImageOCRPreprocessingResult {
        guard !imageAttachments.isEmpty else {
            return ImageOCRPreprocessingResult(messages: messages, imageAttachments: imageAttachments, errorMessage: nil)
        }
        guard !targetModel.model.supportsVisionInput else {
            return ImageOCRPreprocessingResult(messages: messages, imageAttachments: imageAttachments, errorMessage: nil)
        }

        guard let ocrModel = resolveSelectedOCRModel() else {
            let errorMessage = NSLocalizedString("当前模型不支持图片输入，请先在专用模型里选择 OCR 模型。", comment: "Missing OCR model error")
            logger.warning("当前模型不支持图片输入，且未选择 OCR 模型。")
            return ImageOCRPreprocessingResult(messages: messages, imageAttachments: imageAttachments, errorMessage: errorMessage)
        }

        var updatedMessages = messages
        let orderedMessageIDs = updatedMessages.map(\.id)
        let sortedPairs = imageAttachments.sorted { lhs, rhs in
            let lhsIndex = orderedMessageIDs.firstIndex(of: lhs.key) ?? Int.max
            let rhsIndex = orderedMessageIDs.firstIndex(of: rhs.key) ?? Int.max
            return lhsIndex < rhsIndex
        }

        for (messageID, attachments) in sortedPairs {
            guard let messageIndex = updatedMessages.firstIndex(where: { $0.id == messageID }) else { continue }
            var ocrBlocks: [(fileName: String, text: String)] = []
            for attachment in attachments {
                do {
                    let text = try await recognizeImageText(
                        attachment,
                        using: ocrModel,
                        sessionID: sessionID
                    )
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }
                    ocrBlocks.append((fileName: attachment.fileName, text: trimmed))
                } catch {
                    logger.error("图片 OCR 失败: \(error.localizedDescription)")
                    let fallback = String(
                        format: NSLocalizedString("OCR 失败：%@", comment: "OCR failed image block content"),
                        error.localizedDescription
                    )
                    ocrBlocks.append((fileName: attachment.fileName, text: fallback))
                }
            }

            guard !ocrBlocks.isEmpty else { continue }
            let ocrText = makeOCRAppendixText(ocrBlocks)
            if updatedMessages[messageIndex].content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                updatedMessages[messageIndex].content = ocrText
            } else {
                updatedMessages[messageIndex].content += "\n\n\(ocrText)"
            }
        }

        logger.info("当前模型不支持图片输入，已将图片附件转换为 OCR 文本。")
        return ImageOCRPreprocessingResult(messages: updatedMessages, imageAttachments: [:], errorMessage: nil)
    }

    private func makeOCRAppendixText(_ blocks: [(fileName: String, text: String)]) -> String {
        let joinedBlocks = blocks.map { block in
            """
            <image name="\(xmlEscapedAttribute(block.fileName))">
            \(block.text)
            </image>
            """
        }.joined(separator: "\n\n")
        return BuiltInPromptStore.render(
            .imageOCRAppendix,
            variables: ["attachments": joinedBlocks]
        )
    }

    func resolveSelectedOCRModel() -> RunnableModel? {
        let identifier = Persistence.readAppConfigText(key: AppConfigKey.ocrModelIdentifier.rawValue) ?? ""
#if canImport(Vision) && !os(watchOS)
        guard !identifier.isEmpty else {
            return Self.systemOCRRunnableModel
        }
        if identifier == Self.systemOCRRunnableModel.id {
            return Self.systemOCRRunnableModel
        }
#else
        if identifier == Self.systemOCRRunnableModel.id {
            return nil
        }
#endif
        guard !identifier.isEmpty else { return nil }
        return activatedOCRModels.first(where: { $0.id == identifier })
    }

    private func recognizeImageText(
        _ attachment: ImageAttachment,
        using ocrModel: RunnableModel,
        sessionID: UUID
    ) async throws -> String {
        if Self.isSystemOCRModel(ocrModel) {
            return try await SystemImageOCRService.recognizeText(in: attachment.data)
        }
        return try await recognizeImageTextWithRemoteModel(
            attachment,
            using: ocrModel,
            sessionID: sessionID
        )
    }

    private func recognizeImageTextWithRemoteModel(
        _ attachment: ImageAttachment,
        using ocrModel: RunnableModel,
        sessionID: UUID
    ) async throws -> String {
        guard let adapter = adapters[ocrModel.effectiveAPIFormat] else {
            throw DetachedCompletionError.unsupportedAdapter
        }
        if let configurationError = providerConfigurationValidationErrorMessage(
            for: ocrModel.provider,
            action: NSLocalizedString("执行图片 OCR", comment: "Execute image OCR action")
        ) {
            throw NetworkError.invalidProviderConfiguration(message: configurationError)
        }

        let prompt = BuiltInPromptStore.render(.remoteOCR)
        let message = ChatMessage(role: .user, content: prompt)
        let payload: [String: Any] = [
            "temperature": 0,
            "stream": false
        ]
        guard let request = adapter.buildChatRequest(
            for: ocrModel,
            commonPayload: payload,
            messages: [message],
            tools: nil,
            audioAttachments: [:],
            imageAttachments: [message.id: [attachment]],
            fileAttachments: [:]
        ) else {
            throw DetachedCompletionError.buildRequestFailed
        }

        let requestContext = RequestLogContext(
            requestID: UUID(),
            sessionID: sessionID,
            providerID: ocrModel.provider.id,
            providerName: ocrModel.provider.name,
            modelID: ocrModel.model.modelName,
            requestSource: .imageOCR,
            isStreaming: false,
            requestedAt: Date()
        )

        do {
            let data = try await fetchData(for: request, provider: ocrModel.provider)
            let responseMessage = try adapter.parseResponse(data: data, responseFieldMappings: ocrModel.provider.responseFieldMappings)
            persistRequestLog(
                context: requestContext,
                status: .success,
                tokenUsage: responseMessage.tokenUsage,
                finishedAt: Date()
            )
            return responseMessage.content.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch is CancellationError {
            persistRequestLog(
                context: requestContext,
                status: .cancelled,
                tokenUsage: nil,
                finishedAt: Date(),
                errorKind: "cancelled"
            )
            throw CancellationError()
        } catch NetworkError.badStatusCode(let code, let bodyData) {
            persistRequestLog(
                context: requestContext,
                status: .failed,
                tokenUsage: nil,
                finishedAt: Date(),
                httpStatusCode: code,
                errorKind: "bad_status_code"
            )
            throw NetworkError.badStatusCode(code: code, responseBody: bodyData)
        } catch {
            persistRequestLog(
                context: requestContext,
                status: isCancellationError(error) ? .cancelled : .failed,
                tokenUsage: nil,
                finishedAt: Date(),
                errorKind: isCancellationError(error) ? "cancelled" : "ocr_failed"
            )
            throw error
        }
    }
}
