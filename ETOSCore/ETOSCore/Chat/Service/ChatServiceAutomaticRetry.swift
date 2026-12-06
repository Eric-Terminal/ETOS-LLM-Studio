import Foundation

public struct ChatRequestRetryStatus: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case automatic
        case apiKey
    }

    public let kind: Kind
    public let attempt: Int
    public let maximumAttempts: Int
    /// 仅退避等待期间有值，请求发出后不再显示倒计时。
    public let remainingSeconds: Int?

    init(attempt: Int, maximumAttempts: Int, remainingSeconds: Int? = nil, kind: Kind = .automatic) {
        self.kind = kind
        self.attempt = attempt
        self.maximumAttempts = maximumAttempts
        self.remainingSeconds = remainingSeconds
    }

    public var thinkingText: String {
        if kind == .apiKey {
            return String(format: NSLocalizedString("正在思考·切换 Key(%d/%d)", comment: ""), attempt, maximumAttempts)
        }
        if let remainingSeconds {
            return String(
                format: NSLocalizedString("正在思考·重试(%d/%d)·%ds", comment: ""),
                attempt, maximumAttempts, remainingSeconds
            )
        }
        return String(format: NSLocalizedString("正在思考·重试(%d/%d)", comment: ""), attempt, maximumAttempts)
    }
}

public enum ChatRequestRetryPolicy {
    public static let defaultMaximumRetries = 3
    public static let allowedMaximumRetries = 0...10

    static func maximumRetries(from text: String) -> Int? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }),
              let count = Int(text), allowedMaximumRetries.contains(count) else { return nil }
        return count
    }

    static func delay(forRetry retry: Int) -> TimeInterval {
        min(30, pow(2, Double(max(0, min(retry - 1, 5)))))
    }

    static func isRetryable(_ error: Error, smartDetectionEnabled: Bool = true) -> Bool {
        // 用户主动停止或拒绝连接仍然结束请求，不受错误筛选开关影响。
        guard !(error is CancellationError), !NetworkConnectionSecurityError.isRejection(error) else { return false }
        guard smartDetectionEnabled else { return true }
        if case ChatService.NetworkError.badStatusCode(let code, _) = error {
            return [408, 429, 500, 502, 503, 504, 529].contains(code)
        }
        let nsError = error as NSError
        guard nsError.domain == NSURLErrorDomain else { return false }
        return [URLError.timedOut, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
                .networkConnectionLost, .notConnectedToInternet].contains { $0.rawValue == nsError.code }
    }
}

