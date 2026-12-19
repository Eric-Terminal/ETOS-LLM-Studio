import Foundation
import ETOSCore

nonisolated enum BubbleSegmentPosition: Hashable, Sendable {
    case single, first, middle, last
    var startsGroup: Bool { self == .single || self == .first }
    var endsGroup: Bool { self == .single || self == .last }
}

nonisolated enum ChatMediaPlacement: Hashable, Sendable {
    case leading, audio, trailing
}

nonisolated enum ChatDisclosure: Hashable, Sendable {
    case collapsed, preview, expanded
}

nonisolated enum ChatHistoryBannerState: Hashable, Sendable {
    case manual(count: Int)
    case loading
}

nonisolated struct ChatMessageHeader: Hashable, Sendable {
    let avatarRole: MessageRole
    let showsSideAvatar: Bool
    let showsAboveAvatar: Bool
    let showsSpeaker: Bool
    let characterID: UUID?
    let characterName: String?
    let timestamp: Date?
    let sourceSessionID: UUID?
    let sourceName: String?

    var needsRow: Bool { showsAboveAvatar || showsSpeaker || sourceSessionID != nil }
}

nonisolated struct ChatRowInteraction: Hashable, Sendable {
    var isSelecting = false
    var isSelected = false
    var isSearchHit = false
    var searchQuery: String?
    var allowsMenu = true
    var hasTurnChoices = false
}

nonisolated struct ChatMessageActions: Hashable, Sendable {
    enum Speech: Hashable, Sendable { case idle, preparing, playing, paused }

    let items: [MessageActionBarItem]
    let alignment: MessageActionBarAlignment
    let fontScale: Double
    let showsBorder: Bool
    let speech: Speech
    let versionIndex: Int
    let versionCount: Int
    let attemptID: UUID?
    let requestDate: Date?
    let duration: TimeInterval?
    let usage: MessageTokenUsage?
    let cost: MessageCostEstimate?
    let canRetry: Bool
    let canCopy: Bool
}

nonisolated struct ChatProcessHeader: Hashable, Sendable {
    let disclosure: ChatDisclosure
    let count: Int
    let reasoningCount: Int
    let toolCount: Int
    let failedCount: Int
    let activeTool: InternalToolCall?
    let activeToolTitle: String?
    let liveThinkingTitle: String?
    let awaitsApproval: Bool
    let running: Bool
    let seconds: Int?
    let startedAt: Date?
    let summary: String?
    let preview: ChatTextFragment?
    let previewHeight: CGFloat
    let pendingCall: ChatToolPresentation?
}

nonisolated struct ChatReasoningPart: Hashable, Sendable {
    let disclosure: ChatDisclosure
    let fragment: ChatTextFragment?
    let previewHeight: CGFloat
    let title: String?
    let summary: String?
    let startedAt: Date?
    let completedAt: Date?
    let fallbackDuration: TimeInterval?
    let streaming: Bool
}

nonisolated struct ChatToolPresentation: Hashable, Sendable {
    let sourceID: UUID
    let call: InternalToolCall
    let effectiveName: String
    let displayTitle: String?
    let approvalID: UUID?
    let result: String
    let isPending: Bool
    let expanded: Bool
    let experimental: Bool
}

nonisolated enum ChatProcessStepContent: Hashable, Sendable {
    case reasoning(ChatReasoningPart)
    case tool(ChatToolPresentation)
}

nonisolated enum ChatSpecialContent: Hashable, Sendable {
    case mermaid(ChatTextFragment)
    case roleplayHTML(RoleplayHTMLDocument, version: Int)
    case widget(ToolWidgetPayload)

    // Core 的 Widget 只实现了 Equatable；每次后端就地编辑也需要刷新卡片。
    func hash(into hasher: inout Hasher) {
        switch self {
        case .mermaid(let fragment):
            hasher.combine(0)
            hasher.combine(fragment)
        case .roleplayHTML(let document, let version):
            hasher.combine(1)
            hasher.combine(document)
            hasher.combine(version)
        case .widget(let value):
            hasher.combine(2)
            hasher.combine(value.widgetID)
            hasher.combine(value.version)
            hasher.combine(value.action)
            hasher.combine(value.presentation)
            hasher.combine(value.appliedEdits)
            hasher.combine(value.title)
            hasher.combine(value.widgetCode)
            hasher.combine(value.loadingMessages)
            hasher.combine(value.inlineAspectRatio.rawValue)
        }
    }
}

