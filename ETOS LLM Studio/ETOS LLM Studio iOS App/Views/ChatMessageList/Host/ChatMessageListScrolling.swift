import UIKit
import SwiftUI
import ETOSCore

extension ChatMessageListViewController {
    private var limits: ClosedRange<CGFloat> {
        ChatViewportMetrics(list).limits(forContentHeight: layout.heights.contentHeight)
    }

    private var reachedTail: Bool {
        layout.snapshot?.hasLaterHistory == false && limits.upperBound - list.contentOffset.y <= 1
    }

    private func setOffset(_ proposed: CGFloat) {
        let y = ChatViewportMetrics(list).clampedOffsetY(proposed, forContentHeight: layout.heights.contentHeight)
        if list.isDecelerating || list.contentOffset.y != y {
            list.setContentOffset(CGPoint(x: list.contentOffset.x, y: y), animated: false)
        }
    }

    func restorePosition() {
        guard let snapshot = layout.snapshot, !userInteracting, !list.isDragging,
              !list.isDecelerating, !list.isTracking, list.bounds.height > 0 else { return }
        let metrics = ChatViewportMetrics(list)
        let target = layout.viewportController.resolve(
            ChatListTransaction(reason: .snapshot, viewport: metrics), in: snapshot, heights: layout.heights
        )
        setOffset(target.targetOffsetY)
        layout.viewportController.complete(target, in: snapshot, heights: layout.heights, viewport: metrics)
    }

    func rememberPosition() {
        guard let snapshot = layout.snapshot else { return }
        layout.viewportController.recordReadingPosition(
            in: snapshot, heights: layout.heights, viewport: ChatViewportMetrics(list)
        )
    }

