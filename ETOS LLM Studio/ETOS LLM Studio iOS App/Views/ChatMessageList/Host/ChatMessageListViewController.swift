import Combine
import UIKit
import ETOSCore

@MainActor
final class ChatMessageListCollectionView: UICollectionView {
    weak var host: ChatMessageListViewController?

    override func adjustedContentInsetDidChange() {
        super.adjustedContentInsetDidChange()
        host?.insetsChanged()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        host?.listDidLayout()
    }
}

@MainActor
final class ChatMessageListViewController: UIViewController, UICollectionViewDataSource,
    UICollectionViewDelegate, UIGestureRecognizerDelegate, ChatMessageListActionHandler {
    let layout = ChatMessageListLayout()
    lazy var list = ChatMessageListCollectionView(frame: .zero, collectionViewLayout: layout)
    lazy var cells = ChatMessageListCells(layout: layout, handler: self)
    let edge = ChatTimelineEdgePanController()
    weak var model: ChatViewModel?
    weak var coordinator: ChatScrollCoordinator?
    var onAction: ((ChatCellAction, ChatItemRevision, ChatPresentationSnapshot) -> Void)?
    var onDismiss: (() -> Void)?
    var onUserPan: (() -> Void)?
    var onIdle: (() -> Void)?
    var inTransaction = false
    var userInteracting = false
    var appliedWindow: ChatHistoryWindow?
    var appliedIdentityVersion: Int?
    var expandedPageID: UUID?
    var pendingMetrics = false
    var checkInsetPosition = false
    var historyMutation = false
    var lastInset: UIEdgeInsets?
    var lastSize = CGSize.zero

    private let consumer = UUID()
    private var subscriptions = Set<AnyCancellable>()
    private var rowSubscriptions: [UUID: AnyCancellable] = [:]
    private var renderInputs: [UUID: ChatListRenderInput] = [:]
    private var dirtyRows = Set<UUID>()
    private var observedVersion: Int?
    private var capturedRevision: Int?
    private var toolLabels: [String: String] = [:]
    private var observedSession: UUID?
    private var collapsedCode = Set<ChatListItem.ID>()
    private var hostState: ChatListHostState?
    private var installedState: ChatListHostState?
    private var environmentRevision: UInt = 0
    private var buildTask: Task<Void, Never>?
    private var needsBuild = false
    private var scheduled = false
    private var lastSpeechID: UUID?
    private var lastApprovalID: UUID?
    private var approvalDeadline: Date?

    override func loadView() {
        list.backgroundColor = .clear
        list.isOpaque = false
        list.keyboardDismissMode = .interactive
        list.contentInsetAdjustmentBehavior = .always
        list.alwaysBounceVertical = true
        list.showsVerticalScrollIndicator = true
        list.showsHorizontalScrollIndicator = false
        list.accessibilityIdentifier = "chat.messageList"
        cells.register(in: list)
        list.dataSource = self
        list.delegate = self
        list.host = self
        let tap = UITapGestureRecognizer(target: self, action: #selector(blankTapped))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        list.addGestureRecognizer(tap)
        edge.attach(to: list)
        view = list
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        insetsChanged()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        insetsChanged()
    }

    func insetsChanged() {
        guard !inTransaction, list.bounds.height > 0,
              lastInset != list.adjustedContentInset || lastSize != list.bounds.size else { return }
        lastInset = list.adjustedContentInset
        lastSize = list.bounds.size
        checkInsetPosition = true
        layout.adjustedContentInsetDidChange()
        scheduleMetrics()
    }

    func listDidLayout() {
        guard !inTransaction else { return }
        coordinator?.sendFlightTransition.refresh()
        scheduleMetrics()
    }

    @objc private func blankTapped() { onDismiss?() }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let path = list.indexPathForItem(at: touch.location(in: list)) else { return true }
        return list.cellForItem(at: path) is ChatSpacerCell
    }

    func connect(_ model: ChatViewModel, coordinator: ChatScrollCoordinator) {
        self.model = model
        self.coordinator = coordinator
        coordinator.messageListController = self
        coordinator.sendFlightTransition.attach(to: list)
        if model.nativeMessageListConsumers.isEmpty {
            for task in model.markdownPrepareTasks.values { task.cancel() }
            for task in model.reasoningMarkdownPrepareTasks.values { task.cancel() }
            model.markdownPrepareTasks.removeAll()
            model.reasoningMarkdownPrepareTasks.removeAll()
            model.cleanupStreamingMarkdownPreparation(validIDs: [])
        }
        model.nativeMessageListConsumers.insert(consumer)
        model.nativeMessageListDidChange.sink { [weak self] in self?.requestBuild() }.store(in: &subscriptions)
        model.nativeMessageListWillSend.sink { [weak self] in self?.prepareForSend() }.store(in: &subscriptions)
        model.$providers.dropFirst().sink { [weak self] _ in self?.requestBuild() }.store(in: &subscriptions)
        coordinator.chatScrollPositionController.objectWillChange.sink { [weak self] in
            self?.scheduleMetrics()
        }.store(in: &subscriptions)
        coordinator.$pendingViewportPageRequest.dropFirst().sink { [weak self] _ in
            self?.scheduleMetrics()
        }.store(in: &subscriptions)
        ChatAvatarModel.shared.objectWillChange.sink { [weak self] in
            self?.invalidateEnvironment()
        }.store(in: &subscriptions)
        ChatAppearanceProfileManager.shared.$activeProfile.dropFirst().sink { [weak self] _ in
            self?.invalidateEnvironment()
        }.store(in: &subscriptions)
        MCPManager.shared.$toolCallTitleEnabled.dropFirst().sink { [weak self] _ in
            self?.observedVersion = nil
            self?.requestBuild()
        }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: .syncFontsUpdated)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in
                self?.invalidateEnvironment()
            }.store(in: &subscriptions)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitUserInterfaceStyle.self,
                                 UITraitDisplayScale.self, UITraitAccessibilityContrast.self]) {
            (controller: ChatMessageListViewController, _: UITraitCollection) in controller.invalidateEnvironment()
        }
        let tts = TTSManager.shared
        tts.$currentSpeakingMessageID.combineLatest(tts.$playbackState.map(\.status).removeDuplicates())
            .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.refreshSpeech() }.store(in: &subscriptions)
    }

    func disconnect() {
        buildTask?.cancel()
        buildTask = nil
        model?.nativeMessageListConsumers.remove(consumer)
        if coordinator?.messageListController === self {
            if let snapshot = layout.snapshot, let installedState, let appliedIdentityVersion,
               snapshot.sessionID == model?.currentSession?.id, !historyMutation {
                coordinator?.retainedListPresentation = ChatListRetainedPresentation(
                    snapshot: snapshot, state: installedState, identityVersion: appliedIdentityVersion,
                    window: appliedWindow, collapsedCode: collapsedCode, ownership: layout.viewportController.ownership,
                    settings: cells.settings
                )
            }
            coordinator?.messageListController = nil
            coordinator?.sendFlightTransition.reset()
        }
        edge.detach()
        subscriptions.removeAll()
        rowSubscriptions.removeAll()
        for cell in list.visibleCells { cells.didEndDisplaying(cell) }
        cells.audio.stop()
        list.host = nil
        list.delegate = nil
        list.dataSource = nil
        model = nil
        coordinator = nil
        onAction = nil
        onDismiss = nil
        onUserPan = nil
        onIdle = nil
    }

    func update(_ state: ChatListHostState) {
        guard state != hostState else { return }
        let urgent = hostState == nil || hostState?.sessionID != state.sessionID
        if hostState?.sessionID != state.sessionID {
            // 会话边界比后台构建结果优先。旧请求即使晚到，也无权清理新会话的任务。
            buildTask?.cancel()
            buildTask = nil
            historyMutation = false
            expandedPageID = nil
            appliedIdentityVersion = nil
        }
        if hostState?.environment != state.environment || hostState?.settings != state.settings {
            environmentRevision &+= 1
        }
        if hostState == nil { resumeIfCurrent(state) }
        hostState = state
        if urgent {
            needsBuild = true
            startBuild()
        } else {
            requestBuild()
        }
    }

    private func resumeIfCurrent(_ state: ChatListHostState) {
        guard let saved = coordinator?.retainedListPresentation, let model else { return }
        coordinator?.retainedListPresentation = nil
        guard saved.snapshot.sessionID == state.sessionID, saved.state == state,
              saved.snapshot.source.revision == model.preparedMessageSnapshot?.revision,
              saved.identityVersion == model.displayMessageIdentityVersion, saved.window == model.historyWindow else { return }
        observedSession = state.sessionID
        collapsedCode = saved.collapsedCode
        cells.settings = saved.settings
        environmentRevision = saved.snapshot.environment.revision
        installedState = saved.state
        appliedIdentityVersion = saved.identityVersion
        appliedWindow = saved.window
        if case .reading(let anchor) = saved.ownership { layout.viewportController.restoreReadingAnchor(anchor) }
        layout.apply(saved.snapshot)
        list.reloadData()
    }

    private func invalidateEnvironment() {
        environmentRevision &+= 1
        requestBuild()
    }

    // 同一时刻最多一个构建任务和一个脏标记。持续收到 token 时仍提交同窗口的中间帧，
    // 只有切会话、改窗口等会使旧坐标失效的操作才丢弃在途结果。
    func requestBuild() {
        needsBuild = true
        guard !scheduled, buildTask == nil else { return }
        scheduled = true
        Task { @MainActor [weak self] in
            self?.scheduled = false
            self?.startBuild()
        }
    }

    private func captureRows(_ model: ChatViewModel) {
        let source = model.preparedMessageSnapshot
        let reset = observedSession != model.historyWindowSessionID || observedVersion != model.displayMessageIdentityVersion
        if observedSession != model.historyWindowSessionID {
            collapsedCode.removeAll()
            observedSession = model.historyWindowSessionID
            cells.audio.stop()
        }
        if reset {
            toolLabels.removeAll(keepingCapacity: true)
            rowSubscriptions.removeAll()
            renderInputs.removeAll(keepingCapacity: true)
            observedVersion = model.displayMessageIdentityVersion
            for state in model.displayMessages {
                let id = state.id
                dirtyRows.insert(id)
                rowSubscriptions[id] = state.objectWillChange.sink { [weak self] in
                    self?.dirtyRows.insert(id)
                    self?.requestBuild()
                }
            }
        } else if let source, source.revision != capturedRevision {
            if source.baseRevision == capturedRevision && !source.forceRendering {
                for change in source.changes {
                    dirtyRows.insert(source.hostMessageID(for: change.message.id) ?? change.message.id)
                }
            } else {
                dirtyRows.formUnion(rowSubscriptions.keys)
            }
        }
        capturedRevision = source?.revision
        for id in dirtyRows where rowSubscriptions[id] != nil {
            guard let state = model.messageStateByID[id] else { continue }
            if state.message.isReceivingStream { state.retainStreamingAssistantWidth() }
            renderInputs[id] = ChatListRenderInput(
                state, showsToolTitles: MCPManager.shared.toolCallTitleEnabled,
                usesStreamingFastPath: model.canUseStreamingMarkdownFastPath(for: state.message)
            )
            if let input = renderInputs[id] {
                for name in input.effectiveNames.values where toolLabels[name] == nil {
                    toolLabels[name] = ChatBubble.resolvedToolDisplayLabel(for: name)
                }
            }
        }
        dirtyRows.removeAll(keepingCapacity: true)
    }

    private func startBuild() {
        guard needsBuild, buildTask == nil, let state = hostState, let model,
              state.sessionID == model.currentSession?.id, state.sessionID == model.historyWindowSessionID else { return }
        // beginHistorySession 先清空缓存，真正的空会话也会随后发布一份有效空快照。
        // 不把这两次通知之间的瞬态空数组提交给 UIKit。
        if state.sessionID != nil, model.preparedMessageSnapshot == nil, model.allMessagesForSession.isEmpty { return }
        needsBuild = false
        captureRows(model)
        let identityVersion = model.displayMessageIdentityVersion
        let previous = layout.snapshot
        let sessionID = model.historyWindowSessionID
        var options = ChatPresentationOptions()
        options.environment = state.environment
        options.environment.captureAvatars(ChatAvatarModel.shared, sessionID: sessionID)
        options.environment.profile = ChatAppearanceProfileManager.shared.activeProfile
        options.environment.revision = environmentRevision
        let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection)
        options.environment.lineHeight = font.lineHeight * CGFloat(state.settings.fontScale)
        options.environment.characterWidth = font.pointSize * CGFloat(state.settings.fontScale) / 2
        options.window = model.historyWindow
        options.renderInputs = renderInputs
        if !model.isHistoryFullyLoaded {
            if model.usesManualHistoryLoading { options.banner = .manual(count: model.historyLoadChunkCount) }
            else if historyMutation { options.banner = .loading }
        }
        options.continuation = state.continuation
        options.continuationDisclosure = state.disclosure
        options.outgoing = state.unanchored
        options.sessionNames = state.names
        options.isSending = model.isSendingMessage
        options.providers = model.providers
        options.selectionMode = state.selectionMode
        options.selectedIDs = state.selection
        if let hit = state.searchHit { options.searchHitIDs = [hit] }
        options.searchQuery = state.searchQuery
        options.collapsedCodeBlocks = collapsedCode
        options.approval = state.approval
        options.mergesProcesses = model.mergeReasoningAndToolCalls
        let request = ChatListBuildRequest(
            prepared: model.preparedMessageSnapshot, messages: model.allMessagesForSession,
            sessionID: sessionID, configuration: model.messageRenderConfiguration,
            previous: previous, options: options,
            reasoning: model.reasoningExpandedState, autoReasoning: model.autoReasoningPreviewMessageIDs,
            process: model.mergedProcessExpandedState, autoProcess: model.autoMergedProcessPreviewIDs,
            tools: model.toolCallsExpandedState, outgoing: state.outgoing
        )
        buildTask = Task(priority: .userInitiated) { @MainActor [weak self] in
            let change = await request.build()
            guard !Task.isCancelled, let self, let model = self.model else { return }
            self.buildTask = nil
            if model.currentSession?.id == sessionID, model.historyWindowSessionID == sessionID,
               model.displayMessageIdentityVersion == identityVersion,
               model.historyWindow == request.options.window, self.environmentRevision == request.options.environment.revision {
                self.appliedIdentityVersion = identityVersion
                self.appliedWindow = request.options.window
                self.installedState = state
                self.installSettings(state)
                self.apply(change)
                if self.historyMutation {
                    self.historyMutation = false
                    self.coordinator?.isHistoryLoadInFlight = false
                    if case .loading? = request.options.banner { self.needsBuild = true }
                }
                if let tool = change.pendingTool, self.hostState?.mayPresentApproval == true,
                   ToolPermissionCenter.shared.canAutoPresentRequestDetails,
                   let requestID = tool.approvalID, requestID == ToolPermissionCenter.shared.activeRequest?.id,
                   let host = change.snapshot.hostMessageID(for: tool.sourceID),
                   let index = change.snapshot.itemIndicesByMessageID[host]?.lowerBound {
                    let key = "\(tool.sourceID.uuidString)#\(tool.call.id)"
                    if !model.hasAutoOpenedPendingToolCall(key) {
                        model.markPendingToolCallAutoOpened(key)
                        self.handle(.toolDetails(tool), for: change.snapshot.items[index].revision)
                    }
                }
            }
            if self.needsBuild { self.requestBuild() }
        }
    }

    private func installSettings(_ state: ChatListHostState) {
        if lastApprovalID != state.approval?.id {
            lastApprovalID = state.approval?.id
            approvalDeadline = nil
            if let request = state.approval,
               let seconds = ToolPermissionCenter.shared.autoApproveRemainingSeconds(for: request) {
                approvalDeadline = Date().addingTimeInterval(TimeInterval(seconds))
            }
        }
        cells.settings = state.settings
        cells.settings.approvalDeadline = approvalDeadline
        cells.settings.toolLabels = toolLabels
    }

    func apply(_ change: ChatListChange) {
        let next = change.snapshot
        let structural = !change.insertions.isEmpty || !change.deletions.isEmpty
        inTransaction = true
        UIView.performWithoutAnimation {
            if change.replace {
                layout.apply(next)
                list.reloadData()
            } else if structural {
                // UIKit 在闭包两端读取数据源数量，快照和高度树必须同时换代。
                list.performBatchUpdates {
                    layout.installForBatch(next)
                    list.deleteItems(at: change.deletions)
                    list.insertItems(at: change.insertions)
                }
            } else if !change.changed.isEmpty {
                layout.reconfigure(next, changedIDs: change.changed)
            } else {
                layout.adoptContent(next)
            }
            list.layoutIfNeeded()
            if !change.replace, !change.changed.isEmpty {
                var reload: [IndexPath] = []
                for path in list.indexPathsForVisibleItems where next.items.indices.contains(path.item) {
                    let item = next.items[path.item]
                    guard change.changed.contains(item.id),
                          let cell = list.cellForItem(at: path) as? ChatMessageListCell else { continue }
                    // 插入时 UIKit 可能已按新修订调用过 willDisplay，避免重复卸载网页或取消排版。
                    if cell.item?.revision == item.revision, !change.refreshRow.contains(item.id),
                       cell.item?.segment == item.segment { continue }
                    if cells.reconfigure(cell, at: path) {
                        updateSpeech(cell)
                    } else {
                        reload.append(path)
                    }
                }
                if !reload.isEmpty { list.reloadItems(at: reload) }
            }
            if structural || change.replace || !change.changed.isEmpty { restorePosition() }
            if structural { layout.refreshBatchDecorations() }
            list.layoutIfNeeded()
        }
        inTransaction = false
        if let navigation = change.navigation {
            coordinator?.chatNavigationMessageIDs = next.source.renderableMessageIDs
            coordinator?.chatNavigationIndexByMessageID = navigation
        }
        insetsChanged()
        consumeCommands()
        listDidLayout()
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        layout.snapshot?.items.count ?? 0
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        cells.cell(in: collectionView, at: indexPath)
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell,
                        forItemAt indexPath: IndexPath) {
        if let snapshot = layout.snapshot, snapshot.items.indices.contains(indexPath.item),
           (cell as? ChatMessageListCell)?.item?.revision != snapshot.items[indexPath.item].revision {
            if !cells.reconfigure(cell, at: indexPath) {
                // 预取但未显示的代码单元格可能在屏外封口为图表，不能在回调栈内重载。
                let revision = snapshot.items[indexPath.item].revision
                Task { @MainActor [weak self, weak cell] in
                    guard let self, let cell, self.list.cellForItem(at: indexPath) === cell,
                          self.layout.snapshot?.indexByItemID[revision.itemID] == indexPath.item,
                          self.layout.snapshot?.accepts(revision) == true else { return }
                    UIView.performWithoutAnimation { self.list.reloadItems(at: [indexPath]) }
                }
            }
        }
        cells.willDisplay(cell)
        updateSpeech(cell)
    }

    func collectionView(_ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell,
                        forItemAt indexPath: IndexPath) {
        cells.didEndDisplaying(cell)
        cell.alpha = 1
    }

    private func updateSpeech(_ cell: UICollectionViewCell) {
        guard let cell = cell as? ChatMessageActionCell, let id = cell.item?.messageID else { return }
        let tts = TTSManager.shared
        let speech: ChatMessageActions.Speech
        switch tts.currentSpeakingMessageID == id ? tts.playbackState.status : .idle {
        case .buffering: speech = .preparing
        case .playing: speech = .playing
        case .paused: speech = .paused
        default: speech = .idle
        }
        cell.updateSpeech(speech, messageID: id)
    }

    private func refreshSpeech() {
        let current = TTSManager.shared.currentSpeakingMessageID
        for case let cell as ChatMessageActionCell in list.visibleCells
        where cell.item?.messageID == current || cell.item?.messageID == lastSpeechID {
            updateSpeech(cell)
        }
        lastSpeechID = current
    }

    func handle(_ action: ChatCellAction, for revision: ChatItemRevision) {
        guard let snapshot = layout.snapshot, snapshot.accepts(revision),
              let model, snapshot.sessionID == model.currentSession?.id else { return }
        switch action {
        case .toggleAudio(let name):
            cells.audio.toggle(name)
        case .seekAudio(let name, let fraction):
            cells.audio.seek(name, fraction: fraction)
        case .toggleReasoning, .toggleProcess, .toggleTool, .continuation:
            rememberPosition()
            onAction?(action, revision, snapshot)
            requestBuild()
        case .toggleCode(let block):
            guard let id = revision.messageID else { return }
            rememberPosition()
            let key = ChatListItem.ID.markdownBlock(id, blockIndex: block)
            if !collapsedCode.insert(key).inserted { collapsedCode.remove(key) }
            requestBuild()
        default:
            onAction?(action, revision, snapshot)
        }
    }
}
