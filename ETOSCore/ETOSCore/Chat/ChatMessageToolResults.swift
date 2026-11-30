import Foundation

/// 时间线读取按调用索引的快照；同一挂件在一条助手消息中的两次交付也各有自己的卡片。
public struct ChatMessageToolResults: Sendable {
    public struct Card: Identifiable, Sendable {
        public let id: String
        public let payload: ToolWidgetPayload
    }

    public private(set) var hasResults = false
    public private(set) var inlineCards: [Card] = []
    public private(set) var standaloneWidget: ToolWidgetPayload?
    public private(set) var widgetsByCallID: [String: ToolWidgetPayload] = [:]

    init() {}

    init(message: ChatMessage) {
        guard !message.isReceivingStream, message.role == .tool || message.role == .assistant else { return }
        let calls = message.toolCalls ?? []
        let content = message.role == .tool ? message.content : nil
        hasResults = content?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        if calls.isEmpty {
            standaloneWidget = ToolWidgetHistoryResolver.completedPayload(in: message)
            return
        }
        for call in calls {
            if let text = call.result, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { hasResults = true }
            // 聊天工具消息对应一个调用。多调用的历史记录只使用各自明确挂载的结果。
            guard let payload = ToolWidgetHistoryResolver.completedPayload(for: call, content: calls.count == 1 ? content : nil,
                                                                           messageID: message.id) else { continue }
            widgetsByCallID[call.id] = payload
            if call.toolName == AppToolKind.showWidget.toolName {
                inlineCards.append(Card(id: call.id, payload: payload))
            }
        }
    }
}
