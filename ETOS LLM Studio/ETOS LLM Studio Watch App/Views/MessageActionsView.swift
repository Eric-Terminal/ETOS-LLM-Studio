// ============================================================================
// MessageActionsView.swift
// ============================================================================
// ETOS LLM Studio Watch App 消息操作菜单视图
//
// 功能特性:
// - 提供编辑、重试、删除单条消息的快捷操作
// ============================================================================

import SwiftUI
import Foundation
import ETOSCore

struct MessageActionsView: View {
    
    // MARK: - 属性与操作
    
    let initialMessage: ChatMessage
    let turnChoices: [ChatProcessSourceTurn]
    let prefersAllTurnsScopeInitially: Bool
    let isUserContentTruncated: Bool
    let responseAttemptVersionInfo: ChatResponseAttemptVersionInfo?
    let canRetry: Bool
    let canRetryMessage: ((ChatMessage) -> Bool)?
    let canPrefill: Bool
    let canRewrite: Bool
    let canRewriteMessage: ((ChatMessage) -> Bool)?
    let onInsertText: (String) -> Void
    let onEdit: () -> Void
    let onEditMessage: ((ChatMessage) -> Void)?
    let onRewrite: () -> Void
    let onRewriteMessage: ((ChatMessage) -> Void)?
    let onRewriteSelection: (MessageRewriteSelectionTarget) -> Void
    let onRewriteMessageSelection: ((ChatMessage, MessageRewriteSelectionTarget) -> Void)?
    let onRetry: (ChatMessage) -> Void
    let onPrefill: (ChatMessage) -> Void
    let onRetryVideoAnalysis: (ChatMessage, String) async throws -> VideoAnalysisResult
    let onSpeak: (ChatMessage) -> Void
    let onStopSpeaking: () -> Void
    let onSelectMultiple: () -> Void
    let onSelectMultipleMessage: ((ChatMessage) -> Void)?
    let onDelete: () -> Void
    let onDeleteTurnSteps: ((Set<UUID>) -> Void)?
    let onDeleteVersion: (Int) -> Void
    let onSwitchVersion: (Int) -> Void
    let onBranch: (Bool) -> Void
    let onBranchFromMessage: ((ChatMessage, Bool) -> Void)?
    let onShowFullError: ((String) -> Void)?
    let supportsMathRenderToggle: Bool
    let isMathRenderingEnabled: Bool
    let onToggleMathRendering: () -> Void
    let mathRenderContent: String?
    let onJumpToMessageIndex: (Int) -> Bool
    let session: ChatSession?
    let allMessages: [ChatMessage]
    let providers: [Provider]
    
    let initialMessageIndex: Int?
    let totalMessages: Int

    init(
        message: ChatMessage,
        turnChoices: [ChatProcessSourceTurn] = [],
        prefersAllTurnsScopeInitially: Bool = false,
        isUserContentTruncated: Bool,
        responseAttemptVersionInfo: ChatResponseAttemptVersionInfo?,
        canRetry: Bool,
        canRetryMessage: ((ChatMessage) -> Bool)? = nil,
        canPrefill: Bool,
        canRewrite: Bool,
        canRewriteMessage: ((ChatMessage) -> Bool)? = nil,
        onInsertText: @escaping (String) -> Void,
        onEdit: @escaping () -> Void,
        onEditMessage: ((ChatMessage) -> Void)? = nil,
        onRewrite: @escaping () -> Void,
        onRewriteMessage: ((ChatMessage) -> Void)? = nil,
        onRewriteSelection: @escaping (MessageRewriteSelectionTarget) -> Void,
        onRewriteMessageSelection: ((ChatMessage, MessageRewriteSelectionTarget) -> Void)? = nil,
        onRetry: @escaping (ChatMessage) -> Void,
        onPrefill: @escaping (ChatMessage) -> Void,
        onRetryVideoAnalysis: @escaping (ChatMessage, String) async throws -> VideoAnalysisResult,
        onSpeak: @escaping (ChatMessage) -> Void,
        onStopSpeaking: @escaping () -> Void,
        onSelectMultiple: @escaping () -> Void,
        onSelectMultipleMessage: ((ChatMessage) -> Void)? = nil,
        onDelete: @escaping () -> Void,
        onDeleteTurnSteps: ((Set<UUID>) -> Void)? = nil,
        onDeleteVersion: @escaping (Int) -> Void,
        onSwitchVersion: @escaping (Int) -> Void,
        onBranch: @escaping (Bool) -> Void,
        onBranchFromMessage: ((ChatMessage, Bool) -> Void)? = nil,
        onShowFullError: ((String) -> Void)?,
        supportsMathRenderToggle: Bool = false,
        isMathRenderingEnabled: Bool = false,
        onToggleMathRendering: @escaping () -> Void = {},
        mathRenderContent: String? = nil,
        onJumpToMessageIndex: @escaping (Int) -> Bool,
        session: ChatSession?,
        allMessages: [ChatMessage],
        providers: [Provider],
        messageIndex: Int?,
        totalMessages: Int
    ) {
        self.initialMessage = message
        self.turnChoices = turnChoices
        self.prefersAllTurnsScopeInitially = prefersAllTurnsScopeInitially
        self.isUserContentTruncated = isUserContentTruncated
        self.responseAttemptVersionInfo = responseAttemptVersionInfo
        self.canRetry = canRetry
        self.canRetryMessage = canRetryMessage
        self.canPrefill = canPrefill
        self.canRewrite = canRewrite
        self.canRewriteMessage = canRewriteMessage
        self.onInsertText = onInsertText
        self.onEdit = onEdit
        self.onEditMessage = onEditMessage
        self.onRewrite = onRewrite
        self.onRewriteMessage = onRewriteMessage
        self.onRewriteSelection = onRewriteSelection
        self.onRewriteMessageSelection = onRewriteMessageSelection
        self.onRetry = onRetry
        self.onPrefill = onPrefill
        self.onRetryVideoAnalysis = onRetryVideoAnalysis
        self.onSpeak = onSpeak
        self.onStopSpeaking = onStopSpeaking
        self.onSelectMultiple = onSelectMultiple
        self.onSelectMultipleMessage = onSelectMultipleMessage
        self.onDelete = onDelete
        self.onDeleteTurnSteps = onDeleteTurnSteps
        self.onDeleteVersion = onDeleteVersion
        self.onSwitchVersion = onSwitchVersion
        self.onBranch = onBranch
        self.onBranchFromMessage = onBranchFromMessage
        self.onShowFullError = onShowFullError
        self.supportsMathRenderToggle = supportsMathRenderToggle
        self.isMathRenderingEnabled = isMathRenderingEnabled
        self.onToggleMathRendering = onToggleMathRendering
        self.mathRenderContent = mathRenderContent
        self.onJumpToMessageIndex = onJumpToMessageIndex
        self.session = session
        self.allMessages = allMessages
        self.providers = providers
        self.initialMessageIndex = messageIndex
        self.totalMessages = totalMessages
    }
    
