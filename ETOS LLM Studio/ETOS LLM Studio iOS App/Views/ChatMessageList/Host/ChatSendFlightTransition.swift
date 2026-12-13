import UIKit
import ETOSCore

/// 交接只借用当前屏幕上的视图。不能把临时透明度写进布局属性缓存，否则超时后
/// UIKit 仍可能把旧属性应用到刚刚复用的气泡上。
@MainActor
final class ChatSendFlightTransition {
    private weak var list: ChatMessageListCollectionView?
    private weak var controller: ChatSendFlightController?
    private var state: SendFlightState?
    private var carriers: [UUID: ChatSendFlightTargetCarrier] = [:]
    private var deadline: Task<Void, Never>?
    private var reportFrames: (([UUID: CGRect]) -> Void)?
    private var confirm: ((Set<UUID>) -> Void)?
    private(set) var flightHandoffProgress: CGFloat = 1
    private var reporting = false

    func attach(to list: ChatMessageListCollectionView) {
        self.list = list
    }

    func begin(
        _ initial: SendFlightState, controller: ChatSendFlightController,
        reportFrames: @escaping ([UUID: CGRect]) -> Void,
        confirm: @escaping (Set<UUID>) -> Void, timeout: @escaping () -> Void
    ) {
        reset()
        state = initial
        flightHandoffProgress = 0
        self.controller = controller
        self.reportFrames = reportFrames
        self.confirm = confirm
        // 从起飞开始计时，等待消息身份、等待布局和弹簧收敛共用一个预算。
        let clock = ContinuousClock()
        let expires = clock.now.advanced(by: .milliseconds(1200))
        deadline = Task { @MainActor [weak self] in
            do { try await clock.sleep(until: expires) } catch { return }
            guard let self, self.state?.id == initial.id else { return }
            self.reset()
            timeout()
        }
    }

    func update(_ next: SendFlightState) {
        guard let state, state.id == next.id else { return }
        for id in Array(carriers.keys) where next.sourcesByMessageID[id] == nil {
            removeCarrier(id, from: state)
        }
        self.state = next
        if reporting { applyVisibility() } else { refresh() }
    }

    func handoff(id: UUID, completion: @escaping () -> Void) {
        guard state?.id == id else { return }
        flightHandoffProgress = 1
        UIView.animate(withDuration: 0.12, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.applyVisibility()
        } completion: { [weak self] _ in
            guard self?.state?.id == id else { return }
            completion()
        }
    }

    static func targetRect(
        messageID: UUID, source: ChatSendPresentationSource, in list: UICollectionView, surface: UIView
    ) -> CGRect? {
        guard let layout = list.collectionViewLayout as? ChatMessageListLayout,
              let snapshot = layout.snapshot else { return nil }
        let first: Int
        let last: Int
        switch source {
        case .file, .image:
            guard let index = snapshot.indexByItemID[.mediaAttachments(messageID, placement: .leading)] else { return nil }
            first = index
            last = index
        case .text, .audio:
            guard let range = snapshot.bubbleGroupSpans[messageID] else { return nil }
            first = range.lowerBound
            last = range.upperBound - 1
        }
        guard let start = layout.layoutAttributesForItem(at: IndexPath(item: first, section: 0)),
              let end = layout.layoutAttributesForItem(at: IndexPath(item: last, section: 0)) else { return nil }
        return list.convert(start.frame.union(end.frame), to: surface)
    }

    func refresh() {
        guard let state, !reporting else { return }
        reporting = true
        defer { reporting = false }
        applyVisibility()
        guard let list, let window = list.window, let surface = controller?.surface,
              surface.window === window, let layout = list.collectionViewLayout as? ChatMessageListLayout,
              let snapshot = layout.snapshot, snapshot.sessionID == state.sessionID else { return }
        var frames: [UUID: CGRect] = [:]
        for (id, source) in state.sourcesByMessageID {
            guard let frame = Self.targetRect(messageID: id, source: source, in: list, surface: surface) else { continue }
            // 弹簧取展示层坐标并在落地时把快照移入承载视图。承载视图不能是透明目标
            // 单元格的子视图，否则会和目标一起被隐藏。
            let carrier = carriers[id] ?? ChatSendFlightTargetCarrier()
            if carrier.superview !== surface {
                carrier.isUserInteractionEnabled = false
                carrier.accessibilityElementsHidden = true
                surface.addSubview(carrier)
                carriers[id] = carrier
                controller?.registerTarget(carrier, for: .init(flightID: state.id, source: source))
            }
            carrier.frame = frame
            frames[id] = frame
        }
        confirm?(Set(frames.keys))
        if self.state?.id == state.id { reportFrames?(frames) }
    }

    private func applyVisibility() {
        guard let list, let layout = list.collectionViewLayout as? ChatMessageListLayout else { return }
        func update(_ view: UIView, id: UUID?, item: ChatListItem? = nil) {
            var alpha: CGFloat = 1
            if let id, let state, let snapshot = layout.snapshot, snapshot.sessionID == state.sessionID,
               let message = snapshot.rows[id]?.message, state.hidesDuringFlight(message) {
                // 发送者的头像、菜单和续聊链接不属于快照内容。后续响应在交接完成前整体隐藏。
                if let source = state.sourcesByMessageID[id] {
                    switch source {
                    case .text, .audio:
                        if item == nil || item?.bubbleGroupID == id { alpha = flightHandoffProgress }
                    case .image, .file:
                        if item?.id == .mediaAttachments(id, placement: .leading) { alpha = flightHandoffProgress }
                    }
                } else {
                    alpha = flightHandoffProgress
                }
            }
            if view.alpha != alpha { view.alpha = alpha }
        }
        for case let cell as ChatMessageListCell in list.visibleCells {
            update(cell, id: cell.item?.messageID, item: cell.item)
        }
        for case let bubble as ChatBubbleGroupDecorationView in list.subviews where !bubble.isHidden {
            update(bubble, id: bubble.representedGroupID)
        }
    }

    private func removeCarrier(_ id: UUID, from state: SendFlightState) {
        guard let carrier = carriers.removeValue(forKey: id) else { return }
        if let source = state.sourcesByMessageID[id] {
            controller?.unregisterTarget(carrier, for: .init(flightID: state.id, source: source))
        }
        carrier.removeFromSuperview()
    }

    func reset() {
        guard state != nil else { return }
        deadline?.cancel()
        deadline = nil
        if let state {
            for id in Array(carriers.keys) { removeCarrier(id, from: state) }
        }
        state = nil
        flightHandoffProgress = 1
        applyVisibility()
        reportFrames = nil
        confirm = nil
        controller = nil
    }
}
