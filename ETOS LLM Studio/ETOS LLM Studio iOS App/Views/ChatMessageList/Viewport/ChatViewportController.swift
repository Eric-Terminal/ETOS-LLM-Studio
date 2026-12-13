import UIKit

@MainActor
final class ChatViewportController {
    private(set) var ownership: ChatScrollOwnership = .pinnedToBottom
    private(set) var requestsLatestWindow = false
    var deferNonCriticalSelfSizing = true

    func pinToBottom() { ownership = .pinnedToBottom }

    func restoreReadingAnchor(_ anchor: ChatReadingAnchor) {
        ownership = .reading(anchor)
    }
    func navigate(to target: ChatNavigationTarget) { ownership = .navigating(target) }

    /// 调用方收到 true 后先向历史窗口请求最新尾部，避免在旧窗口底部启动发送动画。
    @discardableResult
    func didSendMessage(in snapshot: ChatPresentationSnapshot) -> Bool {
        requestsLatestWindow = snapshot.hasLaterHistory
        pinToBottom()
        return requestsLatestWindow
    }

    func recordReadingPosition(
        in snapshot: ChatPresentationSnapshot, heights: ChatMessageHeightIndex,
        viewport: ChatViewportMetrics, preferredItemID: ChatListItem.ID? = nil
    ) {
        if let anchor = ChatReadingAnchor.capture(
            in: snapshot, heights: heights, viewport: viewport, preferredItemID: preferredItemID
        ) {
            ownership = .reading(anchor)
        } else {
            pinToBottom()
        }
    }

    func resolve(
        _ transaction: ChatListTransaction, in snapshot: ChatPresentationSnapshot,
        heights: ChatMessageHeightIndex
    ) -> ChatViewportResolution {
        precondition(snapshot.items.count == heights.count)
        let viewport = transaction.viewport
        let inset = viewport.adjustedContentInset
        let contentHeight = heights.contentHeight
        if transaction.reason == .send { didSendMessage(in: snapshot) }
        if !snapshot.hasLaterHistory { requestsLatestWindow = false }

        func solution(
            _ offset: CGFloat, _ match: ChatViewportResolution.Match, index: Int? = nil
        ) -> ChatViewportResolution {
            let target = viewport.clampedOffsetY(offset, forContentHeight: contentHeight)
            return ChatViewportResolution(
                targetOffsetY: target, match: match, itemID: index.map { snapshot.items[$0].id }
            )
        }

        func position(_ index: Int, _ distance: CGFloat, _ match: ChatViewportResolution.Match) -> ChatViewportResolution {
            solution(heights.minY(at: index) - distance - inset.top, match, index: index)
        }

        var navigation = transaction.fallbackTarget
        switch ownership {
        case .pinnedToBottom:
            navigation = nil
        case .reading(let anchor):
            if anchor.sessionID == snapshot.sessionID {
                if let i = snapshot.indexByItemID[anchor.anchorItemID] {
                    return position(i, anchor.topOffsetFromVisibleTop, .original)
                }
                if let old = anchor.messageID, let host = snapshot.hostMessageID(for: old),
                   let primary = snapshot.primaryItemID(for: host), let i = snapshot.indexByItemID[primary] {
                    return position(i, anchor.topOffsetFromVisibleTop, .host)
                }
                for witness in anchor.witnesses {
                    if let i = snapshot.indexByItemID[witness.itemID] {
                        return position(i, witness.topOffsetFromVisibleTop, .witness)
                    }
                }
            }
        case .navigating(let target):
            navigation = target
        }

        if let target = navigation, let id = snapshot.primaryItemID(for: target.messageID),
           let i = snapshot.indexByItemID[id] {
            let range = heights.frameYRange(at: i)
            let offset: CGFloat
            switch target.alignment {
            case .top: offset = range.lowerBound - inset.top
            case .center:
                let available = max(0, viewport.viewportHeight - inset.top - inset.bottom)
                offset = (range.lowerBound + range.upperBound - available) / 2 - inset.top
            case .bottom: offset = range.upperBound - viewport.viewportHeight + inset.bottom
            }
            return solution(offset, .navigation, index: i)
        }
        return solution(viewport.limits(forContentHeight: contentHeight).upperBound, .bottom)
    }

    /// 宿主完成一次提交后刷新见证者。跨窗跳转尚未命中时保留跳转意图，等待目标窗口。
    func complete(
        _ resolution: ChatViewportResolution, in snapshot: ChatPresentationSnapshot,
        heights: ChatMessageHeightIndex, viewport: ChatViewportMetrics
    ) {
        if case .pinnedToBottom = ownership { return }
        if resolution.match == .bottom {
            if case .reading = ownership { pinToBottom() }
            return
        }
        recordReadingPosition(
            in: snapshot, heights: heights,
            viewport: ChatViewportMetrics(
                offsetY: resolution.targetOffsetY, viewportHeight: viewport.viewportHeight,
                adjustedContentInset: viewport.adjustedContentInset
            ),
            preferredItemID: resolution.itemID
        )
    }
}
