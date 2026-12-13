// ============================================================================
// ChatViewScrollHelpers.swift
// ============================================================================
// ETOS LLM Studio
//
// 搜索与操作面板共用消息身份解析。保留既有静态滚动策略供兼容性回归使用。
// ============================================================================
import SwiftUI
import UIKit
import ETOSCore

extension ChatView {
    /// 非流式尺寸变化交给 SwiftUI；流式期间由 UIKit 单独动画真实滚动偏移，避免双重吸底。
    nonisolated static func chatSizeChangeScrollAnchor(
        keepsBottomPinned: Bool,
        isStreaming: Bool,
        isStreamingViewportFollowing: Bool = false
    ) -> UnitPoint? {
        keepsBottomPinned && !isStreaming && !isStreamingViewportFollowing ? .bottom : nil
    }

    /// 用户手势与离底导航永远优先于自动吸底；静止时只有真正回到底部才重新接管。
    nonisolated static func resolvedBottomPinIntent(
        currentIntent: Bool,
        distanceToBottom: CGFloat,
        arrivalTolerance: CGFloat,
        isUserInteracting: Bool,
        isLayoutSettling: Bool,
        isNavigatingAwayFromBottom: Bool = false
    ) -> Bool {
        if isUserInteracting || isNavigatingAwayFromBottom {
            return false
        }
        if currentIntent {
            return true
        }
        return !isLayoutSettling && distanceToBottom <= arrivalTolerance
    }

    /// 相连气泡属于同一视觉组，不能被逐条滚动位移撕开连接处。
    nonisolated static func chatScrollTransitionOffset(
        phaseValue: CGFloat,
        configuredOffset: Double,
        isEnabled: Bool,
        isConnectedToAdjacentBubble: Bool,
        isBottomPinnedStreamingBubble: Bool = false,
        isViewportTransitioning: Bool = false,
        isTimelineNavigationActive: Bool = false,
        keepsBottomPinned: Bool = false,
        isUserInteracting: Bool = false,
        isSendFlightTarget: Bool = false
    ) -> CGFloat {
        // 静止贴底也由视口掌管位置，发送收尾不能重新引入尚未归零的波浪相位。
        guard isEnabled,
              !isConnectedToAdjacentBubble,
              !isBottomPinnedStreamingBubble,
              !isViewportTransitioning,
              !isTimelineNavigationActive,
              (!keepsBottomPinned || isUserInteracting),
              !isSendFlightTarget else {
            return 0
        }
        return phaseValue * CGFloat(configuredOffset)
    }

    /// 相邻导航即使需要先扩展懒加载窗口，也必须沿用同一个短动画节奏。
    nonisolated static func resolvedMessageJumpDuration(
        defaultDuration: TimeInterval,
        usesAdjacentAnimation: Bool,
        isFinalSegment: Bool,
        adjacentDuration: TimeInterval = 0.28
    ) -> TimeInterval {
        usesAdjacentAnimation && isFinalSegment ? adjacentDuration : defaultDuration
    }

    /// 相邻目标扩窗后已经可用时直接提交最终落点，不能先排队旧边界定位。
    nonisolated static func shouldUseSingleFinalAdjacentJump(
        usesAdjacentAnimation: Bool,
        targetIsVisibleAfterWindowShift: Bool
    ) -> Bool {
        usesAdjacentAnimation && targetIsVisibleAfterWindowShift
    }

    /// 只有贴底内容随视口变化时才暂停气泡波浪，历史阅读与用户手势始终保留直接反馈。
    nonisolated static func shouldSuppressScrollTransitionForViewportChange(
        isLayoutSettling: Bool,
        keepsBottomPinned: Bool,
        isUserInteracting: Bool
    ) -> Bool {
        isLayoutSettling && keepsBottomPinned && !isUserInteracting
    }

    nonisolated static func shouldReleaseActiveBottomScrollCommand(
        hasActiveTarget: Bool,
        distanceToBottom: CGFloat,
        isUserInteracting: Bool,
        arrivalTolerance: CGFloat,
        hasExceededMaximumLifetime: Bool = false
    ) -> Bool {
        hasActiveTarget
            && (isUserInteracting
                || distanceToBottom <= arrivalTolerance
                || hasExceededMaximumLifetime)
    }

    nonisolated static func shouldSuspendAutomaticHistoryNavigation(
        hasRetainedTimelineNavigationTarget: Bool,
        isMessageJumpInFlight: Bool,
        hasPendingHistoryReset: Bool,
        hasPendingBottomSnap: Bool,
        hasActiveBottomTarget: Bool,
        hasPendingOrAppliedTarget: Bool
    ) -> Bool {
        hasRetainedTimelineNavigationTarget
            || isMessageJumpInFlight
            || hasPendingHistoryReset
            || hasPendingBottomSnap
            || hasActiveBottomTarget
            || hasPendingOrAppliedTarget
    }

