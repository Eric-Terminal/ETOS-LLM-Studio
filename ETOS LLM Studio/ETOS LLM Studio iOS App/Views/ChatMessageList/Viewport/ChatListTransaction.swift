import UIKit

nonisolated struct ChatViewportMetrics: Sendable {
    let offsetY: CGFloat
    let viewportHeight: CGFloat
    let adjustedContentInset: UIEdgeInsets

    init(offsetY: CGFloat, viewportHeight: CGFloat, adjustedContentInset: UIEdgeInsets = .zero) {
        self.offsetY = offsetY
        self.viewportHeight = viewportHeight
        self.adjustedContentInset = adjustedContentInset
    }

    @MainActor
    init(_ view: UICollectionView) {
        self.init(offsetY: view.contentOffset.y, viewportHeight: view.bounds.height, adjustedContentInset: view.adjustedContentInset)
    }

    func limits(forContentHeight height: CGFloat) -> ClosedRange<CGFloat> {
        let minimum = -adjustedContentInset.top
        let maximum = max(minimum, height - viewportHeight + adjustedContentInset.bottom)
        return minimum...maximum
    }

    func clampedOffsetY(_ proposed: CGFloat, forContentHeight height: CGFloat) -> CGFloat {
        let range = limits(forContentHeight: height)
        guard proposed.isFinite else { return range.upperBound }
        return min(range.upperBound, max(range.lowerBound, proposed))
    }
}

/// 外部只提交变化原因与最终几何；旧列表销毁前，阅读位置已由控制器独立保存。
nonisolated struct ChatListTransaction: Sendable {
    enum Reason: Sendable { case snapshot, selfSizing, resize, insets, navigation, send }
    let reason: Reason
    let viewport: ChatViewportMetrics
    var fallbackTarget: ChatNavigationTarget?
}

nonisolated struct ChatViewportResolution: Sendable {
    enum Match: Equatable, Sendable { case original, host, witness, navigation, bottom }
    let targetOffsetY: CGFloat
    let match: Match
    let itemID: ChatListItem.ID?
}
