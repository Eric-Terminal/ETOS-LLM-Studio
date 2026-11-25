import Foundation

struct ProviderResponseDetailError: LocalizedError {
    let detail: String
    var errorDescription: String? { detail }
}

/// 自定义字段只替换命中的槽位。工具增量、签名、媒体和响应元数据都由原协议解析器负责。
struct ProviderMappedResponse {
    typealias Node = ProviderResponsePathResolver.Node
    enum Format { case chat, responses, anthropic, gemini, interactions }
    let resolver: ProviderResponsePathResolver
    let format: Format
    let streaming: Bool
    var content: [[Node]] = []
    var reasoning: [[Node]] = []
    var usage: [[Node]] = []
    var finish: [[Node]] = []
    var errors: [[Node]] = []
    var readsText = true
    var isFailure = false
    var hasNormalEnvelope = false
    private var geminiParts: [Node] = []

    init(_ payload: [String: Any], format: Format, streaming: Bool, mappings: ProviderResponseFieldMappings) {
        self.format = format
        self.streaming = streaming
        let root = Node(value: payload)
        resolver = ProviderResponsePathResolver(root: root, mappings: mappings)
        let event = (payload["event_type"] ?? payload["type"]) as? String ?? ""
        let delta = root.child("delta")
        let response = root.child("response")
        let interaction = root.child("interaction")
        func groups(_ nodes: Node?...) -> [[Node]] { nodes.compactMap { $0.map { [$0] } } }
        usage = groups(root.child("usage"))
        errors = groups(root.child("error"))
        switch format {
        case .chat:
            let choice = root.child("choices")?.firstElement
            let message = choice?.child(streaming ? "delta" : "message")
            content = groups(message)
            reasoning = content
            finish = groups(choice, message)
            hasNormalEnvelope = message != nil || (streaming && (payload["choices"] is [Any] || payload["usage"] is [String: Any]))
        case .responses:
            if streaming {
                let isLifecycle = event.hasPrefix("response.") && (
                    event.hasSuffix(".done") || event.hasSuffix(".added") ||
                    ["response.created", "response.queued", "response.in_progress", "response.completed",
                     "response.failed", "response.cancelled", "response.incomplete"].contains(event)
                )
                readsText = !isLifecycle && !event.hasPrefix("response.function_call_arguments.")
                hasNormalEnvelope = isLifecycle || (event.hasSuffix(".delta") && delta != nil)
                content = groups(delta)
                reasoning = content
                usage = groups(root.child("usage"), response?.child("usage"))
                finish = groups(response, response?.child("incomplete_details"))
                errors = groups(response?.child("error"), root.child("error"), response?.child("incomplete_details"))
            } else {
                let output = root.child("output")?.elements ?? []
                let messages = output.filter { $0.child("type")?.value as? String == "message" }
                content = [messages, messages.flatMap { $0.child("content")?.elements ?? [] }]
                reasoning = [output.filter { $0.child("type")?.value as? String == "reasoning" }]
                errors = groups(root.child("error"), root.child("incomplete_details"))
                hasNormalEnvelope = payload["output"] is [Any]
            }
        case .anthropic:
            if streaming {
                readsText = !["message_start", "message_delta", "message_stop", "content_block_start",
                              "content_block_stop", "ping"].contains(event)
                hasNormalEnvelope = !readsText || event == "content_block_delta"
                content = groups(delta)
                usage = groups(root.child("usage"), root.child("message")?.child("usage"), delta?.child("usage"))
                finish = groups(delta)
            } else {
                content = [root.child("content")?.elements ?? []]
                hasNormalEnvelope = payload["content"] is [Any]
            }
            reasoning = content
        case .gemini:
            let candidate = root.child("candidates")?.firstElement
            let body = candidate?.child("content")
            geminiParts = body?.child("parts")?.elements ?? []
            content = [geminiParts] + groups(body, candidate)
            reasoning = content
            usage = groups(root.child("usageMetadata"))
            finish = groups(candidate)
            hasNormalEnvelope = candidate != nil || (streaming && (payload["candidates"] is [Any] || payload["usageMetadata"] != nil))
        case .interactions:
            if streaming {
                readsText = !["step.stop", "interaction.created", "interaction.completed", "interaction.status_update",
                              "interaction.start", "interaction.in_progress"].contains(event)
                hasNormalEnvelope = !readsText || ["step.start", "step.delta"].contains(event)
                content = event == "step.start" ? groups(root.child("step")) : groups(delta, delta?.child("content"))
                reasoning = content
                usage = groups(root.child("usage"), interaction?.child("usage"), root.child("metadata")?.child("total_usage"))
                finish = groups(interaction)
            } else {
                let steps = root.child("steps")?.elements ?? []
                content = [steps.filter { $0.child("type")?.value as? String == "model_output" }]
                reasoning = [steps.filter { $0.child("type")?.value as? String == "thought" }]
                hasNormalEnvelope = payload["steps"] is [Any]
            }
            errors = groups(root.child("error"), root.child("errors")?.firstElement,
                            interaction?.child("error"), interaction?.child("errors")?.firstElement)
        }
        let failed = ["failed", "cancelled", "canceled", "incomplete"]
        if streaming && ["ping", "heartbeat", "keepalive"].contains(event) {
            readsText = false
            hasNormalEnvelope = true
        }
        isFailure = event == "error" || ["response.error", "response.failed", "response.incomplete", "response.cancelled"].contains(event)
            || [root, response, interaction].compactMap { $0 }.contains { node in
                if let error = node.child("error")?.value, !(error is NSNull) { return true }
                if format == .interactions, let errors = node.child("errors")?.value as? [Any], !errors.isEmpty { return true }
                return failed.contains(node.child("status")?.value as? String ?? "")
            }
    }

