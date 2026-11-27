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
        let hasContentPrefix = messages.first { $0.id == loadingMessageID }?.content.isEmpty == false
        let streamingDisplayMode = await MainActor.run {
            ChatStreamingDisplayMode.normalized(AppConfigStore.shared.chatStreamingDisplayMode)
        }
        var streamingPublishCoalescer = StreamingUIPublishCoalescer.platformDefault(
            displayMode: streamingDisplayMode
        )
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

            var parser = ProviderResponseStreamParser(adapter: adapter, provider: provider)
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
                if let index = messages.firstIndex(where: { $0.id == loadingMessageID }) {
                    let previousStreamingMessage = messages[index]
                    let partReceivedAt = Date()
                    lastStreamPartReceivedAt = partReceivedAt
                    if let usage = part.tokenUsage {
                        let mergedUsage = mergeTokenUsage(existing: latestTokenUsage, incoming: usage)
                        latestTokenUsage = mergedUsage
                        messages[index].tokenUsage = mergedUsage
                        if let completionTokens = mergedUsage.completionTokens, completionTokens > 0 {
                            latestOfficialCompletionTokens = completionTokens
                        }
                    }
                    var didReceiveTextDelta = false
                    var didReceiveGeneratedDelta = false
                    var shouldForceStreamingPublish = false
                    if messages[index].requestRetryStatus != nil,
                       part.content?.isEmpty == false || part.reasoningContent?.isEmpty == false || part.toolCallDeltas?.isEmpty == false {
                        messages[index].requestRetryStatus = nil
                        shouldForceStreamingPublish = true
                    }
                    if let contentPart = part.content {
                        messages[index].content += contentPart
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
                        if messages[index].role == .tool {
                            let trimmedContent = messages[index].content.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmedContent.isEmpty {
                                messages[index].role = .assistant
                                shouldForceStreamingPublish = true
                            }
                        }
                    }
                    if let reasoningPart = part.reasoningContent {
                        if messages[index].reasoningContent == nil { messages[index].reasoningContent = "" }
                        messages[index].reasoningContent! += reasoningPart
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
                        if messages[index].role == .tool {
                            let trimmedReasoning = messages[index].reasoningContent?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                            if !trimmedReasoning.isEmpty {
                                messages[index].role = .assistant
                                shouldForceStreamingPublish = true
                            }
                        }
                    }
                    if let reasoningProviderSpecificFields = part.reasoningProviderSpecificFields {
                        messages[index].reasoningProviderSpecificFields = mergeReasoningProviderSpecificFields(
                            existing: messages[index].reasoningProviderSpecificFields,
                            incoming: reasoningProviderSpecificFields
                        )
                    }
                    if let providerResponseMetadata = part.providerResponseMetadata {
                        messages[index].providerResponseMetadata = mergeProviderResponseMetadata(
                            existing: messages[index].providerResponseMetadata,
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
                            if messages[index].toolCallsPlacement == nil {
                                messages[index].toolCallsPlacement = inferredToolCallsPlacement(from: messages[index].content)
                            }
                            messages[index].toolCalls = partialToolCalls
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
                        messages[index].responseMetrics = makeResponseMetrics(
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
                    messages = publishStreamingMessages(
                        messages,
                        loadingMessageID: loadingMessageID,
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
            if let index = messages.firstIndex(where: { $0.id == loadingMessageID }) {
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
                // 重试前刷新未发布的尾部 token，确保预填充从真实接收边界开始。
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

        let toolDefs = availableTools ?? []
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
                    triggeringMessageID: activeAttemptMetadata?.groupID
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
                            triggeringMessageID: activeAttemptMetadata?.groupID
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
                        triggeringMessageID: activeAttemptMetadata?.groupID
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