    // MARK: - 环境
    
    @Environment(\.dismiss) var dismiss
    @State private var showDeleteConfirm = false
    @State private var turnStepsToDelete: Set<UUID>?
    @State private var selectedTurnMessageID: UUID?
    @State private var didInitializeTurnSelection = false
    @State private var showBranchOptions = false
    @State private var versionIndexToDelete: Int?
    @State private var pendingRetryMessage: ChatMessage?
    @State private var pendingPrefill = false
    @State private var jumpInput: String = ""
    @State private var jumpError: String?
    @State private var mathHTMLPageItem: WatchWebHTMLPageItem?
    @State private var videoAnalysisOverrides: [String: VideoAnalysisResult] = [:]
    @State private var retryingVideoFileNames: Set<String> = []
    @State private var videoAnalysisError: String?
    @State private var inlineContents: [InlineHTMLContent] = []
    @ObservedObject private var appConfig = AppConfigStore.shared
    @ObservedObject private var ttsManager = TTSManager.shared
    @Environment(\.colorScheme) private var colorScheme

    private var hasMultiTurnChoices: Bool {
        turnChoices.count > 1
    }

    private var isTargetingAllTurnSteps: Bool {
        hasMultiTurnChoices && selectedTurnMessageID == nil
    }

    private var isTargetingSpecificTurnStep: Bool {
        hasMultiTurnChoices && selectedTurnMessageID != nil
    }

    private var message: ChatMessage {
        if let selectedID = selectedTurnMessageID,
           let matched = turnChoices.first(where: { $0.id == selectedID })?.message {
            return matched
        }
        if isTargetingAllTurnSteps, let last = turnChoices.last?.message {
            return last
        }
        return initialMessage
    }

    private var messageIndex: Int? {
        if hasMultiTurnChoices {
            return allMessages.firstIndex { $0.id == message.id }
        }
        return initialMessageIndex
    }

    private var effectiveCanRetry: Bool {
        hasMultiTurnChoices ? (canRetryMessage?(message) ?? canRetry) : canRetry
    }

    private var effectiveCanRewrite: Bool {
        (!isTargetingAllTurnSteps) && (hasMultiTurnChoices ? (canRewriteMessage?(message) ?? canRewrite) : canRewrite)
    }

    private var hasDisplayVersions: Bool {
        responseAttemptVersionInfo != nil || message.hasMultipleVersions
    }

    private var displayVersionCount: Int {
        responseAttemptVersionInfo?.totalCount ?? message.getAllVersions().count
    }

    private var displayCurrentVersionIndex: Int {
        responseAttemptVersionInfo?.currentIndex ?? message.getCurrentVersionIndex()
    }

    private var resolvedCostEstimate: MessageCostEstimate? {
        let estimate = MessageCostResolver.resolvedCost(for: message, providers: providers)
        guard let estimate, estimate.totalCost > 0 else { return nil }
        return estimate
    }

