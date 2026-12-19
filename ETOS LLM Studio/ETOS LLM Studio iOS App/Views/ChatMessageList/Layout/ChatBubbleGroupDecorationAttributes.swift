import UIKit
import ETOSCore

nonisolated struct ChatBubbleClip: Equatable, Sendable {
    let fullGroupFrame: CGRect
    let frame: CGRect
    let showsTopCorners: Bool
    let showsBottomCorners: Bool
    let gradientStartRatio: CGFloat
    let gradientEndRatio: CGFloat

    init?(fullGroupFrame full: CGRect, viewport: CGRect, overscan: CGFloat = 48) {
        guard full.height > 0, viewport.width > 0, viewport.height > 0 else { return nil }
        let expanded = viewport.insetBy(dx: 0, dy: -max(0, overscan))
        let clipped = full.intersection(expanded)
        guard !clipped.isNull, !clipped.isEmpty else { return nil }
        fullGroupFrame = full
        frame = clipped
        showsTopCorners = full.minY >= expanded.minY
        showsBottomCorners = full.maxY <= expanded.maxY
        gradientStartRatio = max(0, min(1, (clipped.minY - full.minY) / full.height))
        gradientEndRatio = max(0, min(1, (clipped.maxY - full.minY) / full.height))
    }
}

nonisolated struct ChatBubbleDecorationStyle: Equatable, Sendable {
    let groupID: UUID
    let role: MessageRole
    let outgoing: Bool
    let fill: ChatBubbleFill
    let profile: ChatAppearanceProfile?
    let backgroundEnabled: Bool
    let topRadius: CGFloat
    let bottomRadius: CGFloat
    let separatorY: CGFloat?
    let separatorThickness: CGFloat
}

@MainActor
final class ChatBubbleGroupDecorationAttributes: UICollectionViewLayoutAttributes {
    static let elementKind = "ChatBubbleGroupDecoration"
    var clip: ChatBubbleClip?
    var style: ChatBubbleDecorationStyle?
    // 屏外回查时没有裁剪交集，仍需保留整组的真实几何。
    var fullGroupFrame: CGRect = .zero
    var showsTopCorners: Bool { clip?.showsTopCorners == true && (style?.topRadius ?? 0) > 0 }
    var showsBottomCorners: Bool { clip?.showsBottomCorners == true && (style?.bottomRadius ?? 0) > 0 }
    var gradientStartRatio: CGFloat { clip?.gradientStartRatio ?? 0 }
    var gradientEndRatio: CGFloat { clip?.gradientEndRatio ?? 1 }

    override func copy(with zone: NSZone? = nil) -> Any {
        let result = super.copy(with: zone)
        if let copy = result as? ChatBubbleGroupDecorationAttributes {
            copy.clip = clip
            copy.style = style
            copy.fullGroupFrame = fullGroupFrame
        }
        return result
    }

    nonisolated override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? ChatBubbleGroupDecorationAttributes, super.isEqual(other) else { return false }
        return MainActor.assumeIsolated {
            fullGroupFrame == other.fullGroupFrame && clip == other.clip && style == other.style
        }
    }
}

@MainActor
final class ChatMessageCellAttributes: UICollectionViewLayoutAttributes {
    var heightKey: ChatMessageHeightCache.Key?
    var contentInsets: UIEdgeInsets = .zero
    var layoutContentWidth: CGFloat = 0
    var sideAvatarFrame: CGRect?

    override func copy(with zone: NSZone? = nil) -> Any {
        let result = super.copy(with: zone)
        if let copy = result as? ChatMessageCellAttributes {
            copy.heightKey = heightKey
            copy.contentInsets = contentInsets
            copy.layoutContentWidth = layoutContentWidth
            copy.sideAvatarFrame = sideAvatarFrame
        }
        return result
    }

    nonisolated override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? ChatMessageCellAttributes, super.isEqual(other) else { return false }
        return MainActor.assumeIsolated {
            heightKey == other.heightKey
                && contentInsets == other.contentInsets
                && layoutContentWidth == other.layoutContentWidth
                && sideAvatarFrame == other.sideAvatarFrame
        }
    }
}
