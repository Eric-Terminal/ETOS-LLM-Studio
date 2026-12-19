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

/// 只比较影响内容的输入。使用不可变引用盒避免在多层 SwiftUI 视图泛型树中反复按值拷贝大结构体。
nonisolated struct ChatListHostState: Equatable, Sendable {
    private nonisolated final class Storage: @unchecked Sendable {
        let sessionID: UUID?
        let environment: ChatListEnvironment
        let settings: ChatCellSettings
        let continuation: ConversationContinuationContext?
        let disclosure: ChatDisclosure
        let outgoing: [UUID: [ConversationContinuationContext]]
        let unanchored: [ConversationContinuationContext]
        let names: [UUID: String]
        let selectionMode: Bool
        let selection: Set<UUID>
        let searchHit: UUID?
        let searchQuery: String?
        let sending: Bool
        let reasoning: [UUID: Bool]
        let process: [String: Bool]
        let tools: [UUID: Bool]
        let approval: ToolPermissionRequest?
        let mayPresentApproval: Bool

        init(
            sessionID: UUID?, environment: ChatListEnvironment, settings: ChatCellSettings,
            continuation: ConversationContinuationContext?, disclosure: ChatDisclosure,
            outgoing: [UUID: [ConversationContinuationContext]], unanchored: [ConversationContinuationContext],
            names: [UUID: String], selectionMode: Bool, selection: Set<UUID>,
            searchHit: UUID?, searchQuery: String?, sending: Bool,
            reasoning: [UUID: Bool], process: [String: Bool], tools: [UUID: Bool],
            approval: ToolPermissionRequest?, mayPresentApproval: Bool
        ) {
            self.sessionID = sessionID
            self.environment = environment
            self.settings = settings
            self.continuation = continuation
            self.disclosure = disclosure
            self.outgoing = outgoing
            self.unanchored = unanchored
            self.names = names
            self.selectionMode = selectionMode
            self.selection = selection
            self.searchHit = searchHit
            self.searchQuery = searchQuery
            self.sending = sending
            self.reasoning = reasoning
            self.process = process
            self.tools = tools
            self.approval = approval
            self.mayPresentApproval = mayPresentApproval
        }
    }

    private let storage: Storage

    var sessionID: UUID? { storage.sessionID }
    var environment: ChatListEnvironment { storage.environment }
    var settings: ChatCellSettings { storage.settings }
    var continuation: ConversationContinuationContext? { storage.continuation }
    var disclosure: ChatDisclosure { storage.disclosure }
    var outgoing: [UUID: [ConversationContinuationContext]] { storage.outgoing }
    var unanchored: [ConversationContinuationContext] { storage.unanchored }
    var names: [UUID: String] { storage.names }
    var selectionMode: Bool { storage.selectionMode }
    var selection: Set<UUID> { storage.selection }
    var searchHit: UUID? { storage.searchHit }
    var searchQuery: String? { storage.searchQuery }
    var sending: Bool { storage.sending }
    var reasoning: [UUID: Bool] { storage.reasoning }
    var process: [String: Bool] { storage.process }
    var tools: [UUID: Bool] { storage.tools }
    var approval: ToolPermissionRequest? { storage.approval }
    var mayPresentApproval: Bool { storage.mayPresentApproval }

    static func == (lhs: ChatListHostState, rhs: ChatListHostState) -> Bool {
        if lhs.storage === rhs.storage { return true }
        let a = lhs.storage
        let b = rhs.storage
        return a.sessionID == b.sessionID
            && a.environment == b.environment
            && a.settings == b.settings
            && a.continuation == b.continuation
            && a.disclosure == b.disclosure
            && a.outgoing == b.outgoing
            && a.unanchored == b.unanchored
            && a.names == b.names
            && a.selectionMode == b.selectionMode
            && a.selection == b.selection
            && a.searchHit == b.searchHit
            && a.searchQuery == b.searchQuery
            && a.sending == b.sending
            && a.reasoning == b.reasoning
            && a.process == b.process
            && a.tools == b.tools
            && a.approval == b.approval
            && a.mayPresentApproval == b.mayPresentApproval
    }

    @MainActor
    init(_ chat: ChatView, previewHeight: CGFloat) {
        let model = chat.viewModel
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
        var settings = ChatCellSettings()
        settings.capture(chat.appConfig)
        let disclosure: ChatDisclosure
        switch chat.continuationExpansionState {
        case .collapsed: disclosure = .collapsed
        case .preview: disclosure = .preview
        case .full: disclosure = .expanded
        }
        let center = chat.toolPermissionCenter
        let approval = center.activeRequest
        let mayPresentApproval = approval != nil && chat.isChatVisible
            && center.canAutoPresentRequestDetails && !chat.chatToolPermissionAutoPresentationBlocked
        if let request = approval, center.isAutomationActive(for: request.sourceSessionID), !request.forcePrompt {
            settings.autoApproveEnabled = !center.isAutoApproveDisabled(for: request.toolName)
        }
        storage = Storage(
            sessionID: model.currentSession?.id,
            environment: environment,
            settings: settings,
            continuation: chat.continuationContext,
            disclosure: disclosure,
            outgoing: chat.outgoingContinuationContextsByMessageID,
            unanchored: chat.unanchoredOutgoingContinuationContexts,
            names: chat.continuationSessionNamesByID,
            selectionMode: chat.isMessageSelectionMode,
            selection: chat.selectedMessageIDs,
            searchHit: chat.chatListSearchHit,
            searchQuery: chat.chatListSearchQuery,
            sending: model.isSendingMessage,
            reasoning: model.reasoningExpandedState,
            process: model.mergedProcessExpandedState,
            tools: model.toolCallsExpandedState,
            approval: approval,
            mayPresentApproval: mayPresentApproval
        )
    }
}

