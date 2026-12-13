// ============================================================================
// ChatViewTimelineNavigation.swift
// ============================================================================
// 四键时间线导航的视口翻页、活动显隐与首尾命令。
// ============================================================================

import Foundation
import SwiftUI
import ETOSCore

extension ChatView {
    nonisolated static func shouldEnableTimelineEdgeNavigation(
        isHistoryBoundaryLoaded: Bool,
        distanceToEdge: CGFloat,
        arrivalTolerance: CGFloat = 1
    ) -> Bool {
        !isHistoryBoundaryLoaded || distanceToEdge > arrivalTolerance
    }

    nonisolated static func shouldEnableTimelineBottomNavigation(
        isLaterHistoryBoundaryLoaded: Bool,
        keepsBottomPinned: Bool,
        distanceToBottom: CGFloat,
        arrivalTolerance: CGFloat = 1
    ) -> Bool {
        if !isLaterHistoryBoundaryLoaded { return true }
        return !keepsBottomPinned && distanceToBottom > arrivalTolerance
    }

    nonisolated static func shouldLoadHistoryBeforeViewportPage(
        isHistoryBoundaryLoaded: Bool,
        distanceToEdge: CGFloat,
        arrivalTolerance: CGFloat = 1
    ) -> Bool {
        !isHistoryBoundaryLoaded && distanceToEdge <= arrivalTolerance
    }

    nonisolated static func canPresentExpandedScrollNavigation(
        viewportHeight: CGFloat,
        panelHeight: CGFloat,
        minimumClearance: CGFloat = 32
    ) -> Bool {
        viewportHeight >= panelHeight + minimumClearance
    }

    nonisolated static func shouldRevealScrollNavigationForEdgeSwipe(
        startLocationX: CGFloat,
        viewportWidth: CGFloat,
        translation: CGSize,
        edgeActivationWidth: CGFloat = ChatTimelineEdgePanController.activationWidth,
        minimumHorizontalDistance: CGFloat = 14
    ) -> Bool {
        guard viewportWidth > 0,
              startLocationX >= viewportWidth - edgeActivationWidth,
              translation.width <= -minimumHorizontalDistance else {
            return false
        }
        return abs(translation.width) > abs(translation.height) * 1.2
    }

    nonisolated static func shouldSuspendAdjacentNavigationForBottomArrival(
        awaitsFreshSnapshot: Bool,
        hasProgrammaticScrollOwnership: Bool,
        currentSnapshotRevision: UInt,
        baselineSnapshotRevision: UInt
    ) -> Bool {
        awaitsFreshSnapshot
            && (hasProgrammaticScrollOwnership
                || currentSnapshotRevision <= baselineSnapshotRevision)
    }

    var canNavigateToTimelineTop: Bool {
        !viewModel.displayMessages.isEmpty
            && Self.shouldEnableTimelineEdgeNavigation(
                isHistoryBoundaryLoaded: viewModel.isHistoryFullyLoaded,
                distanceToEdge: scrollCoordinator.scrollDistanceToTop
            )
    }

    var canNavigateToTimelineBottom: Bool {
        !viewModel.displayMessages.isEmpty
            && Self.shouldEnableTimelineBottomNavigation(
                isLaterHistoryBoundaryLoaded: viewModel.isLaterHistoryFullyLoaded,
                keepsBottomPinned: scrollCoordinator.shouldKeepBottomPinned,
                distanceToBottom: scrollCoordinator.scrollDistanceToBottom
            )
    }

    var canNavigateOnePageUp: Bool {
        !viewModel.displayMessages.isEmpty
            && Self.shouldEnableTimelineEdgeNavigation(
                isHistoryBoundaryLoaded: viewModel.isHistoryFullyLoaded,
                distanceToEdge: scrollCoordinator.scrollDistanceToTop
            )
    }

    var canNavigateOnePageDown: Bool {
        !viewModel.displayMessages.isEmpty
            && Self.shouldEnableTimelineEdgeNavigation(
                isHistoryBoundaryLoaded: viewModel.isLaterHistoryFullyLoaded,
                distanceToEdge: scrollCoordinator.scrollDistanceToBottom
            )
    }

    func handleScrollToTopButtonTap() {
        guard appConfig.chatTimelineNavigationEnabled, !viewModel.displayMessages.isEmpty else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        revealScrollNavigationPanel()
        scrollCoordinator.cancelViewportPageRequest()
        scrollCoordinator.chatScrollPositionController.issueCommand(to: .top, anchor: .top)
    }

    func handleScrollToBottomButtonTap() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        revealScrollNavigationPanel()
        scrollCoordinator.cancelViewportPageRequest()
        scrollCoordinator.chatScrollPositionController.issueCommand(to: .bottom, anchor: .bottom)
    }

    func handleViewportPageNavigation(_ direction: ChatViewportPageDirection) {
        guard appConfig.chatTimelineNavigationEnabled, !scrollCoordinator.isChatScrollUserInteracting else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        revealScrollNavigationPanel()
        scrollCoordinator.chatScrollPositionController.releaseCommand()
        scrollCoordinator.issueViewportPageRequest(direction: direction)
    }
    func revealScrollNavigationPanel() {
        guard appConfig.chatTimelineNavigationEnabled,
              !viewModel.displayMessages.isEmpty else { return }
        scrollCoordinator.scrollNavigationHideTask?.cancel()
        scrollCoordinator.scrollNavigationHideTask = nil
        if !scrollCoordinator.showScrollNavigationPanel {
            withAnimation(
                accessibilityReduceMotion
                    ? .easeInOut(duration: 0.16)
                    : .spring(response: 0.30, dampingFraction: 1.0)
            ) {
                scrollCoordinator.showScrollNavigationPanel = true
            }
        }
        if !scrollCoordinator.isChatScrollUserInteracting {
            scheduleScrollNavigationPanelHide()
        }
    }

    func scheduleScrollNavigationPanelHide() {
        scrollCoordinator.scrollNavigationHideTask?.cancel()
        scrollCoordinator.scrollNavigationHideTask = nil
        guard scrollCoordinator.showScrollNavigationPanel, !accessibilityVoiceOverEnabled else { return }
        scrollCoordinator.scrollNavigationHideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, !scrollCoordinator.isChatScrollUserInteracting else { return }
            withAnimation(
                accessibilityReduceMotion
                    ? .easeInOut(duration: 0.16)
                    : .spring(response: 0.30, dampingFraction: 1.0)
            ) {
                scrollCoordinator.showScrollNavigationPanel = false
            }
            scrollCoordinator.scrollNavigationHideTask = nil
        }
    }

    func hideScrollNavigationPanel() {
        scrollCoordinator.scrollNavigationHideTask?.cancel()
        scrollCoordinator.scrollNavigationHideTask = nil
        guard scrollCoordinator.showScrollNavigationPanel else { return }
        withAnimation(
            accessibilityReduceMotion
                ? .easeInOut(duration: 0.16)
                : .spring(response: 0.30, dampingFraction: 1.0)
        ) {
            scrollCoordinator.showScrollNavigationPanel = false
        }
    }

}
