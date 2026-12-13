// ============================================================================
// ChatHistoryWindow.swift
// ============================================================================
// ETOS LLM Studio
//
// 用稳定的双向区间约束聊天渲染树，避免长会话随着历史浏览持续膨胀。
// ============================================================================

import Foundation

public struct ChatHistoryWindow: Equatable, Sendable {
    public let lowerBound: Int
    public let upperBound: Int

    public init(lowerBound: Int, upperBound: Int) {
        let normalizedLowerBound = max(0, lowerBound)
        self.lowerBound = normalizedLowerBound
        self.upperBound = max(normalizedLowerBound, upperBound)
    }

    public var range: Range<Int> {
        lowerBound..<upperBound
    }

    public func clamped(to messageCount: Int) -> ChatHistoryWindow {
        let safeCount = max(0, messageCount)
        let lower = min(lowerBound, safeCount)
        let upper = min(max(upperBound, lower), safeCount)
        return ChatHistoryWindow(lowerBound: lower, upperBound: upper)
    }
}

public enum ChatHistoryWindowPosition: Equatable, Sendable {
    case earlier
    case visible
    case later
}

/// 与可见分支一起在后台建立，翻页时不再重算整段会话的权重和位置。
public struct ChatHistoryWindowIndex: Equatable, Sendable {
    let weights: [Int]
    let positions: [UUID: Int]
    public let renderableMessageIDs: [UUID]
    public let renderableIDSet: Set<UUID>
    private let hiddenHosts: [UUID: UUID]
    private let renderablePrefix: [Int]

    public init(
        messages: [ChatMessage],
        absorbedMessageIDs: Set<UUID> = [],
        hiddenToolCallResultIDs: Set<String> = [],
        hostMessageIDByAbsorbedID: [UUID: UUID] = [:]
    ) {
        var positions: [UUID: Int] = [:]
        var ids: [UUID] = []
        var prefix = [0]
        var weights: [Int] = []
        var hasAssistant = false
        positions.reserveCapacity(messages.count)
        ids.reserveCapacity(messages.count)
        prefix.reserveCapacity(messages.count + 1)
        weights.reserveCapacity(messages.count)
        for (position, message) in messages.enumerated() {
            positions[message.id] = position
            if hostMessageIDByAbsorbedID[message.id] == nil, ChatJumpTargetSupport.isRenderedAsBubble(
                message, hiddenToolCallResultIDs: hiddenToolCallResultIDs, absorbedMessageIDs: absorbedMessageIDs
            ) {
                ids.append(message.id)
                weights.append(ChatHistoryWindowSupport.visibleWeight(for: message.role, hasAssistant: &hasAssistant))
            } else {
                weights.append(0)
            }
            prefix.append(ids.count)
        }
        self.positions = positions
        self.weights = weights
        renderableMessageIDs = ids
        renderableIDSet = Set(ids)
        renderablePrefix = prefix
        hiddenHosts = ChatJumpTargetSupport.hiddenMessageHosts(
            in: messages, renderableIDSet: renderableIDSet, hostMessageIDByAbsorbedID: hostMessageIDByAbsorbedID
        )
    }

    public func hostMessageID(for messageID: UUID) -> UUID? {
        renderableIDSet.contains(messageID) ? messageID : hiddenHosts[messageID]
    }

    fileprivate func hostPosition(for messageID: UUID) -> Int? {
        hostMessageID(for: messageID).flatMap { positions[$0] }
    }

    /// 预算和可见性独立。工具气泡与同轮错误可以显示但不占预算，不能用权重和判断空窗。
    fileprivate func coveringHost(_ window: ChatHistoryWindow, in messages: [ChatMessage]) -> ChatHistoryWindow {
        let clamped = window.clamped(to: messages.count)
        guard !renderableMessageIDs.isEmpty else { return clamped }
        var lower = clamped.lowerBound
        var upper = clamped.upperBound
        if renderablePrefix[lower] == renderablePrefix[upper] {
            // 删除、切换版本或重新归并后，旧区间可能只剩隐藏步骤。
            let candidate = min(lower, messages.count - 1)
            if let host = hostPosition(for: messages[candidate].id) {
                lower = host
                upper = host + 1
            }
        }
        // 纯隐藏的首尾不应成为下一次翻页的唯一增量，否则气泡 ID 不变，视口收不到换页回执。
        return ChatHistoryWindow(
            lowerBound: renderablePrefix[lower] == 0 ? 0 : lower,
            upperBound: renderablePrefix[upper] == renderableMessageIDs.count ? messages.count : upper
        )
    }
}

public enum ChatHistoryWindowSupport {
    /// 独立工具结果和已有助手回复后的错误沿用原来的零预算规则。
    fileprivate static func visibleWeight(for role: MessageRole, hasAssistant: inout Bool) -> Int {
        switch role {
        case .user:
            hasAssistant = false
            return 1
        case .assistant:
            hasAssistant = true
            return 1
        case .tool:
            return 0
        case .error:
            return hasAssistant ? 0 : 1
        case .system:
            return 1
        }
    }

