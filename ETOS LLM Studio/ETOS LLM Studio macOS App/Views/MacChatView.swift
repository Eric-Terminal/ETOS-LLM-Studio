import AppKit
import Combine
import ETOSCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct MacChatView: View {
    let showSessions: () -> Void
    let showsSessionAnalytics: Bool
    let startGuide: (GuideOnboardingTopic) -> Void
    @ObservedObject private var setup = GuideSetupPresentation.shared
    @State private var viewportHeight: CGFloat = 0
    @State private var viewportBounds = CGRect.zero
    @State private var composerBounds = CGRect.zero
    @State private var sendRevision = UUID()
    @StateObject private var sendMotion = MacSendMotionModel()
    @StateObject private var slashComposer = MacSlashCommandComposerModel()
    @Environment(\.openSettings) private var openSettings
    @FocusState private var composerFocused: Bool
    @State private var slashDestination: MacChatQuickActionDestination?
    @State private var showsSlashModelPicker = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var workspace: MacWorkspaceModel
    @ObservedObject private var configuration = AppConfigStore.shared
    @ObservedObject private var appLock = AppLockManager.shared
    @State private var importing = false
    @State private var importContext: UUID?
    @State private var isVisible = false
    @State private var editingMessage: MacMessageEditTarget?
    @State private var rewritingMessage: MacMessageEditTarget?
    @State private var deletingMessage: MacMessageDeletionTarget?
    @State private var showsRequestControls = false
    @State private var showsBrowser = false
    @State private var linuxJobsTarget: MacLinuxJobsTarget?
    @State private var groupSettingsTarget: MacLinuxJobsTarget?
    @State private var speechSource: MacSpeechInputSource?
    @State private var transcriptExport: MacTranscriptExportTarget?

    @ViewBuilder
    private var emptyChat: some View {
        if let state = setup.state, state != .ready {
            MacChatOnboardingCardView(state: state, startGuide: startGuide)
                .frame(maxWidth: .infinity)
        } else {
            ContentUnavailableView {
                Label(NSLocalizedString("新的对话", value: "New Chat", comment: "聊天空状态"), systemImage: "bubble.left.and.bubble.right")
            } description: {
                Text(NSLocalizedString("选择模型后发送消息。", value: "Select a model and send a message.", comment: "聊天空状态说明"))
            }
        }
    }

    private var conversationContent: some View {
        VStack(spacing: 0) {
            MacChatTimeline(isActive: isVisible && workspace.canManageLocalModels, hasMessages: !workspace.messages.isEmpty, sendRevision: sendRevision,
                onUserInteraction: { sendMotion.cancel() }, viewportHeight: $viewportHeight, viewportBounds: $viewportBounds) {
                    LazyVStack(alignment: .leading, spacing: 24) {
                        MacContinuationHeader(model: workspace.contextCompression).padding(.horizontal)
                        if workspace.messages.isEmpty && workspace.contextCompression.presentation?.context == nil {
                            emptyChat
                            // 消息列表左对齐，空白提示需要占满宽度才能以聊天区为中心。
                            .frame(maxWidth: .infinity, minHeight: max(180, viewportHeight * 0.65))
                            .padding(.horizontal)
                        }
                        ForEach(workspace.messages) { row in
                            MacMessageRow(
                                row: row,
                                viewportHeight: viewportHeight,
                                onEditMessage: { target in
                                    if let sessionID = workspace.currentSession?.id {
                                        editingMessage = MacMessageEditTarget(message: target, sessionID: sessionID)
                                    }
                                },
                                onDeleteSingleStep: { target in
                                    prepareDeletion(target, kind: .singleTurnStep)
                                },
                                onDeleteTurnSteps: { turns in
                                    if let last = turns.last?.message {
                                        prepareDeletion(last, kind: .singleTurnStep, stepIDs: Set(turns.map(\.id)))
                                    }
                                }
                            )
                                .modifier(MacMessageEntryMotion(model: sendMotion, messageID: row.id, sessionID: workspace.currentSession?.id,
                                    viewport: viewportBounds, isActive: isVisible && workspace.canManageLocalModels))
                                .contextMenu {
                                    if row.turnChoices.count > 1 {
                                        Menu(NSLocalizedString("操作轮次", comment: "")) {
                                            ForEach(row.turnChoices) { choice in
                                                Menu(choice.summaryTitle) {
                                                    Button(NSLocalizedString("编辑", comment: "")) {
                                                        if let sessionID = workspace.currentSession?.id {
                                                            editingMessage = MacMessageEditTarget(message: choice.message, sessionID: sessionID)
                                                        }
                                                    }
                                                    .disabled(!workspace.canModifyCurrentHistory)

                                                    Button(NSLocalizedString("重新生成", comment: "")) {
                                                        workspace.retryMessage(choice.message)
                                                    }
                                                    .disabled(!workspace.canModifyCurrentHistory || workspace.effectiveModelName == nil)

                                                    Menu(NSLocalizedString("从此处创建分支", comment: "")) {
                                                        Button(NSLocalizedString("仅复制消息历史", comment: "")) {
                                                            workspace.branchSession(at: choice.message, copyPrompts: false)
                                                        }
                                                        Button(NSLocalizedString("复制消息历史和提示词", comment: "")) {
                                                            workspace.branchSession(at: choice.message)
                                                        }
                                                    }
                                                    .disabled(!workspace.canModifyCurrentHistory)

                                                    Divider()

                                                    Button(NSLocalizedString("删除此轮步骤", comment: ""), role: .destructive) {
                                                        prepareDeletion(choice.message, kind: .singleTurnStep)
                                                    }
                                                    .disabled(!workspace.canModifyCurrentHistory)
                                                }
                                            }
                                            Divider()
                                            Button(
                                                String(format: NSLocalizedString("删除这 %d 个轮次", comment: ""), row.turnChoices.count),
                                                role: .destructive
                                            ) {
                                                if let last = row.turnChoices.last?.message {
                                                    prepareDeletion(last, kind: .singleTurnStep, stepIDs: Set(row.turnChoices.map(\.id)))
                                                }
                                            }
                                            .disabled(!workspace.canModifyCurrentHistory)
                                        }
                                        Divider()
                                    }
                                    Button(NSLocalizedString("复制", comment: "")) {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(row.message.content, forType: .string)
                                    }
                                    MacReadAloudButton(model: workspace.tts, message: row.message,
                                        sessionID: workspace.currentSession?.id, isActive: workspace.canManageLocalModels)
                                    Button(NSLocalizedString("编辑", comment: "")) {
                                        if let sessionID = workspace.currentSession?.id { editingMessage = MacMessageEditTarget(message: row.message, sessionID: sessionID) }
                                    }
                                        .disabled(!workspace.canModifyCurrentHistory)
                                    Button(NSLocalizedString("导出至此消息", comment: "")) {
                                        if let session = workspace.currentSession { transcriptExport = .init(session: session, upToMessageID: row.id) }
                                    }
                                    Button(NSLocalizedString("提取正文图片", value: "Extract inline images", comment: "")) {
                                        guard let sessionID = workspace.currentSession?.id else { return }
                                        Task {
                                            do { try await workspace.extractMarkdownImages(from: row.message, sessionID: sessionID) }
                                            catch { workspace.errorMessage = error.localizedDescription }
                                        }
                                    }.disabled(!workspace.canModifyCurrentHistory)
                                    if row.message.role != .system {
                                        Button(NSLocalizedString("重新生成", comment: "")) { workspace.retryMessage(row.message) }
                                            .disabled(!workspace.canModifyCurrentHistory || workspace.effectiveModelName == nil)
                                    }
                                    if row.message.canPrefill && workspace.selectedModelSupportsPrefill {
                                        Button(NSLocalizedString("预填充续写", comment: "")) { workspace.retryMessage(row.message, prefill: true) }
                                            .disabled(!workspace.canModifyCurrentHistory)
                                    }
                                    Menu(NSLocalizedString("从此处创建分支", comment: "")) {
                                        Button(NSLocalizedString("仅复制消息历史", comment: "")) { workspace.branchSession(at: row.message, copyPrompts: false) }
                                        Button(NSLocalizedString("复制消息历史和提示词", comment: "")) { workspace.branchSession(at: row.message) }
                                    }
                                    .disabled(!workspace.canModifyCurrentHistory)
                                    if row.canRewrite {
                                        Button(NSLocalizedString("重写回复", comment: "")) {
                                            if let sessionID = workspace.currentSession?.id { rewritingMessage = MacMessageEditTarget(message: row.message, sessionID: sessionID) }
                                        }
                                        .disabled(!workspace.canModifyCurrentHistory || !workspace.selectedModelSupportsRewrite)
                                    }
                                    if !row.versionOptions.isEmpty {
                                        MacMessageVersionMenu(row: row)
                                        Button(NSLocalizedString("删除当前版本", comment: ""), role: .destructive) { prepareDeletion(row.message, kind: .currentVersion) }
                                            .disabled(!workspace.canModifyCurrentHistory)
                                        Button(NSLocalizedString("删除所有版本", comment: ""), role: .destructive) { prepareDeletion(row.message, kind: .allVersions) }
                                            .disabled(!workspace.canModifyCurrentHistory)
                                    }
                                    Button(NSLocalizedString("删除", comment: ""), role: .destructive) { prepareDeletion(row.message, kind: .message) }
                                        .disabled(!workspace.canModifyCurrentHistory)
                                }
                            MacContinuationMessageLinks(model: workspace.contextCompression, messageID: row.id).padding(.horizontal)
                        }
                    }
                    .padding(.vertical)
                    .frame(maxWidth: 820)
                    .frame(maxWidth: .infinity)
            }
            .id(workspace.currentSession?.id)
            .background { MacChatBackgroundView(model: workspace.backgrounds) }
            .overlay(alignment: .bottomTrailing) {
                if LocalLinuxChatPreviewPlacement.normalized(configuration.localLinuxChatPreviewPlacement) == .floating {
                    MacChatExecutionPreview(isActive: isVisible && workspace.canManageLocalModels).padding()
                }
            }
            if LocalLinuxChatPreviewPlacement.normalized(configuration.localLinuxChatPreviewPlacement) == .aboveInput {
                MacChatExecutionPreview(isActive: isVisible && workspace.canManageLocalModels).padding(.horizontal)
            }
            MacTTSPlaybackView(model: workspace.tts, isActive: workspace.canManageLocalModels).padding(.horizontal)
            MacRoleplayScriptHost(runtime: workspace.roleplayRuntime).padding(.horizontal)
            if configuration.localModelPerformanceMonitorEnabled && workspace.selectedModelIsLocal && workspace.canManageLocalModels {
                MacLocalResourceUsageView()
            }
            if let mode = workspace.temporaryChatMemoryMode {
                Label(mode.isMemoryEnabled ? NSLocalizedString("允许使用记忆", comment: "") : NSLocalizedString("隔离记忆上下文", comment: ""), systemImage: "clock")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let model = workspace.activeQuestionnaireModel {
                MacQuestionnaireView(model: model)
            } else {
                composer.modifier(MacComposerAppearance())
                    .frame(maxWidth: 820)
                    .padding([.horizontal, .bottom])
                    .frame(maxWidth: .infinity)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(MacMessageEntryMotion.coordinateSpace)) } action: { composerBounds = $0 }
            }
        }
    }

    private var interactiveConversation: some View {
        conversationContent
        .coordinateSpace(name: MacMessageEntryMotion.coordinateSpace)
        .modifier(MacSessionAchievementTriggers())
        .onAppear { isVisible = true; workspace.setRoleplayHostVisible(true); refreshSlashCommands(); if workspace.dailyPulse.consumePendingComposerFocus() { composerFocused = true } }
        .onReceive(workspace.dailyPulse.$composerFocusRequestID.dropFirst()) { _ in _ = workspace.dailyPulse.consumePendingComposerFocus(); composerFocused = true }
        .onDisappear { isVisible = false; sendMotion.cancel(); importing = false; showsBrowser = false; linuxJobsTarget = nil; groupSettingsTarget = nil; speechSource = nil; workspace.setRoleplayHostVisible(false); slashComposer.invalidate(); slashDestination = nil; showsSlashModelPicker = false }
        .onChange(of: workspace.currentSession?.id) { _, _ in sendMotion.cancel(); showsBrowser = false; linuxJobsTarget = nil; groupSettingsTarget = nil; speechSource = nil; slashComposer.invalidate(); refreshSlashCommands() }
        .onChange(of: workspace.canManageLocalModels) { _, available in if !available { sendMotion.cancel() }; refreshSlashCommands() }
        .onChange(of: appLock.state) { _, state in if state == .locked { sendMotion.cancel(); groupSettingsTarget = nil; slashComposer.invalidate(); slashDestination = nil; showsSlashModelPicker = false } }
        .onChange(of: workspace.draft) { _, _ in refreshSlashCommands(inputChanged: true) }
        .onChange(of: configuration.enableSlashCommands) { _, _ in refreshSlashCommands() }
        .onReceive(workspace.slashCommands.$revision) { _ in refreshSlashCommands() }
        .onChange(of: reduceMotion) { _, reduce in if reduce { sendMotion.cancel() } }
        .onChange(of: configuration.chatSendAnimationEnabled) { _, enabled in if !enabled { sendMotion.cancel() } }
        .onChange(of: workspace.linux.epoch) { _, _ in linuxJobsTarget = nil }
        .onChange(of: workspace.incomingDocuments.contextID) { _, _ in importing = false; importContext = nil }
        .dropDestination(for: URL.self, action: receiveDroppedDocuments)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard isVisible, workspace.canManageLocalModels, importContext == workspace.incomingDocuments.contextID else { return }
            switch result {
            case .success(let urls): workspace.receiveDocuments(urls)
            case .failure(let error): workspace.errorMessage = error.localizedDescription
            }
        }
    }

    var body: some View {
        interactiveConversation
        .task(id: workspace.phase) { MacToolWidgetPanels.shared.observe(workspace.service) }
        .guideSettingsPageContext(
            id: GuidePageID(rawValue: "mac-chat-\(workspace.currentSession?.id.uuidString ?? "none")"),
            title: NSLocalizedString("对话", comment: ""),
            documents: [GuideDocumentReference(id: "getting-started-guide", title: "Getting Started"),
                        GuideDocumentReference(id: "app-features-tour", title: "App Features"),
                        GuideDocumentReference(id: "macos-workspace", title: "macOS Workspace"),
                        GuideDocumentReference(id: "local-models", title: "Local Models"), GuideDocumentReference(id: "tts", title: "Text to Speech"),
                        GuideDocumentReference(id: "slash-commands", title: "Quick Commands")],
            isActive: chatGuideActive,
            settings: [
                .readOnly("attachment_count", label: NSLocalizedString("附件", comment: ""), value: { .int(workspace.attachments.count) }),
                .readOnly("has_audio_draft", label: NSLocalizedString("语音输入", comment: ""), value: { .bool(workspace.audioAttachment != nil) }),
                .readOnly("tts_playback_status", label: NSLocalizedString("语音输出", comment: ""), value: { .string(workspace.tts.player.playbackState.status.rawValue) }),
                .readOnly("importing_files", label: NSLocalizedString("处理中", comment: ""), value: { .bool(workspace.isImportingAttachments) }),
                .readOnly("imported_local_models", label: NSLocalizedString("本地模型", comment: ""), value: { .int(workspace.incomingDocuments.importedModelCount) }),
                .readOnly("requires_manual_send", label: NSLocalizedString("发送", comment: ""), value: { .bool(true) })
            ]
        )
        .sheet(item: $editingMessage) { target in
            MacMessageEditor(message: target.message, sessionID: target.sessionID)
        }
        .sheet(item: $transcriptExport) { MacTranscriptExportView(target: $0) }
        .toolbar {
            Button { if let session = workspace.currentSession { transcriptExport = .init(session: session) } } label: {
                Label(NSLocalizedString("导出对话", comment: ""), systemImage: "square.and.arrow.up")
            }.disabled(!workspace.canManageLocalModels || workspace.currentSession == nil)
        }
        .sheet(item: $rewritingMessage) { MacMessageRewriteView(target: $0) }
        .sheet(item: $speechSource) { MacSpeechRecorderView(model: workspace.speechInput, source: $0) }
        .sheet(isPresented: $showsRequestControls) { MacRequestRuntimeView(model: workspace.requestControls) }
        .modifier(MacContextCompressionHost(model: workspace.contextCompression))
        .sheet(item: $slashDestination) { MacChatQuickActionSheet(target: $0) }
        .sheet(isPresented: $showsSlashModelPicker) { MacSlashCommandModelPicker() }
        .sheet(item: $linuxJobsTarget) { target in
            NavigationStack {
                MacLinuxJobsView(isActive: isVisible && workspace.canManageLocalModels, runtime: workspace.linux, sessionID: target.sessionID)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button(NSLocalizedString("关闭", comment: "")) { linuxJobsTarget = nil } } }
            }.frame(minWidth: 620, minHeight: 480)
        }
        .sheet(item: $groupSettingsTarget) { target in
            NavigationStack {
                RoleplayGroupEditorView(
                    sessionID: target.sessionID,
                    showsCancelButton: true,
                    wrap: { AnyView($0.modifier(MacGuideInspector())) }
                )
            }
            .frame(minWidth: 540, minHeight: 520)
        }
        .sheet(isPresented: $showsBrowser) {
            NavigationStack {
                MacBrowserView(sessionID: workspace.currentSession?.id, isTemporary: workspace.temporaryChatMemoryMode != nil,
                               isActive: isVisible && workspace.canManageLocalModels, model: workspace.browser)
            }
        }
        .confirmationDialog(NSLocalizedString("删除消息", comment: ""), isPresented: Binding(
            get: { deletingMessage != nil }, set: { if !$0 { deletingMessage = nil } }
        ), titleVisibility: .visible) {
            Button(NSLocalizedString("删除", comment: ""), role: .destructive) {
                if let deletingMessage { workspace.deleteMessage(deletingMessage) }
                deletingMessage = nil
            }
        } message: {
            if let stepIDs = deletingMessage?.stepMessageIDs, stepIDs.count > 1 {
                Text(String(format: NSLocalizedString("将删除选中的 %d 个轮次及其工具返回结果，操作无法恢复。", comment: ""), stepIDs.count))
            } else {
                switch deletingMessage?.kind {
                case .allVersions: Text(NSLocalizedString("删除后将无法恢复这条消息的所有版本。", comment: ""))
                case .currentVersion: Text(NSLocalizedString("删除后将无法恢复此版本的内容。", comment: ""))
                case .singleTurnStep: Text(NSLocalizedString("将删除该轮次及其配对的工具返回结果，同一回复中的其他轮次不受影响。", comment: ""))
                default: EmptyView()
                }
            }
        }
        .guideSettingsPageContext(
            id: "mac-message-deletion", title: NSLocalizedString("删除消息", comment: ""),
            documents: [GuideDocumentReference(id: "macos-workspace", title: "macOS Workspace")],
            isActive: deletingMessage != nil,
            settings: [
                .readOnly("session_id", label: NSLocalizedString("对话", comment: ""), value: { .string(deletingMessage?.sessionID.uuidString ?? "") }),
                .readOnly("operation", label: NSLocalizedString("删除", comment: ""), value: { .string(deletingMessage?.kind.rawValue ?? "") })
            ]
        )
    }

    private var chatGuideActive: Bool {
        guard isVisible, workspace.canManageLocalModels, !showsSessionAnalytics, !importing,
              editingMessage == nil, transcriptExport == nil, rewritingMessage == nil,
              deletingMessage == nil, !showsRequestControls, !showsBrowser,
              linuxJobsTarget == nil, groupSettingsTarget == nil, speechSource == nil, slashDestination == nil, !showsSlashModelPicker else { return false }
        return !workspace.tts.isExportPanelOpen && !workspace.backgrounds.isPresentingMedia && !workspace.fonts.isImportPanelOpen
            && workspace.contextCompression.optionsSession == nil && !workspace.contextCompression.showsDetails
    }

    private func receiveDroppedDocuments(_ urls: [URL], _ location: CGPoint) -> Bool {
        guard isVisible, workspace.canManageLocalModels else { return false }
        return workspace.receiveDocuments(urls)
    }

    private func openSpeechRecorder() {
        guard workspace.canManageLocalModels, let sessionID = workspace.currentSession?.id else { return }
        let model = configuration.sendSpeechAsAudio ? nil : workspace.speechInput.catalog.resolve(configuration.speechModelIdentifier)
        guard configuration.sendSpeechAsAudio || model != nil else {
            workspace.errorMessage = NSLocalizedString("请选择一个语音转文字模型。", comment: "")
            return
        }
        speechSource = MacSpeechInputSource(sessionID: sessionID, composerContextID: workspace.incomingDocuments.contextID,
            format: AudioRecordingFormat(rawValue: configuration.audioRecordingFormat) ?? .aac, model: model)
    }

    private func prepareDeletion(_ message: ChatMessage, kind: MessageHistoryDeletionKind, stepIDs: Set<UUID>? = nil) {
        guard let sessionID = workspace.currentSession?.id else { return }
        deletingMessage = MacMessageDeletionTarget(message: message, sessionID: sessionID, kind: kind, stepMessageIDs: stepIDs)
    }

    private func sendMessage() {
        guard isVisible, workspace.canManageLocalModels, workspace.canSend, let sessionID = workspace.currentSession?.id else { return }
        sendRevision = UUID()
        guard configuration.chatSendAnimationEnabled, !reduceMotion, composerBounds.height > 0 else {
            sendMotion.cancel(); workspace.send(); return
        }
        let id = sendMotion.begin(sessionID: sessionID, origin: CGPoint(x: composerBounds.midX, y: composerBounds.midY))
        workspace.send { [weak model = sendMotion] presentation in model?.accept(presentation, for: id) }
    }

    private func refreshSlashCommands(inputChanged: Bool = false) {
        guard isVisible, workspace.canManageLocalModels else { slashComposer.invalidate(); return }
        slashComposer.refresh(text: workspace.draft, sessionID: workspace.currentSession?.id,
            enabled: configuration.enableSlashCommands, catalog: workspace.slashCommands.catalog, inputChanged: inputChanged)
    }

    private func submitComposer() {
        guard isVisible, workspace.canManageLocalModels else { return }
        let sessionID = workspace.currentSession?.id, revision = workspace.slashCommands.revision
        let enabled = configuration.enableSlashCommands
        Task {
            guard let result = await slashComposer.resolve(text: workspace.draft, sessionID: sessionID,
                enabled: enabled, catalog: workspace.slashCommands.catalog),
                  isVisible, workspace.canManageLocalModels, workspace.currentSession?.id == sessionID,
                  workspace.service?.currentSessionSubject.value?.id == sessionID,
                  workspace.slashCommands.revision == revision, configuration.enableSlashCommands == enabled,
                  workspace.draft == result.text else { return }
            if let suggestion = result.recognized { performSlashCommand(suggestion) }
            else { sendMessage() }
        }
    }

    private func performSlashCommand(_ suggestion: ChatSlashCommandSuggestion) {
        guard isVisible, workspace.canManageLocalModels, configuration.enableSlashCommands else { return }
        sendMotion.cancel()
        switch suggestion {
        case .custom(let command):
            guard workspace.slashCommands.catalog?.commandsByID[command.id] == command else { return }
            slashComposer.markCustomPrefill(command.prompt); workspace.draft = command.prompt; composerFocused = true
            refreshSlashCommands()
        case .builtIn(let command):
            workspace.draft = ""; slashComposer.invalidate()
            switch MacSlashCommandRoute(command) {
            case .new: workspace.newSession()
            case .model: composerFocused = false; showsSlashModelPicker = true
            case .sessions: composerFocused = false; showSessions()
            case .settings: composerFocused = false; openSettings()
            case .daily: composerFocused = false; workspace.dailyPulse.showsWindow = true
            case .page(let page):
                composerFocused = false
                slashDestination = MacChatQuickActionDestination(page: page, sessionID: workspace.currentSession?.id,
                    isTemporary: workspace.temporaryChatMemoryMode != nil)
            case .temporary: workspace.slashCommands.actions.temporary(workspace: workspace)
            case .compact:
                if workspace.contextCompression.canCompress { composerFocused = false; workspace.contextCompression.openOptions() }
                else { workspace.errorMessage = NSLocalizedString("当前会话没有可以压缩的对话内容。", comment: "") }
            case .retry: workspace.slashCommands.actions.retry(workspace: workspace)
            case .stop:
                if workspace.isGenerating || workspace.isPreparingSend { workspace.stop() }
                else { workspace.errorMessage = NSLocalizedString("当前没有正在生成的回复。", comment: "") }
            case .clear: workspace.clearComposer()
            }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading) {
            if isVisible, workspace.canManageLocalModels, let id = workspace.currentSession?.id {
                RoleplayGroupDirector(sessionID: id, text: $workspace.draft, isEditing: composerFocused,
                                      wrap: { AnyView($0.modifier(MacGuideInspector())) }).id(id)
            }
            if configuration.enableSlashCommands {
                MacSlashCommandSuggestionsView(model: slashComposer) { suggestion, text, sessionID in
                    guard workspace.draft == text, workspace.currentSession?.id == sessionID,
                          workspace.service?.currentSessionSubject.value?.id == sessionID else { return }
                    performSlashCommand(suggestion)
                }
            }
            if let audio = workspace.audioAttachment {
                HStack(alignment: .top) {
                    MacAudioPreviewView(attachment: audio, isActive: isVisible && workspace.canManageLocalModels && speechSource == nil)
                    Button(NSLocalizedString("移除附件", comment: ""), role: .destructive) { workspace.removeAudioAttachment() }
                }.buttonStyle(.borderless)
            }
            if workspace.incomingDocuments.importedModelCount > 0 {
                Text(String(format: NSLocalizedString("已导入 %d 个本地模型，可在模型管理中查看。", comment: ""), workspace.incomingDocuments.importedModelCount))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if !workspace.attachments.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(workspace.attachments) { attachment in
                            HStack {
                                Label(attachment.fileName, systemImage: attachment.image == nil ? "doc" : "photo")
                                Button { workspace.removeAttachment(attachment.id) } label: {
                                    Image(systemName: "xmark.circle.fill")
                                }
                                .help(NSLocalizedString("移除附件", comment: ""))
                            }
                            .font(.caption)
                        }
                    }
                }
            }
            TextEditor(text: $workspace.draft)
                .focused($composerFocused)
                .onKeyPress(.upArrow) {
                    guard slashComposer.input?.text == workspace.draft else { return .ignored }
                    return slashComposer.moveSelection(-1) ? .handled : .ignored
                }
                .onKeyPress(.downArrow) {
                    guard slashComposer.input?.text == workspace.draft else { return .ignored }
                    return slashComposer.moveSelection(1) ? .handled : .ignored
                }
                .onKeyPress(.tab) {
                    guard slashComposer.input?.text == workspace.draft, let selected = slashComposer.selectedSuggestion() else { return .ignored }
                    workspace.draft = selected.invocation; return .handled
                }
                .onKeyPress(.escape) {
                    guard slashComposer.input?.rows.isEmpty == false else { return .ignored }
                    slashComposer.dismissSuggestions(); return .handled
                }
                .font(.body)
                .scrollContentBackground(.hidden)
                .frame(minHeight: 64, maxHeight: 140)
                .overlay(alignment: .topLeading) {
                    if workspace.draft.isEmpty {
                        Text(NSLocalizedString("消息", comment: ""))
                            .foregroundStyle(.tertiary)
                            .padding(.leading, 5).padding(.top, 1)
                            .allowsHitTesting(false)
                    }
                }
                .accessibilityLabel(NSLocalizedString("消息", comment: ""))
            HStack {
                Button {
                    importContext = workspace.incomingDocuments.contextID; importing = true
                } label: {
                    Label(NSLocalizedString("添加附件", comment: ""), systemImage: "paperclip")
                }
                .disabled(workspace.isImportingAttachments || !workspace.canManageLocalModels)
                .help(NSLocalizedString("添加附件", comment: ""))
                if configuration.enableSpeechInput {
                    Button { openSpeechRecorder() } label: { Label(NSLocalizedString("语音输入", comment: ""), systemImage: "mic") }
                        .disabled(!workspace.canManageLocalModels || workspace.currentSession == nil)
                        .help(NSLocalizedString("语音输入", comment: ""))
                }
                if workspace.isImportingAttachments { ProgressView().controlSize(.small) }
                MacChatQuickActionsView()
                    .help(NSLocalizedString("聊天快捷功能", comment: ""))
                if isVisible, workspace.canManageLocalModels, let sessionID = workspace.currentSession?.id {
                    RoleplayGroupDirectorMenu(
                        sessionID: sessionID,
                        text: $workspace.draft,
                        isEditing: composerFocused,
                        onOpenSettings: { groupSettingsTarget = MacLinuxJobsTarget(sessionID: sessionID) }
                    ) { isAutoActive in
                        Label(
                            RoleplayGroupText.group,
                            systemImage: isAutoActive ? "person.2.wave.2.fill" : "person.2.wave.2"
                        )
                        .foregroundStyle(isAutoActive ? Color.accentColor : Color.primary)
                    }
                    .menuIndicator(.hidden)
                    .help(RoleplayGroupText.group)
                }
                Button { showsBrowser = true } label: { Label(NSLocalizedString("浏览器", comment: ""), systemImage: "safari") }
                    .disabled(workspace.currentSession == nil || !workspace.canManageLocalModels || workspace.browser.isSuspended)
                    .help(NSLocalizedString("浏览器", comment: ""))
                Menu {
                    Button { showsRequestControls = true } label: {
                        Label(NSLocalizedString("聊天控制", comment: ""), systemImage: "slider.horizontal.3")
                    }.disabled(workspace.effectiveModelName == nil || !workspace.canEditRequestControls)
                    MacContextCompressionEntry(model: workspace.contextCompression)
                    Button {
                        if let sessionID = workspace.currentSession?.id { linuxJobsTarget = MacLinuxJobsTarget(sessionID: sessionID) }
                    } label: { Label(NSLocalizedString("任务与终端", comment: ""), systemImage: "list.bullet.rectangle") }
                        .disabled(workspace.currentSession == nil || !workspace.canManageLocalModels || workspace.linux.isSuspended)
                    if let sessionID = workspace.currentSession?.id {
                        Divider()
                        MacSessionToolApprovalMenu(sessionID: sessionID, isEnabled: workspace.canManageLocalModels)
                    }
                } label: {
                    Label(NSLocalizedString("聊天控制", comment: ""), systemImage: "slider.horizontal.3")
                }
                .menuIndicator(.hidden)
                .help(NSLocalizedString("聊天控制", comment: ""))
                Spacer()
                if configuration.enableSlashCommands && workspace.draft.first == "/" {
                    Button(slashComposer.input?.recognized == nil ? NSLocalizedString("发送", comment: "") : NSLocalizedString("执行指令", comment: ""), action: submitComposer)
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(!workspace.canManageLocalModels || CloudSyncManager.shared.isReplacingWithCloudData || workspace.slashCommands.catalog == nil || slashComposer.isResolving
                            || (slashComposer.input?.recognized == nil && !workspace.canSend))
                } else if workspace.isGenerating || workspace.isPreparingSend {
                    Button { workspace.stop() } label: {
                        Label(NSLocalizedString("停止生成", comment: ""), systemImage: "stop.fill")
                    }
                } else {
                    Button { submitComposer() } label: {
                        Label(NSLocalizedString("发送", comment: ""), systemImage: "arrow.up")
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!workspace.canSend)
                    .help(NSLocalizedString("发送", comment: ""))
                }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .controlSize(.large)
        }
        .padding()
    }
}

