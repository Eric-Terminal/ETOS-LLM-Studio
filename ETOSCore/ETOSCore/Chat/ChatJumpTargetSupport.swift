// ============================================================================
// ChatJumpTargetSupport.swift
// ============================================================================
// ETOS LLM Studio
//
// 把原始消息序号解析为聊天列表中实际存在的气泡，供跨窗口跳转复用。
// ============================================================================

import Foundation

public enum ChatJumpTargetSupport {
    /// 上游已经选好回复版本。合并步骤直接指向宿主，连续隐藏的工具结果沿用序号跳转的就近规则，等距时向前。
    static func hiddenMessageHosts(
        in messages: [ChatMessage],
        renderableIDSet: Set<UUID>,
        hostMessageIDByAbsorbedID: [UUID: UUID]
    ) -> [UUID: UUID] {
        guard !renderableIDSet.isEmpty, renderableIDSet.count < messages.count else { return [:] }
        var hosts: [UUID: UUID] = [:]
        var previous: (index: Int, host: UUID)?
        for (index, message) in messages.enumerated() {
            let host = hostMessageIDByAbsorbedID[message.id] ?? message.id
            guard renderableIDSet.contains(host) else { continue }
            if host != message.id { hosts[message.id] = host }
            let start = previous.map { $0.index + 1 } ?? 0
            for position in start..<index {
                let id = messages[position].id
                if let previous, position - previous.index <= index - position {
                    hosts[id] = previous.host
                } else {
                    hosts[id] = host
                }
            }
            previous = (index, host)
        }
        if let previous {
            for position in (previous.index + 1)..<messages.count {
                hosts[messages[position].id] = previous.host
            }
        }
        return hosts
    }

    public static func renderedMessageIDs(
        in messages: [ChatMessage],
        hiddenToolCallResultIDs: Set<String>,
        absorbedMessageIDs: Set<UUID> = []
    ) -> [UUID] {
        ChatResponseAttemptSupport.visibleMessages(from: messages).compactMap { message in
            isRenderedAsBubble(
                message,
                hiddenToolCallResultIDs: hiddenToolCallResultIDs,
                absorbedMessageIDs: absorbedMessageIDs
            )
                ? message.id
                : nil
        }
    }

    public static func messageID(
        at rawMessageIndex: Int,
        in messages: [ChatMessage],
        hiddenToolCallResultIDs: Set<String>,
        absorbedMessageIDs: Set<UUID> = [],
        hostMessageIDByAbsorbedID: [UUID: UUID] = [:]
    ) -> UUID? {
        guard messages.indices.contains(rawMessageIndex) else { return nil }
        let rawTarget = messages[rawMessageIndex]
        let visibleMessages = ChatResponseAttemptSupport.visibleMessages(from: messages)

        let selectedTarget: ChatMessage?
        if visibleMessages.contains(where: { $0.id == rawTarget.id }) {
            selectedTarget = rawTarget
        } else if let groupID = rawTarget.responseGroupID {
            selectedTarget = visibleMessages.first(where: { $0.responseGroupID == groupID })
        } else {
            selectedTarget = nil
        }

        guard let selectedTarget else { return nil }
        if let hostID = hostMessageIDByAbsorbedID[selectedTarget.id] { return hostID }
        if isRenderedAsBubble(
            selectedTarget, hiddenToolCallResultIDs: hiddenToolCallResultIDs, absorbedMessageIDs: absorbedMessageIDs
        ) {
            return selectedTarget.id
        }
        let renderable = Set(visibleMessages.compactMap { message in
            isRenderedAsBubble(
                message, hiddenToolCallResultIDs: hiddenToolCallResultIDs, absorbedMessageIDs: absorbedMessageIDs
            ) ? message.id : nil
        })
        return hiddenMessageHosts(
            in: visibleMessages, renderableIDSet: renderable, hostMessageIDByAbsorbedID: hostMessageIDByAbsorbedID
        )[selectedTarget.id]
    }

    public static func isRenderedAsBubble(
        _ message: ChatMessage,
        hiddenToolCallResultIDs: Set<String>,
        absorbedMessageIDs: Set<UUID> = []
    ) -> Bool {
        if absorbedMessageIDs.contains(message.id) {
            return false
        }
        guard message.role == .tool,
              let toolCalls = message.toolCalls,
              !toolCalls.isEmpty else {
            return true
        }
        return toolCalls.allSatisfy { !hiddenToolCallResultIDs.contains($0.id) }
    }
}