    public static func weights(
        in messages: [ChatMessage],
        absorbedMessageIDs: Set<UUID> = [],
        hiddenToolCallResultIDs: Set<String> = [],
        hostMessageIDByAbsorbedID: [UUID: UUID] = [:]
    ) -> [Int] {
        var hasAssistant = false
        return messages.map { message in
            guard hostMessageIDByAbsorbedID[message.id] == nil,
                  ChatJumpTargetSupport.isRenderedAsBubble(
                    message, hiddenToolCallResultIDs: hiddenToolCallResultIDs, absorbedMessageIDs: absorbedMessageIDs
                  ) else { return 0 }
            return visibleWeight(for: message.role, hasAssistant: &hasAssistant)
        }
    }

    public static func weightedCount(
        in messages: [ChatMessage],
        window: ChatHistoryWindow? = nil,
        index: ChatHistoryWindowIndex? = nil
    ) -> Int {
        let weights = index?.weights ?? weights(in: messages)
        let range = (window ?? full(messageCount: messages.count)).clamped(to: messages.count).range
        return range.reduce(into: 0) { result, index in
            result += weights[index]
        }
    }

    public static func full(messageCount: Int) -> ChatHistoryWindow {
        ChatHistoryWindow(lowerBound: 0, upperBound: max(0, messageCount))
    }

    public static func trailing(
        in messages: [ChatMessage],
        weightedLimit: Int,
        index: ChatHistoryWindowIndex? = nil
    ) -> ChatHistoryWindow {
        let index = index ?? ChatHistoryWindowIndex(messages: messages)
        let lower = lowerBound(
            endingAt: messages.count,
            weights: index.weights,
            weightedLimit: max(1, weightedLimit)
        )
        return index.coveringHost(ChatHistoryWindow(lowerBound: lower, upperBound: messages.count), in: messages)
    }

    public static func leading(
        in messages: [ChatMessage],
        weightedLimit: Int,
        index: ChatHistoryWindowIndex? = nil
    ) -> ChatHistoryWindow {
        let index = index ?? ChatHistoryWindowIndex(messages: messages)
        let upper = upperBound(
            startingAt: 0,
            weights: index.weights,
            weightedLimit: max(1, weightedLimit)
        )
        return index.coveringHost(ChatHistoryWindow(lowerBound: 0, upperBound: upper), in: messages)
    }

    public static func centered(
        on messageID: UUID,
        in messages: [ChatMessage],
        maximumWeightedCount: Int,
        index: ChatHistoryWindowIndex? = nil
    ) -> ChatHistoryWindow? {
        let index = index ?? ChatHistoryWindowIndex(messages: messages)
        guard let targetIndex = index.hostPosition(for: messageID) else { return nil }
        let maximumWeightedCount = max(1, maximumWeightedCount)
        let weights = index.weights
        let leadingBudget = max(1, maximumWeightedCount / 2)
        var lower = lowerBound(
            endingAt: targetIndex + 1,
            weights: weights,
            weightedLimit: leadingBudget
        )
        var upper = upperBound(
            startingAt: lower,
            weights: weights,
            weightedLimit: maximumWeightedCount
        )

        // 靠近尾部时把未用完的后向预算补到前方，避免目标附近窗口无谓变小。
        if upper == messages.count {
            lower = lowerBound(
                endingAt: upper,
                weights: weights,
                weightedLimit: maximumWeightedCount
            )
        } else if upper <= targetIndex {
            upper = min(messages.count, targetIndex + 1)
        }

        return index.coveringHost(
            ChatHistoryWindow(lowerBound: min(lower, targetIndex), upperBound: upper), in: messages
        )
    }

    public static func expandingEarlier(
        _ window: ChatHistoryWindow,
        in messages: [ChatMessage],
        weightedBatchSize: Int,
        maximumWeightedCount: Int?,
        index: ChatHistoryWindowIndex? = nil
    ) -> ChatHistoryWindow {
        let index = index ?? ChatHistoryWindowIndex(messages: messages)
        let current = index.coveringHost(window, in: messages)
        guard current.lowerBound > 0, weightedBatchSize > 0 else { return current }
        let weights = index.weights
        let lower = lowerBound(
            endingAt: current.lowerBound,
            weights: weights,
            weightedLimit: weightedBatchSize
        )

        guard let maximumWeightedCount, maximumWeightedCount > 0 else {
            return index.coveringHost(ChatHistoryWindow(lowerBound: lower, upperBound: current.upperBound), in: messages)
        }
        let upper = upperBound(
            startingAt: lower,
            weights: weights,
            weightedLimit: maximumWeightedCount
        )
        return index.coveringHost(ChatHistoryWindow(
            lowerBound: lower,
            upperBound: max(min(upper, messages.count), current.lowerBound + 1)
        ), in: messages)
    }