    var errorText: String? { resolver.text(.errorMessage, scopes: errors)?.value }

    func message(data: Data, parse: (Data) throws -> ChatMessage) throws -> ChatMessage {
        try message(recover: { try parse(JSONSerialization.data(withJSONObject: $0)) }) { try parse(data) }
    }

    func message(recover: ([String: Any]) throws -> ChatMessage, native: () throws -> ChatMessage) throws -> ChatMessage {
        let original: ChatMessage
        do {
            original = try native()
        } catch {
            if !isFailure, let part = overlay(nil, allowUnparsedError: false) {
                if let recovered = try? recover(nativeEnvelope(for: part)) {
                    return applyingFields(to: recovered)
                }
                return ChatMessage(role: .assistant, content: part.content ?? "", reasoningContent: part.reasoningContent,
                                   tokenUsage: part.tokenUsage)
            }
            guard let errorText else { throw error }
            throw ProviderResponseDetailError(detail: errorText)
        }
        if isFailure, let errorText {
            throw ProviderResponseDetailError(detail: errorText)
        }
        return applyingFields(to: original)
    }

    private func applyingFields(to original: ChatMessage) -> ChatMessage {
        let part = overlay(ChatMessagePart(content: original.content, reasoningContent: original.reasoningContent,
                                           tokenUsage: original.tokenUsage))
        var message = original
        message.content = part?.content ?? ""
        message.reasoningContent = part?.reasoningContent
        message.tokenUsage = part?.tokenUsage
        return message
    }

    func streamingPart(_ native: ChatMessagePart?, decode: (Data) -> ChatMessagePart?) -> ChatMessagePart? {
        if native == nil, !isFailure, let custom = overlay(nil, allowUnparsedError: false) {
            if (hasNormalEnvelope || !usage.isEmpty),
               let data = try? JSONSerialization.data(withJSONObject: nativeEnvelope(for: custom)),
               let recovered = decode(data) { return overlay(recovered) }
            return custom
        }
        return overlay(native)
    }

    func overlay(_ native: ChatMessagePart?, allowUnparsedError: Bool = true) -> ChatMessagePart? {
        var part = native ?? ChatMessagePart()
        var matched = false
        var tokens = part.tokenUsage ?? MessageTokenUsage(promptTokens: nil, completionTokens: nil, totalTokens: nil)
        for kind in ProviderResponseFieldKind.allCases {
            guard let key = kind.usageKey, let value = resolver.number(kind, scopes: usage) else { continue }
            tokens[keyPath: key] = value
            matched = true
        }
        let anthropicDerivedTotal = format == .anthropic &&
            !usage.joined().contains(where: { $0.child("cache_creation_input_tokens")?.value is NSNumber }) &&
            resolver.number(.cacheWriteTokens, scopes: usage) == nil
        if tokens.cacheWriteTokens == nil || anthropicDerivedTotal {
            if tokens.cacheWriteFiveMinuteTokens != nil || tokens.cacheWriteOneHourTokens != nil {
                tokens.cacheWriteTokens = MessageTokenUsage.cacheWriteTotal(fiveMinutes: tokens.cacheWriteFiveMinuteTokens,
                                                                            oneHour: tokens.cacheWriteOneHourTokens)
                part.cacheWriteTotalIsDerived = true
            }
        }
        part.tokenUsage = tokens.hasData ? tokens : nil
        if case .failed = part.streamTermination {
            if let errorText { part.streamTermination = .failed(reason: errorText) }
            return part
        }
        if isFailure {
            part.streamTermination = .failed(reason: errorText ?? (resolver.root.child("error")?.child("message")?.value as? String))
            return part
        }
        let body = readsText ? resolver.text(.content, scopes: content) : nil
        let thought = readsText ? resolver.text(.reasoningContent, scopes: reasoning) : nil
        let ending = resolver.text(.finishReason, scopes: finish)
        if let body { part.content = body.value }
        if let thought { part.reasoningContent = thought.value }
        if format == .gemini {
            if let thought, body == nil { excludeGeminiText(thought.sources, thinking: false, from: &part.content) }
            if let body, thought == nil { excludeGeminiText(body.sources, thinking: true, from: &part.reasoningContent) }
            if let thought, let body, !thought.sources.isDisjoint(with: body.sources) {
                // 两个自定义路径指向同一段时，思考通道优先，正文仍保留独立片段。
                let excluded = thought.sources
                let remaining = body.fragments.filter { !excluded.contains($0.location) }.compactMap { $0.value as? String }.joined()
                part.content = remaining.isEmpty ? nil : remaining
            }
        }
        if ending != nil { part.streamTermination = .completed }
        if native != nil || matched || body != nil || thought != nil || ending != nil { return part }
        if allowUnparsedError, !hasNormalEnvelope, let errorText { return ChatMessagePart(streamTermination: .failed(reason: errorText)) }
        return nil
    }

    private func excludeGeminiText(_ sources: Set<[String]>, thinking: Bool, from native: inout String?) {
        let parts = geminiParts.filter { ($0.child("thought")?.value as? Bool == true) == thinking }.compactMap { $0.child("text") }
        guard parts.contains(where: { sources.contains($0.location) }) else { return }
        native = nil
        for node in parts where !sources.contains(node.location) {
            guard let text = node.value as? String else { continue }
            if thinking && !streaming { appendSegment(text, to: &native) }
            else { native = (native ?? "") + text }
        }
    }
}