private struct MacLinuxJobsTarget: Identifiable {
    let id = UUID()
    let sessionID: UUID
}

private struct MacSessionToolApprovalMenu: View {
    let sessionID: UUID
    let isEnabled: Bool
    @State private var mode: SessionToolApprovalMode = .followGlobal
    @State private var revision: UInt = 0

    var body: some View {
        Menu {
            Picker(
                NSLocalizedString("tool.approval.sessionOverride.label", value: "Session Tool Approval", comment: ""),
                selection: Binding(
                    get: { mode },
                    set: { updated in
                        guard mode != updated else { return }
                        revision &+= 1
                        mode = updated
                        Task.detached(priority: .userInitiated) {
                            _ = Persistence.saveSessionToolApprovalMode(updated, sessionID: sessionID)
                        }
                    }
                )
            ) {
                ForEach(SessionToolApprovalMode.allCases) { item in
                    Text(item.displayName).tag(item)
                }
            }
        } label: {
            Label(
                NSLocalizedString("tool.approval.sessionOverride.label", value: "Session Tool Approval", comment: ""),
                systemImage: "checkmark.shield"
            )
        }
        .disabled(!isEnabled)
        .task(id: sessionID) {
            let currentRevision = revision
            let stored = await Task.detached(priority: .userInitiated) {
                Persistence.sessionToolApprovalMode(sessionID: sessionID)
            }.value
            if !Task.isCancelled, revision == currentRevision {
                mode = stored
            }
        }
    }
}