nonisolated struct ChatMediaAttachments: Hashable, Sendable {
    let images: [String]
    let files: [String]
    let audio: String?
}

nonisolated enum ChatBubbleFill: Hashable, Sendable {
    case none, solid, gradient, liquidGlass
}

/// 同一消息的结构和操作上下文只存一次。侧边头像占首项旁边的槽位，不增加独立的垂直高度。
nonisolated struct ChatMessageRow: Sendable {
    let message: ChatMessage
    let preparedBody: ChatMarkdownBlockSplitter.Prepared?
    let header: ChatMessageHeader
    let actions: ChatMessageActions
    let interaction: ChatRowInteraction
    let outgoing: Bool
    let avatarVisible: Bool
    let mergedAbove: Bool
    let mergedBelow: Bool
    let timelineFromPrevious: Bool
    let timelineToNext: Bool
    let fill: ChatBubbleFill
    let forcesWidth: Bool
    let explicitWidth: Bool
    let preferredWidth: CGFloat
    let font: ETTextFontSnapshot?
}

nonisolated struct ChatItemRevision: Hashable, Sendable {
    let sessionID: UUID?
    let messageID: UUID?
    let itemID: ChatListItem.ID
    let contentRevision: Int
    let layoutEnvironmentRevision: UInt
}

nonisolated struct ChatListItem: Identifiable, Sendable {
    // 未闭合的语言标记可能从普通 Markdown 变成代码或图表，正文身份只取语法块序号和片序。
    enum ID: Hashable, Sendable {
        case topSpacer, historyBanner, bottomSpacer
        case continuationSourceLink(UUID)
        case continuationSummary(UUID)
        case messageHeader(UUID)
        case userMessage(UUID, part: Int = 0)
        case mergedProcessHeader(UUID, groupID: String)
        case mergedProcessStep(UUID, groupID: String, stepID: String, part: Int = 0)
        case inlineReasoning(UUID, part: Int = 0)
        case markdownBlock(UUID, blockIndex: Int, part: Int = 0)
        case html(UUID, documentID: Int)
        case widget(UUID, callID: String?)
        case toolCallItem(UUID, toolCallID: String)
        case mediaAttachments(UUID, placement: ChatMediaPlacement)
        case status(UUID)
        case messageActionBar(UUID)
        case outgoingContinuationLink(UUID?, contextID: UUID)
    }

    enum Kind: Hashable, Sendable {
        case topSpacer, bottomSpacer
        case historyBanner(ChatHistoryBannerState)
        case continuationSourceLink(UUID, name: String, available: Bool)
        case continuationSummary(String, ChatDisclosure)
        case messageHeader(ChatMessageHeader)
        case userMessage(ChatTextFragment, truncated: Bool, showsFullContent: Bool)
        case mergedProcessHeader(ChatProcessHeader)
        case mergedProcessStep(source: UUID, number: Int, content: ChatProcessStepContent)
        case inlineReasoning(ChatReasoningPart)
        case markdownBlock(ChatTextFragment)
        case codeBlock(ChatTextFragment)
        case specialContentBlock(ChatSpecialContent)
        case toolCallItem(ChatToolPresentation)
        case mediaAttachments(ChatMediaAttachments)
        case status(thinking: Bool, shimmering: Bool, retry: ChatRequestRetryStatus?)
        case messageActionBar(ChatMessageActions)
        case outgoingContinuationLink(UUID, name: String?, available: Bool)
    }

    let revision: ChatItemRevision
    let kind: Kind
    let segment: BubbleSegmentPosition?
    let spacingAfter: CGFloat
    var id: ID { revision.itemID }
    var messageID: UUID? { revision.messageID }
    var contentRevision: Int { revision.contentRevision }
    var bubbleGroupID: UUID? { segment == nil ? nil : messageID }

    init(
        id: ID, kind: Kind, sessionID: UUID?, messageID: UUID? = nil,
        environment: UInt, segment: BubbleSegmentPosition? = nil, spacingAfter: CGFloat = 0,
        interaction: ChatRowInteraction? = nil
    ) {
        self.kind = kind
        self.segment = segment
        self.spacingAfter = spacingAfter
        // 进程内缓存签名。首尾内边距归布局管理，不让尾片变中片时污染已排版正文。
        var hash = Hasher()
        hash.combine(kind)
        hash.combine(interaction)
        revision = ChatItemRevision(
            sessionID: sessionID, messageID: messageID, itemID: id,
            contentRevision: hash.finalize(), layoutEnvironmentRevision: environment
        )
    }
}