private final class ChatMessageListHostBridge {
    let chat: ChatView

    init(_ chat: ChatView) {
        self.chat = chat
    }

    func handleAction(_ action: ChatCellAction, _ revision: ChatItemRevision, _ snapshot: ChatPresentationSnapshot) {
        chat.handleListAction(action, revision, snapshot)
    }

    func handleDismiss() {
        chat.dismissComposerInput()
    }

    func handleUserPan() {
        chat.cancelSendFlight()
    }

    func handleIdle() {
        chat.scheduleScrollNavigationPanelHide()
    }

    func handleRevealNavigation() {
        chat.revealScrollNavigationPanel()
    }
}

/// 仅持有两个不可变引用盒指针（16B），避免在 SwiftUI 修饰器泛型树与多个回调闭包中重复按值拷贝巨型 ChatView。
struct ChatMessageListHost: UIViewControllerRepresentable {
    let state: ChatListHostState
    private let bridge: ChatMessageListHostBridge

    @MainActor
    init(chat: ChatView, previewHeight: CGFloat) {
        // 在父视图构造时读取状态，保证选择、搜索和续聊摘要参与 SwiftUI 依赖追踪。
        state = ChatListHostState(chat, previewHeight: previewHeight)
        bridge = ChatMessageListHostBridge(chat)
    }

    func makeUIViewController(context: Context) -> ChatMessageListViewController {
        let controller = ChatMessageListViewController()
        controller.loadViewIfNeeded()
        controller.connect(bridge.chat.viewModel, coordinator: bridge.chat.scrollCoordinator)
        return controller
    }

    func updateUIViewController(_ controller: ChatMessageListViewController, context: Context) {
        let bridge = self.bridge
        controller.onAction = bridge.handleAction
        controller.onDismiss = bridge.handleDismiss
        controller.onUserPan = bridge.handleUserPan
        controller.onIdle = bridge.handleIdle
        controller.edge.update(
            isEnabled: bridge.chat.appConfig.chatTimelineNavigationEnabled,
            onReveal: bridge.handleRevealNavigation,
            onEnded: bridge.handleIdle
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
                      a.forcesWidth != b.forcesWidth || a.explicitWidth != b.explicitWidth ||
                      (!b.forcesWidth && a.preferredWidth != b.preferredWidth) ||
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
