// ============================================================================
// ChatServiceResponseExecution.swift
// ============================================================================
// ETOS LLM Studio
//
// 负责 ChatService 的响应执行、消息发布与标准响应处理。
// ============================================================================

import Foundation
import Combine
import os.log

extension ChatService {
    /// 仅在内存中保留“最近一条助手消息”的流式速度采样，避免历史样本长期占用内存。
    private func normalizedMessagesForRuntime(
        _ messages: [ChatMessage],
        keepingSpeedSamplesFor preferredMessageID: UUID? = nil
    ) -> [ChatMessage] {
        guard !messages.isEmpty else { return messages }
        let keepMessageID = preferredMessageID ?? messages.last(where: { $0.role == .assistant })?.id

        return messages.map { message in
            guard var metrics = message.responseMetrics, metrics.speedSamples != nil else {
                return message
            }
            if let keepMessageID, message.id == keepMessageID {
                return message
            }
            var trimmedMessage = message
            metrics.speedSamples = nil
            trimmedMessage.responseMetrics = metrics
            return trimmedMessage
        }
    }

    /// 将流式采样作为临时 UI 数据，不写入磁盘，避免会话文件膨胀。
    private func normalizedMessagesForPersistence(_ messages: [ChatMessage]) -> [ChatMessage] {
        messages.map { message in
            guard var metrics = message.responseMetrics, metrics.speedSamples != nil else {
                return message
            }
            var trimmedMessage = message
            metrics.speedSamples = nil
            trimmedMessage.responseMetrics = metrics
            return trimmedMessage
        }
    }

    func publishMessagesIfCurrentSession(
        _ messages: [ChatMessage],
        for sessionID: UUID?,
        keepingSpeedSamplesFor preferredMessageID: UUID? = nil
    ) {
        if let sessionID { sessionMessageUpdates.send((sessionID, messages)) }
        guard currentSessionSubject.value?.id == sessionID else { return }
        let normalized = normalizedMessagesForRuntime(messages, keepingSpeedSamplesFor: preferredMessageID)
        messagesForSessionSubject.send(normalized)
    }

    func messagesByMergingStreamingUpdate(
        _ streamingMessages: [ChatMessage],
        loadingMessageID: UUID,
        sessionID: UUID
    ) -> [ChatMessage] {
        guard let streamingIndex = streamingMessages.firstIndex(where: { $0.id == loadingMessageID }) else {
            return streamingMessages
        }
        var latestMessages = messagesSnapshot(for: sessionID)
        guard let latestIndex = latestMessages.firstIndex(where: { $0.id == loadingMessageID }) else {
            return latestMessages
        }
        latestMessages[latestIndex] = streamingMessages[streamingIndex]
        return latestMessages
    }

    func publishStreamingMessages(
        _ messages: [ChatMessage],
        loadingMessageID: UUID,
        sessionID: UUID
    ) -> [ChatMessage] {
        let merged = messagesByMergingStreamingUpdate(
            messages,
            loadingMessageID: loadingMessageID,
            sessionID: sessionID
        )
        storeRuntimeMessagesSnapshot(merged, for: sessionID)
        publishMessagesIfCurrentSession(merged, for: sessionID, keepingSpeedSamplesFor: loadingMessageID)
        return merged
    }

    func publishStreamingMessages(
        _ messages: [ChatMessage],
        loadingMessageID: UUID,
        sessionID: UUID,
        coalescer: inout StreamingUIPublishCoalescer,
        force: Bool = false
    ) -> [ChatMessage] {
        let merged = messagesByMergingStreamingUpdate(
            messages,
            loadingMessageID: loadingMessageID,
            sessionID: sessionID
        )
        storeRuntimeMessagesSnapshot(merged, for: sessionID)
        if coalescer.shouldPublish(force: force) {
            publishMessagesIfCurrentSession(merged, for: sessionID, keepingSpeedSamplesFor: loadingMessageID)
        }
        return merged
    }

    func flushPendingStreamingMessages(
        _ messages: [ChatMessage],
        loadingMessageID: UUID,
        sessionID: UUID,
        coalescer: inout StreamingUIPublishCoalescer
    ) -> [ChatMessage] {
        let merged = messagesByMergingStreamingUpdate(
            messages,
            loadingMessageID: loadingMessageID,
            sessionID: sessionID
        )
        storeRuntimeMessagesSnapshot(merged, for: sessionID)
        if coalescer.shouldFlushPending() {
            publishMessagesIfCurrentSession(merged, for: sessionID, keepingSpeedSamplesFor: loadingMessageID)
        }
        return merged
    }