private struct MacMessageRow: View {
    @EnvironmentObject private var workspace: MacWorkspaceModel
    @ObservedObject private var configuration = AppConfigStore.shared
    @ObservedObject private var avatarModel = ChatAvatarModel.shared
    let row: MacMessagePresentation
    let viewportHeight: CGFloat
    var onEditMessage: (ChatMessage) -> Void = { _ in }
    var onDeleteSingleStep: (ChatMessage) -> Void = { _ in }
    var onDeleteTurnSteps: ([ChatProcessSourceTurn]) -> Void = { _ in }
    @State private var showsFullContent = false
    @Environment(\.colorScheme) private var colorScheme
    private var outgoing: Bool { row.message.role == .user && row.message.authorKind == .user }
    private var textPalette: MacChatTextPalette {
        row.palette.text[.resolve(outgoing: outgoing, dark: colorScheme == .dark)] ?? .automatic
    }
    private var textColor: Color { textPalette.body ?? (row.message.role == .error ? .red : (outgoing ? .white : .primary)) }

    var body: some View {
        let sessionID = workspace.currentSession?.id
        // 长消息与底部操作栏不应把头像推离气泡顶部。
        HStack(alignment: .top, spacing: 0) {
            if !outgoing, avatarModel.showsSideAvatar(role: row.avatarPresentation.role) {
                ChatMessageAvatar(role: row.avatarPresentation.role, sessionID: sessionID,
                                  message: row.message, showsImage: row.avatarPresentation.showsAvatar)
                    .padding(.trailing, CGFloat(avatarModel.layout.messageSpacing))
            }
            VStack(alignment: outgoing ? .trailing : .leading, spacing: CGFloat(avatarModel.layout.messageSpacing)) {
                if row.avatarPresentation.showsAvatar {
                    if avatarModel.showsRoleplaySpeaker(row.message, sessionID: sessionID) {
                        RoleplaySpeakerBadge(row.message, sessionID: sessionID,
                                             showsCompactAvatar: !avatarModel.showsSideAvatar(role: row.avatarPresentation.role))
                    } else if avatarModel.showsHeader(role: row.avatarPresentation.role) {
                        ChatAvatarHeader(role: row.avatarPresentation.role, sessionID: sessionID, message: row.message,
                                         date: row.message.responseMetrics?.requestStartedAt ?? row.message.requestedAt, outgoing: outgoing)
                    }
                }
                bubble
            }
            if outgoing, avatarModel.showsSideAvatar(role: row.avatarPresentation.role) {
                ChatMessageAvatar(role: row.avatarPresentation.role, sessionID: sessionID,
                                  message: row.message, showsImage: row.avatarPresentation.showsAvatar)
                    .padding(.leading, CGFloat(avatarModel.layout.messageSpacing))
            }
        }
        .padding(.horizontal, avatarModel.isVisible(role: row.avatarPresentation.role) ? CGFloat(avatarModel.layout.edgeInset) : nil)
    }

