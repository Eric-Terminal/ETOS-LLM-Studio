// ============================================================================
// ChatServiceMessageSending.swift
// ============================================================================
// ETOS LLM Studio
//
// 负责 ChatService 的用户消息发送入口、附件落盘、临时会话转正与请求任务启动。
// ============================================================================

import Foundation
import Combine
import os.log

extension ChatService {
    public func sendAndProcessMessage(
        content: String,
        aiTemperature: Double,
        aiTopP: Double,
        systemPrompt: String,
        maxChatHistory: Int,
        enableStreaming: Bool,
        enhancedPrompt: String?,
        enableMemory: Bool,
        enableMemoryWrite: Bool,
        enableMemoryActiveRetrieval: Bool = false,
        includeSystemTime: Bool,
        systemTimeInjectionPosition: SystemTimeInjectionPosition = .front,
        enablePeriodicTimeLandmark: Bool = false,
        periodicTimeLandmarkIntervalMinutes: Int = 30,
        enableResponseSpeedMetrics: Bool = true,
        audioAttachment: AudioAttachment? = nil,
        imageAttachments: [ImageAttachment] = [],
        fileAttachments: [FileAttachment] = [],
        isRetry: Bool = false,
        targetSessionID: UUID? = nil,
        messageAuthorKind: ConversationMessageAuthorKind = .user,
        sourceSessionID: UUID? = nil,
        sourceMessageID: UUID? = nil,
        conversationEventID: UUID? = nil,
        conversationRun: ConversationRun? = nil,
        existingInputMessageID: UUID? = nil,
        requestedLocalAgentMode: LocalAgentMode? = nil,
        shortcutReadAloud: Bool? = nil,
        shortcutSubmission: ShortcutChatSubmission? = nil,
        onMessagesPrepared: ChatSendPresentationHandler? = nil
    ) async {
        guard CloudOverwriteAccess.shared.admitMutation() else { return }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        await waitForInitialPersistenceStateIfNeeded()

        let resolvedTargetSessionID = targetSessionID ?? currentSessionSubject.value?.id
        let currentSessionSnapshot = currentSessionSubject.value
        guard let resolvedTargetSessionID,
              var currentSession = currentSessionSnapshot?.id == resolvedTargetSessionID
                ? currentSessionSnapshot
                : conversationSession(withID: resolvedTargetSessionID) else {
            addErrorMessage(
                NSLocalizedString("错误: 没有目标会话。", comment: "No target session error"),
                sessionID: resolvedTargetSessionID
            )
            requestStatusSubject.send(.error)
            return
        }

        // 新增后台等待前固定目标与模型；输入准备期间切换界面不能改写本轮路由。
        let runConfiguredModelIdentifier = shortcutSubmission?.modelID ?? conversationRun?.requestConfiguration.modelIdentifier
        let runConfiguredModel = runConfiguredModelIdentifier.flatMap { identifier in
            activatedConversationModels.first(where: { $0.id == identifier })
        }
        let selectedModel = runConfiguredModel ?? currentSession.preferredModelIdentifier.flatMap { identifier in
            activatedConversationModels.first(where: { $0.id == identifier })
        } ?? selectedModelSubject.value
        let preparationSessionID = currentSession.id
        if messageAuthorKind == .user {
            roleplayGroupTurns.setAuto(preparationSessionID, operation: nil)
            if roleplayGroupTurns.states.value[preparationSessionID]?.isGenerating == true {
                await cancelRequest(for: preparationSessionID)
            }
        }
        let preparedMode = await Task.detached(priority: .userInitiated) { () -> LocalAgentMode? in
            if let requestedLocalAgentMode {
                // 明确选择仍为本次发送的权威值；未指定时在后台读取持久化模式。
                guard Persistence.saveLocalAgentMode(requestedLocalAgentMode, sessionID: preparationSessionID) else {
                    return nil
                }
                return requestedLocalAgentMode
            }
            return Persistence.localAgentMode(sessionID: preparationSessionID)
        }.value
        guard let effectiveLocalAgentMode = preparedMode else {
            addErrorMessage(
                NSLocalizedString("错误: 无法保存会话模式。", comment: "Unable to persist requested session mode"),
                sessionID: currentSession.id
            )
            requestStatusSubject.send(.error)
            return
        }

        if !isRetry {
            resetConsecutiveRetryTracking()
        }

        // 只有图像类型模型进入独立生图通道，聊天模型的图片输出由对话响应处理。
        // 已排队的 Run 必须使用入队时固化的模型；用户后来切换全局模型不能污染它。
        if runConfiguredModelIdentifier != nil, runConfiguredModel == nil {
            let reason = NSLocalizedString("错误: 没有选中的可用模型。请在设置中激活一个模型。", comment: "No active model error")
            addErrorMessage(reason, sessionID: currentSession.id)
            if let conversationRun {
                _ = Persistence.updateConversationRunStatus(id: conversationRun.id, status: .failed, errorMessage: reason)
            }
            requestStatusSubject.send(.error)
            return
        }
        if let selectedModel,
           shouldRouteMessageToImageGeneration(using: selectedModel) {
            if audioAttachment != nil {
                let reason = NSLocalizedString("生图模式不支持语音附件。", comment: "Image mode does not support audio attachments")
                addErrorMessage(reason, sessionID: currentSession.id)
                requestStatusSubject.send(.error)
                return
            }
            if !fileAttachments.isEmpty {
                let reason = NSLocalizedString("生图模式仅支持文本提示词和图片参考图。", comment: "Image mode only supports text prompt and reference images")
                addErrorMessage(reason, sessionID: currentSession.id)
                requestStatusSubject.send(.error)
                return
            }

            await generateImageAndProcessMessage(
                prompt: content,
                imageAttachments: imageAttachments,
                runnableModel: selectedModel,
                targetSessionID: currentSession.id,
                shortcutReadAloud: shortcutReadAloud ?? conversationRun?.shortcutReadAloud,
                shortcutSubmission: shortcutSubmission,
                onMessagesPrepared: onMessagesPrepared
            )
            return
        }

        // 准备用户消息和UI占位消息
        let audioPlaceholder = NSLocalizedString("[语音消息]", comment: "Audio message placeholder")
        let imagePlaceholder = NSLocalizedString("[图片]", comment: "Image message placeholder")
        let filePlaceholder = NSLocalizedString("[文件]", comment: "File message placeholder")
        let videoPlaceholder = NSLocalizedString("[视频]", comment: "Video message placeholder")
        // async 默认可能继承 UI actor，必须显式离开它执行规则和附件 I/O。
        // 准备期沿用原有不可取消语义，等待全部结果后才提交身份与服务状态。
        let preparedInput = await Task.detached(priority: .userInitiated) {
            ChatSendMessagePreparation.prepare(
                content: content, audioAttachment: audioAttachment,
                imageAttachments: imageAttachments, fileAttachments: fileAttachments,
                placeholders: (audioPlaceholder, imagePlaceholder, filePlaceholder, videoPlaceholder),
                authorKind: messageAuthorKind, sourceSessionID: sourceSessionID,
                sourceMessageID: sourceMessageID, conversationEventID: conversationEventID
            )
        }.value
        let messageContent = preparedInput.content
        let requestTimestamp = preparedInput.requestedAt
        let savedImageFileNames = preparedInput.imageFileNames
        let messageIDsBySource = preparedInput.messageIDsBySource
        var userMessages = preparedInput.messages
        var primaryUserMessage = preparedInput.primaryMessage

        if let existingInputMessageID {
            let existingMessages = messagesSnapshot(for: currentSession.id)
            guard let existingMessage = existingMessages.first(where: {
                $0.id == existingInputMessageID && $0.role == .user
            }) else {
                addErrorMessage(
                    NSLocalizedString("错误: 未找到待处理的会话输入。", comment: "Missing queued conversation input"),
                    sessionID: currentSession.id
                )
                requestStatusSubject.send(.error)
                return
            }
            // steering 输入的文本和附件共用同一事件 ID，延后执行时也必须保留整个原子消息序列。
            if let eventID = existingMessage.conversationEventID {
                let eventMessages = existingMessages.filter {
                    $0.role == .user && $0.conversationEventID == eventID
                }
                userMessages = eventMessages.isEmpty ? [existingMessage] : eventMessages
            } else {
                userMessages = [existingMessage]
            }
            primaryUserMessage = existingMessage
        }

        // 兜底：如果没有生成任何用户消息，直接报错返回
        guard !userMessages.isEmpty else {
            addErrorMessage(
                NSLocalizedString("错误: 待发送消息为空。", comment: "Empty message error"),
                sessionID: currentSession.id
            )
            requestStatusSubject.send(.error)
            return
        }

        // 用于命名会话/记忆检索的代表消息：优先用户正文，其次第一条附件消息。
        if primaryUserMessage == nil {
            primaryUserMessage = userMessages.first
        }

        if let onMessagesPrepared, existingInputMessageID == nil,
           let responseMessage = userMessages.last {
            // 发布第一条附件之前就交出整组身份，UI 不必靠正文、时间或追加顺序猜测。
            await onMessagesPrepared(ChatSendPresentation(
                sessionID: currentSession.id,
                messageIDsBySource: messageIDsBySource,
                responseGroupID: responseMessage.id
            ))
        }

        if messageAuthorKind == .user,
           let waitingRun = Persistence.loadLatestConversationRun(sessionID: currentSession.id),
           waitingRun.status == .waitingConversation,
           !hasActiveRequestContext(for: currentSession.id) {
            for var wait in Persistence.loadConversationWaits(waitingRunID: waitingRun.id)
                where wait.status == .pending {
                wait.status = .cancelled
                _ = Persistence.saveConversationWait(wait)
            }
            _ = Persistence.updateConversationRunStatus(id: waitingRun.id, status: .cancelled)
        }

        // 供应商请求已经发出时，用户输入先作为 steering 原子落库；协调器会在
        // 当前请求结束的安全边界启动新 Run，绝不覆盖正在执行的请求上下文。
        if existingInputMessageID == nil,
           messageAuthorKind == .user,
           hasActiveRequestContext(for: currentSession.id) {
            let eventID = UUID()
            var storedMessages: [ChatMessage] = []
            for var message in userMessages {
                message.conversationEventID = eventID
                if let stored = try? await appendConversationMessage(message, to: currentSession.id) {
                    storedMessages.append(stored)
                }
            }
            guard let triggerMessage = storedMessages.last else {
                addErrorMessage(
                    NSLocalizedString("错误: 无法保存等待处理的用户消息。", comment: "Unable to persist steering input"),
                    sessionID: currentSession.id
                )
                return
            }
            let steeringCapabilities = AgentToolCapabilityPolicy.resolve(
                mode: effectiveLocalAgentMode,
                isToolContextIsolated: currentSession.isToolContextIsolationActive,
                localLinuxEnabled: AppConfigStore.boolValue(for: .localLinuxEnabled)
            )
            let steeringMCPServerIDs = steeringCapabilities.preparesAgentRun
                ? MCPServerStore.loadServers().filter(\.isSelectedForChat).map(\.id)
                : []
            let steeringConfiguration = ConversationRunRequestConfiguration(
                modelIdentifier: selectedModel?.id,
                temperature: aiTemperature,
                topP: aiTopP,
                systemPrompt: systemPrompt,
                maxChatHistory: maxChatHistory,
                enableStreaming: enableStreaming,
                enhancedPrompt: currentSession.enhancedPrompt ?? enhancedPrompt,
                enableMemory: enableMemory,
                enableMemoryWrite: enableMemoryWrite,
                enableMemoryActiveRetrieval: enableMemoryActiveRetrieval,
                includeSystemTime: includeSystemTime,
                systemTimeInjectionPosition: systemTimeInjectionPosition,
                enablePeriodicTimeLandmark: enablePeriodicTimeLandmark,
                periodicTimeLandmarkIntervalMinutes: periodicTimeLandmarkIntervalMinutes,
                enableResponseSpeedMetrics: enableResponseSpeedMetrics,
                browserDataProfile: Persistence.browserAgentDataProfile(sessionID: currentSession.id),
                agentToolsEnabled: steeringCapabilities.preparesAgentRun,
                localLinuxToolsEnabled: steeringCapabilities.includesLocalLinuxTools,
                selectedAgentMCPServerIDs: steeringMCPServerIDs
            )
            var steeringRun = ConversationRun(
                id: shortcutSubmission?.id ?? UUID(),
                sessionID: currentSession.id,
                triggerEventID: eventID,
                status: .queued,
                requestConfiguration: steeringConfiguration
            )
            steeringRun.shortcutReadAloud = shortcutReadAloud
            steeringRun.requestConfiguration.shortcutSpeech?.managesNotifications = shortcutSubmission != nil
            let savedRun = Persistence.saveConversationRun(steeringRun)
            let savedEvent = savedRun && Persistence.saveConversationEvent(
                ConversationEvent(
                    id: eventID,
                    destinationSessionID: currentSession.id,
                    messageID: triggerMessage.id,
                    kind: .incomingMessage,
                    deliveryPolicy: .respondWhenIdle,
                    payloadJSON: encodeConversationToolResult(["source": "user_steering"])
                )
            )
            guard savedEvent else {
                if savedRun { _ = Persistence.updateConversationRunStatus(id: steeringRun.id, status: .failed) }
                addErrorMessage(ETOSSystemEntryError.persistenceUnavailable.localizedDescription, sessionID: currentSession.id)
                return
            }
            await shortcutSubmission?.accepted(currentSession)
            publishParticipantActivityIfNeeded(
                sessionID: currentSession.id,
                messageID: triggerMessage.id
            )
            await ConversationRunCoordinator.shared.signal()
            return
        }

        let speakers = roleplaySpeakers(sessionID: currentSession.id, history: messagesSnapshot(for: currentSession.id), input: content)
        let round = speakers.flatMap { roleplayGroupTurns.begin($0, session: currentSession.id) }
        if let speakers, !speakers.isEmpty, round == nil { return }
        defer { if let round { roleplayGroupTurns.finish(currentSession.id, token: round) } }
        let firstSpeaker = round.flatMap { roleplayGroupTurns.next($0, session: currentSession.id) }.flatMap(roleplayStore.character(id:))
        let savesInputOnly = speakers?.isEmpty == true
        let responseAttempt = ResponseAttemptMetadata(
            groupID: userMessages[userMessages.index(before: userMessages.endIndex)].id,
            attemptID: UUID(),
            attemptIndex: 0
        )
        if !savesInputOnly, let anchorUserIndex = userMessages.indices.last {
            userMessages[anchorUserIndex].selectedResponseAttemptID = responseAttempt.attemptID
            if primaryUserMessage?.id == userMessages[anchorUserIndex].id {
                primaryUserMessage = userMessages[anchorUserIndex]
            }
        }
        let previousAssistantReply = latestAssistantReply(in: currentSession.id)
        let loadingMessage = ChatMessage(
            role: .assistant,
            content: "",
            requestedAt: requestTimestamp,
            responseGroupID: responseAttempt.groupID,
            responseAttemptID: responseAttempt.attemptID,
            responseAttemptIndex: responseAttempt.attemptIndex,
            selectedResponseAttemptID: responseAttempt.attemptID,
            roleplayCharacterID: firstSpeaker?.id,
            roleplayCharacterNameSnapshot: firstSpeaker?.name
        ) // 内容为空的助手消息作为加载占位符
        var wasTemporarySession = false

        do {
            if existingInputMessageID == nil {
                let submissionMessages = savesInputOnly ? userMessages : userMessages + [loadingMessage]
                let submissionSessionID = currentSession.id
                // 先整组提交，再由下方的数据库快照一次发布；不让附件逐条推动显示窗口。
                _ = try await Task.detached(priority: .userInitiated) {
                    try Persistence.appendConversationMessages(submissionMessages, to: submissionSessionID)
                }.value
            } else if !savesInputOnly {
                _ = try await appendConversationMessage(loadingMessage, to: currentSession.id)
            }
        } catch {
            addErrorMessage(
                NSLocalizedString("错误: 无法保存会话消息。", comment: "Unable to persist conversation messages"),
                sessionID: currentSession.id
            )
            requestStatusSubject.send(.error)
            return
        }
        // 请求以原子追加完成后的数据库顺序为准；读取放到后台，避免陈旧内存缓存
        // 裁掉此前由邮箱、同步或其他持久化入口写入的消息。
        let requestSessionID = currentSession.id
        let messages = await Task.detached(priority: .userInitiated) {
            Persistence.loadMessages(for: requestSessionID)
        }.value
        storeRuntimeMessagesSnapshot(messages, for: currentSession.id)
        publishMessagesIfCurrentSession(messages, for: currentSession.id)
        await consumePendingUserSteeringEvents(
            in: currentSession.id,
            includedMessageIDs: Set(messages.map(\.id))
        )
        if messageAuthorKind == .user, let primaryUserMessage {
            publishParticipantActivityIfNeeded(
                sessionID: currentSession.id,
                messageID: primaryUserMessage.id
            )
        }
        scheduleUserMessageAchievementDetectionIfNeeded(
            content: messageContent,
            userMessageCount: messages.filter { $0.role == .user }.count,
            sentAt: requestTimestamp,
            previousAssistantReply: previousAssistantReply
        )

        // 注意：当音频作为附件直接发送给模型时，不再需要后台转文字
        // 因为每次发送消息都会重新加载音频文件并以 base64 发送
        // UI 上通过 audioFileName 属性标识这是一条语音消息

        // 处理临时会话的转换
        if currentSession.isTemporary,
           !isTemporaryChatEnabled(for: currentSession.id),
           let sessionTitleSource = primaryUserMessage {
            wasTemporarySession = true // 标记此为首次交互
            currentSession.name = String(sessionTitleSource.content.prefix(20))
            currentSession.isTemporary = false
            if currentSessionSubject.value?.id == currentSession.id {
                currentSessionSubject.send(currentSession)
            }
            var updatedSessions = chatSessionsSubject.value
            if let index = updatedSessions.firstIndex(where: { $0.id == currentSession.id }) { updatedSessions[index] = currentSession }
            chatSessionsSubject.send(updatedSessions)
            Persistence.saveChatSessions(updatedSessions, removingUnlisted: false)
            logger.info("临时会话已转为永久会话: \(currentSession.name)")

            // 用户发送第一条消息时，立即异步生成标题（无需等待AI响应）
            let trimmedTitleSource = sessionTitleSource.content.trimmingCharacters(in: .whitespacesAndNewlines)
            let isPlaceholderTitle = trimmedTitleSource == audioPlaceholder
                || trimmedTitleSource == imagePlaceholder
                || trimmedTitleSource == filePlaceholder
                || trimmedTitleSource == videoPlaceholder
            if !trimmedTitleSource.isEmpty && !isPlaceholderTitle {
                let sessionIDForTitle = currentSession.id
                let userMessageForTitle = sessionTitleSource
                Task {
                    await self.generateAndApplySessionTitle(for: sessionIDForTitle, firstUserMessage: userMessageForTitle)
                }
            } else {
                logger.info("跳过自动标题生成：首条消息为空或仅包含附件占位。")
            }
        } else if !currentSession.isTemporary {
            // 老会话重新收到消息时，将其排到列表顶部
            await promoteSessionToTopIfNeeded(sessionID: currentSession.id)
        } else if let sessionTitleSource = primaryUserMessage,
                  currentSession.name == NSLocalizedString("新的对话", comment: "Default new chat session name") {
            currentSession.name = String(sessionTitleSource.content.prefix(20))
            if currentSessionSubject.value?.id == currentSession.id {
                currentSessionSubject.send(currentSession)
            }
            var updatedSessions = chatSessionsSubject.value
            if let index = updatedSessions.firstIndex(where: { $0.id == currentSession.id }) {
                updatedSessions[index] = currentSession
                chatSessionsSubject.send(updatedSessions)
            }
        }

        if savesInputOnly {
            await shortcutSubmission?.accepted(currentSession)
            if let conversationRun { _ = Persistence.updateConversationRunStatus(id: conversationRun.id, status: .completed) }
            emitSessionRequestStatus(.finished, sessionID: currentSession.id)
            return
        }
        emitSessionRequestStatus(.started, sessionID: currentSession.id)

        let agentCapabilities = AgentToolCapabilityPolicy.resolve(
            mode: effectiveLocalAgentMode,
            isToolContextIsolated: currentSession.isToolContextIsolationActive,
            localLinuxEnabled: AppConfigStore.boolValue(for: .localLinuxEnabled)
        )
        let shouldPrepareAgentRun = agentCapabilities.preparesAgentRun
        let includeLocalLinuxCapability = agentCapabilities.includesLocalLinuxTools
        let selectedMCPServerIDs = shouldPrepareAgentRun
            ? MCPServerStore.loadServers().filter(\.isSelectedForChat).map(\.id)
            : []
        let requestConfiguration = ConversationRunRequestConfiguration(
            modelIdentifier: selectedModel?.id,
            temperature: aiTemperature,
            topP: aiTopP,
            systemPrompt: systemPrompt,
            maxChatHistory: maxChatHistory,
            enableStreaming: enableStreaming,
            enhancedPrompt: currentSession.enhancedPrompt ?? enhancedPrompt,
            enableMemory: enableMemory,
            enableMemoryWrite: enableMemoryWrite,
            enableMemoryActiveRetrieval: enableMemoryActiveRetrieval,
            includeSystemTime: includeSystemTime,
            systemTimeInjectionPosition: systemTimeInjectionPosition,
            enablePeriodicTimeLandmark: enablePeriodicTimeLandmark,
            periodicTimeLandmarkIntervalMinutes: periodicTimeLandmarkIntervalMinutes,
            enableResponseSpeedMetrics: enableResponseSpeedMetrics,
            browserDataProfile: Persistence.browserAgentDataProfile(sessionID: currentSession.id),
            agentToolsEnabled: shouldPrepareAgentRun,
            localLinuxToolsEnabled: includeLocalLinuxCapability,
            selectedAgentMCPServerIDs: selectedMCPServerIDs
        )
        let isNewRootRun = conversationRun == nil
        var runtimeRun = conversationRun ?? ConversationRun(
            id: shortcutSubmission?.id ?? UUID(),
            sessionID: currentSession.id,
            requestConfiguration: requestConfiguration
        )
        runtimeRun.status = .running
        runtimeRun.startedAt = runtimeRun.startedAt ?? Date()
        runtimeRun.requestConfiguration = requestConfiguration
        runtimeRun.shortcutReadAloud = shortcutReadAloud ?? conversationRun?.shortcutReadAloud
        runtimeRun.requestConfiguration.shortcutSpeech?.managesNotifications = shortcutSubmission != nil || conversationRun?.shortcutManagesNotifications == true
        runtimeRun.loadingMessageID = loadingMessage.id
        let savedRun = Persistence.saveConversationRun(runtimeRun)
        if !savedRun, shortcutSubmission != nil {
            addErrorMessage(ETOSSystemEntryError.persistenceUnavailable.localizedDescription, sessionID: currentSession.id)
            emitSessionRequestStatus(.error, sessionID: currentSession.id)
            return
        }
        await shortcutSubmission?.accepted(currentSession)
        if isNewRootRun {
            _ = Persistence.saveConversationExecutionBudget(
                ConversationExecutionBudget(
                    rootRunID: runtimeRun.rootRunID,
                    maximumExecutions: ConversationExecutionBudgetPolicy.configuredMaximumExecutions(),
                    usedExecutions: 1
                )
            )
        }

        let runtimeRunID = runtimeRun.id
        let rootRuntimeRunID = runtimeRun.rootRunID
        let parentRuntimeRunID = runtimeRun.parentRunID

        let requestToken = UUID()
        guard installRequestContext(
            RequestExecutionContext(
                token: requestToken,
                task: nil,
                loadingMessageID: loadingMessage.id,
                imageGenerationContext: nil,
                conversationRunID: runtimeRun.id,
                rootConversationRunID: runtimeRun.rootRunID,
                shortcutReadAloud: runtimeRun.shortcutReadAloud,
                shortcutManagesNotifications: runtimeRun.shortcutManagesNotifications,
                shortcutInvocation: conversationRun == nil && shortcutReadAloud == true ? ShortcutReplySpeech.invocation : nil
            ),
            for: currentSession.id, groupRound: round
        ) else {
            _ = Persistence.updateConversationRunStatus(id: runtimeRunID, status: .cancelled)
            await removeMessage(withID: loadingMessage.id, in: currentSession.id)
            return
        }

        let requestTask = Task<Void, Error> { [weak self] in
            guard let self else { return }
            try Task.checkCancellation()
            var localAgentContext: AgentRuntimeContext?
            if includeLocalLinuxCapability {
                do {
                    let prepared = try await LocalAgentRuntimeContextManager.shared.beginRun(
                        sessionID: currentSession.id,
                        triggeringMessageID: responseAttempt.groupID,
                        runID: runtimeRunID,
                        rootRunID: rootRuntimeRunID,
                        parentRunID: parentRuntimeRunID,
                        selectedMCPServerIDs: selectedMCPServerIDs,
                        browserSessionID: currentSession.id
                    )
                    localAgentContext = prepared.context
                    _ = try await LocalLinuxRuntimeController.shared.ensureReady(trigger: .agentRequest)
                    try Task.checkCancellation()
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    await LocalAgentRuntimeContextManager.shared.finishRun(
                        id: runtimeRunID,
                        state: .failed
                    )
                    _ = Persistence.updateConversationRunStatus(
                        id: runtimeRunID,
                        status: .failed,
                        errorMessage: error.localizedDescription
                    )
                    self.addErrorMessage(
                        String(
                            format: NSLocalizedString("错误: 无法准备 Agent Run：%@", comment: "Prepare local Agent run failure"),
                            error.localizedDescription
                        ),
                        sessionID: currentSession.id
                    )
                    self.emitSessionRequestStatus(.error, sessionID: currentSession.id)
                    return
                }
            }
            let requestTooling = await self.resolveRequestTooling(
                for: currentSession,
                enableMemory: enableMemory,
                enableMemoryWrite: enableMemoryWrite,
                enableMemoryActiveRetrieval: enableMemoryActiveRetrieval,
                localAgentContext: localAgentContext,
                agentCapabilities: agentCapabilities,
                selectedAgentMCPServerIDs: Set(selectedMCPServerIDs)
            )
            try Task.checkCancellation()
            await self.executeMessageRequest(
                messages: messages,
                loadingMessageID: loadingMessage.id,
                currentSessionID: currentSession.id,
                userMessage: primaryUserMessage,
                wasTemporarySession: wasTemporarySession,
                aiTemperature: aiTemperature,
                aiTopP: aiTopP,
                systemPrompt: systemPrompt,
                maxChatHistory: maxChatHistory,
                enableStreaming: enableStreaming,
                enhancedPrompt: enhancedPrompt,
                tools: requestTooling.tools,
                localAgentPrompt: localAgentContext?.promptContent,
                enableMemory: requestTooling.policy.enableMemory,
                enableMemoryWrite: requestTooling.policy.enableMemoryWrite,
                enableMemoryActiveRetrieval: requestTooling.policy.enableMemoryActiveRetrieval,
                includeSystemTime: includeSystemTime,
                systemTimeInjectionPosition: systemTimeInjectionPosition,
                enablePeriodicTimeLandmark: enablePeriodicTimeLandmark,
                periodicTimeLandmarkIntervalMinutes: periodicTimeLandmarkIntervalMinutes,
                enableResponseSpeedMetrics: enableResponseSpeedMetrics,
                currentAudioAttachment: audioAttachment,
                currentImageAttachments: imageAttachments.filter {
                    savedImageFileNames.contains($0.fileName)
                },
                currentFileAttachments: fileAttachments
            )
        }
        updateRequestTask(requestTask, for: currentSession.id, token: requestToken)

        defer {
            clearRequestContextIfNeeded(for: currentSession.id, token: requestToken)
        }

        do {
            try await requestTask.value
            if let round, roleplayGroupTurns.owns(round, session: currentSession.id) {
                clearRequestContextIfNeeded(for: currentSession.id, token: requestToken)
                await generateRemainingGroupSpeakers(session: currentSession, token: round, configuration: requestConfiguration, after: loadingMessage)
            }
        } catch is CancellationError {
            logger.info("请求已被用户取消，将等待后续动作。")
        } catch {
            // URLError.cancelled 不会匹配 CancellationError，需要单独检测
            if isCancellationError(error) {
                logger.info("请求已被用户取消 (URLError)，将等待后续动作。")
            } else {
                logger.error("请求执行过程中出现未预期错误: \(error.localizedDescription)")
            }
        }
    }

    private func publishParticipantActivityIfNeeded(sessionID: UUID, messageID: UUID) {
        guard let origin = Persistence.loadConversationOrigin(childSessionID: sessionID),
              let parentSessionID = origin.parentSessionID else {
            return
        }
        _ = Persistence.saveConversationEvent(
            ConversationEvent(
                destinationSessionID: parentSessionID,
                sourceSessionID: sessionID,
                messageID: messageID,
                kind: .participantActivity,
                deliveryPolicy: .deliverOnly,
                payloadJSON: encodeConversationToolResult([
                    "conversation_id": sessionID.uuidString,
                    "activity": "user_message"
                ])
            )
        )
    }
}
