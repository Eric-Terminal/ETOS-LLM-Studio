import Foundation
import ETOSCore

/// 仅在对应行的准备结果发生改变时捕获。后台队列不持有 ObservableObject 或主线程闭包。
nonisolated struct ChatListRenderInput: Sendable {
    let visual: ChatMessage
    let truncated: Bool
    let font: ETTextFontSnapshot?
    let html: RoleplayHTMLExtraction?
    let results: ChatMessageToolResults
    let retainsWidth: Bool
    let toolTitles: [String: String]
    let effectiveNames: [String: String]

    @MainActor
    init(_ state: ChatMessageRenderState, showsToolTitles: Bool, usesStreamingFastPath: Bool = true) {
        var message = state.visualMessage
        if usesStreamingFastPath && state.message.isReceivingStream {
            // 流式快车道只更新业务真值，展示副本可能仍停留在上一帧。
            message = state.message
        }
        visual = message
        truncated = state.isUserContentTruncated
        font = state.textFontSnapshot
        html = state.roleplayHTML
        results = state.toolResults
        retainsWidth = state.retainsStreamingAssistantWidth
        var titles: [String: String] = [:]
        var names: [String: String] = [:]
        for call in (message.toolCalls ?? []) + (state.mergedProcess?.allMergedToolCalls ?? []) {
            titles[call.id] = state.toolCallDisplayTitle(for: call.id, isEnabled: showsToolTitles)
            names[call.id] = state.effectiveToolName(for: call)
        }
        toolTitles = titles
        effectiveNames = names
    }
}

nonisolated struct ChatListEnvironment: Sendable, Equatable {
    // 字体、行距、头像布局、文字规则等排版输入变化时由宿主递增，纯滚动和流式追加不递增。
    var revision: UInt = 0
    var avatars = ChatAvatarLayout()
    var avatarDiameter: CGFloat = 32
    var showsAssistantAvatar = false
    var showsUserAvatar = false
    var groupRoleplay = false
    var enableNoBubbleUI = false
    var enableLiquidGlass = false
    var enableBackground = false
    var profile: ChatAppearanceProfile?
    var enableMarkdown = true
    var enableAdvancedRenderer = true
    var enableMathRendering = true
    var enableExperimentalToolResultDisplay = true
    var lineHeight: CGFloat = 22
    var characterWidth: CGFloat = 8.5
    var previewHeight: CGFloat = 177
    var actionBar = MessageActionBarConfiguration.iOSDefaultConfiguration

    @MainActor
    mutating func captureAvatars(_ model: ChatAvatarModel, sessionID: UUID?) {
        avatars = model.layout
        avatarDiameter = ChatAvatarImage.diameter
        showsAssistantAvatar = model.isVisible(role: .assistant)
        showsUserAvatar = model.isVisible(role: .user)
        groupRoleplay = model.isGroupSession(sessionID)
    }
}

nonisolated struct ChatPresentationOptions: Sendable {
    var environment = ChatListEnvironment()
    var window: ChatHistoryWindow?
    var renderInputs: [UUID: ChatListRenderInput] = [:]
    var banner: ChatHistoryBannerState?
    var continuation: ConversationContinuationContext?
    var continuationDisclosure = ChatDisclosure.collapsed
    var outgoing: [ConversationContinuationContext] = []
    var sessionNames: [UUID: String] = [:]
    var isSending: Bool?
    var retryableIDs: Set<UUID>?
    var providers: [Provider] = []
    var speechMessageID: UUID?
    var speech = ChatMessageActions.Speech.idle
    var selectionMode = false
    var selectedIDs: Set<UUID> = []
    var searchHitIDs: Set<UUID> = []
    var searchQuery: String?
    var reasoningDisclosure: [UUID: ChatDisclosure] = [:]
    var processDisclosure: [String: ChatDisclosure] = [:]
    var thinkingTitles: [UUID: String] = [:]
    var expandedToolMessageIDs: Set<UUID> = []
    var collapsedCodeBlocks: Set<ChatListItem.ID> = []
    var approval: ToolPermissionRequest?
    var mergesProcesses = false
    var preferredBubbleWidths: [UUID: CGFloat] = [:]
}

nonisolated struct ChatPresentationSnapshot: Sendable {
    let source: ChatMessageListSnapshot
    let environment: ChatListEnvironment
    let items: [ChatListItem]
    let rows: [UUID: ChatMessageRow]
    let indexByItemID: [ChatListItem.ID: Int]
    let itemIndicesByMessageID: [UUID: Range<Int>]
    let bubbleGroupSpans: [UUID: Range<Int>]
    let continuations: [UUID: ConversationContinuationContext]
    let approval: ToolPermissionRequest?
    let hasLaterHistory: Bool
    var sessionID: UUID? { source.sessionID }

    init(
        source: ChatMessageListSnapshot, options: ChatPresentationOptions, items: [ChatListItem],
        rows: [UUID: ChatMessageRow], hasLaterHistory: Bool
    ) {
        self.source = source
        self.environment = options.environment
        self.items = items
        self.rows = rows
        approval = options.approval
        self.hasLaterHistory = hasLaterHistory
        var contexts: [UUID: ConversationContinuationContext] = [:]
        for context in options.outgoing { contexts[context.id] = context }
        if let context = options.continuation { contexts[context.id] = context }
        continuations = contexts
        var indices: [ChatListItem.ID: Int] = [:]
        var ranges: [UUID: Range<Int>] = [:]
        var groups: [UUID: Range<Int>] = [:]
        indices.reserveCapacity(items.count)
        for (index, item) in items.enumerated() {
            let previous = indices.updateValue(index, forKey: item.id)
            precondition(previous == nil, "列表项目身份重复")
            if let id = item.messageID {
                let first = ranges[id]?.lowerBound ?? index
                ranges[id] = first..<(index + 1)
            }
            if let group = item.bubbleGroupID {
                let first = groups[group]?.lowerBound ?? index
                groups[group] = first..<(index + 1)
            }
        }
        indexByItemID = indices
        itemIndicesByMessageID = ranges
        bubbleGroupSpans = groups
    }

    func hostMessageID(for messageID: UUID) -> UUID? {
        source.hostMessageID(for: messageID)
    }

    /// 跳转与发送落点优先选正文的首块，纯附件消息退到首个可见项目。
    func primaryItemID(for messageID: UUID) -> ChatListItem.ID? {
        guard let id = hostMessageID(for: messageID),
              let index = bubbleGroupSpans[id]?.lowerBound ?? itemIndicesByMessageID[id]?.lowerBound else { return nil }
        return items[index].id
    }

    func accepts(_ revision: ChatItemRevision) -> Bool {
        guard let index = indexByItemID[revision.itemID] else { return false }
        return items[index].revision == revision
    }
}
