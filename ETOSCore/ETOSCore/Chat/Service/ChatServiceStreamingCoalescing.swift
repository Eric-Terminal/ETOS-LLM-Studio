// ============================================================================
// ChatServiceStreamingCoalescing.swift
// ============================================================================
// ETOS LLM Studio
//
// 负责聊天流式输出的 UI 发布合并，避免 token 频率直接驱动 SwiftUI 刷新。
// ============================================================================

import Foundation

struct StreamingUIPublishCoalescer {
    let interval: TimeInterval
    private(set) var lastPublishedAt: Date?
    private(set) var hasPendingUpdate = false
    // 每次请求独占，允许用户在生成中插入消息。提示下标每次使用前仍需校验消息 ID。
    var loadingIndex: Int?
    var lastDisplay: (messageID: UUID, messages: [ChatMessage])?

    static var platformDefaultInterval: TimeInterval {
        ChatStreamingDisplayMode.defaultMode.uiPublishInterval
    }

    static func platformDefault(
        displayMode: ChatStreamingDisplayMode = .defaultMode
    ) -> StreamingUIPublishCoalescer {
        StreamingUIPublishCoalescer(interval: displayMode.uiPublishInterval)
    }

    init(interval: TimeInterval) {
        self.interval = max(0, interval)
    }

    mutating func shouldPublish(now: Date = Date(), force: Bool = false) -> Bool {
        hasPendingUpdate = true
        if force || lastPublishedAt == nil {
            markPublished(at: now)
            return true
        }

        guard let lastPublishedAt else { return false }
        if now.timeIntervalSince(lastPublishedAt) >= interval {
            markPublished(at: now)
            return true
        }
        return false
    }

    mutating func shouldFlushPending(now: Date = Date()) -> Bool {
        guard hasPendingUpdate else { return false }
        markPublished(at: now)
        return true
    }

    private mutating func markPublished(at date: Date) {
        lastPublishedAt = date
        hasPendingUpdate = false
    }
}
