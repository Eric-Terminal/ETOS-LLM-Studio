import Foundation

extension ProviderResponseFieldMappings {
    func errorMessage(in data: Data?, apiFormat: String) -> String? {
        guard !self[.errorMessage].isEmpty, let data,
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let format: ProviderMappedResponse.Format
        // 模型可覆盖提供商的协议。优先采用明确的错误信封，普通 error 对象由各协议共用。
        if payload["response"] != nil || payload["incomplete_details"] != nil || payload["object"] as? String == "response" {
            format = .responses
        } else if payload["interaction"] != nil || payload["errors"] != nil {
            format = .interactions
        } else {
            switch apiFormat {
            case "openai-responses": format = .responses
            case "anthropic": format = .anthropic
            case "gemini": format = .gemini
            case "gemini-interactions": format = .interactions
            default: format = .chat
            }
        }
        let streaming = payload["response"] != nil || payload["interaction"] != nil
        return ProviderMappedResponse(payload, format: format, streaming: streaming, mappings: self).errorText
    }
}

/// SSE 的 event 行和 data 行分开到达；状态只属于本次请求，不能放到跨会话共享的适配器上。
struct ProviderResponseStreamParser {
    let adapter: APIAdapter
    let provider: Provider
    private var expectsError = false
    private var anthropicReplay = AnthropicSearchReplay()
    private var interactionsSearchIndices = Set<Int>()
    private let capturesAnthropicSearch: Bool
    private var partialJSON = Data()
    private var partialUsesSSE = false
    private(set) var failureBody: String?
    private var fiveMinuteWrites: Int?
    private var oneHourWrites: Int?
    private var reportedWrites: Int?

    init(adapter: APIAdapter, provider: Provider, capturesAnthropicSearch: Bool = true) {
        self.capturesAnthropicSearch = capturesAnthropicSearch
        self.adapter = adapter
        self.provider = provider
    }

    mutating func parse(_ input: String) -> ChatMessagePart? {
        let mappings = provider.responseFieldMappings
        var line = input
        failureBody = nil
        if !mappings[.errorMessage].isEmpty {
            if line.hasPrefix("event:") {
                partialJSON.removeAll()
                expectsError = line.dropFirst(6).trimmingCharacters(in: .whitespaces) == "error"
                return nil
            }
            if line.isEmpty { expectsError = false }
            guard let assembled = assembledLine(line) else { return nil }
            line = assembled
            if expectsError, line.hasPrefix("data:") {
                expectsError = false
                if let message = mappings.errorMessage(in: Data(line.dropFirst(5).utf8), apiFormat: provider.apiFormat) {
                    failureBody = String(line.dropFirst(5))
                    return ChatMessagePart(streamTermination: .failed(reason: message))
                }
            }
            // 某些中转在 SSE 连接结尾直接写 JSON 错误体。先排除可解析的成功响应。
            if !line.hasPrefix("data:"), line.trimmingCharacters(in: .whitespaces).hasPrefix("{") {
                let data = Data(line.utf8)
                if (try? adapter.parseResponse(data: data, responseFieldMappings: mappings)) == nil,
                   let message = mappings.errorMessage(in: data, apiFormat: provider.apiFormat) {
                    failureBody = line
                    return ChatMessagePart(streamTermination: .failed(reason: message))
                }
            }
        }
        let parsed: ChatMessagePart?
        if let anthropic = adapter as? AnthropicAdapter {
            parsed = anthropic.parseStreamingResponse(line: line, responseFieldMappings: mappings, capturesSearch: capturesAnthropicSearch)
        } else {
            parsed = adapter.parseStreamingResponse(line: line, responseFieldMappings: mappings)
        }
        guard var part = parsed else { return nil }
        if capturesAnthropicSearch, adapter is AnthropicAdapter { anthropicReplay.consume(&part) }
        if adapter is GeminiInteractionsAdapter,
           case .dictionary(let operations) = part.providerResponseMetadata?[GeminiInteractionsAdapter.stepsKey] {
            for (key, operation) in operations {
                guard let index = Int(key), case .dictionary(let fields) = operation,
                      case .dictionary(let step) = fields["step"], case .string(let type) = step["type"] else { continue }
                if type == "tool_search_call" || type == "tool_search_result" { interactionsSearchIndices.insert(index) }
                else { interactionsSearchIndices.remove(index) }
            }
            if let deltas = part.toolCallDeltas, !interactionsSearchIndices.isEmpty {
                // 检索与函数调用共用 arguments_delta 事件，只有函数调用交给本地执行。
                let functions = deltas.filter { delta in
                    guard let index = delta.index else { return true }
                    return !interactionsSearchIndices.contains(index)
                }
                part.toolCallDeltas = functions.isEmpty ? nil : functions
            }
        }
        if !mappings[.errorMessage].isEmpty, case .failed = part.streamTermination, line.hasPrefix("data:") {
            failureBody = String(line.dropFirst(5))
        }
        if (!mappings[.cacheWriteFiveMinuteTokens].isEmpty || !mappings[.cacheWriteOneHourTokens].isEmpty),
           var usage = part.tokenUsage {
            fiveMinuteWrites = usage.cacheWriteFiveMinuteTokens ?? fiveMinuteWrites
            oneHourWrites = usage.cacheWriteOneHourTokens ?? oneHourWrites
            if !part.cacheWriteTotalIsDerived, let direct = usage.cacheWriteTokens { reportedWrites = direct }
            if part.cacheWriteTotalIsDerived {
                usage.cacheWriteTokens = reportedWrites ?? MessageTokenUsage.cacheWriteTotal(fiveMinutes: fiveMinuteWrites, oneHour: oneHourWrites)
                part.tokenUsage = usage
            }
        }
        return part
    }

    /// 裸 JSON 错误体可能带缩进，SSE 也允许同一事件使用多行 data。只暂存未闭合的对象，
    /// 避免为常见的单行增量重复解码，同时沿用网络层的错误体上限。
    private mutating func assembledLine(_ line: String) -> String? {
        if partialJSON.isEmpty && line.hasSuffix("}") { return line }
        let usesSSE = line.hasPrefix("data:")
        let fragment = (usesSSE ? line.dropFirst(5) : line[...]).trimmingCharacters(in: .whitespacesAndNewlines)
        if !partialJSON.isEmpty, (partialUsesSSE && line.isEmpty) || (usesSSE && !partialUsesSSE) {
            partialJSON.removeAll()
        }
        if partialJSON.isEmpty {
            guard fragment.hasPrefix("{"), !fragment.hasSuffix("}") else { return line }
            partialUsesSSE = usesSSE
        } else if line.isEmpty || line.hasPrefix(":") { return nil }
        guard partialJSON.count + fragment.utf8.count + 1 <= 64 * 1024 else {
            partialJSON.removeAll()
            return nil
        }
        partialJSON.append(contentsOf: fragment.utf8)
        partialJSON.append(0x0A)
        guard fragment.hasSuffix("}"), (try? JSONSerialization.jsonObject(with: partialJSON)) != nil else { return nil }
        let joined = String(decoding: partialJSON, as: UTF8.self)
        partialJSON.removeAll()
        return partialUsesSSE ? "data: " + joined : joined
    }
}
