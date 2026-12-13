import Foundation

nonisolated struct ChatReadingAnchor: Equatable, Sendable {
    struct Witness: Equatable, Sendable {
        let itemID: ChatListItem.ID
        let messageID: UUID?
        let topOffsetFromVisibleTop: CGFloat
    }

    let sessionID: UUID?
    let anchorItemID: ChatListItem.ID
    let messageID: UUID?
    let topOffsetFromVisibleTop: CGFloat
    let witnesses: [Witness]

    /// 邻居按距离交替记录，各自保存原屏幕位置。删除首行时不把下一行强行吸到屏幕顶部。
    static func capture(
        in snapshot: ChatPresentationSnapshot, heights: ChatMessageHeightIndex,
        viewport: ChatViewportMetrics
    ) -> Self? {
        guard heights.count == snapshot.items.count, heights.count > 2 else { return nil }
        let top = viewport.offsetY + viewport.adjustedContentInset.top
        let bottom = max(top, viewport.offsetY + viewport.viewportHeight - viewport.adjustedContentInset.bottom)
        let hits = heights.indexRange(intersecting: top...bottom)
        // 两端固定的 spacer 永远存活，不能让它们抢走真实见证者的优先级。
        var first = min(max(hits.lowerBound, 1), heights.count - 2)
        if first < heights.count - 2, heights.frameYRange(at: first).upperBound <= top {
            first += 1
        }
        // 历史横幅会随窗口前移而换位或消失，优先锁住它下面正在阅读的第一块。
        if snapshot.items[first].id == .historyBanner, first + 1 < hits.upperBound,
           first + 1 < heights.count - 1 { first += 1 }
        var neighbors: [Int] = []
        for distance in 1...4 {
            for i in [first + distance, first - distance] where i > 0 && i < heights.count - 1 {
                neighbors.append(i)
            }
        }
        let item = snapshot.items[first]
        // 长代码块被整条删除时，附近的几个分片会同时消失。直接跨过消息范围保留两侧见证者。
        if let id = item.messageID, let span = snapshot.itemIndicesByMessageID[id] {
            for i in [span.upperBound, span.lowerBound - 1] where i > 0 && i < heights.count - 1 {
                if !neighbors.contains(i) { neighbors.append(i) }
            }
        }
        let witnesses = neighbors.map { i in
            let neighbor = snapshot.items[i]
            return Witness(
                itemID: neighbor.id, messageID: neighbor.messageID, topOffsetFromVisibleTop: heights.minY(at: i) - top
            )
        }
        return Self(
            sessionID: snapshot.sessionID, anchorItemID: item.id, messageID: item.messageID,
            topOffsetFromVisibleTop: heights.minY(at: first) - top, witnesses: witnesses
        )
    }
}

nonisolated struct ChatNavigationTarget: Equatable, Sendable {
    enum Alignment: Sendable { case top, center, bottom }
    let messageID: UUID
    let alignment: Alignment
}

nonisolated enum ChatScrollOwnership: Equatable, Sendable {
    case pinnedToBottom
    case reading(ChatReadingAnchor)
    case navigating(ChatNavigationTarget)
}
