import SwiftUI
import UIKit
import ETOSCore

/// 宿主被 SwiftUI 重新挂载时只交接值，不延长单元格、WebView 或玻璃表面的生命周期。
struct ChatListRetainedPresentation {
    let snapshot: ChatPresentationSnapshot
    let state: ChatListHostState
    let identityVersion: Int
    let window: ChatHistoryWindow?
    let collapsedCode: Set<ChatListItem.ID>
    let ownership: ChatScrollOwnership
    let settings: ChatCellSettings
}

/// 只比较影响内容的输入。键盘、滚动距离、草稿变化和语音进度都不能触发分块。
nonisolated struct ChatListHostState: Equatable, Sendable {
    let sessionID: UUID?
    var environment: ChatListEnvironment
    var settings: ChatCellSettings
    var continuation: ConversationContinuationContext?
    var disclosure: ChatDisclosure
    var outgoing: [UUID: [ConversationContinuationContext]]
    var unanchored: [ConversationContinuationContext]
    var names: [UUID: String]
    var selectionMode: Bool
    var selection: Set<UUID>
    var searchHit: UUID?
    var searchQuery: String?
    var sending: Bool
    var reasoning: [UUID: Bool]
    var process: [String: Bool]
    var tools: [UUID: Bool]
    var approval: ToolPermissionRequest?
    var mayPresentApproval: Bool

    @MainActor
    init(_ chat: ChatView, previewHeight: CGFloat) {
        let model = chat.viewModel
        sessionID = model.currentSession?.id
        var environment = ChatListEnvironment()
        environment.enableNoBubbleUI = model.enableNoBubbleUI
        environment.enableLiquidGlass = chat.isLiquidGlassEnabled
        environment.enableBackground = model.enableBackground
        environment.enableMarkdown = model.enableMarkdown
        environment.enableAdvancedRenderer = model.enableAdvancedRenderer
        environment.enableMathRendering = model.enableAdvancedRenderer
        environment.enableExperimentalToolResultDisplay = model.enableExperimentalToolResultDisplay
        environment.previewHeight = previewHeight
        environment.actionBar = chat.appConfig.messageActionBarSettings
        self.environment = environment
        var settings = ChatCellSettings()
        settings.capture(chat.appConfig)
        continuation = chat.continuationContext
        switch chat.continuationExpansionState {
        case .collapsed: disclosure = .collapsed
        case .preview: disclosure = .preview
        case .full: disclosure = .expanded
        }
        outgoing = chat.outgoingContinuationContextsByMessageID
        unanchored = chat.unanchoredOutgoingContinuationContexts
        names = chat.continuationSessionNamesByID
        selectionMode = chat.isMessageSelectionMode
        selection = chat.selectedMessageIDs
        searchHit = chat.chatListSearchHit
        searchQuery = chat.chatListSearchQuery
        sending = model.isSendingMessage
        reasoning = model.reasoningExpandedState
        process = model.mergedProcessExpandedState
        tools = model.toolCallsExpandedState
        let center = chat.toolPermissionCenter
        let approval = center.activeRequest
        self.approval = approval
        mayPresentApproval = approval != nil && chat.isChatVisible
            && center.canAutoPresentRequestDetails && !chat.chatToolPermissionAutoPresentationBlocked
        if let request = approval, center.isAutomationActive(for: request.sourceSessionID), !request.forcePrompt {
            settings.autoApproveEnabled = !center.isAutoApproveDisabled(for: request.toolName)
        }
        self.settings = settings
    }
}

struct ChatMessageListHost: UIViewControllerRepresentable {
    let chat: ChatView
    let state: ChatListHostState

    init(chat: ChatView, previewHeight: CGFloat) {
        self.chat = chat
        // 在父视图构造时读取状态，保证选择、搜索和续聊摘要参与 SwiftUI 依赖追踪。
        state = ChatListHostState(chat, previewHeight: previewHeight)
    }

    func makeUIViewController(context: Context) -> ChatMessageListViewController {
        let controller = ChatMessageListViewController()
        controller.loadViewIfNeeded()
        controller.connect(chat.viewModel, coordinator: chat.scrollCoordinator)
        return controller
    }

    func updateUIViewController(_ controller: ChatMessageListViewController, context: Context) {
        controller.onAction = chat.handleListAction
        controller.onDismiss = chat.dismissComposerInput
        controller.onUserPan = chat.cancelSendFlight
        controller.onIdle = chat.scheduleScrollNavigationPanelHide
        controller.edge.update(
            isEnabled: chat.appConfig.chatTimelineNavigationEnabled,
            onReveal: chat.revealScrollNavigationPanel, onEnded: chat.scheduleScrollNavigationPanelHide
        )
        controller.update(state)
    }

    static func dismantleUIViewController(_ controller: ChatMessageListViewController, coordinator: ()) {
        controller.disconnect()
    }
}