    public static func expandingLater(
        _ window: ChatHistoryWindow,
        in messages: [ChatMessage],
        weightedBatchSize: Int,
        maximumWeightedCount: Int,
        index: ChatHistoryWindowIndex? = nil
    ) -> ChatHistoryWindow {
        let index = index ?? ChatHistoryWindowIndex(messages: messages)
        let current = index.coveringHost(window, in: messages)
        guard current.upperBound < messages.count,
              weightedBatchSize > 0,
              maximumWeightedCount > 0 else {
            return current
        }
        let weights = index.weights
        let upper = upperBound(
            startingAt: current.upperBound,
            weights: weights,
            weightedLimit: weightedBatchSize
        )
        let lower = lowerBound(
            endingAt: upper,
            weights: weights,
            weightedLimit: maximumWeightedCount
        )
        return index.coveringHost(ChatHistoryWindow(
            lowerBound: min(lower, max(0, current.upperBound - 1)),
            upperBound: upper
        ), in: messages)
    }

    public static func rebased(
        _ window: ChatHistoryWindow,
        from previousMessages: [ChatMessage],
        to messages: [ChatMessage],
        minimumTrailingWeightedCount: Int = 1,
        previousIndex: ChatHistoryWindowIndex? = nil,
        index: ChatHistoryWindowIndex? = nil
    ) -> ChatHistoryWindow? {
        let previous = window.clamped(to: previousMessages.count)
        let index = index ?? ChatHistoryWindowIndex(messages: messages)
        guard !previous.range.isEmpty else {
            guard !index.renderableMessageIDs.isEmpty else { return nil }
            return trailing(in: messages, weightedLimit: minimumTrailingWeightedCount, index: index)
        }
        let followedTail = previous.upperBound == previousMessages.count
        // 短会话增长时至少扩到平台基线，不能永久继承最初的一两条容量。
        let previousWeightedCount = max(
            minimumTrailingWeightedCount,
            weightedCount(in: previousMessages, window: previous, index: previousIndex)
        )

        if followedTail {
            return trailing(in: messages, weightedLimit: previousWeightedCount, index: index)
        }

        // 旧窗口边缘可能恰好是为跨页保留的隐藏步骤。只跟随原先真正显示的边界气泡迁移。
        let firstID = previousMessages[previous.lowerBound].id
        let lastID = previousMessages[previous.upperBound - 1].id
        func rebasedPosition(_ id: UUID) -> Int? {
            if previousIndex?.renderableIDSet.contains(id) == false { return index.positions[id] }
            return index.hostPosition(for: id)
        }
        guard let lower = rebasedPosition(firstID), let last = rebasedPosition(lastID), lower <= last else {
            guard !index.renderableMessageIDs.isEmpty else { return nil }
            if let survivor = previous.range.first(where: { index.hostPosition(for: previousMessages[$0].id) != nil }) {
                return centered(on: previousMessages[survivor].id, in: messages,
                                maximumWeightedCount: previousWeightedCount, index: index)
            }
            return trailing(in: messages, weightedLimit: previousWeightedCount, index: index)
        }
        return index.coveringHost(ChatHistoryWindow(lowerBound: lower, upperBound: last + 1), in: messages)
    }

    public static func messages(
        in window: ChatHistoryWindow,
        from messages: [ChatMessage]
    ) -> [ChatMessage] {
        let range = window.clamped(to: messages.count).range
        guard !range.isEmpty else { return [] }
        return Array(messages[range])
    }

    public static func position(
        of messageID: UUID,
        in messages: [ChatMessage],
        window: ChatHistoryWindow,
        index: ChatHistoryWindowIndex? = nil
    ) -> ChatHistoryWindowPosition? {
        let position = if let index { index.hostPosition(for: messageID) }
            else { messages.firstIndex(where: { $0.id == messageID }) }
        guard let messageIndex = position else {
            return nil
        }
        let current = window.clamped(to: messages.count)
        if messageIndex < current.lowerBound { return .earlier }
        if messageIndex >= current.upperBound { return .later }
        return .visible
    }

    public static func distance(
        to messageID: UUID,
        in messages: [ChatMessage],
        window: ChatHistoryWindow,
        index: ChatHistoryWindowIndex? = nil
    ) -> Int? {
        let position = if let index { index.hostPosition(for: messageID) }
            else { messages.firstIndex(where: { $0.id == messageID }) }
        guard let messageIndex = position else {
            return nil
        }
        let current = window.clamped(to: messages.count)
        if messageIndex < current.lowerBound {
            return current.lowerBound - messageIndex
        }
        if messageIndex >= current.upperBound {
            return messageIndex - current.upperBound + 1
        }
        return 0
    }

    private static func lowerBound(
        endingAt endIndex: Int,
        weights: [Int],
        weightedLimit: Int
    ) -> Int {
        var remaining = max(0, weightedLimit)
        var index = min(max(0, endIndex), weights.count)
        while index > 0 {
            guard remaining > 0 else { break }
            let candidate = index - 1
            let weight = weights[candidate]
            if weight > remaining { break }
            remaining -= weight
            index = candidate
        }
        return index
    }

    private static func upperBound(
        startingAt startIndex: Int,
        weights: [Int],
        weightedLimit: Int
    ) -> Int {
        var remaining = max(0, weightedLimit)
        var index = min(max(0, startIndex), weights.count)
        while index < weights.count {
            let weight = weights[index]
            guard weight == 0 || remaining > 0 else { break }
            if weight > remaining { break }
            remaining -= weight
            index += 1
        }
        return index
    }
}