    private var videoFileNames: [String] {
        (message.fileFileNames ?? []).filter { VideoAttachmentSupport.isVideo(fileName: $0) }
    }

    // MARK: - 视图主体
    
    var body: some View {
        // 有附件的消息不显示编辑按钮，避免修改正文后附件语义与内容不一致。
        let hasAttachments = message.audioFileName != nil
            || (message.imageFileNames?.isEmpty == false)
            || (message.fileFileNames?.isEmpty == false)
        
        Form {
            if hasMultiTurnChoices {
                Section(
                    header: Text(NSLocalizedString("操作轮次", comment: "Turn step selection section header")),
                    footer: Text(NSLocalizedString("合并框包含多个工具与思考轮次。点选具体轮次即可单独编辑、创建分支或仅删除该轮。", comment: "Turn step selection section footer"))
                ) {
                    Button {
                        selectedTurnMessageID = nil
                    } label: {
                        HStack {
                            Text(
                                String(
                                    format: NSLocalizedString("全部关联轮次（共 %d 轮）", comment: "Select all merged turn steps"),
                                    turnChoices.count
                                )
                            )
                            Spacer()
                            if selectedTurnMessageID == nil {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                    }
                    .buttonStyle(.plain)

                    ForEach(turnChoices) { choice in
                        Button {
                            selectedTurnMessageID = choice.id
                        } label: {
                            HStack {
                                Text(choice.summaryTitle)
                                    .lineLimit(1)
                                Spacer()
                                if selectedTurnMessageID == choice.id {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Section {
                if !inlineContents.isEmpty {
                    NavigationLink {
                        if inlineContents.count == 1, let content = inlineContents.first {
                            WatchInlineHTMLActionsPage(content: content, onCopy: onInsertText)
                        } else {
                        List(inlineContents) { content in
                            NavigationLink(content.title) {
                                WatchInlineHTMLActionsPage(content: content, onCopy: onInsertText)
                            }
                        }
                        .navigationTitle(NSLocalizedString("内联内容", comment: ""))
                        .guideSettingsPageContext(
                            id: GuidePageID(rawValue: "inline-html-list-\(message.id)"),
                            title: NSLocalizedString("内联内容", comment: ""),
                            documents: [GuideDocumentReference(id: "inline-html-actions", title: NSLocalizedString("内联内容", comment: ""))],
                            settings: [.readOnly("count", label: NSLocalizedString("内联内容", comment: ""), value: { .int(inlineContents.count) })]
                        )
                        .watchGuideEntry()
                        }
                    } label: {
                        Label(NSLocalizedString("内联内容", comment: ""), systemImage: "curlybraces.square")
                    }
                }
                if message.role == .user, isUserContentTruncated {
                    NavigationLink {
                        FullMessageContentView(content: message.content)
                    } label: {
                        Label(NSLocalizedString("查看完整内容", comment: ""), systemImage: "doc.text.magnifyingglass")
                    }
                }

                if !hasAttachments && !isTargetingAllTurnSteps {
                    Button {
                        if let onEditMessage {
                            onEditMessage(message)
                        } else {
                            onEdit()
                        }
                        dismiss()
                    } label: {
                        Label(NSLocalizedString("编辑消息", comment: ""), systemImage: "pencil")
                    }
                }

                if effectiveCanRetry {
                    Button {
                        pendingRetryMessage = message
                        dismiss()
                    } label: {
                        Label(NSLocalizedString("重试", comment: ""), systemImage: "arrow.clockwise")
                    }
                    if canPrefill && message.canPrefill && !isTargetingAllTurnSteps {
                        Button {
                            pendingPrefill = true
                            pendingRetryMessage = message
                            dismiss()
                        } label: {
                            Label(NSLocalizedString("预填充续写", comment: ""), systemImage: "text.append")
                        }
                    }
                }
                
                // 如果错误消息有完整内容（被截断），显示查看完整响应按钮
                if message.role == .error, let fullContent = message.fullErrorContent, let onShowFullError {
                    Button {
                        onShowFullError(fullContent)
                        dismiss()
                    } label: {
                        Label(NSLocalizedString("查看完整响应", comment: ""), systemImage: "doc.text.magnifyingglass")
                    }
                }
                
                Button {
                    showBranchOptions = true
                } label: {
                    Label(NSLocalizedString("从此处创建分支", comment: ""), systemImage: "arrow.triangle.branch")
                }

                if message.role == .assistant || message.role == .tool || message.role == .system {
                    Button {
                        if ttsManager.currentSpeakingMessageID == message.id, ttsManager.isSpeaking {
                            onStopSpeaking()
                        } else {
                            onSpeak(message)
                        }
                        dismiss()
                    } label: {
                        Label(
                            ttsManager.currentSpeakingMessageID == message.id && ttsManager.isSpeaking ? NSLocalizedString("停止朗读", comment: "") : NSLocalizedString("朗读消息", comment: ""),
                            systemImage: ttsManager.currentSpeakingMessageID == message.id && ttsManager.isSpeaking ? "stop.circle" : "speaker.wave.2"
                        )
                    }
                }

                if supportsMathRenderToggle {
                    Button {
                        if let mathRenderContent {
                            openMathRenderingPage(content: mathRenderContent)
                        } else {
                            onToggleMathRendering()
                            dismiss()
                        }
                    } label: {
                        let usesToggleFallback = mathRenderContent == nil && isMathRenderingEnabled
                        Label(
                            usesToggleFallback ? NSLocalizedString("取消渲染公式", comment: "") : NSLocalizedString("渲染公式", comment: ""),
                            systemImage: usesToggleFallback ? "xmark.circle" : "function"
                        )
                    }
                }

                if effectiveCanRewrite {
                    Button {
                        if let onRewriteMessage {
                            onRewriteMessage(message)
                        } else {
                            onRewrite()
                        }
                        dismiss()
                    } label: {
                        Label(NSLocalizedString("重写", comment: "Rewrite message action"), systemImage: "wand.and.stars")
                    }
                }

                if !isTargetingAllTurnSteps {
                    NavigationLink {
                        WatchMessageTextSelectionView(
                            message: message,
                            onRewriteSelection: effectiveCanRewrite ? { target in
                                if let onRewriteMessageSelection {
                                    onRewriteMessageSelection(message, target)
                                } else {
                                    onRewriteSelection(target)
                                }
                                dismiss()
                            } : nil
                        ) { text in
                            onInsertText(text)
                            dismiss()
                        }
                    } label: {
                        Label(
                            NSLocalizedString("选定文字", comment: "Open message text selection"),
                            systemImage: "character.cursor.ibeam"
                        )
                    }
                }

                Button {
                    if let onSelectMultipleMessage {
                        onSelectMultipleMessage(message)
                    } else {
                        onSelectMultiple()
                    }
                    dismiss()
                } label: {
                    Label(NSLocalizedString("多选", comment: "Enter message selection mode"), systemImage: "checkmark.circle")
                }
            }

            videoAnalysisSections

            if hasDisplayVersions {
                Section(NSLocalizedString("版本管理", comment: "")) {
                    ForEach(0..<displayVersionCount, id: \.self) { index in
                        Button {
                            onSwitchVersion(index)
                            dismiss()
                        } label: {
                            MessageVersionRow(
                                index: index,
                                isCurrent: index == displayCurrentVersionIndex
                            )
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if displayVersionCount > 1 {
                                Button(role: .destructive) {
                                    versionIndexToDelete = index
                                } label: {
                                    Label(NSLocalizedString("删除", comment: ""), systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
            
            if isTargetingSpecificTurnStep {
                Section(footer: Text(NSLocalizedString("仅移除当前选中的单个轮次及其配对的工具返回结果，保留同一回复中的其余轮次。", comment: "Single turn step deletion explanation"))) {
                    Button(role: .destructive) {
                        turnStepsToDelete = [message.id]
                    } label: {
                        Label(NSLocalizedString("删除此轮步骤", comment: "Delete only the selected assistant turn step"), systemImage: "trash")
                    }
                }
            } else if isTargetingAllTurnSteps {
                Section {
                    Button(role: .destructive) {
                        turnStepsToDelete = Set(turnChoices.map(\.id))
                    } label: {
                        Label(
                            String(
                                format: NSLocalizedString("删除这 %d 个轮次", comment: "Delete all turn steps in merged process"),
                                turnChoices.count
                            ),
                            systemImage: "trash"
                        )
                    }
                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        Label(hasDisplayVersions ? NSLocalizedString("删除所有版本", comment: "") : NSLocalizedString("删除整轮回复", comment: "Delete entire assistant turn response"), systemImage: "trash.fill")
                    }
                }
            } else {
                Section {
                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        Label(hasDisplayVersions ? NSLocalizedString("删除所有版本", comment: "") : NSLocalizedString("删除消息", comment: ""), systemImage: "trash.fill")
                    }
                }
            }

            Section(header: Text(NSLocalizedString("快速定位", comment: "Quick message jump section title"))) {
                TextField(
                    String(
                        format: NSLocalizedString("输入消息序号（1-%d）", comment: "Message index input placeholder"),
                        totalMessages
                    ),
                    text: $jumpInput.watchKeyboardNewlineBinding()
                )
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

                Button {
                    submitJump()
                } label: {
                    Label(NSLocalizedString("跳转到该条消息", comment: "Jump to message button title"), systemImage: "location")
                }

                if let jumpError, !jumpError.isEmpty {
                    Text(jumpError)
                        .etFont(.caption2)
                        .foregroundStyle(.red)
                }
            }
            
            if let usage = message.tokenUsage, usage.hasData {
                Section(NSLocalizedString("Token 用量", comment: "")) {
                    if let prompt = usage.promptTokens {
                        LabeledContent(NSLocalizedString("发送 Tokens", comment: ""), value: "\(prompt)")
                    }
                    if let completion = usage.completionTokens {
                        LabeledContent(NSLocalizedString("接收 Tokens", comment: ""), value: "\(completion)")
                    }
                    if let thinking = usage.thinkingTokens {
                        LabeledContent(NSLocalizedString("思考 Tokens", comment: "Thinking tokens label"), value: "\(thinking)")
                    }
                    if let cacheWrite = usage.cacheWriteTokens, cacheWrite > 0 {
                        LabeledContent(NSLocalizedString("缓存写入 Tokens", comment: "Cache write tokens label"), value: "\(cacheWrite)")
                    }
                    if let cacheRead = usage.cacheReadTokens, cacheRead > 0 {
                        LabeledContent(NSLocalizedString("缓存读取 Tokens", comment: "Cache read tokens label"), value: "\(cacheRead)")
                    }
                    if let total = usage.totalTokens, (usage.promptTokens != total || usage.completionTokens != total) {
                        LabeledContent(NSLocalizedString("总计", comment: ""), value: "\(total)")
                    } else if let totalOnly = usage.totalTokens, usage.promptTokens == nil && usage.completionTokens == nil {
                        LabeledContent(NSLocalizedString("总计", comment: ""), value: "\(totalOnly)")
                    }
                    if let costEstimate = resolvedCostEstimate {
                        MessageCostDetailRows(estimate: costEstimate)
                    }
                }
            }

            if message.tokenUsage?.hasData != true, let costEstimate = resolvedCostEstimate {
                Section(NSLocalizedString("Token 用量", comment: "")) {
                    MessageCostDetailRows(estimate: costEstimate)
                }
            }

            if let metrics = message.responseMetrics,
               metrics.timeToFirstToken != nil
                || metrics.totalResponseDuration != nil
                || metrics.reasoningDuration != nil
                || metrics.completionTokensForSpeed != nil
                || metrics.tokenPerSecond != nil {
                Section(NSLocalizedString("响应测速", comment: "Response speed metrics section title")) {
                    if let firstToken = metrics.timeToFirstToken {
                        LabeledContent(NSLocalizedString("首字时间", comment: "Time to first token"), value: formatDuration(firstToken))
                    }
                    if let totalDuration = metrics.totalResponseDuration {
                        LabeledContent(NSLocalizedString("总回复时间", comment: "Total response time"), value: formatDuration(totalDuration))
                    }
                    if let reasoningDuration = metrics.reasoningDuration {
                        LabeledContent(NSLocalizedString("思考耗时", comment: "Reasoning duration"), value: formatDuration(reasoningDuration))
                    }
                    if let completionTokens = metrics.completionTokensForSpeed {
                        LabeledContent(NSLocalizedString("测速 Tokens", comment: "Tokens used for speed calculation"), value: "\(completionTokens)")
                    }
                    if let speed = metrics.tokenPerSecond {
                        LabeledContent(NSLocalizedString("响应速度", comment: "Response speed"), value: formatSpeed(speed, estimated: metrics.isTokenPerSecondEstimated))
                    }
                }
            }

            if let metrics = message.responseMetrics,
               let samples = metrics.speedSamples,
               !samples.isEmpty {
                Section(NSLocalizedString("流式速度曲线", comment: "Streaming speed chart title")) {
                    MessageActionsStreamingSpeedChart(metrics: metrics)
                }
            }

            Section(NSLocalizedString("导出", comment: "")) {
                NavigationLink {
                    ChatExportFormatsView(
                        session: session,
                        messages: allMessages,
                        upToMessageID: nil
                    )
                } label: {
                    Label(NSLocalizedString("导出整个会话", comment: ""), systemImage: "square.and.arrow.up")
                }

                NavigationLink {
                    ChatExportFormatsView(
                        session: session,
                        messages: allMessages,
                        upToMessageID: message.id
                    )
                } label: {
                    Label(NSLocalizedString("导出到此消息（含上文）", comment: ""), systemImage: "arrow.up.doc")
                }
            }

            Section(header: Text(NSLocalizedString("详细信息", comment: ""))) {
                if let index = messageIndex {
                    VStack(alignment: .leading) {
                        Text(NSLocalizedString("会话位置", comment: ""))
                            .etFont(.caption)
                            .foregroundColor(.secondary)
                        Text(String(format: NSLocalizedString("第 %d / %d 条", comment: ""), index + 1, totalMessages))
                            .etFont(.caption2)
                    }
                }

                if hasDisplayVersions {
                    VStack(alignment: .leading) {
                        Text(NSLocalizedString("版本信息", comment: ""))
                            .etFont(.caption)
                            .foregroundColor(.secondary)
                        Text(
                            String(
                                format: NSLocalizedString("当前显示第 %d / %d 版", comment: ""),
                                displayCurrentVersionIndex + 1,
                                displayVersionCount
                            )
                        )
                            .etFont(.caption2)
                    }
                }

                if let modelReference = message.modelReference {
                    VStack(alignment: .leading) {
                        Text(NSLocalizedString("提供商", comment: ""))
                            .etFont(.caption)
                            .foregroundColor(.secondary)
                        Text(modelReference.providerName)
                            .etFont(.caption2)
                    }

                    VStack(alignment: .leading) {
                        Text(NSLocalizedString("模型名称", comment: ""))
                            .etFont(.caption)
                            .foregroundColor(.secondary)
                        Text(modelReference.modelDisplayName)
                            .etFont(.caption2)
                    }

                    VStack(alignment: .leading) {
                        Text(NSLocalizedString("模型ID", comment: ""))
                            .etFont(.caption)
                            .foregroundColor(.secondary)
                        Text(modelReference.modelName)
                            .etFont(.caption2)
                    }
                }

                VStack(alignment: .leading) {
                    Text(NSLocalizedString("消息 ID", comment: ""))
                        .etFont(.caption)
                        .foregroundColor(.secondary)
                    Text(message.id.uuidString)
                        .etFont(.caption2)
                }
            }
        }
        .navigationTitle(NSLocalizedString("操作", comment: ""))
        .onAppear {
            guard !didInitializeTurnSelection else { return }
            didInitializeTurnSelection = true
            if hasMultiTurnChoices && prefersAllTurnsScopeInitially {
                selectedTurnMessageID = nil
            } else {
                selectedTurnMessageID = initialMessage.id
            }
        }
        .task(id: message.id) {
            inlineContents = InlineHTMLContentRegistry.shared.contents(messageID: message.id, versionIndex: message.getCurrentVersionIndex())
        }
        .navigationBarTitleDisplayMode(.inline)
        .alert(
            NSLocalizedString("确认删除所选轮次", comment: "Confirm deleting selected turn steps"),
            isPresented: Binding(
                get: { turnStepsToDelete != nil },
                set: { if !$0 { turnStepsToDelete = nil } }
            )
        ) {
            Button(NSLocalizedString("删除", comment: ""), role: .destructive) {
                if let targetIDs = turnStepsToDelete {
                    onDeleteTurnSteps?(targetIDs)
                }
                turnStepsToDelete = nil
                dismiss()
            }
            Button(NSLocalizedString("取消", comment: ""), role: .cancel) {
                turnStepsToDelete = nil
            }
        } message: {
            let count = turnStepsToDelete?.count ?? 1
            Text(
                count > 1
                    ? String(
                        format: NSLocalizedString("将删除选中的 %d 个轮次及其工具返回结果，操作无法恢复。", comment: "Confirm deleting multiple turn steps message"),
                        count
                    )
                    : NSLocalizedString("将删除该轮次及其配对的工具返回结果，同一回复中的其他轮次不受影响。", comment: "Confirm deleting single turn step message")
            )
        }
        .alert(NSLocalizedString("确认删除消息", comment: ""), isPresented: $showDeleteConfirm) {
            Button(NSLocalizedString("删除", comment: ""), role: .destructive) {
                onDelete()
                dismiss()
            }
            Button(NSLocalizedString("取消", comment: ""), role: .cancel) { }
        } message: {
            Text(hasDisplayVersions ? NSLocalizedString("删除后将无法恢复这条消息的所有版本。", comment: "") : NSLocalizedString("删除后无法恢复这条消息。", comment: ""))
        }
        .alert(NSLocalizedString("确认删除", comment: ""), isPresented: deleteVersionConfirmPresented) {
            Button(NSLocalizedString("删除", comment: ""), role: .destructive) {
                if let versionIndexToDelete {
                    onDeleteVersion(versionIndexToDelete)
                }
                versionIndexToDelete = nil
                dismiss()
            }
            Button(NSLocalizedString("取消", comment: ""), role: .cancel) {
                versionIndexToDelete = nil
            }
        } message: {
            Text(NSLocalizedString("删除后将无法恢复此版本的内容。", comment: ""))
        }
        .alert(NSLocalizedString("视频解析失败", comment: "Video analysis failure title"), isPresented: videoAnalysisErrorPresented) {
            Button(NSLocalizedString("好", comment: "Dismiss alert button"), role: .cancel) { }
        } message: {
            Text(videoAnalysisError ?? "")
        }
        .confirmationDialog(NSLocalizedString("创建分支选项", comment: ""), isPresented: $showBranchOptions, titleVisibility: .visible) {
            Button(NSLocalizedString("仅复制消息历史", comment: "")) {
                if let onBranchFromMessage {
                    onBranchFromMessage(message, false)
                } else {
                    onBranch(false)
                }
                dismiss()
            }
            Button(NSLocalizedString("复制消息历史和提示词", comment: "")) {
                if let onBranchFromMessage {
                    onBranchFromMessage(message, true)
                } else {
                    onBranch(true)
                }
                dismiss()
            }
            Button(NSLocalizedString("取消", comment: ""), role: .cancel) { }
        } message: {
            if let index = messageIndex {
                Text(String(format: NSLocalizedString("将从第 %d 条消息处创建新的分支会话。", comment: ""), index + 1))
            }
        }
        .onDisappear {
            performPendingRetryIfNeeded()
        }
        .sheet(item: $mathHTMLPageItem) { item in
            NavigationStack {
                WatchWebHTMLPage(item: item)
            }
        }
    }

    private var deleteVersionConfirmPresented: Binding<Bool> {
        Binding(
            get: { versionIndexToDelete != nil },
            set: { if !$0 { versionIndexToDelete = nil } }
        )
    }

    private var videoAnalysisErrorPresented: Binding<Bool> {
        Binding(
            get: { videoAnalysisError != nil },
            set: { if !$0 { videoAnalysisError = nil } }
        )
    }

    @ViewBuilder
    private var videoAnalysisSections: some View {
        ForEach(videoFileNames, id: \.self) { fileName in
            Section {
                if let result = videoAnalysisResult(for: fileName) {
                    NavigationLink {
                        WatchVideoAnalysisDetailView(result: result)
                    } label: {
                        Label(NSLocalizedString("查看视频解析", comment: "View saved video analysis"), systemImage: "doc.text.magnifyingglass")
                    }
                } else {
                    Label(NSLocalizedString("暂无视频解析结果", comment: "No saved video analysis"), systemImage: "doc.text")
                        .foregroundStyle(.secondary)
                }

                Button {
                    retryVideoAnalysis(fileName: fileName)
                } label: {
                    if retryingVideoFileNames.contains(fileName) {
                        Label {
                            Text(NSLocalizedString("正在重新解析视频…", comment: "Video analysis retry progress"))
                        } icon: {
                            ProgressView()
                        }
                    } else {
                        Label(NSLocalizedString("重新解析视频", comment: "Retry video analysis"), systemImage: "arrow.clockwise")
                    }
                }
                .disabled(retryingVideoFileNames.contains(fileName))
            } header: {
                Text(fileName)
            } footer: {
                Text(NSLocalizedString("重新解析会替换已保存的结果，之后发送和压缩上下文都会使用新内容。", comment: "Video analysis retry explanation"))
            }
        }
    }

    private func videoAnalysisResult(for fileName: String) -> VideoAnalysisResult? {
        videoAnalysisOverrides[fileName] ?? message.videoAnalysisResult(for: fileName)
    }

    private func retryVideoAnalysis(fileName: String) {
        Task { @MainActor in
            retryingVideoFileNames.insert(fileName)
            defer { retryingVideoFileNames.remove(fileName) }

            do {
                videoAnalysisOverrides[fileName] = try await onRetryVideoAnalysis(message, fileName)
            } catch is CancellationError {
            } catch {
                videoAnalysisError = error.localizedDescription
            }
        }
    }

    private func formatDuration(_ duration: TimeInterval) -> String {
        let clamped = max(0, duration)
        return String(format: "%.2fs", clamped)
    }

    private func formatSpeed(_ speed: Double, estimated: Bool) -> String {
        let base = String(format: "%.2f %@", max(0, speed), NSLocalizedString("token/s", comment: "Tokens per second unit"))
        if estimated {
            return "\(base) (\(NSLocalizedString("估算", comment: "Estimated")))"
        }
        return base
    }

    private func openMathRenderingPage(content: String) {
        let fontScale = FontLibrary.effectiveFontScale(
            appConfig.fontCustomScale,
            isCustomFontEnabled: appConfig.fontUseCustomFonts
        )
        mathHTMLPageItem = WatchWebHTMLPageItem(
            title: NSLocalizedString("公式预览", comment: "Math rendering preview title"),
            html: WatchWebHTMLDocumentFactory.mathDocument(
                content: content,
                prefersDarkPalette: colorScheme == .dark,
                fontScale: fontScale
            )
        )
    }

    private func submitJump() {
        let trimmed = jumpInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let displayIndex = Int(trimmed) else {
            jumpError = NSLocalizedString("请输入有效的序号。", comment: "Invalid message index hint")
            return
        }

        guard displayIndex >= 1 && displayIndex <= totalMessages else {
            jumpError = String(
                format: NSLocalizedString("序号超出范围，请输入 1 到 %d。", comment: "Out of range message index hint"),
                totalMessages
            )
            return
        }

        guard onJumpToMessageIndex(displayIndex) else {
            jumpError = String(
                format: NSLocalizedString("序号超出范围，请输入 1 到 %d。", comment: "Out of range message index hint"),
                totalMessages
            )
            return
        }

        jumpError = nil
        dismiss()
    }

    private func performPendingRetryIfNeeded() {
        guard let message = pendingRetryMessage else { return }
        let isPrefill = pendingPrefill
        pendingRetryMessage = nil
        pendingPrefill = false
        Task { @MainActor in
            await Task.yield()
            if isPrefill {
                onPrefill(message)
            } else {
                onRetry(message)
            }
        }
    }
}

private struct WatchVideoAnalysisDetailView: View {
    let result: VideoAnalysisResult

    var body: some View {
        List {
            Section(NSLocalizedString("视频", comment: "Video details section")) {
                LabeledContent(NSLocalizedString("文件", comment: "File name label"), value: result.fileName)
                LabeledContent(NSLocalizedString("解析模型", comment: "Video analysis model label"), value: result.modelDisplayName)
                LabeledContent {
                    Text(result.generatedAt, format: .dateTime.year().month().day().hour().minute())
                } label: {
                    Text(NSLocalizedString("解析时间", comment: "Video analysis date label"))
                }
            }

            Section(NSLocalizedString("解析文字", comment: "Video analysis text section")) {
                ETPagedTextContent(text: result.content, presentation: .paged) { Text(verbatim: $0) }
            }
        }
        .navigationTitle(NSLocalizedString("视频解析", comment: "Video analysis detail title"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct MessageVersionRow: View {
    let index: Int
    let isCurrent: Bool

    var body: some View {
        Label {
            HStack(spacing: 6) {
                Text(String(format: NSLocalizedString("版本 %d", comment: ""), index + 1))
                Spacer(minLength: 4)
                if isCurrent {
                    Text(NSLocalizedString("当前", comment: ""))
                        .etFont(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        } icon: {
            Image(systemName: isCurrent ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(isCurrent ? Color.accentColor : Color.secondary)
        }
    }
}

private struct MessageActionsStreamingSpeedChart: View {
    let metrics: MessageResponseMetrics

    private var samples: [MessageResponseMetrics.SpeedSample] {
        let values = metrics.speedSamples ?? []
        return values.sorted { $0.elapsedSecond < $1.elapsedSecond }
    }

    private var currentSpeed: Double {
        max(0, samples.last?.tokenPerSecond ?? metrics.tokenPerSecond ?? 0)
    }

    private var fluctuation: Double? {
        guard samples.count >= 2 else { return nil }
        guard let minSpeed = samples.map(\.tokenPerSecond).min(),
              let maxSpeed = samples.map(\.tokenPerSecond).max() else {
            return nil
        }
        return max(0, maxSpeed - minSpeed)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(String(format: "%.2f %@", currentSpeed, NSLocalizedString("token/s", comment: "Tokens per second unit")))
                    .etFont(.caption2.monospacedDigit())
                Spacer(minLength: 0)
                Text(NSLocalizedString("每秒采样", comment: "Per-second speed sampling"))
                    .etFont(.caption2)
                    .foregroundStyle(.secondary)
            }

            GeometryReader { proxy in
                let points = normalizedPoints(in: proxy.size)
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.secondary.opacity(0.08))

                    if points.count >= 2 {
                        smoothedAreaPath(points: points, height: proxy.size.height)
                            .fill(
                                LinearGradient(
                                    colors: [Color.accentColor.opacity(0.2), Color.accentColor.opacity(0.02)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )

                        smoothedLinePath(points: points)
                            .stroke(
                                Color.accentColor.opacity(0.9),
                                style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round)
                            )
                    }

                    if let last = points.last {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 5, height: 5)
                            .position(last)
                    }
                }
            }
            .frame(height: 70)

            if let fluctuation {
                Text("\(NSLocalizedString("波动", comment: "Speed fluctuation label")) \(String(format: "%.2f %@", fluctuation, NSLocalizedString("token/s", comment: "Tokens per second unit")))")
                    .etFont(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }

    private func normalizedPoints(in size: CGSize) -> [CGPoint] {
        guard !samples.isEmpty, size.width > 0, size.height > 0 else { return [] }
        let minSecond = Double(samples.first?.elapsedSecond ?? 0)
        let maxSecond = Double(samples.last?.elapsedSecond ?? 0)
        let secondSpan = max(1, maxSecond - minSecond)
        let maxSpeed = max(1, samples.map(\.tokenPerSecond).max() ?? 1)

        return samples.map { sample in
            let xRatio = (Double(sample.elapsedSecond) - minSecond) / secondSpan
            let yRatio = sample.tokenPerSecond / maxSpeed
            return CGPoint(
                x: xRatio * size.width,
                y: (1 - yRatio) * size.height
            )
        }
    }

    private func smoothedLinePath(points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)

        guard points.count > 1 else { return path }
        for index in 1..<points.count {
            let previous = points[index - 1]
            let current = points[index]
            let midpoint = CGPoint(
                x: (previous.x + current.x) / 2,
                y: (previous.y + current.y) / 2
            )
            path.addQuadCurve(to: midpoint, control: previous)
            if index == points.count - 1 {
                path.addQuadCurve(to: current, control: current)
            }
        }
        return path
    }

    private func smoothedAreaPath(points: [CGPoint], height: CGFloat) -> Path {
        var path = smoothedLinePath(points: points)
        guard let first = points.first, let last = points.last else { return path }
        path.addLine(to: CGPoint(x: last.x, y: height))
        path.addLine(to: CGPoint(x: first.x, y: height))
        path.closeSubpath()
        return path
    }
}