/// 主线程只采集值和变更过的状态，分块、索引和差量一起在后台生成。
nonisolated struct ChatListBuildRequest: Sendable {
    let prepared: ChatMessageListSnapshot?
    let messages: [ChatMessage]
    let sessionID: UUID?
    let configuration: ChatMessageRenderConfiguration
    let previous: ChatPresentationSnapshot?
    var options: ChatPresentationOptions
    let reasoning: [UUID: Bool]
    let autoReasoning: Set<UUID>
    let process: [String: Bool]
    let autoProcess: Set<String>
    let tools: [UUID: Bool]
    let outgoing: [UUID: [ConversationContinuationContext]]

    @concurrent
    func build() async -> ChatListChange {
        let source = prepared ?? ChatMessageListSnapshot(
            messages: messages, sessionID: sessionID, renderConfiguration: configuration,
            mergeReasoningAndToolCalls: options.mergesProcesses
        )
        var options = self.options
        options.outgoing.append(contentsOf: outgoing.values.joined())
        for (id, expanded) in reasoning where expanded {
            options.reasoningDisclosure[id] = autoReasoning.contains(id) ? .preview : .expanded
        }
        for (id, expanded) in process where expanded {
            options.processDisclosure[id] = autoProcess.contains(id) ? .preview : .expanded
        }
        for (id, expanded) in tools where expanded { options.expandedToolMessageIDs.insert(id) }
        for (id, input) in options.renderInputs {
            if let text = input.visual.reasoningContent {
                options.thinkingTitles[id] = ETPreparedMarkdownRenderPayload.extractThinkingTitle(from: text)
            }
            if let groups = source.mergedProcessSnapshot.hostPresentations[id]?.allGroups {
                for group in groups where group.isActivelyRunning {
                    for step in group.steps {
                        if let text = step.sourceMessage.reasoningContent {
                            options.thinkingTitles[step.sourceMessage.id] = ETPreparedMarkdownRenderPayload.extractThinkingTitle(from: text)
                        }
                    }
                }
            }
        }
        let snapshot = ChatPresentationBuilder(source: source, options: options, previous: previous).build()
        return ChatListChange(previous: previous, next: snapshot)
    }
}

nonisolated struct ChatListChange: Sendable {
    let snapshot: ChatPresentationSnapshot
    var changed: Set<ChatListItem.ID> = []
    var refreshRow: Set<ChatListItem.ID> = []
    var insertions: [IndexPath] = []
    var deletions: [IndexPath] = []
    var replace = false
    var navigation: [UUID: Int]?
    var pendingTool: ChatToolPresentation?

    init(previous: ChatPresentationSnapshot?, next: ChatPresentationSnapshot) {
        snapshot = next
        if next.approval != nil {
            for item in next.items {
                switch item.kind {
                case .toolCallItem(let tool), .mergedProcessStep(_, _, .tool(let tool)):
                    if tool.approvalID != nil { pendingTool = tool }
                case .mergedProcessHeader(let header):
                    if header.pendingCall?.approvalID != nil { pendingTool = header.pendingCall }
                default: break
                }
                if pendingTool != nil { break }
            }
        }
        let ids = next.source.renderableMessageIDs
        if previous?.sessionID != next.sessionID || previous?.source.renderableMessageIDs != ids {
            navigation = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })
        }
        guard let previous, previous.sessionID == next.sessionID else {
            replace = true
            return
        }
        // 保留项必须有严格单调的旧下标。真正的跨序重排用一次无动画替换，
        // 不把移动误编码为在相同位置同时插入、删除和刷新。
        var lastIndex = -1
        for (index, item) in next.items.enumerated() {
            guard let oldIndex = previous.indexByItemID[item.id] else {
                insertions.append(IndexPath(item: index, section: 0))
                continue
            }
            guard oldIndex > lastIndex else { replace = true; return }
            lastIndex = oldIndex
            let old = previous.items[oldIndex]
            if old.revision != item.revision || old.segment != item.segment || old.spacingAfter != item.spacingAfter {
                changed.insert(item.id)
            } else if let id = item.messageID, let a = previous.rows[id], let b = next.rows[id],
                      a.forcesWidth != b.forcesWidth || (!b.forcesWidth && a.preferredWidth != b.preferredWidth) ||
                      a.header != b.header || a.timelineFromPrevious != b.timelineFromPrevious ||
                      a.timelineToNext != b.timelineToNext || a.mergedAbove != b.mergedAbove ||
                      a.mergedBelow != b.mergedBelow || a.fill != b.fill {
                changed.insert(item.id)
                refreshRow.insert(item.id)
            }
        }
        for (index, old) in previous.items.enumerated() where next.indexByItemID[old.id] == nil {
            deletions.append(IndexPath(item: index, section: 0))
        }
    }
}
