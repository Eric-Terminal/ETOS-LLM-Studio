// ============================================================================
// ChatViewHistoryLoading.swift
// ============================================================================
// 手动加载入口与旧滚动策略的兼容性断言。实时扩窗和锚点恢复由原生宿主执行。
// ============================================================================

import Foundation
import SwiftUI
import ETOSCore

extension ChatView {
    /// 手势阶段只记录加载意图，避免窗口变化打断 UIScrollView 的惯性减速。
    nonisolated static func shouldQueueAutomaticHistoryLoad(
        usesAutomaticHistoryWindow: Bool,
        isUserInteracting: Bool,
        distanceToEdge: CGFloat,
        triggerDistance: CGFloat,
        anchorMessageID: UUID?,
        lastLoadAnchorID: UUID?
    ) -> Bool {
        guard usesAutomaticHistoryWindow,
              isUserInteracting,
              distanceToEdge < triggerDistance,
              let anchorMessageID else {
            return false
        }
        return anchorMessageID != lastLoadAnchorID
    }

    func performManualHistoryLoad() {
        scrollCoordinator.messageListController?.performManualHistoryLoad()
    }
}
