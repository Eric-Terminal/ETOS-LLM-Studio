// ============================================================================
// ChatServiceResponsePipeline.swift
// ============================================================================
// ETOS LLM Studio
//
// 负责 ChatService 的流式响应接收、已解析消息收敛与工具调用编排。
// ============================================================================

import Foundation
import os.log

extension ChatService {
    func handleStreamedResponse(
        request: URLRequest,
        provider: Provider,
        selectedAPIKey: String? = nil,
        adapter: APIAdapter,
        loadingMessageID: UUID,
        currentSessionID: UUID,
        userMessage: ChatMessage?,
        wasTemporarySession: Bool,
        aiTemperature: Double,
        aiTopP: Double,
        systemPrompt: String,
        maxChatHistory: Int,
        availableTools: [InternalToolDefinition]?,
        presentation: RequestToolPresentation? = nil,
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
        responsesFullInputFallbackRequest: URLRequest? = nil,
        retryHandler: ((Error) async -> Bool)? = nil
    ) async {
        setMessageReceivingStream(true, messageID: loadingMessageID, sessionID: currentSessionID)
        defer { setMessageReceivingStream(false, messageID: loadingMessageID, sessionID: currentSessionID) }
        var latestTokenUsage: MessageTokenUsage?
        var trailingUnparsedResponseBody = ""
        var trailingUnparsedHTTPStatusCode: Int?
        var messages = messagesSnapshot(for: currentSessionID)
        let initialIndex = messages.streamingIndex(of: loadingMessageID)
        let hasContentPrefix = initialIndex.map { !messages[$0].content.isEmpty } ?? false
        let streamingDisplayMode = await MainActor.run {
            ChatStreamingDisplayMode.normalized(AppConfigStore.shared.chatStreamingDisplayMode)
        }
        var streamingPublishCoalescer = StreamingUIPublishCoalescer.platformDefault(
            displayMode: streamingDisplayMode
        )
        streamingPublishCoalescer.loadingIndex = initialIndex
        let shouldRecordRequestLog = AppConfigStore.boolValue(for: .requestLogEnabled)
        let shouldCaptureRawStreamingResponse = RequestLogCapturePolicy.shouldCaptureStreamingBody(
            requestLogEnabled: shouldRecordRequestLog,
            plainMessageEnabled: AppConfigStore.boolValue(for: .requestLogPlainMessageEnabled)
        )
        var rawStreamingResponseLines: [String]? = shouldCaptureRawStreamingResponse ? [] : nil
        var streamingResponseByteCount = 0
        var hasReceivedStreamingLine = false
        var streamTermination: ChatMessagePart.StreamTermination?
        var streamFailureResponse: (body: String, httpStatusCode: Int?)?
        let streamingSignpost = TelemetrySignpost.begin(
            .streamingResponseProcessing,
            correlatingWith: requestLogContext.requestID
        )
        defer {
            TelemetrySignpost.end(streamingSignpost)
        }

        func rawStreamingResponseBody() -> String {
            rawStreamingResponseLines?.joined(separator: "\n") ?? ""
        }

        func logCapturedStreamingResponse(isPartial: Bool = false, httpStatusCode: Int? = nil) {
            guard shouldRecordRequestLog, streamingResponseByteCount > 0 else { return }
            logResponseBodySnapshot(
                context: requestLogContext,
                request: request,
                body: rawStreamingResponseBody(),
                byteCount: streamingResponseByteCount,
                httpStatusCode: httpStatusCode,
                isPartial: isPartial,
                hasCapturedStreamingBody: rawStreamingResponseLines != nil
            )
        }

        do {
            let bytes = try await streamData(for: request, provider: provider)

            var toolCallBuilders: [Int: (id: String?, name: String?, arguments: String, providerSpecificFields: [String: JSONValue]?)] = [:]
            var toolCallOrder: [Int] = []
            var toolCallIndexByID: [String: Int] = [:]
            var latestOfficialCompletionTokens: Int?
            var accumulatedOutputText = ""
            var firstTokenAt: Date?
            var lastStreamPartReceivedAt: Date?
            var lastGeneratedDeltaAt: Date?
            var reasoningStartedAt: Date?
            var reasoningLastDeltaAt: Date?
            var reasoningCompletedAt: Date?
            var receivedDedicatedReasoning = false
            var isInsideInlineReasoning = false
            var inlineReasoningMayStartAtContentStart = true
            var inlineReasoningDetectionTail = ""
            var speedSamples: [MessageResponseMetrics.SpeedSample] = []
            var finalResponseCompletedAtForLog: Date?

            var parser = ProviderResponseStreamParser(adapter: adapter, provider: provider,
                capturesAnthropicSearch: presentation?.presentedTools.contains { $0.kind == .nativeToolSearch } == true)
            for try await line in bytes.lines {
                if shouldRecordRequestLog {
                    if hasReceivedStreamingLine {
                        streamingResponseByteCount += 1
                    }
                    streamingResponseByteCount += line.lengthOfBytes(using: .utf8)
                    hasReceivedStreamingLine = true
                }
                if shouldCaptureRawStreamingResponse {
                    rawStreamingResponseLines?.append(line)
                }

                guard let part = parser.parse(line) else {
                    updateTrailingUnparsedStreamingResponse(
                        with: line,
                        body: &trailingUnparsedResponseBody,
                        httpStatusCode: &trailingUnparsedHTTPStatusCode
                    )
                    continue
                }
                if let incomingTermination = part.streamTermination {
                    switch incomingTermination {
                    case .completed:
                        if streamTermination == nil {
                            streamTermination = .completed
                        }
                    case .failed:
                        streamTermination = incomingTermination
                        // 部分服务把 503 等错误装在 HTTP 200 的 SSE 事件里。
                        var failureBody = ""
                        var failureStatusCode: Int?
                        updateTrailingUnparsedStreamingResponse(
                            with: parser.failureBody ?? line, body: &failureBody, httpStatusCode: &failureStatusCode
                        )
                        streamFailureResponse = makeUnparsedStreamingResponseError(
                            body: failureBody, fallbackHTTPStatusCode: failureStatusCode
                        )
                    }
                }
                trailingUnparsedResponseBody = ""
                trailingUnparsedHTTPStatusCode = nil
                if let index = messages.streamingIndex(of: loadingMessageID, hint: streamingPublishCoalescer.loadingIndex) {
                    let previousStreamingMessage = messages[index]
                    var streamingMessage = previousStreamingMessage
                    let partReceivedAt = Date()
                    lastStreamPartReceivedAt = partReceivedAt
                    if let usage = part.tokenUsage {
                        let mergedUsage = mergeTokenUsage(existing: latestTokenUsage, incoming: usage)
                        latestTokenUsage = mergedUsage
                        streamingMessage.tokenUsage = mergedUsage
                        if let completionTokens = mergedUsage.completionTokens, completionTokens > 0 {
                            latestOfficialCompletionTokens = completionTokens
                        }
                    }
                    var didReceiveTextDelta = false
                    var didReceiveGeneratedDelta = false
                    var shouldForceStreamingPublish = false
                    if streamingMessage.requestRetryStatus != nil,
                       part.content?.isEmpty == false || part.reasoningContent?.isEmpty == false || part.toolCallDeltas?.isEmpty == false {
                        streamingMessage.requestRetryStatus = nil
                        shouldForceStreamingPublish = true
                    }
                    if let contentPart = part.content {
                        streamingMessage.content += contentPart
                        if !contentPart.isEmpty {
                            accumulatedOutputText += contentPart
                            didReceiveTextDelta = true
                            didReceiveGeneratedDelta = true
                            if previousStreamingMessage.content.isEmpty {
                                shouldForceStreamingPublish = true
                            }
                            updateReasoningTimingFromInlineThoughtTags(
                                in: contentPart,
                                receivedAt: partReceivedAt,
                                reasoningStartedAt: &reasoningStartedAt,
                                reasoningLastDeltaAt: &reasoningLastDeltaAt,
                                reasoningCompletedAt: &reasoningCompletedAt,
                                isInsideInlineReasoning: &isInsideInlineReasoning,
                                mayStartAtContentStart: &inlineReasoningMayStartAtContentStart,
                                detectionTail: &inlineReasoningDetectionTail
                            )
                            if receivedDedicatedReasoning && reasoningCompletedAt == nil {
                                reasoningCompletedAt = reasoningLastDeltaAt
                            }
                        }
                        if streamingMessage.role == .tool {
                            let trimmedContent = streamingMessage.content.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmedContent.isEmpty {
                                streamingMessage.role = .assistant
                                shouldForceStreamingPublish = true
                            }
                        }
                    }
                    if let reasoningPart = part.reasoningContent {
                        if streamingMessage.reasoningContent == nil { streamingMessage.reasoningContent = "" }
                        streamingMessage.reasoningContent! += reasoningPart
                        if !reasoningPart.isEmpty {
                            accumulatedOutputText += reasoningPart
                            didReceiveTextDelta = true
                            didReceiveGeneratedDelta = true
                            receivedDedicatedReasoning = true
                            if (previousStreamingMessage.reasoningContent ?? "").isEmpty {
                                shouldForceStreamingPublish = true
                            }
                            if reasoningStartedAt == nil {
                                reasoningStartedAt = partReceivedAt
                            }
                            reasoningLastDeltaAt = partReceivedAt
                            reasoningCompletedAt = nil
                        }
                        if streamingMessage.role == .tool {
                            let trimmedReasoning = streamingMessage.reasoningContent?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                            if !trimmedReasoning.isEmpty {
                                streamingMessage.role = .assistant
                                shouldForceStreamingPublish = true
                            }
                        }
                    }
                    if let reasoningProviderSpecificFields = part.reasoningProviderSpecificFields {
                        streamingMessage.reasoningProviderSpecificFields = mergeReasoningProviderSpecificFields(
                            existing: streamingMessage.reasoningProviderSpecificFields,
                            incoming: reasoningProviderSpecificFields
                        )
                    }
                    if let providerResponseMetadata = part.providerResponseMetadata {
                        streamingMessage.providerResponseMetadata = mergeProviderResponseMetadata(
                            existing: streamingMessage.providerResponseMetadata,
                            incoming: providerResponseMetadata
                        )
                    }
                    if let toolDeltas = part.toolCallDeltas, !toolDeltas.isEmpty {
                        didReceiveGeneratedDelta = true
                        for delta in toolDeltas {
                            let resolvedIndex: Int
                            if let id = delta.id, let existed = toolCallIndexByID[id] {
                                resolvedIndex = existed
                            } else if let explicitIndex = delta.index {
                                resolvedIndex = explicitIndex
                                if let id = delta.id {
                                    toolCallIndexByID[id] = explicitIndex
                                }
                            } else {
                                resolvedIndex = (toolCallOrder.last ?? -1) + 1
                                if let id = delta.id {
                                    toolCallIndexByID[id] = resolvedIndex
                                }
                            }
                            var builder = toolCallBuilders[resolvedIndex] ?? (id: nil, name: nil, arguments: "", providerSpecificFields: nil)
                            if let id = delta.id { builder.id = id }
                            if let nameFragment = delta.nameFragment, !nameFragment.isEmpty { builder.name = nameFragment }
                            if let argumentsReplacement = delta.argumentsReplacement {
                                builder.arguments = argumentsReplacement
                            } else if let argsFragment = delta.argumentsFragment, !argsFragment.isEmpty {
                                builder.arguments += argsFragment
                            }
                            if let providerSpecificFields = delta.providerSpecificFields, !providerSpecificFields.isEmpty {
                                builder.providerSpecificFields = mergeProviderResponseMetadata(
                                    existing: builder.providerSpecificFields,
                                    incoming: providerSpecificFields
                                )
                            }
                            toolCallBuilders[resolvedIndex] = builder
                            if !toolCallOrder.contains(resolvedIndex) {
                                toolCallOrder.append(resolvedIndex)
                            }
                        }
                        let partialToolCalls: [InternalToolCall] = toolCallOrder.compactMap { orderIdx in
                            guard let builder = toolCallBuilders[orderIdx], let name = builder.name else { return nil }
                            let id = builder.id ?? "tool-\(loadingMessageID.uuidString)-\(orderIdx)"
                            let resolvedName = resolveToolName(name, availableTools: availableTools ?? [])
                            return InternalToolCall(
                                id: id,
                                toolName: resolvedName,
                                arguments: builder.arguments.isEmpty ? "{}" : builder.arguments,
                                providerSpecificFields: builder.providerSpecificFields
                            )
                        }
                        if !partialToolCalls.isEmpty {
                            if streamingMessage.toolCallsPlacement == nil {
                                streamingMessage.toolCallsPlacement = inferredToolCallsPlacement(from: streamingMessage.content)
                            }
                            streamingMessage.toolCalls = partialToolCalls
                            let previousToolSignature = (previousStreamingMessage.toolCalls ?? []).map { "\($0.id)|\($0.toolName)" }
                            let currentToolSignature = partialToolCalls.map { "\($0.id)|\($0.toolName)" }
                            if previousToolSignature != currentToolSignature {
                                shouldForceStreamingPublish = true
                            }
                            if receivedDedicatedReasoning && reasoningCompletedAt == nil {
                                reasoningCompletedAt = reasoningLastDeltaAt
                            }
                        }
                    }
                    if didReceiveGeneratedDelta {
                        lastGeneratedDeltaAt = partReceivedAt
                    }
                    if enableResponseSpeedMetrics || reasoningStartedAt != nil {
                        if didReceiveTextDelta, firstTokenAt == nil {
                            firstTokenAt = partReceivedAt
                        }
                        let metricsSnapshotAt = lastGeneratedDeltaAt ?? partReceivedAt
                        let estimatedTokens = estimatedCompletionTokens(from: accumulatedOutputText)
                        let completionTokensForSpeed = latestOfficialCompletionTokens ?? (estimatedTokens > 0 ? estimatedTokens : nil)
                        let speed: Double?
                        if enableResponseSpeedMetrics {
                            speed = streamingTokenPerSecond(
                                tokens: completionTokensForSpeed,
                                requestStartedAt: requestStartedAt,
                                firstTokenAt: firstTokenAt,
                                snapshotAt: metricsSnapshotAt
                            )
                            appendSpeedSample(
                                to: &speedSamples,
                                elapsed: max(0, metricsSnapshotAt.timeIntervalSince(requestStartedAt)),
                                speed: speed
                            )
                        } else {
                            speed = nil
                        }
                        streamingMessage.responseMetrics = makeResponseMetrics(
                            requestStartedAt: requestStartedAt,
                            responseCompletedAt: nil,
                            totalResponseDuration: nil,
                            timeToFirstToken: enableResponseSpeedMetrics ? firstTokenAt.map { max(0, $0.timeIntervalSince(requestStartedAt)) } : nil,
                            reasoningStartedAt: reasoningStartedAt,
                            reasoningCompletedAt: reasoningCompletedAt,
                            completionTokensForSpeed: enableResponseSpeedMetrics ? completionTokensForSpeed : nil,
                            tokenPerSecond: speed,
                            isEstimated: enableResponseSpeedMetrics && latestOfficialCompletionTokens == nil && completionTokensForSpeed != nil,
                            speedSamples: enableResponseSpeedMetrics && !speedSamples.isEmpty ? speedSamples : nil
                        )
                    }
                    messages = publishStreamingMessage(
                        streamingMessage,
                        sessionID: currentSessionID,
                        coalescer: &streamingPublishCoalescer,
                        force: shouldForceStreamingPublish
                    )
                }
            }

            if let unparsedError = makeUnparsedStreamingResponseError(
                body: trailingUnparsedResponseBody,
                fallbackHTTPStatusCode: trailingUnparsedHTTPStatusCode
            ) {
                logCapturedStreamingResponse(isPartial: true, httpStatusCode: unparsedError.httpStatusCode)
                messages = flushPendingStreamingMessages(
                    messages,
                    loadingMessageID: loadingMessageID,
                    sessionID: currentSessionID,
                    coalescer: &streamingPublishCoalescer
                )
                let retryError: Error
                if let code = unparsedError.httpStatusCode {
                    retryError = NetworkError.badStatusCode(code: code, responseBody: Data(unparsedError.body.utf8))
                } else {
                    retryError = URLError(.badServerResponse)
                }
                if await retryHandler?(retryError) == true {
                    return
                }
                addErrorMessage(
                    unparsedErrorDescription(unparsedError.body, provider: provider),
                    sessionID: currentSessionID,
                    httpStatusCode: unparsedError.httpStatusCode
                )
                emitSessionRequestStatus(.error, sessionID: currentSessionID)
                persistRequestLog(
                    context: requestLogContext,
                    status: .failed,
                    tokenUsage: latestTokenUsage,
                    finishedAt: Date(),
                    httpStatusCode: unparsedError.httpStatusCode,
                    errorKind: "streaming_unparsed_error_response"
                )
                return
            }

            let terminationFailure: (reason: String, errorKind: String)?
            switch streamTermination {
            case .some(.failed(let reason)):
                let trimmedReason = reason?.trimmingCharacters(in: .whitespacesAndNewlines)
                terminationFailure = (
                    trimmedReason.flatMap { $0.isEmpty ? nil : $0 }
                        ?? URLError(.badServerResponse).localizedDescription,
                    "streaming_provider_failure"
                )
            case .some(.completed):
                terminationFailure = nil
            case nil:
                terminationFailure = adapter.requiresExplicitStreamingTermination
                    ? (URLError(.networkConnectionLost).localizedDescription, "streaming_unexpected_eof")
                    : nil
            }

            if let terminationFailure {
                logCapturedStreamingResponse(isPartial: true)
                messages = await persistAndPublishStreamingMessages(
                    messages,
                    loadingMessageID: loadingMessageID,
                    sessionID: currentSessionID
                )
                let retryError: Error
                if let failure = streamFailureResponse, let code = failure.httpStatusCode {
                    retryError = NetworkError.badStatusCode(code: code, responseBody: Data(failure.body.utf8))
                } else if streamTermination == nil {
                    retryError = URLError(.networkConnectionLost)
                } else {
                    retryError = URLError(.badServerResponse)
                }
                if await retryHandler?(retryError) == true {
                    return
                }
                await finalizeInterruptedReasoningMessageIfNeeded(
                    loadingMessageID: loadingMessageID,
                    in: currentSessionID
                )
                addErrorMessage(
                    String(
                        format: NSLocalizedString("流式传输错误: %@", comment: "Streaming error with description"),
                        terminationFailure.reason
                    ),
                    sessionID: currentSessionID,
                    httpStatusCode: streamFailureResponse?.httpStatusCode
                )
                emitSessionRequestStatus(.error, sessionID: currentSessionID)
                persistRequestLog(
                    context: requestLogContext,
                    status: .failed,
                    tokenUsage: latestTokenUsage,
                    finishedAt: Date(),
                    errorKind: terminationFailure.errorKind,
                    chatFailureCategory: GuideChatErrorCategory.classify(retryError)
                )
                return
            }

            var finalAssistantMessage: ChatMessage?
            if let index = messages.streamingIndex(of: loadingMessageID, hint: streamingPublishCoalescer.loadingIndex) {
                let (finalContent, extractedReasoning) = parseResponseThoughtTags(
                    from: messages[index], trimWhitespace: !hasContentPrefix
                )
                messages[index].content = finalContent
                if !extractedReasoning.isEmpty {
                    if messages[index].reasoningContent == nil { messages[index].reasoningContent = "" }
                    messages[index].reasoningContent! += "\n" + extractedReasoning
                }
                if messages[index].toolCalls == nil && !toolCallOrder.isEmpty {
                    let finalToolCalls: [InternalToolCall] = toolCallOrder.compactMap { orderIdx in
                        guard let builder = toolCallBuilders[orderIdx], let name = builder.name else {
                            logger.error("流式响应中检测到未完成的工具调用 (index: \(orderIdx))，缺少名称。")
                            return nil
                        }
                        let id = builder.id ?? "tool-\(loadingMessageID.uuidString)-\(orderIdx)"
                        let resolvedName = resolveToolName(name, availableTools: availableTools ?? [])
                        return InternalToolCall(
                            id: id,
                            toolName: resolvedName,
                            arguments: builder.arguments.isEmpty ? "{}" : builder.arguments,
                            providerSpecificFields: builder.providerSpecificFields
                        )
                    }
                    if !finalToolCalls.isEmpty {
                        if messages[index].toolCallsPlacement == nil {
                            messages[index].toolCallsPlacement = inferredToolCallsPlacement(from: messages[index].content)
                        }
                        messages[index].toolCalls = finalToolCalls
                    }
                }
                if let latestTokenUsage {
                    messages[index].tokenUsage = latestTokenUsage
                    if let completionTokens = latestTokenUsage.completionTokens, completionTokens > 0 {
                        latestOfficialCompletionTokens = completionTokens
                    }
                }
                let responseCompletedAt = effectiveStreamResponseCompletedAt(
                    lastGeneratedDeltaAt: lastGeneratedDeltaAt,
                    lastStreamPartReceivedAt: lastStreamPartReceivedAt,
                    fallbackCompletedAt: Date()
                )
                finalResponseCompletedAtForLog = responseCompletedAt
                if reasoningStartedAt == nil,
                   !extractedReasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    reasoningStartedAt = requestStartedAt
                    reasoningLastDeltaAt = lastGeneratedDeltaAt ?? responseCompletedAt
                    reasoningCompletedAt = responseCompletedAt
                }
                if reasoningStartedAt != nil && reasoningCompletedAt == nil {
                    reasoningCompletedAt = reasoningLastDeltaAt ?? responseCompletedAt
                }
                if enableResponseSpeedMetrics || reasoningStartedAt != nil {
                    let totalDuration = max(0, responseCompletedAt.timeIntervalSince(requestStartedAt))
                    let estimatedTokens = estimatedCompletionTokens(from: accumulatedOutputText)
                    let completionTokensForSpeed = latestOfficialCompletionTokens ?? (estimatedTokens > 0 ? estimatedTokens : nil)
                    let finalSpeed: Double?
                    if enableResponseSpeedMetrics {
                        finalSpeed = streamingTokenPerSecond(
                            tokens: completionTokensForSpeed,
                            requestStartedAt: requestStartedAt,
                            firstTokenAt: firstTokenAt,
                            snapshotAt: responseCompletedAt
                        )
                        appendSpeedSample(
                            to: &speedSamples,
                            elapsed: totalDuration,
                            speed: finalSpeed
                        )
                    } else {
                        finalSpeed = nil
                    }
                    messages[index].responseMetrics = makeResponseMetrics(
                        requestStartedAt: requestStartedAt,
                        responseCompletedAt: enableResponseSpeedMetrics ? responseCompletedAt : nil,
                        totalResponseDuration: enableResponseSpeedMetrics ? totalDuration : nil,
                        timeToFirstToken: enableResponseSpeedMetrics ? firstTokenAt.map { max(0, $0.timeIntervalSince(requestStartedAt)) } : nil,
                        reasoningStartedAt: reasoningStartedAt,
                        reasoningCompletedAt: reasoningCompletedAt,
                        completionTokensForSpeed: enableResponseSpeedMetrics ? completionTokensForSpeed : nil,
                        tokenPerSecond: finalSpeed,
                        isEstimated: enableResponseSpeedMetrics && latestOfficialCompletionTokens == nil && completionTokensForSpeed != nil,
                        speedSamples: enableResponseSpeedMetrics && !speedSamples.isEmpty ? speedSamples : nil
                    )
                }
                finalizeResponsesGeneratedImages(in: &messages[index])
                attachOpenAIResponsesRequestMetadata(
                    to: &messages[index],
                    request: request,
                    messagesBeforeResponse: messages
                )
                attachCostEstimateIfPossible(to: &messages[index], using: requestLogContext)
                finalAssistantMessage = messages[index]
                messages = await persistAndPublishStreamingMessages(
                    messages,
                    loadingMessageID: loadingMessageID,
                    sessionID: currentSessionID
                )
            }

            if let finalAssistantMessage = finalAssistantMessage {
                let finishedAt = finalResponseCompletedAtForLog ?? finalAssistantMessage.responseMetrics?.responseCompletedAt ?? Date()
                logCapturedStreamingResponse()
                persistRequestLog(
                    context: requestLogContext,
                    status: .success,
                    tokenUsage: finalAssistantMessage.tokenUsage,
                    finishedAt: finishedAt
                )
                await processResponseMessage(
                    responseMessage: finalAssistantMessage,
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
                    enableStreaming: true,
                    enableMemory: enableMemory,
                    enableMemoryWrite: enableMemoryWrite,
                    enableMemoryActiveRetrieval: enableMemoryActiveRetrieval,
                    includeSystemTime: includeSystemTime,
                    systemTimeInjectionPosition: systemTimeInjectionPosition,
                    enablePeriodicTimeLandmark: enablePeriodicTimeLandmark,
                    periodicTimeLandmarkIntervalMinutes: periodicTimeLandmarkIntervalMinutes,
                    isPrefillResponse: hasContentPrefix
                )
            } else {
                logCapturedStreamingResponse()
                persistRequestLog(
                    context: requestLogContext,
                    status: .success,
                    tokenUsage: nil,
                    finishedAt: Date()
                )
                await finishSessionRequestAndCleanupFileHistory(sessionID: currentSessionID)
            }
        } catch is CancellationError {
            logger.info("流式请求在处理中被取消。")
            logCapturedStreamingResponse(isPartial: true)
            messages = flushPendingStreamingMessages(
                messages,
                loadingMessageID: loadingMessageID,
                sessionID: currentSessionID,
                coalescer: &streamingPublishCoalescer
            )
            await finalizeInterruptedReasoningMessageIfNeeded(loadingMessageID: loadingMessageID, in: currentSessionID)
            persistRequestLog(
                context: requestLogContext,
                status: .cancelled,
                tokenUsage: latestTokenUsage,
                finishedAt: Date(),
                errorKind: "cancelled"
            )
        } catch NetworkError.badStatusCode(let code, let bodyData) {
            let bodySnippet = responseBodySnippet(from: bodyData, provider: provider)
            logResponseBodySnapshot(
                context: requestLogContext,
                request: request,
                bodyData: bodyData,
                httpStatusCode: code
            )
            if let fallbackRequest = responsesFullInputFallbackRequest,
               isOpenAIResponsesPreviousResponseMissing(statusCode: code, bodyData: bodyData) {
                logger.info("Responses previous_response_id 已失效，正在改用完整 input 重试。")
                await handleStreamedResponse(
                    request: fallbackRequest,
                    provider: provider,
                    selectedAPIKey: selectedAPIKey,
                    adapter: adapter,
                    loadingMessageID: loadingMessageID,
                    currentSessionID: currentSessionID,
                    userMessage: userMessage,
                    wasTemporarySession: wasTemporarySession,
                    aiTemperature: aiTemperature,
                    aiTopP: aiTopP,
                    systemPrompt: systemPrompt,
                    maxChatHistory: maxChatHistory,
                    availableTools: availableTools,
                    presentation: presentation,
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
                    responsesFullInputFallbackRequest: nil,
                    retryHandler: retryHandler
                )
                return
            }
            messages = flushPendingStreamingMessages(
                messages,
                loadingMessageID: loadingMessageID,
                sessionID: currentSessionID,
                coalescer: &streamingPublishCoalescer
            )
            if await retryHandler?(NetworkError.badStatusCode(code: code, responseBody: bodyData)) == true {
                return
            }
            addErrorMessage(bodySnippet, sessionID: currentSessionID, httpStatusCode: code)
            emitSessionRequestStatus(.error, sessionID: currentSessionID)
            persistRequestLog(
                context: requestLogContext,
                status: .failed,
                tokenUsage: latestTokenUsage,
                finishedAt: Date(),
                httpStatusCode: code,
                errorKind: "bad_status_code"
            )
        } catch {
            if isCancellationError(error) {
                recordChatFailure(GuideChatErrorCategory.classify(error), source: requestLogContext.requestSource)
                logger.info("流式请求在处理中被取消 (URLError)。")
                logCapturedStreamingResponse(isPartial: true)
                messages = flushPendingStreamingMessages(
                    messages,
                    loadingMessageID: loadingMessageID,
                    sessionID: currentSessionID,
                    coalescer: &streamingPublishCoalescer
                )
                await finalizeInterruptedReasoningMessageIfNeeded(loadingMessageID: loadingMessageID, in: currentSessionID)
                persistRequestLog(
                    context: requestLogContext,
                    status: .cancelled,
                    tokenUsage: latestTokenUsage,
                    finishedAt: Date(),
                    errorKind: "cancelled"
                )
            } else {
                // 将最后一批增量纳入中断判断和历史版本。
                messages = flushPendingStreamingMessages(
                    messages, loadingMessageID: loadingMessageID,
                    sessionID: currentSessionID, coalescer: &streamingPublishCoalescer
                )
                let retryError: Error
                if let unparsedError = makeUnparsedStreamingResponseError(
                    body: trailingUnparsedResponseBody, fallbackHTTPStatusCode: trailingUnparsedHTTPStatusCode
                ), let code = unparsedError.httpStatusCode {
                    retryError = NetworkError.badStatusCode(code: code, responseBody: Data(unparsedError.body.utf8))
                } else {
                    retryError = error
                }
                if await retryHandler?(retryError) == true {
                    logCapturedStreamingResponse(isPartial: true)
                    return
                }
                if let unparsedError = makeUnparsedStreamingResponseError(
                    body: trailingUnparsedResponseBody,
                    fallbackHTTPStatusCode: trailingUnparsedHTTPStatusCode
                ) {
                    logCapturedStreamingResponse(isPartial: true, httpStatusCode: unparsedError.httpStatusCode)
                    messages = flushPendingStreamingMessages(
                        messages,
                        loadingMessageID: loadingMessageID,
                        sessionID: currentSessionID,
                        coalescer: &streamingPublishCoalescer
                    )
                    addErrorMessage(
                        unparsedErrorDescription(unparsedError.body, provider: provider),
                        sessionID: currentSessionID,
                        httpStatusCode: unparsedError.httpStatusCode
                    )
                    emitSessionRequestStatus(.error, sessionID: currentSessionID)
                    persistRequestLog(
                        context: requestLogContext,
                        status: .failed,
                        tokenUsage: latestTokenUsage,
                        finishedAt: Date(),
                        httpStatusCode: unparsedError.httpStatusCode,
                        errorKind: "streaming_unparsed_error_response"
                    )
                } else {
                    logCapturedStreamingResponse(isPartial: true)
                    messages = flushPendingStreamingMessages(
                        messages,
                        loadingMessageID: loadingMessageID,
                        sessionID: currentSessionID,
                        coalescer: &streamingPublishCoalescer
                    )
                    addErrorMessage(String(
                        format: NSLocalizedString("流式传输错误: %@", comment: "Streaming error with description"),
                        error.localizedDescription
                    ), sessionID: currentSessionID)
                    emitSessionRequestStatus(.error, sessionID: currentSessionID)
                    persistRequestLog(
                        context: requestLogContext,
                        status: .failed,
                        tokenUsage: latestTokenUsage,
                        finishedAt: Date(),
                        errorKind: "streaming_error",
                        chatFailureCategory: GuideChatErrorCategory.classify(error)
                    )
                }
            }
        }
    }

}
