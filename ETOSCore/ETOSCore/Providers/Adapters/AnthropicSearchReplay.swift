import Foundation

/// 每个 SSE 解析器独占一份累积状态，只有包含服务端工具的消息才需要保存原始块。
struct AnthropicSearchReplay {
    static let key = "anthropic_search_content"
    static let operationKey = "anthropic_stream_block_event"
    private var blocks: [Int: [String: JSONValue]] = [:]
    private var partialInputs: [Int: String] = [:]
    private var hostedIndices = Set<Int>()

    static func isHosted(_ type: String) -> Bool {
        type == "server_tool_use" || type == "tool_search_tool_result"
    }

    static func metadata(from data: Data, hasSearch: Bool) -> [String: JSONValue]? {
        guard hasSearch, let response = try? JSONDecoder().decode([String: JSONValue].self, from: data),
              case .array(let blocks) = response["content"] else { return nil }
        return [key: .array(blocks)]
    }

    static func streamOperation(_ data: Data) -> JSONValue? {
        guard let event = try? JSONDecoder().decode([String: JSONValue].self, from: data),
              case .int = event["index"], event["content_block"] != nil || event["delta"] != nil else { return nil }
        return .dictionary(event)
    }

    mutating func consume(_ part: inout ChatMessagePart) {
        if let operation = part.providerResponseMetadata?.removeValue(forKey: Self.operationKey),
           case .dictionary(let event) = operation, case .int(let index) = event["index"] {
            if case .dictionary(let block) = event["content_block"] {
                blocks[index] = block
                if case .string(let type) = block["type"], Self.isHosted(type) { hostedIndices.insert(index) }
            } else if case .dictionary(let delta) = event["delta"] {
                switch delta["type"] {
                case .string("input_json_delta"):
                    if case .string(let text) = delta["partial_json"] { partialInputs[index, default: ""] += text }
                    if hostedIndices.contains(index) { part.toolCallDeltas = nil }
                case .string("text_delta"): append(delta["text"], key: "text", index: index)
                case .string("thinking_delta"): append(delta["thinking"], key: "thinking", index: index)
                case .string("signature_delta"): append(delta["signature"], key: "signature", index: index)
                case .string("citations_delta"):
                    if let citation = delta["citation"] {
                        var citations: [JSONValue] = []
                        if case .array(let previous) = blocks[index]?["citations"] { citations = previous }
                        blocks[index]?["citations"] = .array(citations + [citation])
                    }
                default: break
                }
            }
            if part.providerResponseMetadata?.isEmpty == true { part.providerResponseMetadata = nil }
        }
        guard case .completed = part.streamTermination, !hostedIndices.isEmpty else { return }
        for (index, text) in partialInputs where !text.isEmpty {
            guard let arguments = DeferredToolGateway.object(text) else { return }
            blocks[index]?["input"] = .dictionary(arguments)
        }
        let ordered = blocks.keys.sorted().compactMap { blocks[$0].map(JSONValue.dictionary) }
        part.providerResponseMetadata = (part.providerResponseMetadata ?? [:]).merging([Self.key: .array(ordered)]) { _, new in new }
    }

    private mutating func append(_ value: JSONValue?, key: String, index: Int) {
        guard case .string(let fragment) = value else { return }
        if case .string(let previous) = blocks[index]?[key] {
            blocks[index]?[key] = .string(previous + fragment)
        } else {
            blocks[index]?[key] = .string(fragment)
        }
    }

    static func content(for message: ChatMessage, sanitize: (String) -> String) -> [[String: Any]]? {
        guard case .array(let blocks) = message.providerResponseMetadata?[key] else { return nil }
        let raw = blocks.compactMap { $0.toAny() as? [String: Any] }
        let text = raw.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
        let uses = raw.filter { $0["type"] as? String == "tool_use" }
        let calls = message.toolCalls ?? []
        guard text == message.content, uses.count == calls.count else { return nil }
        for (block, call) in zip(uses, calls) {
            guard block["id"] as? String == call.id, block["name"] as? String == sanitize(call.toolName),
                  let input = block["input"] as? [String: Any], let raw = try? JSONSerialization.data(withJSONObject: input),
                  let original = try? JSONDecoder().decode([String: JSONValue].self, from: raw),
                  original == DeferredToolGateway.object(call.arguments) else { return nil }
        }
        return raw
    }
}