    func prepareForSend() {
        guard let snapshot = layout.snapshot else {
            if model?.isLaterHistoryFullyLoaded == false { model?.resetLazyLoadState() }
            return
        }
        coordinator?.cancelViewportPageRequest()
        coordinator?.chatScrollPositionController.releaseCommand()
        if list.isDecelerating { setOffset(list.contentOffset.y) }
        if userInteracting && !list.isDragging { endUserPan(loadHistory: false) }
        let requiresTail = layout.viewportController.didSendMessage(in: snapshot)
        if requiresTail || model?.isLaterHistoryFullyLoaded == false {
            model?.resetLazyLoadState()
        } else {
            restorePosition()
        }
        scheduleMetrics()
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { beginUserPan() }

    func beginUserPan() {
        guard !userInteracting else { return }
        userInteracting = true
        onUserPan?()
        cells.beginInteraction()
        coordinator?.cancelViewportPageRequest()
        if let coordinator {
            _ = coordinator.prepareForUserPan(isMessageJumpInFlight: false, bottomScrollTarget: .bottom)
            coordinator.pendingScrollTargetTask?.cancel()
            coordinator.pendingScrollTargetTask = nil
        }
        rememberPosition()
        scheduleMetrics()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !inTransaction else { return }
        if userInteracting { rememberPosition() }
        scheduleMetrics()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { endUserPan() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { endUserPan() }

    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
        model?.moveHistoryWindowToStart()
        coordinator?.chatScrollPositionController.issueCommand(to: .top, anchor: .top)
        return false
    }

    func endUserPan(loadHistory: Bool = true) {
        guard userInteracting else { return }
        userInteracting = false
        _ = coordinator?.updateInteractionState(false)
        cells.finishInteraction(pinnedToBottom: reachedTail)
        list.layoutIfNeeded()
        restorePosition()
        onIdle?()
        scheduleMetrics()
        guard loadHistory, let model, model.usesAutomaticHistoryWindow, !historyMutation else { return }
        let above = list.contentOffset.y - limits.lowerBound
        let below = limits.upperBound - list.contentOffset.y
        if above < 240, !model.isHistoryFullyLoaded, above <= below || model.isLaterHistoryFullyLoaded {
            expandHistory(.earlier)
        } else if below < 240, !model.isLaterHistoryFullyLoaded {
            expandHistory(.later)
        }
    }

    func performManualHistoryLoad() {
        guard model?.usesManualHistoryLoading == true else { return }
        expandHistory(.earlier)
    }

    @discardableResult
    private func expandHistory(_ direction: ChatHistoryWindowShiftDirection, forPage: Bool = false) -> Bool {
        guard let model, !historyMutation, !userInteracting else { return false }
        rememberPosition()
        let loaded: Bool
        if forPage {
            loaded = model.shiftHistoryWindow(direction, weightedBatchSize: 1, preservesCurrentWindowSize: true)
        } else if model.usesManualHistoryLoading {
            loaded = model.loadMoreHistoryChunk()
        } else {
            switch direction {
            case .earlier: loaded = model.loadMoreAutomaticHistoryIfNeeded()
            case .later: loaded = model.loadMoreAutomaticLaterHistoryIfNeeded()
            }
        }
        guard loaded else { return false }
        historyMutation = true
        coordinator?.isHistoryLoadInFlight = true
        return true
    }

    /// 先等待目标窗口真正进入数据源，再消费命令。否则在旧窗口执行一次回底会误吞搜索跳转。
    func consumeCommands() {
        guard !inTransaction, !userInteracting, !historyMutation,
              let coordinator, let model, let snapshot = layout.snapshot,
              snapshot.sessionID == model.currentSession?.id, appliedWindow == model.historyWindow,
              appliedIdentityVersion == model.displayMessageIdentityVersion,
              list.bounds.height > 0 else { return }
        let command = coordinator.chatScrollPositionController
        if let target = command.activeCommandTarget {
            switch target {
            case .top:
                if !model.isHistoryFullyLoaded { model.moveHistoryWindowToStart(); return }
                setOffset(limits.lowerBound)
                rememberPosition()
            case .bottom:
                if !model.isLaterHistoryFullyLoaded { model.resetLazyLoadState(); return }
                layout.viewportController.pinToBottom()
                restorePosition()
            case .message(let id):
                if snapshot.primaryItemID(for: id) != nil {
                    let alignment: ChatNavigationTarget.Alignment = command.targetAnchor == .bottom
                        ? .bottom : command.targetAnchor == .center ? .center : .top
                    layout.viewportController.navigate(to: ChatNavigationTarget(messageID: id, alignment: alignment))
                    restorePosition()
                } else if model.centerHistoryWindow(on: id) { return }
            }
            command.releaseCommand(expectedTarget: target)
            list.layoutIfNeeded()
        }
        guard let page = coordinator.pendingViewportPageRequest else { return }
        let up = page.direction == .upward
        let distance = up ? list.contentOffset.y - limits.lowerBound : limits.upperBound - list.contentOffset.y
        if expandedPageID != page.id, ChatView.shouldLoadHistoryBeforeViewportPage(
            isHistoryBoundaryLoaded: up ? model.isHistoryFullyLoaded : model.isLaterHistoryFullyLoaded,
            distanceToEdge: distance
        ), expandHistory(up ? .earlier : .later, forPage: true) {
            expandedPageID = page.id
            return
        }
        expandedPageID = nil
        let inset = list.adjustedContentInset
        let height = max(1, list.bounds.height - inset.top - inset.bottom)
        setOffset(list.contentOffset.y + page.direction.offsetMultiplier * height * page.viewportFraction)
        if reachedTail { layout.viewportController.pinToBottom() } else { rememberPosition() }
        coordinator.completeViewportPageRequest(id: page.id)
        list.layoutIfNeeded()
    }

    // 合并同一轮内的高度回写，避免在 SwiftUI 更新或 UIKit 布局栈内发布状态。
    func scheduleMetrics() {
        guard coordinator != nil, !pendingMetrics else { return }
        pendingMetrics = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.pendingMetrics = false
            // 系统可能在 adjustedContentInsetDidChange 返回后再调整一次偏移。
            // 只在发生过尺寸变化的这一轮复核，普通滚动不争夺用户的视口。
            if self.checkInsetPosition {
                self.checkInsetPosition = false
                self.restorePosition()
            }
            self.consumeCommands()
            self.publishMetrics()
        }
    }

    private func publishMetrics() {
        guard let coordinator, let snapshot = layout.snapshot,
              snapshot.sessionID == model?.currentSession?.id else { return }
        let range = limits
        let top = max(0, list.contentOffset.y - range.lowerBound)
        let bottom = max(0, range.upperBound - list.contentOffset.y)
        let pinned = layout.viewportController.ownership == .pinnedToBottom && !userInteracting
        let following = pinned && model?.isSendingMessage == true && !snapshot.hasLaterHistory
        let showBottom = !pinned && (bottom > 48 || snapshot.hasLaterHistory)
        coordinator.needsImmediateBottomSnap = false
        coordinator.setListDistances(top: top, bottom: bottom)
        if coordinator.chatScrollViewportWidth != list.bounds.width { coordinator.chatScrollViewportWidth = list.bounds.width }
        let available = max(0, list.bounds.height - list.adjustedContentInset.top - list.adjustedContentInset.bottom)
        if coordinator.chatScrollViewportHeight != available { coordinator.chatScrollViewportHeight = available }
        if coordinator.shouldKeepBottomPinned != pinned { coordinator.shouldKeepBottomPinned = pinned }
        if coordinator.isStreamingViewportFollowing != following { coordinator.isStreamingViewportFollowing = following }
        if coordinator.showScrollToBottom != showBottom { coordinator.showScrollToBottom = showBottom }
        let visibleTop = list.contentOffset.y + list.adjustedContentInset.top
        let visibleBottom = max(visibleTop, list.contentOffset.y + list.bounds.height - list.adjustedContentInset.bottom)
        let hits = layout.heights.indexRange(intersecting: visibleTop...visibleBottom)
        let id = hits.lazy.compactMap { snapshot.items[$0].messageID }.first
        let index = id.flatMap { coordinator.chatNavigationIndexByMessageID[$0] }
        let ids = coordinator.chatNavigationMessageIDs
        let previous = index.flatMap { ids.indices.contains($0 - 1) ? ids[$0 - 1] : nil }
        let next = index.flatMap { $0 + 1 < ids.count ? ids[$0 + 1] : nil }
        if coordinator.previousMessageNavigationTargetID != previous { coordinator.previousMessageNavigationTargetID = previous }
        if coordinator.nextMessageNavigationTargetID != next { coordinator.nextMessageNavigationTargetID = next }
    }
}