    private var bubble: some View {
        let hidesRoleTitle = avatarModel.showsHeader(role: row.message.role)
            || avatarModel.showsRoleplaySpeaker(row.message, sessionID: workspace.currentSession?.id)
        let hasMergedProcess = row.leadingMergedProcess != nil || row.trailingMergedProcess != nil
        let hasVisibleText = !row.message.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading) {
            if !hidesRoleTitle || row.activity.isActive {
                HStack {
                    if !hidesRoleTitle {
                        Text(row.roleTitle).font(.caption).foregroundStyle(.secondary)
                    }
                    if row.activity.isActive && !hasMergedProcess { ProgressView().controlSize(.mini) }
                    Spacer()
                }
            }
            if let leadingMerged = row.leadingMergedProcess {
                MacMergedProcessView(
                    presentation: leadingMerged,
                    viewportHeight: viewportHeight,
                    canModifyHistory: workspace.canModifyCurrentHistory,
                    canRetryAnyMessage: workspace.effectiveModelName != nil,
                    onEditTurn: onEditMessage,
                    onRetryTurn: { workspace.retryMessage($0) },
                    onBranchTurn: { workspace.branchSession(at: $0, copyPrompts: $1) },
                    onDeleteSingleTurn: onDeleteSingleStep,
                    onDeleteAllTurns: onDeleteTurnSteps
                )
            } else if !row.suppressesInlineProcess, row.activity.hasReasoning, let reasoning = row.reasoning {
                MacMessageReasoningView(activity: row.activity, reasoning: reasoning, viewportHeight: viewportHeight)
            }
            if !hasMergedProcess {
                MacMessageWaitingView(activity: row.activity)
            } else if let retry = row.activity.retryText {
                Text(retry).font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            if configuration.enableExperimentalToolResultDisplay, let widget = row.widget {
                MacToolWidgetView(widget: widget, messageID: row.id, sessionID: workspace.currentSession?.id)
            } else if hasVisibleText || !row.roleplayDocuments.isEmpty || !row.suppressesInlineProcess {
                Group {
                    if row.message.role == .tool {
                        ETPagedTextContent(attributedText: (colorScheme == .dark
                            ? row.content.darkRules : row.content.lightRules) ?? row.content.plain) { page in
                            Text(page)
                                .font(row.content.typography.body)
                                .lineSpacing(CGFloat(row.content.typography.lineSpacing))
                                .textSelection(.enabled)
                        }
                    } else if let preview = row.userPreview, !showsFullContent {
                        MacMessageTextView(text: preview, fallback: textColor)
                    } else if hasVisibleText || !row.suppressesInlineProcess {
                        MacMessageTextView(text: row.content, fallback: textColor)
                    }
                }
                .foregroundStyle(textColor)
                if row.userPreview != nil {
                    Button(NSLocalizedString(showsFullContent ? "收起" : "查看完整内容", comment: "")) { showsFullContent.toggle() }
                        .buttonStyle(.link)
                }
                ForEach(row.roleplayDocuments) { document in
                    MacRoleplayHTMLView(document: document, runtime: workspace.roleplayRuntime)
                }
            }
            if let trailingMerged = row.trailingMergedProcess {
                MacMergedProcessView(
                    presentation: trailingMerged,
                    viewportHeight: viewportHeight,
                    canModifyHistory: workspace.canModifyCurrentHistory,
                    canRetryAnyMessage: workspace.effectiveModelName != nil,
                    onEditTurn: onEditMessage,
                    onRetryTurn: { workspace.retryMessage($0) },
                    onBranchTurn: { workspace.branchSession(at: $0, copyPrompts: $1) },
                    onDeleteSingleTurn: onDeleteSingleStep,
                    onDeleteAllTurns: onDeleteTurnSteps
                )
            } else if !row.suppressesInlineProcess {
                ForEach(row.presentedToolCalls) { tool in
                    DisclosureGroup(tool.title) {
                        ETPagedTextContent(text: tool.arguments) { page in
                            Text(page).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        }
                    }
                }
            }
            ForEach(row.attachments) { attachment in
                if attachment.isImage {
                    MacAttachmentImage(url: attachment.url)
                }
                Button {
                    NSWorkspace.shared.open(attachment.url)
                } label: {
                    Label(attachment.url.lastPathComponent, systemImage: attachment.isImage ? "photo" : "doc")
                }
                .buttonStyle(.link)
            }
            MacMessageActionBar(row: row)
        }
        .foregroundStyle(outgoing ? Color.white : Color.primary)
        .tint(outgoing ? Color.white : Color.accentColor)
        .environment(\.macChatTextPalette, textPalette)
        .padding()
        .frame(maxWidth: outgoing ? 620 : .infinity, alignment: .leading)
        .background { MacMessageBubbleBackground(outgoing: outgoing, isError: row.message.role == .error, palette: row.palette) }
        .frame(maxWidth: .infinity, alignment: outgoing ? .trailing : .leading)
        .textSelection(.enabled)
        .onChange(of: row.content.id) { _, _ in showsFullContent = false }
    }
}