extension ChatService {
    /// 只重放当前模型请求；已完成的工具调用和附件预处理不会再次执行。
    func withAutomaticRequestRetries(
        request: URLRequest,
        provider: Provider,
        apiFormat: String,
        loadingMessageID: UUID,
        sessionID: UUID,
        requestLogContext: RequestLogContext,
        initialPrefill: ChatMessage?,
        initialAPIKey: String? = nil,
        prepareKeyRetryRequest: (URLRequest) async throws -> URLRequest = { $0 },
        operation: (URLRequest, String?, UUID, RequestLogContext, @escaping (Error) async -> Bool) async -> Void
    ) async {
        let (configuredMaximum, smartDetectionEnabled) = await MainActor.run {
            (AppConfigStore.shared.maximumRequestRetries, AppConfigStore.shared.requestRetrySmartDetectionEnabled)
        }
        let maximumRetries = min(10, max(0, configuredMaximum))
        let maximumKeyRetries = ProviderAPIKeyRetryPolicy.maximumRetries(for: provider)
        var retryCount = 0
        var keyRetryCount = 0
        var currentRequest = request
        var currentAPIKey = initialAPIKey ?? provider.selectedAPIKey(in: request)
        var currentLoadingID = loadingMessageID
        var currentLogContext = requestLogContext

        defer { setRequestRetryStatus(nil, messageID: currentLoadingID, sessionID: sessionID) }
        while !Task.isCancelled {
            var failure: Error?
            var retryKind: ChatRequestRetryStatus.Kind = .automatic
            var preserveInterruptedVersion = false
            RequestTransactionLogRegistry.bindRequest(
                currentRequest, requestID: currentLogContext.requestID,
                requestedAt: currentLogContext.requestedAt, providerName: currentLogContext.providerName,
                modelID: currentLogContext.modelID, isStreaming: currentLogContext.isStreaming
            )
            await operation(currentRequest, currentAPIKey, currentLoadingID, currentLogContext) { error in
                guard !Task.isCancelled else { return false }
                var hasGeneratedMedia = false
                if var delta = self.messagesSnapshot(for: sessionID).first(where: { $0.id == currentLoadingID }) {
                    // 显式预填充属于请求输入，只有其后的内容才算本次尝试的输出。
                    if let prefix = initialPrefill?.content, !prefix.isEmpty,
                       let range = delta.content.range(of: prefix, options: [.anchored, .literal]) {
                        delta.content.removeSubrange(range)
                    }
                    let parsed = self.parseResponseThoughtTags(from: delta, interrupted: true)
                    let hasGeneratedText = !parsed.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    hasGeneratedMedia = !(delta.imageFileNames ?? []).isEmpty || delta.audioFileName != nil
                    if smartDetectionEnabled && (hasGeneratedText || hasGeneratedMedia) { return false }
                    let reasoning = delta.reasoningContent ?? ""
                    preserveInterruptedVersion = hasGeneratedText || hasGeneratedMedia || !parsed.reasoning.isEmpty
                        || (!reasoning.isEmpty && reasoning != (initialPrefill?.reasoningContent ?? ""))
                }
                if keyRetryCount < maximumKeyRetries, !hasGeneratedMedia,
                   ProviderAPIKeyRetryPolicy.isRetryable(error) {
                    retryKind = .apiKey
                    failure = error
                    return true
                }
                guard retryCount < maximumRetries,
                      ChatRequestRetryPolicy.isRetryable(error, smartDetectionEnabled: smartDetectionEnabled) else { return false }
                retryKind = .automatic
                failure = error
                return true
            }
            guard let failure else { return }
            var interrupted = messagesSnapshot(for: sessionID)
            if let index = interrupted.firstIndex(where: { $0.id == currentLoadingID }) {
                interrupted[index] = finalizeInterruptedReasoningMessage(
                    interrupted[index], discardingPartialToolCalls: currentLogContext.isStreaming
                )
            }
            let persisted = await persistAndPublishStreamingMessages(
                interrupted, loadingMessageID: currentLoadingID, sessionID: sessionID
            )
            let partial = persisted.first { $0.id == currentLoadingID }
            let statusCode: Int?
            if case NetworkError.badStatusCode(let code, _) = failure { statusCode = code } else { statusCode = nil }
            persistRequestLog(
                context: currentLogContext, status: .failed, tokenUsage: partial?.tokenUsage,
                finishedAt: Date(), httpStatusCode: statusCode,
                errorKind: retryKind == .apiKey ? "api_key_retry" : "automatic_retry"
            )

            if retryKind == .apiKey {
                keyRetryCount += 1
            } else {
                retryCount += 1
                // 全局自动重试开始新一轮请求，换 Key 的预算重新计数，两个上限互不覆盖。
                keyRetryCount = 0
            }
            do {
                // 使用同一单调时钟计算等待和显示，挂起恢复后不会补跑过期倒计时。
                // 更新只存在于当前请求的退避期间，取消请求会同时结束等待。
                let clock = ContinuousClock()
                let delay = retryKind == .automatic ? ChatRequestRetryPolicy.delay(forRetry: retryCount) : 0
                let deadline = clock.now.advanced(by: .seconds(delay))
                while clock.now < deadline {
                    try Task.checkCancellation()
                    let remaining = clock.now.duration(to: deadline).components
                    let seconds = Int(remaining.seconds) + (remaining.attoseconds > 0 ? 1 : 0)
                    guard seconds > 0 else { break }
                    setRequestRetryStatus(
                        ChatRequestRetryStatus(
                            attempt: retryCount, maximumAttempts: maximumRetries, remainingSeconds: seconds
                        ),
                        messageID: currentLoadingID, sessionID: sessionID
                    )
                    try await clock.sleep(until: min(deadline, clock.now.advanced(by: .seconds(1))))
                }
                try Task.checkCancellation()
            } catch { return }

            if let partial, preserveInterruptedVersion {
                setRequestRetryStatus(nil, messageID: currentLoadingID, sessionID: sessionID)
                guard let retry = prepareMessageRetry(
                    targetMessage: partial, in: messagesSnapshot(for: sessionID),
                    prefill: false, restartingCurrentRequest: true
                ) else {
                    recordChatFailure(.other, source: currentLogContext.requestSource)
                    addErrorMessage(NSLocalizedString("错误: 无法构建 API 请求。", comment: ""), sessionID: sessionID)
                    emitSessionRequestStatus(.error, sessionID: sessionID)
                    return
                }
                if partial.roleplayCharacterID != nil { roleplayStore.copyMessageVariables(retry.copiedMessageIDs, sessionID: sessionID) }
                persistAndPublishMessages(retry.storedMessages, for: sessionID)
                currentLoadingID = retry.loadingMessage.id
                updateRequestLoadingMessageID(currentLoadingID, for: sessionID)
            }

            resetPartialResponseForRetry(messageID: currentLoadingID, sessionID: sessionID, initialPrefill: initialPrefill)
            if retryKind == .apiKey {
                (currentRequest, currentAPIKey) = provider.rotatingAPIKey(in: currentRequest, apiFormat: apiFormat, after: currentAPIKey)
                do {
                    currentRequest = try await prepareKeyRetryRequest(currentRequest)
                } catch {
                    guard !Task.isCancelled, !(error is CancellationError) else { return }
                    recordChatFailure(GuideChatErrorCategory.classify(error), source: currentLogContext.requestSource)
                    addErrorMessage(error.localizedDescription, sessionID: sessionID)
                    emitSessionRequestStatus(.error, sessionID: sessionID)
                    return
                }
            }
            setRequestRetryStatus(
                ChatRequestRetryStatus(
                    attempt: retryKind == .apiKey ? keyRetryCount : retryCount,
                    maximumAttempts: retryKind == .apiKey ? maximumKeyRetries : maximumRetries,
                    kind: retryKind
                ),
                messageID: currentLoadingID, sessionID: sessionID
            )
            currentLogContext = RequestLogContext(
                requestID: UUID(), sessionID: requestLogContext.sessionID,
                providerID: requestLogContext.providerID, providerName: requestLogContext.providerName,
                modelID: requestLogContext.modelID, requestSource: requestLogContext.requestSource,
                isStreaming: requestLogContext.isStreaming, requestedAt: Date(),
                modelReference: requestLogContext.modelReference, modelPricing: requestLogContext.modelPricing
            )
        }
    }

    func setRequestRetryStatus(_ status: ChatRequestRetryStatus?, messageID: UUID, sessionID: UUID) {
        var messages = messagesSnapshot(for: sessionID)
        guard let index = messages.firstIndex(where: { $0.id == messageID }),
              messages[index].requestRetryStatus != status else { return }
        messages[index].requestRetryStatus = status
        _ = publishStreamingMessages(messages, loadingMessageID: messageID, sessionID: sessionID)
    }

    private func resetPartialResponseForRetry(messageID: UUID, sessionID: UUID, initialPrefill: ChatMessage?) {
        var messages = messagesSnapshot(for: sessionID)
        guard let index = messages.firstIndex(where: { $0.id == messageID }) else { return }
        messages[index].content = initialPrefill?.content ?? ""
        messages[index].reasoningContent = initialPrefill?.reasoningContent
        messages[index].toolCalls = nil
        messages[index].toolCallsPlacement = nil
        messages[index].reasoningProviderSpecificFields = nil
        messages[index].providerResponseMetadata = nil
        messages[index].responseMetrics = nil
        messages[index].tokenUsage = nil
        messages[index].costEstimate = nil
        _ = publishStreamingMessages(messages, loadingMessageID: messageID, sessionID: sessionID)
    }
}