    /// 最后一条消息之后仍可能存在续聊链接与尾部留白，吸底必须定位消息栈的真实末端。
    static var resolvedBottomScrollTarget: ChatScrollTargetID {
        .bottom
    }

    /// 消息版本切换可能让当前滚动目标退出可见集合，必须先释放失效目标。
    nonisolated static func retainedChatScrollTarget(
        _ target: ChatScrollTargetID?,
        visibleMessageIDs: Set<UUID>
    ) -> ChatScrollTargetID? {
        guard let target else { return nil }
        guard case .message(let messageID) = target else { return target }
        return visibleMessageIDs.contains(messageID) ? target : nil
    }

    nonisolated static func isChatScrollTargetAvailable(
        _ target: ChatScrollTargetID,
        visibleMessageIDs: Set<UUID>
    ) -> Bool {
        switch target {
        case .top, .bottom:
            return true
        case .message(let messageID):
            return visibleMessageIDs.contains(messageID)
        }
    }

    nonisolated static func isPendingMessageJumpReady(
        targetSessionID: UUID,
        currentSessionID: UUID?,
        loadedHistorySessionID: UUID?,
        hasMessages: Bool,
        isChatVisible: Bool,
        awaitsPickerDismissal: Bool
    ) -> Bool {
        currentSessionID == targetSessionID
            && loadedHistorySessionID == targetSessionID
            && hasMessages
            && isChatVisible
            && !awaitsPickerDismissal
    }

    func resolvePendingSearchJumpIfNeeded() {
        guard let target = viewModel.pendingSearchJumpTarget,
              Self.isPendingMessageJumpReady(
                targetSessionID: target.sessionID,
                currentSessionID: viewModel.currentSession?.id,
                loadedHistorySessionID: viewModel.historyWindowSessionID,
                hasMessages: !viewModel.allMessagesForSession.isEmpty,
                isChatVisible: isChatVisible,
                awaitsPickerDismissal: awaitsChatPickerDismissalForMessageJump
              ) else {
            return
        }
        guard jumpToMessage(displayIndex: target.messageOrdinal) else { return }
        viewModel.clearPendingMessageJumpTarget()
    }

    func jumpToMessage(displayIndex: Int) -> Bool {
        let targetZeroBasedIndex = displayIndex - 1
        guard targetZeroBasedIndex >= 0, targetZeroBasedIndex < viewModel.allMessagesForSession.count else {
            return false
        }

        guard let targetMessageID = renderedTarget(at: targetZeroBasedIndex) else { return false }
        guard viewModel.historyWindowPosition(of: targetMessageID) != nil else { return false }
        scrollCoordinator.cancelViewportPageRequest()
        guard scrollCoordinator.chatScrollPositionController.issueCommand(
            to: .message(targetMessageID), anchor: .top
        ) else { return false }
        chatListSearchHit = targetMessageID
        chatListSearchQuery = sessionPickerSearchText.isEmpty ? nil : sessionPickerSearchText
        return true
    }

    private func renderedTarget(at targetZeroBasedIndex: Int) -> UUID? {
        let id = viewModel.allMessagesForSession[targetZeroBasedIndex].id
        if let host = viewModel.preparedMessageSnapshot?.hostMessageID(for: id) { return host }
        // 未选中的回复版本没有直接宿主，保留按原始序号解析到已选版本的规则。
        return ChatJumpTargetSupport.messageID(
            at: targetZeroBasedIndex,
            in: viewModel.allMessagesForSession,
            hiddenToolCallResultIDs: viewModel.toolCallResultIDs,
            absorbedMessageIDs: viewModel.absorbedMessageIDs,
            hostMessageIDByAbsorbedID: viewModel.hostMessageIDByAbsorbedID
        )
    }

    func queueMessageActionJumpAfterDismiss(displayIndex: Int) -> Bool {
        let targetZeroBasedIndex = displayIndex - 1
        guard targetZeroBasedIndex >= 0,
              targetZeroBasedIndex < viewModel.allMessagesForSession.count,
              renderedTarget(at: targetZeroBasedIndex) != nil else {
            return false
        }
        pendingMessageActionJumpIndex = displayIndex
        return true
    }

    func performPendingMessageActionJumpIfNeeded() {
        guard let displayIndex = pendingMessageActionJumpIndex else { return }
        pendingMessageActionJumpIndex = nil
        _ = jumpToMessage(displayIndex: displayIndex)
    }

}
