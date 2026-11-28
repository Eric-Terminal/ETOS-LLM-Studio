// ============================================================================
// ChatJumpTargetSupport.swift
// ============================================================================
// ETOS LLM Studio
//
// 把原始消息序号解析为聊天列表中实际存在的气泡，供跨窗口跳转复用。
// ============================================================================

import Foundation

public enum ChatJumpTargetSupport {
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

        guard let selectedTarget,
              let selectedIndex = visibleMessages.firstIndex(where: { $0.id == selectedTarget.id }) else {
            return nil
        }
        if let mappedHostID = hostMessageIDByAbsorbedID[selectedTarget.id] {
            return mappedHostID
        }
        if isRenderedAsBubble(
            selectedTarget,
            hiddenToolCallResultIDs: hiddenToolCallResultIDs,
            absorbedMessageIDs: absorbedMessageIDs
        ) {
            return selectedTarget.id
        }

        // 工具结果或中间推理步骤可能已合并进宿主气泡；序号仍应落到离它最近的实际气泡。
        for distance in 1..<visibleMessages.count {
            let previousIndex = selectedIndex - distance
            if visibleMessages.indices.contains(previousIndex) {
                let previous = visibleMessages[previousIndex]
                if let mappedHostID = hostMessageIDByAbsorbedID[previous.id] {
                    return mappedHostID
                }
                if isRenderedAsBubble(
                    previous,
                    hiddenToolCallResultIDs: hiddenToolCallResultIDs,
                    absorbedMessageIDs: absorbedMessageIDs
                ) {
                    return previous.id
                }
            }

            let nextIndex = selectedIndex + distance
            if visibleMessages.indices.contains(nextIndex) {
                let next = visibleMessages[nextIndex]
                if let mappedHostID = hostMessageIDByAbsorbedID[next.id] {
                    return mappedHostID
                }
                if isRenderedAsBubble(
                    next,
                    hiddenToolCallResultIDs: hiddenToolCallResultIDs,
                    absorbedMessageIDs: absorbedMessageIDs
                ) {
                    return next.id
                }
            }
        }
        return nil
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
