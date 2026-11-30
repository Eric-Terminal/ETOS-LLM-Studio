import Foundation

/// 消息 ID 只在没有调用 ID 的旧工具消息中使用；同一调用的助手记录与结果记录共享身份。
public enum ToolWidgetHistoryResolver {
    private struct ActionField: Decodable { let action: String? }

    static func isRead(_ arguments: String) -> Bool {
        (try? JSONDecoder().decode(ActionField.self, from: Data(arguments.utf8)))?.action == "read"
    }

    public static func completedPayload(for call: InternalToolCall, content: String? = nil, messageID: UUID? = nil) -> ToolWidgetPayload? {
        guard call.resultDisposition != .failed, call.resultDisposition != .rejected,
              let raw = call.result.flatMap({ $0.isEmpty ? nil : $0 }) ?? content,
              call.toolName != AppToolKind.showWidget.toolName || !isRead(call.arguments) else { return nil }
        let callID = call.id.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = callID.isEmpty ? messageID?.uuidString : callID
        return ToolWidgetPayloadParser.parse(from: raw, fallbackWidgetID: fallback)
    }

    public static func completedPayload(in message: ChatMessage) -> ToolWidgetPayload? {
        guard message.role == .tool, !message.isReceivingStream else { return nil }
        if let call = message.toolCalls?.first {
            guard call.toolName == AppToolKind.showWidget.toolName else { return nil }
            return completedPayload(for: call, content: message.content, messageID: message.id)
        }
        return ToolWidgetPayloadParser.parse(from: message.content, fallbackWidgetID: message.id.uuidString)
    }

    static func latest(in messages: [ChatMessage]) -> [String: ToolWidgetPayload] {
        latest(visible: visibleCandidates(in: messages))
    }

    static func visibleCandidates(in messages: [ChatMessage]) -> [ChatMessage] {
        ChatResponseAttemptSupport.visibleMessages(from: messages).filter { message in
            if message.role == .tool {
                return message.toolCalls?.first.map { $0.toolName == AppToolKind.showWidget.toolName } ?? true
            }
            return !message.isReceivingStream && message.role == .assistant && message.toolCalls?.contains {
                $0.toolName == AppToolKind.showWidget.toolName && $0.resultDisposition == .completed
            } == true
        }
    }

    static func latest(visible: [ChatMessage]) -> [String: ToolWidgetPayload] {
        var latest: [String: ToolWidgetPayload] = [:]
        func include(_ payload: ToolWidgetPayload?) {
            guard let payload, payload.version >= (latest[payload.widgetID]?.version ?? 0) else { return }
            latest[payload.widgetID] = payload
        }
        let recorded = Set(visible.lazy.filter { $0.role == .tool }.compactMap { $0.toolCalls?.first?.id })
        for message in visible where !message.isReceivingStream {
            if message.role == .assistant {
                // 同轮工具逐个执行，结果先挂回助手调用，随后才一起插入 tool 消息。
                for call in message.toolCalls ?? [] where call.toolName == AppToolKind.showWidget.toolName
                    && call.resultDisposition == .completed && !recorded.contains(call.id) {
                    include(completedPayload(for: call, messageID: message.id))
                }
            } else {
                include(completedPayload(in: message))
            }
        }
        return latest
    }
}

extension ToolWidgetPayload {
    var summaryFields: [String: JSONValue] {
        [
            "widget_id": .string(widgetID), "version": .int(version),
            "title": title.map(JSONValue.string) ?? .null,
            "inline_aspect_ratio": .string(inlineAspectRatio.rawValue),
            "char_count": .int(widgetCode.count),
            "line_count": .int(widgetCode.utf8.reduce(1) { $1 == 10 ? $0 + 1 : $0 })
        ]
    }

    var resultFields: [String: JSONValue] {
        var fields: [String: JSONValue] = [
            "widget_id": .string(widgetID), "version": .int(version), "action": .string(action.rawValue),
            "presentation": .string(presentation.rawValue), "title": title.map(JSONValue.string) ?? .null,
            "inline_aspect_ratio": .string(inlineAspectRatio.rawValue),
            "widget_code": .string(widgetCode), "loading_messages": .array(loadingMessages.map(JSONValue.string))
        ]
        if let appliedEdits { fields["applied_edits"] = .int(appliedEdits) }
        return fields
    }

    var receipt: JSONValue {
        var fields = summaryFields
        fields["action"] = .string(action.rawValue)
        fields["presentation"] = .string(presentation.rawValue)
        fields["status"] = .string("rendered")
        if let appliedEdits { fields["applied_edits"] = .int(appliedEdits) }
        return .dictionary(fields)
    }
}

enum ToolWidgetContextProjection {
    static func encode(_ value: JSONValue) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    static func message(_ original: ChatMessage) -> ChatMessage {
        guard let payload = ToolWidgetHistoryResolver.completedPayload(in: original),
              let receipt = try? encode(payload.receipt) else { return original }
        var copy = original
        copy.content = receipt
        if copy.toolCalls?.isEmpty == false { copy.toolCalls?[0].result = receipt }
        return copy
    }
}
