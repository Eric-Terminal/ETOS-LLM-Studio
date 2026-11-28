import Foundation
import os.log

extension ChatService {
    /// 处理已解析的聊天消息，包含所有工具调用和 UI 更新的核心逻辑。
    func processResponseMessage(
        responseMessage: ChatMessage,
        balanceProvider: Provider? = nil,
        balanceAPIKey: String? = nil,
        loadingMessageID: UUID,
        currentSessionID: UUID,
        userMessage: ChatMessage?,
        wasTemporarySession: Bool,
        availableTools: [InternalToolDefinition]?,
        presentation: RequestToolPresentation? = nil,
        aiTemperature: Double,
        aiTopP: Double,
        systemPrompt: String,
        maxChatHistory: Int,
        enableStreaming: Bool = false,
        enableMemory: Bool,
        enableMemoryWrite: Bool,
        enableMemoryActiveRetrieval: Bool = false,
        includeSystemTime: Bool,
        systemTimeInjectionPosition: SystemTimeInjectionPosition = .front,
        enablePeriodicTimeLandmark: Bool = false,
        periodicTimeLandmarkIntervalMinutes: Int = 30,
        isPrefillResponse: Bool = false
    ) async {
        var responseMessage = responseMessage
        responseMessage.isReceivingStream = false
        if let reasoning = responseMessage.reasoningContent {
            let normalized = normalizeEscapedNewlinesIfNeeded(reasoning)
            responseMessage.reasoningContent = normalized.isEmpty ? nil : normalized
        }

        // 续写须保留原文缩进与拼接边界；只拆分推理标签，不裁掉已有空白。
        let (finalContent, extractedReasoning) = parseResponseThoughtTags(
            from: responseMessage, trimWhitespace: !isPrefillResponse
        )
        responseMessage.content = finalContent
        if isPrefillResponse {
            // 服务端缓存只代表本次后缀，不能冒充本地合并后的完整消息。
            // 使用空字典覆盖流式占位上的旧元数据，让后续完整历史发送合并正文。
            responseMessage.providerResponseMetadata = [:]
        }
        if !extractedReasoning.isEmpty {
            let normalizedExtracted = normalizeEscapedNewlinesIfNeeded(extractedReasoning)
            if !normalizedExtracted.isEmpty {
                if let existing = responseMessage.reasoningContent, !existing.isEmpty {
                    responseMessage.reasoningContent = existing + "\n" + normalizedExtracted
                } else {
                    responseMessage.reasoningContent = normalizedExtracted
                }
            }
        }
        ensureReasoningTimingIfNeeded(for: &responseMessage)

        if enableStreaming {
            finalizeResponsesGeneratedImages(in: &responseMessage)
        }

        scheduleAssistantReplyAchievementDetectionIfNeeded(responseMessage.content)

        if let toolCalls = responseMessage.toolCalls {
            let resolvedCalls = resolveToolCalls(toolCalls, availableTools: availableTools ?? [])
            let filteredCalls = resolvedCalls.filter { !sanitizedToolName($0.toolName).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            if filteredCalls.count != resolvedCalls.count {
                logger.warning("检测到工具调用缺少有效名称，已忽略无效项。")
            }
            responseMessage.toolCalls = filteredCalls.isEmpty ? nil : filteredCalls
        }
        if responseMessage.toolCalls != nil, responseMessage.toolCallsPlacement == nil {
            responseMessage.toolCallsPlacement = inferredToolCallsPlacement(from: responseMessage.content)
        }

        // 流式与非流式在这里得到同一份定稿，避免把增量、推理或工具原始输出重复读出。
        await readShortcutResponseIfNeeded(responseMessage, messageID: loadingMessageID, sessionID: currentSessionID)

        guard let toolCalls = responseMessage.toolCalls, !toolCalls.isEmpty else {
            await updateMessage(with: responseMessage, for: loadingMessageID, in: currentSessionID)
            if let provider = balanceProvider, let query = provider.balanceQuery, query.isEnabled,
               query.autoRefreshAfterReply {
                Task {
                    await ProviderBalanceService.shared.refresh(provider, automatic: true, apiKey: balanceAPIKey)
                }
            }
            scheduleReasoningSummaryIfNeeded(for: loadingMessageID, in: currentSessionID)
            scheduleConversationMemoryUpdateIfNeeded(for: currentSessionID, enableMemory: enableMemory)
            scheduleLongTermMemoryConsolidationIfNeeded(for: currentSessionID, enableMemory: enableMemory)
            await finishSessionRequestAndCleanupFileHistory(sessionID: currentSessionID)
            return
        }

        await updateMessage(with: responseMessage, for: loadingMessageID, in: currentSessionID)
        scheduleReasoningSummaryIfNeeded(for: loadingMessageID, in: currentSessionID)
        let toolCallMessageID = loadingMessageID
        await ensureToolCallsVisible(toolCalls, in: toolCallMessageID, sessionID: currentSessionID)
        let activeAttemptMetadata = responseAttemptMetadata(for: toolCallMessageID, in: currentSessionID)
            ?? responseAttemptMetadata(from: responseMessage)
        let speaker = messagesSnapshot(for: currentSessionID).first { $0.id == toolCallMessageID }
        let activeAgentRunID = conversationRunIDs(for: currentSessionID)?.runID

        let gatewayTools = presentation?.gatewayEntries.isEmpty == false ? [RequestToolPresentation.inspect, RequestToolPresentation.call] : []
        let toolDefs = (availableTools ?? []) + gatewayTools
        if toolDefs.isEmpty {
            logger.info("当前未提供任何工具定义，忽略 AI 返回的 \(toolCalls.count) 个工具调用。")
            await finishSessionRequestAndCleanupFileHistory(sessionID: currentSessionID)
            return
        }
        let blockingCalls = toolCalls.filter { tc in
            toolDefs.first { $0.name == tc.toolName }?.isBlocking == true
        }
        let nonBlockingCalls = toolCalls.filter { tc in
            toolDefs.first { $0.name == tc.toolName }?.isBlocking != true
        }

        let hasAssistantContent = !responseMessage.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        var blockingResultMessages: [ChatMessage] = []
        var shouldAwaitUserSupplement = false
        var shouldPauseForConversation = false
        if !blockingCalls.isEmpty {
            logger.info("正在执行 \(blockingCalls.count) 个阻塞式工具，即将进入二次调用流程...")
            for toolCall in blockingCalls {
                let outcome = await handleToolCall(
                    toolCall,
                    sessionID: currentSessionID,
                    agentRunID: activeAgentRunID,
                    triggeringMessageID: activeAttemptMetadata?.groupID,
                    presentation: presentation
                )
                if let toolResult = outcome.toolResult {
                    await attachToolResult(
                        toolResult,
                        disposition: outcome.resultDisposition,
                        to: toolCall.id,
                        toolName: toolCall.toolName,
                        loadingMessageID: toolCallMessageID,
                        sessionID: currentSessionID
                    )
                }
                if outcome.shouldPauseForConversation {
                    shouldPauseForConversation = true
                    break
                }
                var outcomeMessage = outcome.message
                outcomeMessage.roleplayCharacterID = speaker?.roleplayCharacterID
                outcomeMessage.roleplayCharacterNameSnapshot = speaker?.roleplayCharacterNameSnapshot
                applyResponseAttemptMetadata(activeAttemptMetadata, to: &outcomeMessage)
                blockingResultMessages.append(outcomeMessage)
                if outcome.shouldAwaitUserSupplement {
                    shouldAwaitUserSupplement = true
                    break
                }
            }
        }

        if shouldPauseForConversation {
            roleplayGroupTurns.setAuto(currentSessionID, operation: nil)
            roleplayGroupTurns.finish(currentSessionID)
            if !blockingResultMessages.isEmpty {
                _ = try? await insertConversationResponseAttemptMessagesAtomically(
                    blockingResultMessages,
                    afterAttemptOf: toolCallMessageID,
                    in: currentSessionID
                )
            }
            await finishSessionRequestAndCleanupFileHistory(sessionID: currentSessionID)
            return
        }

        if shouldAwaitUserSupplement {
            roleplayGroupTurns.setAuto(currentSessionID, operation: nil)
            roleplayGroupTurns.finish(currentSessionID)
            _ = try? await insertConversationResponseAttemptMessagesAtomically(
                blockingResultMessages,
                afterAttemptOf: toolCallMessageID,
                in: currentSessionID
            )
            await finishSessionRequestAndCleanupFileHistory(sessionID: currentSessionID)
            return
        }

        var nonBlockingResultsForFollowUp: [ChatMessage] = []
        if !nonBlockingCalls.isEmpty {
            // 已有阻塞工具时必然会续写；这一轮的其他结果也必须收齐后一起发送，
            // 避免后台回写与续写占位消息竞争插入位置，或让模型看不到已执行的调用。
            if hasAssistantContent && blockingCalls.isEmpty {
                logger.info("在后台启动 \(nonBlockingCalls.count) 个非阻塞式工具...")
                Task {
                    for toolCall in nonBlockingCalls {
                        let outcome = await handleToolCall(
                            toolCall,
                            sessionID: currentSessionID,
                            agentRunID: activeAgentRunID,
                            triggeringMessageID: activeAttemptMetadata?.groupID,
                            presentation: presentation
                        )
                        if let toolResult = outcome.toolResult {
                            await attachToolResult(
                                toolResult,
                                disposition: outcome.resultDisposition,
                                to: toolCall.id,
                                toolName: toolCall.toolName,
                                loadingMessageID: toolCallMessageID,
                                sessionID: currentSessionID
                            )
                        }
                        var outcomeMessage = outcome.message
                        outcomeMessage.roleplayCharacterID = speaker?.roleplayCharacterID
                        outcomeMessage.roleplayCharacterNameSnapshot = speaker?.roleplayCharacterNameSnapshot
                        self.applyResponseAttemptMetadata(activeAttemptMetadata, to: &outcomeMessage)
                        _ = try? await self.insertConversationResponseAttemptMessagesAtomically(
                            [outcomeMessage],
                            afterAttemptOf: toolCallMessageID,
                            in: currentSessionID
                        )
                        logger.info("  - 非阻塞式工具 '\(toolCall.toolName)' 已在后台执行完毕并保存了结果。")
                    }
                }
            } else {
                logger.info("本轮需要工具续写，将等待非阻塞式工具执行结果后一起发起二次调用。")
                for toolCall in nonBlockingCalls {
                    let outcome = await handleToolCall(
                        toolCall,
                        sessionID: currentSessionID,
                        agentRunID: activeAgentRunID,
                        triggeringMessageID: activeAttemptMetadata?.groupID,
                        presentation: presentation
                    )
                    if let toolResult = outcome.toolResult {
                        await attachToolResult(
                            toolResult,
                            disposition: outcome.resultDisposition,
                            to: toolCall.id,
                            toolName: toolCall.toolName,
                            loadingMessageID: toolCallMessageID,
                            sessionID: currentSessionID
                        )
                    }
                    var outcomeMessage = outcome.message
                    outcomeMessage.roleplayCharacterID = speaker?.roleplayCharacterID
                    outcomeMessage.roleplayCharacterNameSnapshot = speaker?.roleplayCharacterNameSnapshot
                    applyResponseAttemptMetadata(activeAttemptMetadata, to: &outcomeMessage)
                    nonBlockingResultsForFollowUp.append(outcomeMessage)
                    if outcome.shouldAwaitUserSupplement {
                        shouldAwaitUserSupplement = true
                        break
                    }
                }
            }
        }

        if shouldAwaitUserSupplement {
            roleplayGroupTurns.setAuto(currentSessionID, operation: nil)
            roleplayGroupTurns.finish(currentSessionID)
            _ = try? await insertConversationResponseAttemptMessagesAtomically(
                blockingResultMessages + nonBlockingResultsForFollowUp,
                afterAttemptOf: toolCallMessageID,
                in: currentSessionID
            )
            await finishSessionRequestAndCleanupFileHistory(sessionID: currentSessionID)
            return
        }

        let shouldTriggerFollowUp = !blockingResultMessages.isEmpty || !nonBlockingResultsForFollowUp.isEmpty

        if shouldTriggerFollowUp {
            var followUpLoadingMessage = ChatMessage(
                role: .assistant,
                content: "",
                requestedAt: Date(), roleplayCharacterID: speaker?.roleplayCharacterID,
                roleplayCharacterNameSnapshot: speaker?.roleplayCharacterNameSnapshot
            )
            applyResponseAttemptMetadata(activeAttemptMetadata, to: &followUpLoadingMessage)
            let updatedMessages: [ChatMessage]
            do {
                updatedMessages = try await insertConversationResponseAttemptMessagesAtomically(
                    blockingResultMessages + nonBlockingResultsForFollowUp + [followUpLoadingMessage],
                    afterAttemptOf: toolCallMessageID,
                    in: currentSessionID
                )
            } catch {
                logger.error("原子保存工具续写消息失败：\(error.localizedDescription)")
                emitSessionRequestStatus(.error, sessionID: currentSessionID)
                return
            }
            await consumePendingUserSteeringEvents(
                in: currentSessionID,
                includedMessageIDs: Set(updatedMessages.map(\.id))
            )
            updateRequestLoadingMessageID(followUpLoadingMessage.id, for: currentSessionID)

            logger.info("正在将工具结果发回 AI 以生成最终回复...")
            await executeMessageRequest(
                messages: updatedMessages, loadingMessageID: followUpLoadingMessage.id, currentSessionID: currentSessionID,
                userMessage: userMessage, wasTemporarySession: wasTemporarySession, aiTemperature: aiTemperature,
                aiTopP: aiTopP, systemPrompt: systemPrompt, maxChatHistory: maxChatHistory,
                enableStreaming: enableStreaming, enhancedPrompt: nil, tools: availableTools,
                localAgentPrompt: conversationRunIDs(for: currentSessionID)
                    .flatMap { Persistence.loadLocalAgentRun(id: $0.runID)?.context.promptContent },
                enableMemory: enableMemory, enableMemoryWrite: enableMemoryWrite,
                enableMemoryActiveRetrieval: enableMemoryActiveRetrieval,
                includeSystemTime: includeSystemTime,
                systemTimeInjectionPosition: systemTimeInjectionPosition,
                enablePeriodicTimeLandmark: enablePeriodicTimeLandmark,
                periodicTimeLandmarkIntervalMinutes: periodicTimeLandmarkIntervalMinutes,
                enableResponseSpeedMetrics: false,
                currentAudioAttachment: nil,
                currentImageAttachments: [],
                currentFileAttachments: []
            )
        } else {
            scheduleConversationMemoryUpdateIfNeeded(for: currentSessionID, enableMemory: enableMemory)
            scheduleLongTermMemoryConsolidationIfNeeded(for: currentSessionID, enableMemory: enableMemory)
            await finishSessionRequestAndCleanupFileHistory(sessionID: currentSessionID)
        }
    }

    func finishSessionRequestAndCleanupFileHistory(sessionID: UUID) async {
        let runID = conversationRunIDs(for: sessionID)?.runID
        emitSessionRequestStatus(.finished, sessionID: sessionID)
        guard let runID,
              Persistence.loadConversationRun(id: runID)?.status.isTerminal == true else {
            return
        }
        if Persistence.loadLocalAgentRun(id: runID)?.state == .running {
            await LocalAgentRuntimeContextManager.shared.finishRun(id: runID, state: .completed)
        } else {
            await SkillAllowedToolRuntime.shared.finishRun(id: runID)
            await LocalAgentFileToolExecutor.shared.finishRun(id: runID)
        }
    }

}