    func persistAndPublishStreamingMessages(
        _ messages: [ChatMessage],
        loadingMessageID: UUID,
        sessionID: UUID
    ) async -> [ChatMessage] {
        guard let updatedMessage = messages.first(where: { $0.id == loadingMessageID }) else {
            return messagesSnapshot(for: sessionID)
        }
        do {
            _ = try await upsertConversationMessage(
                updatedMessage,
                to: sessionID,
                keepingSpeedSamplesFor: loadingMessageID
            )
        } catch {
            logger.error("原子保存流式回复失败：\(error.localizedDescription)")
        }
        return messagesSnapshot(for: sessionID)
    }

    func persistMessages(_ messages: [ChatMessage], for sessionID: UUID) {
        storeRuntimeMessagesSnapshot(messages, for: sessionID)
        guard !isTemporaryChatEnabled(for: sessionID) else { return }
        let persisted = normalizedMessagesForPersistence(messages)
        Persistence.saveMessages(persisted, for: sessionID)
    }

    func handleStandardResponse(
        request: URLRequest,
        provider: Provider,
        selectedAPIKey: String? = nil,
        adapter: APIAdapter,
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
        enableMemory: Bool,
        enableMemoryWrite: Bool,
        enableMemoryActiveRetrieval: Bool,
        includeSystemTime: Bool,
        systemTimeInjectionPosition: SystemTimeInjectionPosition,
        enablePeriodicTimeLandmark: Bool,
        periodicTimeLandmarkIntervalMinutes: Int,
        enableResponseSpeedMetrics: Bool,
        requestStartedAt: Date,
        requestLogContext: RequestLogContext,
        messagesBeforeResponse: [ChatMessage] = [],
        responsesFullInputFallbackRequest: URLRequest? = nil,
        retryHandler: ((Error) async -> Bool)? = nil
    ) async {
        let responsePrefix = messagesSnapshot(for: currentSessionID).first { $0.id == loadingMessageID }
        do {
            let data = try await fetchData(for: request, provider: provider)
            let rawResponse = String(data: data, encoding: .utf8) ?? NSLocalizedString("<二进制数据，无法以 UTF-8 解码>", comment: "Fallback for non-UTF8 response body")
            logger.log("[Log] 收到 AI 响应体，共 \(data.count) 字节。")
            logResponseBodySnapshot(
                context: requestLogContext,
                request: request,
                bodyData: data
            )

            do {
                var parsedMessage = try adapter.parseResponse(data: data, responseFieldMappings: provider.responseFieldMappings)
                // 非流式返回只包含新增后缀；流式接收器已直接追加到同一占位消息。
                if let prefix = responsePrefix {
                    parsedMessage.content = prefix.content + parsedMessage.content
                    parsedMessage.reasoningContent = (prefix.reasoningContent ?? "") + (parsedMessage.reasoningContent ?? "")
                }
                let embeddedImageFileNames = extractGeneratedImagesFromAPIResponseBody(data)
                if !embeddedImageFileNames.isEmpty {
                    parsedMessage.imageFileNames = (parsedMessage.imageFileNames ?? []) + embeddedImageFileNames
                }
                parsedMessage.providerResponseMetadata = compactResponsesImageGenerationMetadata(
                    parsedMessage.providerResponseMetadata
                )
                attachOpenAIResponsesRequestMetadata(
                    to: &parsedMessage,
                    request: request,
                    messagesBeforeResponse: messagesBeforeResponse
                )
                let responseCompletedAt = Date()
                let totalDuration = max(0, responseCompletedAt.timeIntervalSince(requestStartedAt))
                if enableResponseSpeedMetrics {
                    let completionTokens = parsedMessage.tokenUsage?.completionTokens
                    parsedMessage.responseMetrics = makeResponseMetrics(
                        requestStartedAt: requestStartedAt,
                        responseCompletedAt: responseCompletedAt,
                        totalResponseDuration: totalDuration,
                        timeToFirstToken: nil,
                        completionTokensForSpeed: completionTokens,
                        tokenPerSecond: tokenPerSecond(tokens: completionTokens, elapsed: totalDuration),
                        isEstimated: false
                    )
                }
                if !(parsedMessage.reasoningContent ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ensureReasoningTimingIfNeeded(
                        for: &parsedMessage,
                        fallbackRequestStartedAt: requestStartedAt,
                        fallbackCompletedAt: responseCompletedAt
                    )
                }
                attachCostEstimateIfPossible(to: &parsedMessage, using: requestLogContext)
                persistRequestLog(
                    context: requestLogContext,
                    status: .success,
                    tokenUsage: parsedMessage.tokenUsage,
                    finishedAt: Date()
                )
                await processResponseMessage(
                    responseMessage: parsedMessage,
                    balanceProvider: provider,
                    balanceAPIKey: selectedAPIKey ?? provider.selectedAPIKey(in: request),
                    loadingMessageID: loadingMessageID,
                    currentSessionID: currentSessionID,
                    userMessage: userMessage,
                    wasTemporarySession: wasTemporarySession,
                    availableTools: availableTools,
                    presentation: presentation,
                    aiTemperature: aiTemperature,
                    aiTopP: aiTopP,
                    systemPrompt: systemPrompt,
                    maxChatHistory: maxChatHistory,
                    enableStreaming: false,
                    enableMemory: enableMemory,
                    enableMemoryWrite: enableMemoryWrite,
                    enableMemoryActiveRetrieval: enableMemoryActiveRetrieval,
                    includeSystemTime: includeSystemTime,
                    systemTimeInjectionPosition: systemTimeInjectionPosition,
                    enablePeriodicTimeLandmark: enablePeriodicTimeLandmark,
                    periodicTimeLandmarkIntervalMinutes: periodicTimeLandmarkIntervalMinutes,
                    isPrefillResponse: responsePrefix?.content.isEmpty == false
                )
            } catch is CancellationError {
                logger.info("请求在解析阶段被取消，已忽略后续处理。")
                persistRequestLog(
                    context: requestLogContext,
                    status: .cancelled,
                    tokenUsage: nil,
                    finishedAt: Date(),
                    errorKind: "cancelled"
                )
            } catch {
                if isCancellationError(error) { throw error }
                if await retryHandler?(error) == true { return }
                logger.error("解析响应失败: \(error.localizedDescription)")
                let detail = (error as? ProviderResponseDetailError)?.detail
                addErrorMessage(detail ?? String(
                    format: NSLocalizedString("解析响应失败，请查看原始响应:\n%@", comment: "Response parse failed with raw response"),
                    rawResponse
                ), sessionID: currentSessionID)
                emitSessionRequestStatus(.error, sessionID: currentSessionID)
                persistRequestLog(
                    context: requestLogContext,
                    status: .failed,
                    tokenUsage: nil,
                    finishedAt: Date(),
                    errorKind: "parse_response_failed"
                )
            }
        } catch is CancellationError {
            logger.info("请求在拉取数据时被取消。")
            persistRequestLog(
                context: requestLogContext,
                status: .cancelled,
                tokenUsage: nil,
                finishedAt: Date(),
                errorKind: "cancelled"
            )
        } catch NetworkError.badStatusCode(let code, let bodyData) {
            logResponseBodySnapshot(
                context: requestLogContext,
                request: request,
                bodyData: bodyData,
                httpStatusCode: code
            )
            if let fallbackRequest = responsesFullInputFallbackRequest,
               isOpenAIResponsesPreviousResponseMissing(statusCode: code, bodyData: bodyData) {
                logger.info("Responses previous_response_id 已失效，正在改用完整 input 重试。")
                await handleStandardResponse(
                    request: fallbackRequest,
                    provider: provider,
                    selectedAPIKey: selectedAPIKey,
                    adapter: adapter,
                    loadingMessageID: loadingMessageID,
                    currentSessionID: currentSessionID,
                    userMessage: userMessage,
                    wasTemporarySession: wasTemporarySession,
                    availableTools: availableTools,
                    presentation: presentation,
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
                    messagesBeforeResponse: messagesBeforeResponse,
                    responsesFullInputFallbackRequest: nil,
                    retryHandler: retryHandler
                )
                return
            }
            if await retryHandler?(NetworkError.badStatusCode(code: code, responseBody: bodyData)) == true {
                return
            }
            let bodyString = responseBodySnippet(from: bodyData, provider: provider)
            addErrorMessage(bodyString, sessionID: currentSessionID, httpStatusCode: code)
            emitSessionRequestStatus(.error, sessionID: currentSessionID)
            persistRequestLog(
                context: requestLogContext,
                status: .failed,
                tokenUsage: nil,
                finishedAt: Date(),
                httpStatusCode: code,
                errorKind: "bad_status_code"
            )
        } catch {
            if isCancellationError(error) {
                recordChatFailure(GuideChatErrorCategory.classify(error), source: requestLogContext.requestSource)
                logger.info("请求在拉取数据时被取消 (URLError)。")
                persistRequestLog(
                    context: requestLogContext,
                    status: .cancelled,
                    tokenUsage: nil,
                    finishedAt: Date(),
                    errorKind: "cancelled"
                )
            } else {
                if await retryHandler?(error) == true { return }
                addErrorMessage(String(
                    format: NSLocalizedString("网络错误: %@", comment: "Network error with description"),
                    error.localizedDescription
                ), sessionID: currentSessionID)
                emitSessionRequestStatus(.error, sessionID: currentSessionID)
                persistRequestLog(
                    context: requestLogContext,
                    status: .failed,
                    tokenUsage: nil,
                    finishedAt: Date(),
                    errorKind: "network_error",
                    chatFailureCategory: GuideChatErrorCategory.classify(error)
                )
            }
        }
    }

    func scheduleAchievementUnlockIfNeeded(_ id: AchievementID) {
        Task.detached(priority: .utility) {
            let hasUnlocked = await AchievementCenter.shared.hasUnlocked(id: id)
            guard !hasUnlocked else { return }
            await AchievementCenter.shared.unlock(id: id)
        }
    }
}