/// macOS 桌面零配置欢迎引导卡：居中呈现玻璃材质卡片、阶段进度、免费向导主按钮及支持悬停高亮的次级分组导航行。
private struct MacChatOnboardingCardView: View {
    let state: GuideModelSetupState
    let startGuide: (GuideOnboardingTopic) -> Void

    @ObservedObject private var configuration = AppConfigStore.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private let cardShape = RoundedRectangle(cornerRadius: 22, style: .continuous)
    private let groupShape = RoundedRectangle(cornerRadius: 14, style: .continuous)

    var body: some View {
        let isReadyToActivate = state == .needsActivationOrSelection

        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 13) {
                    GuideOnboardingHeroBadge(size: 42, iconSize: 19, cornerRadius: 12)
                    VStack(alignment: .leading, spacing: 4) {
                        if GuideSetupPresentation.hasPartialProgress(for: state) {
                            GuideSetupProgressBadge(state: state)
                        }
                        Text(GuideSetupPresentation.welcomeTitle)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Text(GuideSetupPresentation.welcomeSubtitle(for: state))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button {
                startGuide(.setup)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.body.weight(.semibold))
                    Text(NSLocalizedString("让免费助手带我配好", value: "Set Up with the Free Guide", comment: "助手配置入口"))
                        .fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)

            VStack(spacing: 0) {
                MacOnboardingSecondaryRow(
                    icon: isReadyToActivate ? "checkmark.circle.fill" : "slider.horizontal.3",
                    tint: isReadyToActivate ? .green : .blue,
                    title: NSLocalizedString("自己去模型管理配置", value: "Configure in Model Management", comment: "起步卡手动配置标题"),
                    subtitle: GuideSetupPresentation.manualSetupSubtitle(for: state)
                ) {
                    GuideNavigationCoordinator.shared.request(.providerManagement)
                }

                Divider()
                    .padding(.leading, 54)

                MacOnboardingSecondaryRow(
                    icon: "square.and.arrow.down",
                    tint: .indigo,
                    title: NSLocalizedString("导入配置包或角色卡", value: "Import Config or Character Card", comment: "起步卡导入配置标题"),
                    subtitle: NSLocalizedString("恢复已有备份，或导入酒馆角色卡与世界书", value: "Restore backups, character cards, or worldbooks", comment: "起步卡导入配置副标题")
                ) {
                    GuideNavigationCoordinator.shared.request(.dataImport)
                }

                Divider()
                    .padding(.leading, 54)

                MacOnboardingSecondaryRow(
                    icon: "compass.drawing",
                    tint: .teal,
                    title: NSLocalizedString("先逛逛软件有哪些功能", value: "Explore App Features First", comment: "起步卡功能导览标题"),
                    subtitle: NSLocalizedString("了解角色扮演、记忆系统、工具调用与语音能力", value: "Learn about roleplay, memory, tools, and voice", comment: "起步卡功能导览副标题")
                ) {
                    startGuide(.tour)
                }
            }
            .clipShape(groupShape)
            .background {
                if reduceTransparency {
                    groupShape.fill(Color(nsColor: .underPageBackgroundColor).opacity(0.6))
                } else {
                    groupShape.fill(colorScheme == .dark ? Color.white.opacity(0.055) : Color.black.opacity(0.035))
                }
            }
            .overlay {
                groupShape.strokeBorder(
                    Color.primary.opacity(reduceTransparency ? 0.16 : (colorScheme == .dark ? 0.10 : 0.06)),
                    lineWidth: 0.5
                )
            }
        }
        .padding(22)
        .frame(maxWidth: 420)
        .clipShape(cardShape)
        .background(cardSurface)
        .shadow(
            color: .black.opacity(colorScheme == .dark ? 0.28 : 0.08),
            radius: 18,
            x: 0,
            y: 8
        )
        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.97)))
        .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 1.0), value: state)
    }

    private var cardSurface: some View {
        Group {
            if reduceTransparency {
                cardShape.fill(Color(nsColor: .controlBackgroundColor))
            } else if #available(macOS 26.0, *), configuration.enableLiquidGlass {
                cardShape
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(configuration.liquidGlassTintOpacity))
                    .glassEffect(.regular, in: cardShape)
            } else {
                cardShape.fill(.regularMaterial)
            }
        }
        .overlay {
            cardShape.strokeBorder(
                LinearGradient(
                    colors: reduceTransparency
                        ? [Color.primary.opacity(0.18), Color.primary.opacity(0.14)]
                        : (colorScheme == .dark
                            ? [Color.white.opacity(0.28), Color.white.opacity(0.08)]
                            : [Color.white.opacity(0.75), Color.black.opacity(0.08)]),
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: 0.5
            )
        }
    }
}

