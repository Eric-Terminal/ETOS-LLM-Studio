import Foundation

extension ProviderMappedResponse {
    /// 只有严格解码失败且某个自定义槽位确实命中才走这里。还原原生容器，保住其他槽位、
    /// 工具调用和签名；自定义字段仍从原始 JSON 读取，不从整理过的容器读取。
    func nativeEnvelope(for part: ChatMessagePart) -> [String: Any] {
        var object = resolver.root.value as? [String: Any] ?? [:]
        let empty: [String: Any] = [:]
        switch format {
        case .chat:
            var choices = object["choices"] as? [[String: Any]] ?? []
            var choice = choices.first ?? empty
            let key = streaming ? "delta" : "message"
            var body = choice[key] as? [String: Any] ?? empty
            if let text = part.content { body["content"] = text }
            if let thought = part.reasoningContent {
                body["reasoning_content"] = thought
            }
            choice[key] = body
            if choices.isEmpty { choices.append(choice) } else { choices[0] = choice }
            object["choices"] = choices
        case .anthropic:
            if !streaming {
                // 无 type 的自定义 block 已由路径解析器读取，原生解码器只接受协议 block。
                object["content"] = (object["content"] as? [[String: Any]] ?? []).filter { $0["type"] is String }
            } else if object["type"] == nil {
                object["type"] = "message_delta"
            }
        case .gemini:
            var candidates = object["candidates"] as? [[String: Any]] ?? []
            if candidates.isEmpty { candidates.append(empty) }
            var content = candidates[0]["content"] as? [String: Any] ?? empty
            if !(content["parts"] is [Any]) { content["parts"] = [Any]() }
            candidates[0]["content"] = content
            object["candidates"] = candidates
        case .responses:
            if !(object["output"] is [Any]) { object["output"] = [Any]() }
        case .interactions:
            if object["status"] == nil { object["status"] = "completed" }
            if !(object["steps"] is [Any]) { object["steps"] = [Any]() }
        }
        if format == .chat || format == .anthropic || format == .gemini {
            let usageKey = format == .gemini ? "usageMetadata" : "usage"
            if let usage = object[usageKey] { object[usageKey] = nativeUsage(usage) }
            if format == .anthropic && streaming {
                for key in ["message", "delta"] {
                    guard var nested = object[key] as? [String: Any], let usage = nested["usage"] else { continue }
                    nested["usage"] = nativeUsage(usage)
                    object[key] = nested
                }
            }
        }
        return object
    }

    /// 字符串数值由用户配置的路径解释。交给 Codable 的用量对象只保留原生整数与明细。
    private func nativeUsage(_ raw: Any) -> [String: Any]? {
        guard let usage = raw as? [String: Any] else { return nil }
        return usage.compactMapValues { value -> Any? in
            if value is [String: Any] { return nativeUsage(value) }
            guard value is NSNumber else { return nil }
            return ProviderResponsePathResolver.nonnegativeInteger(value)
        }
    }
}