private struct MacOnboardingSecondaryRow: View {
    let icon: String
    let tint: Color
    let title: String
    let subtitle: String
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(tint.opacity(isHovered ? 0.20 : 0.14))
                    Image(systemName: icon)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(tint)
                }
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isHovered ? .secondary : .tertiary)
                    .offset(x: isHovered && !reduceMotion ? 1.5 : 0)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(MacOnboardingGroupedRowButtonStyle(isHovered: isHovered, colorScheme: colorScheme, reduceMotion: reduceMotion))
        .onHover { hovering in
            if reduceMotion {
                isHovered = hovering
            } else {
                withAnimation(.spring(response: 0.2, dampingFraction: 1.0)) {
                    isHovered = hovering
                }
            }
        }
    }
}

private struct MacOnboardingGroupedRowButtonStyle: ButtonStyle {
    let isHovered: Bool
    let colorScheme: ColorScheme
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        let backgroundOpacity: Double = if configuration.isPressed {
            colorScheme == .dark ? 0.12 : 0.08
        } else if isHovered {
            colorScheme == .dark ? 0.07 : 0.045
        } else {
            0
        }

        configuration.label
            .background(Color.primary.opacity(backgroundOpacity))
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.992 : 1.0)
            .animation(reduceMotion ? nil : .spring(response: 0.18, dampingFraction: 1.0), value: configuration.isPressed)
    }
}
