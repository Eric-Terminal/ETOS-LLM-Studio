// ============================================================================
// ChatBubble.swift
// ============================================================================
// ETOS LLM Studio
//
// 本视图作为 watchOS 聊天消息气泡入口，负责组织消息布局、
// 附件入口、工具详情入口与正文渲染流程。
// ============================================================================

import SwiftUI
import WatchKit
import Foundation
import MarkdownUI
import ETOSCore
import AVFoundation
import Combine

/// 聊天消息气泡组件
struct ChatBubble: View {

    // MARK: - 属性与绑定

    @ObservedObject var messageState: ChatMessageRenderState
    let roleplaySessionID: UUID?
    let roleplayMessages: [ChatMessage]
    let preparedMarkdownPayload: ETPreparedMarkdownRenderPayload?
    let preparedReasoningMarkdownPayload: ETPreparedMarkdownRenderPayload?
    let preparedReasoningByMessageID: [UUID: ETPreparedMarkdownRenderPayload]
    let reasoningThinkingTitle: String?
    let reasoningThinkingTitlesByMessageID: [UUID: String]
    let reasoningPreviewMaxHeight: CGFloat
    @Binding var isReasoningExpanded: Bool
    let isReasoningAutoPreview: Bool
    let mergedProcessExpandedState: (String) -> Bool
    let setMergedProcessExpanded: (Bool, String) -> Void
    let isMergedProcessAutoPreview: (String) -> Bool
    @Binding var isToolCallsExpanded: Bool

    let enableMarkdown: Bool
    let enableBackground: Bool
    let enableLiquidGlass: Bool
    let enableNoBubbleUI: Bool
    let enableAdvancedRenderer: Bool
    let enableExperimentalToolResultDisplay: Bool
    let enableMathRendering: Bool
    let isCurrentResponse: Bool
    let mergeWithPrevious: Bool
    let mergeWithNext: Bool
    let messageActionBarContinuesToNext: Bool
    let connectsTimelineFromPrevious: Bool
    let connectsTimelineToNext: Bool
    let hasAutoOpenedPendingToolCall: (String) -> Bool
    let markPendingToolCallAutoOpened: (String) -> Void
    let onCodeBlockHeaderTap: ((String) -> Void)?
    let responseAttemptVersionInfo: ChatResponseAttemptVersionInfo?
    let canRetry: Bool
    let onRetry: () -> Void
    let onCopy: () -> Void
    let onSwitchToPreviousVersion: () -> Void
    let onSwitchToNextVersion: () -> Void
    let isSelectionMode: Bool
    let isSelected: Bool
    let onToggleSelection: () -> Void
    let onOpenMore: (() -> Void)?
    let onOpenTurnSelectionMore: (([ChatProcessSourceTurn], ChatMessage, Bool) -> Void)?
    let onOpenFullContent: ((ChatMessage) -> Void)?
    let sourceConversationName: String?
    let onOpenSourceConversation: (() -> Void)?
    let onOpenConversation: ((UUID) -> Void)?
    let providers: [Provider]

    @StateObject var audioPlayer = WatchAudioPlayerManager()
    @State var imagePreview: ImagePreviewPayload?
    @State var filePreview: FileAttachmentPreviewPayload?
    @State var toolCallResultExpandedState: [String: Bool] = [:]
    @State var selectedToolCallDetailSheetItem: ToolCallDetailSheetItem?
    @State var webHTMLPageItem: WatchWebHTMLPageItem?
    @State var showRawToolResultInDetailSheet: Bool = false
    @ObservedObject var toolPermissionCenter = ToolPermissionCenter.shared
    @ObservedObject var mcpManager = MCPManager.shared
    @ObservedObject private var appearanceProfileManager = ChatAppearanceProfileManager.shared
    @ObservedObject var appConfig = AppConfigStore.shared
    @ObservedObject var avatarModel = ChatAvatarModel.shared
    @Environment(\.displayScale) var displayScale
    @Environment(\.colorScheme) var colorScheme

    init(
        messageState: ChatMessageRenderState,
        roleplaySessionID: UUID? = nil,
        roleplayMessages: [ChatMessage] = [],
        preparedMarkdownPayload: ETPreparedMarkdownRenderPayload? = nil,
        preparedReasoningMarkdownPayload: ETPreparedMarkdownRenderPayload? = nil,
        preparedReasoningByMessageID: [UUID: ETPreparedMarkdownRenderPayload] = [:],
        reasoningThinkingTitle: String? = nil,
        reasoningThinkingTitlesByMessageID: [UUID: String] = [:],
        reasoningPreviewMaxHeight: CGFloat = 64.5,
        isReasoningExpanded: Binding<Bool>,
        isReasoningAutoPreview: Bool = false,
        mergedProcessExpandedState: @escaping (String) -> Bool = { _ in false },
        setMergedProcessExpanded: @escaping (Bool, String) -> Void = { _, _ in },
        isMergedProcessAutoPreview: @escaping (String) -> Bool = { _ in false },
        isToolCallsExpanded: Binding<Bool>,
        enableMarkdown: Bool,
        enableBackground: Bool,
        enableLiquidGlass: Bool,
        enableNoBubbleUI: Bool,
        enableAdvancedRenderer: Bool = false,
        enableExperimentalToolResultDisplay: Bool = true,
        enableMathRendering: Bool = false,
        isCurrentResponse: Bool,
        mergeWithPrevious: Bool,
        mergeWithNext: Bool,
        messageActionBarContinuesToNext: Bool = false,
        connectsTimelineFromPrevious: Bool = false,
        connectsTimelineToNext: Bool = false,
        hasAutoOpenedPendingToolCall: @escaping (String) -> Bool = { _ in false },
        markPendingToolCallAutoOpened: @escaping (String) -> Void = { _ in },
        onCodeBlockHeaderTap: ((String) -> Void)? = nil,
        responseAttemptVersionInfo: ChatResponseAttemptVersionInfo? = nil,
        canRetry: Bool = false,
        onRetry: @escaping () -> Void = {},
        onCopy: @escaping () -> Void = {},
        onSwitchToPreviousVersion: @escaping () -> Void = {},
        onSwitchToNextVersion: @escaping () -> Void = {},
        isSelectionMode: Bool = false,
        isSelected: Bool = false,
        onToggleSelection: @escaping () -> Void = {},
        onOpenMore: (() -> Void)? = nil,
        onOpenTurnSelectionMore: (([ChatProcessSourceTurn], ChatMessage, Bool) -> Void)? = nil,
        onOpenFullContent: ((ChatMessage) -> Void)? = nil,
        sourceConversationName: String? = nil,
        onOpenSourceConversation: (() -> Void)? = nil,
        onOpenConversation: ((UUID) -> Void)? = nil,
        providers: [Provider] = []
    ) {
        self.messageState = messageState
        self.roleplaySessionID = roleplaySessionID
        self.roleplayMessages = roleplayMessages
        self.preparedMarkdownPayload = preparedMarkdownPayload
        self.preparedReasoningMarkdownPayload = preparedReasoningMarkdownPayload
        self.preparedReasoningByMessageID = preparedReasoningByMessageID
        self.reasoningThinkingTitle = reasoningThinkingTitle
        self.reasoningThinkingTitlesByMessageID = reasoningThinkingTitlesByMessageID
        self.reasoningPreviewMaxHeight = reasoningPreviewMaxHeight
        self._isReasoningExpanded = isReasoningExpanded
        self.isReasoningAutoPreview = isReasoningAutoPreview
        self.mergedProcessExpandedState = mergedProcessExpandedState
        self.setMergedProcessExpanded = setMergedProcessExpanded
        self.isMergedProcessAutoPreview = isMergedProcessAutoPreview
        self._isToolCallsExpanded = isToolCallsExpanded
        self.enableMarkdown = enableMarkdown
        self.enableBackground = enableBackground
        self.enableLiquidGlass = enableLiquidGlass
        self.enableNoBubbleUI = enableNoBubbleUI
        self.enableAdvancedRenderer = enableAdvancedRenderer
        self.enableExperimentalToolResultDisplay = enableExperimentalToolResultDisplay
        self.enableMathRendering = enableMathRendering
        self.isCurrentResponse = isCurrentResponse
        self.mergeWithPrevious = mergeWithPrevious
        self.mergeWithNext = mergeWithNext
        self.messageActionBarContinuesToNext = messageActionBarContinuesToNext
        self.connectsTimelineFromPrevious = connectsTimelineFromPrevious
        self.connectsTimelineToNext = connectsTimelineToNext
        self.hasAutoOpenedPendingToolCall = hasAutoOpenedPendingToolCall
        self.markPendingToolCallAutoOpened = markPendingToolCallAutoOpened
        self.onCodeBlockHeaderTap = onCodeBlockHeaderTap
        self.responseAttemptVersionInfo = responseAttemptVersionInfo
        self.canRetry = canRetry
        self.onRetry = onRetry
        self.onCopy = onCopy
        self.onSwitchToPreviousVersion = onSwitchToPreviousVersion
        self.onSwitchToNextVersion = onSwitchToNextVersion
        self.isSelectionMode = isSelectionMode
        self.isSelected = isSelected
        self.onToggleSelection = onToggleSelection
        self.onOpenMore = onOpenMore
        self.onOpenTurnSelectionMore = onOpenTurnSelectionMore
        self.onOpenFullContent = onOpenFullContent
        self.sourceConversationName = sourceConversationName
        self.onOpenSourceConversation = onOpenSourceConversation
        self.onOpenConversation = onOpenConversation
        self.providers = providers
    }

    var message: ChatMessage {
        messageState.visualMessage
    }

    var activeAppearanceProfile: ChatAppearanceProfile {
        appearanceProfileManager.activeProfile
    }

    var resolvedUserBubbleColorOverride: Color? {
        let slot = activeAppearanceProfile.userBubble
        guard slot.isEnabled else { return nil }
        return ChatAppearanceColorCodec.color(from: slot.hex, fallback: .blue)
    }

    var resolvedAssistantBubbleColorOverride: Color? {
        let fallback = Color(.sRGB, red: 0.949, green: 0.949, blue: 0.969, opacity: 1)
        let slot = activeAppearanceProfile.assistantBubble
        guard slot.isEnabled else { return nil }
        return ChatAppearanceColorCodec.color(from: slot.hex, fallback: fallback)
    }

    var customTextColorOverride: Color? {
        guard !isSelected else { return nil }
        let slot: ChatAppearanceColorSlot
        let fallback: Color
        // watchOS 不区分白天与夜览文字配色，统一使用可跨端同步的白天槽位。
        if isOutgoing {
            slot = activeAppearanceProfile.userLightText
            fallback = .white
        } else {
            slot = activeAppearanceProfile.assistantLightText
            fallback = .primary
        }
        guard slot.isEnabled else { return nil }
        return ChatAppearanceColorCodec.color(from: slot.hex, fallback: fallback)
    }

    var customTextStyleColors: ChatAppearanceTextStyleColors {
        isOutgoing
            ? activeAppearanceProfile.userLightTextStyles
            : activeAppearanceProfile.assistantLightTextStyles
    }

    var isOutgoing: Bool {
        message.role == .user && message.authorKind == .user
    }

    func resolvedTextColor(default defaultColor: Color) -> Color {
        if isSelected {
            return .white
        }
        return customTextColorOverride ?? defaultColor
    }

    func resolvedSecondaryTextColor(default defaultColor: Color, customOpacity: Double) -> Color {
        if isSelected {
            return Color.white.opacity(customOpacity)
        }
        if let customTextColorOverride {
            return customTextColorOverride.opacity(customOpacity)
        }
        return defaultColor
    }

    /// 图片占位符文本（各语言版本）
    static let imagePlaceholders: Set<String> = ["[图片]", "[圖片]", "[Image]", "[画像]", "[Imagen]", "[صورة]", "[Изображение]"]
    static let filePlaceholders: Set<String> = ["[文件]", "[檔案]", "[ファイル]", "[File]", "[Archivo]", "[Fichier]", "[ملف]", "[Файл]"]

    // MARK: - 视图主体

    var usesSegmentedMergedProcessGestures: Bool {
        !(messageState.mergedProcess?.allGroups.isEmpty ?? true)
    }

    var hostSegmentOpenMoreAction: (() -> Void)? {
        if let merged = messageState.mergedProcess,
           !merged.absorbedMessages.isEmpty,
           let onOpenTurnSelectionMore {
            return {
                onOpenTurnSelectionMore(
                    merged.turnChoices(including: messageState.message),
                    messageState.message,
                    false
                )
            }
        }
        return onOpenMore
    }

    var avatarPresentation: ChatAvatarTurnPresentation {
        ChatAvatarTurnPresentation(role: message.role, mergesWithPrevious: mergeWithPrevious, mergesWithNext: mergeWithNext)
    }

    var body: some View {
        VStack(alignment: isOutgoing ? .trailing : .leading) {
            sourceConversationLabel
            // 头像与消息顶部对齐，底部操作栏不参与头像定位。
            HStack(alignment: .top, spacing: 0) {
                if isOutgoing || (usesNoBubbleStyle && !avatarModel.isVisible(role: avatarPresentation.role)) {
                    Spacer(minLength: usesNoBubbleStyle ? 0 : rowSpacerReserveWidth)
                }
                if !isOutgoing, avatarModel.showsSideAvatar(role: avatarPresentation.role) {
                    ChatMessageAvatar(
                        role: avatarPresentation.role,
                        sessionID: roleplaySessionID,
                        message: message,
                        showsImage: avatarPresentation.showsAvatar
                    )
                        .padding(.trailing, CGFloat(avatarModel.layout.messageSpacing))
                }
                VStack(alignment: isOutgoing ? .trailing : .leading, spacing: CGFloat(avatarModel.layout.messageSpacing)) {
                    if avatarPresentation.showsAvatar {
                        if avatarModel.showsRoleplaySpeaker(message, sessionID: roleplaySessionID) {
                            RoleplaySpeakerBadge(
                                message,
                                sessionID: roleplaySessionID,
                                showsCompactAvatar: !avatarModel.showsSideAvatar(role: avatarPresentation.role)
                            )
                        } else if avatarModel.showsHeader(role: avatarPresentation.role) {
                            ChatAvatarHeader(
                                role: avatarPresentation.role,
                                sessionID: roleplaySessionID,
                                message: message,
                                date: message.responseMetrics?.requestStartedAt ?? message.requestedAt,
                                outgoing: isOutgoing
                            )
                        }
                    }
                    switch message.role {
                    case .user:
                        if isOutgoing { userBubble } else { assistantBubble }
                    case .error:
                        errorBubble
                    case .assistant, .system, .tool:
                        assistantBubble
                    @unknown default:
                        EmptyView()
                    }
                }
                .frame(maxWidth: bubbleMaxWidth, alignment: isOutgoing ? .trailing : .leading)
                if isOutgoing, avatarModel.showsSideAvatar(role: avatarPresentation.role) {
                    ChatMessageAvatar(role: avatarPresentation.role, sessionID: roleplaySessionID, showsImage: avatarPresentation.showsAvatar)
                        .padding(.leading, CGFloat(avatarModel.layout.messageSpacing))
                }
                if !isOutgoing || (usesNoBubbleStyle && !avatarModel.isVisible(role: avatarPresentation.role)) {
                    Spacer(minLength: usesNoBubbleStyle ? 0 : rowSpacerReserveWidth)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.thinkingSweepUsesRainbow, messageState.message.usesRainbowThinkingSweep)
        .environment(\.etTextFontSnapshot, messageState.textFontSnapshot)
        .padding(.horizontal, avatarModel.isVisible(role: avatarPresentation.role)
                 ? CGFloat(avatarModel.layout.edgeInset) : (usesNoBubbleStyle ? noBubbleRowHorizontalPadding : nil))
        .padding(.top, mergeWithPrevious ? 0 : rowVerticalPadding)
        .padding(.bottom, mergeWithNext ? 0 : rowVerticalPadding)
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.red, lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
        .modifier(
            ChatBubbleOpenMoreGestureModifier(
                isSelectionMode: isSelectionMode,
                onToggleSelection: onToggleSelection,
                onOpenMore: usesSegmentedMergedProcessGestures ? nil : onOpenMore
            )
        )
        .sheet(item: $imagePreview, onDismiss: {
            refreshChatBubbleLocalPresentationBlocker()
        }) { payload in
            WatchAttachmentImagePreviewSheet(payload: payload)
        }
        .sheet(item: $filePreview, onDismiss: {
            refreshChatBubbleLocalPresentationBlocker()
        }) { payload in
            WatchFileAttachmentPreviewSheet(payload: payload)
        }
        .sheet(item: $selectedToolCallDetailSheetItem, onDismiss: {
            refreshChatBubbleLocalPresentationBlocker()
        }) { item in
            toolCallDetailSheet(for: item)
        }
        .sheet(item: $webHTMLPageItem, onDismiss: {
            refreshChatBubbleLocalPresentationBlocker()
        }) { item in
            NavigationStack {
                WatchWebHTMLPage(item: item, onCopy: onCodeBlockHeaderTap)
            }
        }
        .onAppear {
            refreshChatBubbleLocalPresentationBlocker()
            autoPresentPendingToolCallIfNeeded()
        }
        .onDisappear {
            setChatBubbleLocalPresentationBlocked(false)
        }
        .onChange(of: imagePreview != nil) { _, _ in
            refreshChatBubbleLocalPresentationBlocker()
        }
        .onChange(of: filePreview != nil) { _, _ in
            refreshChatBubbleLocalPresentationBlocker()
        }
        .onChange(of: selectedToolCallDetailSheetItem?.id) { _, _ in
            refreshChatBubbleLocalPresentationBlocker()
        }
        .onChange(of: webHTMLPageItem?.id) { _, _ in
            refreshChatBubbleLocalPresentationBlocker()
        }
        .onChange(of: toolPermissionCenter.activeRequest?.id) { _, _ in
            autoPresentPendingToolCallIfNeeded()
        }
        .onChange(of: toolPermissionCenter.canAutoPresentRequestDetails) { _, canAutoPresent in
            guard canAutoPresent else { return }
            autoPresentPendingToolCallIfNeeded()
        }
        .onChange(of: toolCallAutoPresentationSignature) { _, _ in
            autoPresentPendingToolCallIfNeeded()
        }
    }

    @ViewBuilder
    private var sourceConversationLabel: some View {
        if message.authorKind == .conversation,
           let sourceSessionID = message.sourceSessionID {
            let sourceName = sourceConversationName ?? String(sourceSessionID.uuidString.prefix(8))
            Button {
                onOpenSourceConversation?()
            } label: {
                Label(
                    String(
                        format: NSLocalizedString("来自“%@”", comment: "Cross-conversation message source"),
                        sourceName
                    ),
                    systemImage: "bubble.left.and.bubble.right"
                )
                .etFont(.caption2)
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .disabled(onOpenSourceConversation == nil)
        }
    }

    // MARK: - 气泡视图

    @ViewBuilder
    private var userBubble: some View {
        VStack(alignment: .trailing, spacing: 4) {
            if let imageFileNames = message.imageFileNames, !imageFileNames.isEmpty {
                imageAttachmentsView(fileNames: imageFileNames, isOutgoing: true)
            }

            if let fileFileNames = message.fileFileNames, !fileFileNames.isEmpty {
                fileAttachmentsView(fileNames: fileFileNames, isOutgoing: true)
            }

            if shouldShowUserBubble {
                userTextBubble
            }

            if shouldShowMessageActionBar {
                messageActionBarRow
            }
        }
    }

    @ViewBuilder
    private var errorBubble: some View {
        let content = Text(message.content)
            .padding(10)
            .foregroundColor(usesNoBubbleStyle ? .red : .white)

        if usesNoBubbleStyle {
            content
        } else if enableLiquidGlass {
            if #available(watchOS 26.0, *) {
                content
                    .glassEffect(.clear, in: RoundedRectangle(cornerRadius: 12))
                    .background(errorLiquidGlassBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            } else {
                errorBubbleFallback(content)
            }
        } else {
            errorBubbleFallback(content)
        }
    }

    @ViewBuilder
    private var assistantBubble: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !shouldPlaceAssistantImagesAfterText,
               let imageFileNames = message.imageFileNames,
               !imageFileNames.isEmpty {
                imageAttachmentsView(fileNames: imageFileNames, isOutgoing: false)
            }

            if let fileFileNames = message.fileFileNames, !fileFileNames.isEmpty {
                fileAttachmentsView(fileNames: fileFileNames, isOutgoing: false)
            }

            if shouldShowAssistantBubble {
                if shouldRenderToolCallsAsSeparateBubbles {
                    separatedAssistantBubbles
                } else {
                    assistantTextBubble
                }
            }

            if shouldPlaceAssistantImagesAfterText,
               let imageFileNames = message.imageFileNames,
               !imageFileNames.isEmpty {
                imageAttachmentsView(fileNames: imageFileNames, isOutgoing: false)
            }

            if message.role == .assistant,
               !showsStreamingIndicators,
               preparedMarkdownPayload?.containsMathContent == true,
               let onOpenFullContent,
               !isSelectionMode {
                Button {
                    // 公式页沿用已应用展示正则的正文，与气泡及“更多”中的公式预览保持一致。
                    onOpenFullContent(message)
                } label: {
                    Text(NSLocalizedString("查看完整内容", comment: ""))
                        .etFont(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            if shouldShowMessageActionBar {
                messageActionBarRow
            }
        }
        .frame(width: usesNoBubbleStyle ? bubbleMaxWidth : nil, alignment: .leading)
        .frame(maxWidth: usesNoBubbleStyle ? nil : bubbleMaxWidth, alignment: .leading)
    }

    @ViewBuilder
    private var userTextBubble: some View {
        let userTextColor: Color = usesNoBubbleStyle
            ? resolvedTextColor(default: .primary)
            : resolvedTextColor(default: .white)
        let content = Group {
            if let audioFileName = message.audioFileName {
                audioPlayerView(fileName: audioFileName, isUser: true)
            } else if hasNonPlaceholderText {
                renderContent(message.content)
            }
        }
        .padding(10)
        .foregroundColor(userTextColor)

        if usesNoBubbleStyle {
            content
        } else if enableLiquidGlass {
            if #available(watchOS 26.0, *) {
                content
                    .glassEffect(.clear, in: RoundedRectangle(cornerRadius: 12))
                    .background(userLiquidGlassBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            } else {
                userBubbleFallback(content)
            }
        } else {
            userBubbleFallback(content)
        }
    }

    @ViewBuilder
    private var separatedAssistantBubbles: some View {
        let hasReasoning = message.reasoningContent != nil && !((message.reasoningContent ?? "").isEmpty)
        let isErrorVersion = message.role == .error
        let toolCalls = message.toolCalls ?? []
        let hasMainBubble = hasMainContentWhenToolCallsSeparated
        let totalBubbleCount = toolCalls.count + (hasMainBubble ? 1 : 0)

        VStack(alignment: .leading, spacing: 0) {
            if hasMainBubble {
                let content = VStack(alignment: .leading, spacing: 8) {
                    if let reasoning = message.reasoningContent, !reasoning.isEmpty {
                        reasoningView(reasoning)
                    }

                    if hasReasoning && hasNonPlaceholderText {
                        Divider().background(Color.gray)
                    }

                    if message.role != .tool && hasNonPlaceholderText {
                        renderContent(message.content)
                            .foregroundColor(
                                isErrorVersion
                                    ? resolvedTextColor(default: usesNoBubbleStyle ? .red : .white)
                                    : resolvedTextColor(default: isOutgoing ? .white : .primary)
                            )
                    }
                }
                .padding(assistantContentInsets)

                connectedToolBubbleContainer(
                    isFirst: true,
                    isLast: totalBubbleCount == 1,
                    isError: isErrorVersion
                ) {
                    content
                }
                .contentShape(Rectangle())
            }

            ForEach(Array(toolCalls.enumerated()), id: \.element.id) { offset, call in
                let position = (hasMainBubble ? 1 : 0) + offset
                let isFirst = position == 0
                let isLast = position == (totalBubbleCount - 1)

                let content = toolCallBubbleContent(for: call)
                    .padding(assistantContentInsets)

                connectedToolBubbleContainer(isFirst: isFirst, isLast: isLast, isError: false) {
                    content
                }
                .contentShape(Rectangle())
            }
        }
    }

    @ViewBuilder
    private var assistantTextBubble: some View {
        if message.role == .tool {
            let content = VStack(alignment: .leading, spacing: 6) {
                if shouldRenderReasoningToolTimeline,
                   let toolCalls = message.toolCalls,
                   !toolCalls.isEmpty {
                    reasoningToolTimeline(reasoning: nil, toolCalls: toolCalls)
                } else if let standaloneShowWidgetPayload {
                    widgetInlineSummaryView(payload: standaloneShowWidgetPayload)
                } else if hasNonPlaceholderText {
                    renderContent(message.content)
                }
            }
            .padding(assistantContentInsets)

            assistantBubbleContainer(content, isError: false)
            .contentShape(Rectangle())
        } else if let merged = messageState.mergedProcess {
            let isErrorVersion = message.role == .error
            let inlineWidgets = (message.toolCalls ?? []).compactMap(showWidgetPayload(for:))
            let content = VStack(alignment: .leading, spacing: 8) {
                if let leadingGroup = merged.leadingGroup {
                    watchMergedProcessGroupView(leadingGroup)
                }

                if merged.leadingGroup != nil && (hasNonPlaceholderText || !inlineWidgets.isEmpty) {
                    Divider().background(Color.gray)
                }

                ForEach(Array(inlineWidgets.enumerated()), id: \.offset) { _, payload in
                    widgetInlineSummaryView(payload: payload)
                }

                if hasNonPlaceholderText {
                    renderContent(message.content)
                        .foregroundColor(
                            isErrorVersion
                                ? resolvedTextColor(default: usesNoBubbleStyle ? .red : .white)
                                : resolvedTextColor(default: isOutgoing ? .white : .primary)
                        )
                        .modifier(
                            ChatBubbleOpenMoreGestureModifier(
                                isSelectionMode: false,
                                onToggleSelection: {},
                                onOpenMore: isSelectionMode ? nil : hostSegmentOpenMoreAction
                            )
                        )
                }

                if let trailingGroup = merged.trailingGroup {
                    watchMergedProcessGroupView(trailingGroup)
                }

                if merged.allGroups.isEmpty && !hasNonPlaceholderText && inlineWidgets.isEmpty && shouldShowThinkingIndicator {
                    Group {
                        if shouldShimmerThinkingPlaceholder {
                            ShimmeringText(
                                text: currentThinkingText,
                                font: .caption,
                                baseColor: resolvedSecondaryTextColor(default: .secondary, customOpacity: 0.75),
                                highlightColor: resolvedTextColor(default: .primary.opacity(0.85))
                            )
                            .monospacedDigit()
                        } else {
                            Text(currentThinkingText)
                                .etFont(.caption)
                                .monospacedDigit()
                                .foregroundColor(resolvedSecondaryTextColor(default: .secondary, customOpacity: 0.75))
                        }
                    }
                    .modifier(
                        ChatBubbleOpenMoreGestureModifier(
                            isSelectionMode: false,
                            onToggleSelection: {},
                            onOpenMore: isSelectionMode ? nil : hostSegmentOpenMoreAction
                        )
                    )
                }
            }
            .padding(assistantContentInsets)

            assistantBubbleContainer(content, isError: isErrorVersion)
            .contentShape(Rectangle())
        } else {
            let hasReasoning = message.reasoningContent != nil && !message.reasoningContent!.isEmpty
            let isErrorVersion = message.role == .error
            let toolCalls = message.toolCalls ?? []
            let reasoning = message.reasoningContent?.trimmingCharacters(in: .whitespacesAndNewlines)
            let canUseTimeline = shouldRenderReasoningToolTimeline

            let content = VStack(alignment: .leading, spacing: 8) {
                if canUseTimeline {
                    if let reasoning, !reasoning.isEmpty {
                        reasoningToolTimeline(
                            reasoning: reasoning,
                            toolCalls: shouldShowToolCallsBeforeContent ? toolCalls : []
                        )
                    } else if shouldShowToolCallsBeforeContent {
                        reasoningToolTimeline(reasoning: nil, toolCalls: toolCalls)
                    }
                } else {
                    if let reasoning, !reasoning.isEmpty {
                        reasoningView(reasoning)
                    }

                    if shouldShowToolCallsBeforeContent {
                        toolCallsSection
                    }
                }

                if hasReasoning && hasNonPlaceholderText {
                    Divider().background(Color.gray)
                }

                if hasNonPlaceholderText {
                    renderContent(message.content)
                        .foregroundColor(
                            isErrorVersion
                                ? resolvedTextColor(default: usesNoBubbleStyle ? .red : .white)
                                : resolvedTextColor(default: isOutgoing ? .white : .primary)
                        )
                }

                if canUseTimeline {
                    if shouldShowToolCallsAfterContent {
                        reasoningToolTimeline(reasoning: nil, toolCalls: toolCalls)
                    }
                } else if shouldShowToolCallsAfterContent {
                    toolCallsSection
                }

                if shouldShowThinkingIndicator {
                    if shouldShimmerThinkingPlaceholder {
                        ShimmeringText(
                            text: currentThinkingText,
                            font: .caption,
                            baseColor: resolvedSecondaryTextColor(default: .secondary, customOpacity: 0.75),
                            highlightColor: resolvedTextColor(default: .primary.opacity(0.85))
                        )
                        .monospacedDigit()
                    } else {
                        Text(currentThinkingText)
                            .etFont(.caption)
                            .monospacedDigit()
                            .foregroundColor(resolvedSecondaryTextColor(default: .secondary, customOpacity: 0.75))
                    }
                }
            }
            .padding(assistantContentInsets)

            assistantBubbleContainer(content, isError: isErrorVersion)
            .contentShape(Rectangle())
        }
    }

    private func watchMergedProcessGroupView(_ group: ChatMergedProcessGroup) -> some View {
        var reasoningMap = preparedReasoningByMessageID
        if let localPayload = preparedReasoningMarkdownPayload {
            reasoningMap[message.id] = localPayload
        }
        var titleMap = reasoningThinkingTitlesByMessageID
        if let localTitle = reasoningThinkingTitle {
            titleMap[message.id] = localTitle
        }
        return WatchMergedProcessDisclosureView(
            group: group,
            hostMessageID: message.id,
            preparedReasoningByMessageID: reasoningMap,
            reasoningThinkingTitlesByMessageID: titleMap,
            isExpanded: Binding(
                get: { mergedProcessExpandedState(group.id) },
                set: { newValue in setMergedProcessExpanded(newValue, group.id) }
            ),
            isPreviewing: isMergedProcessAutoPreview(group.id),
            customTextColor: customTextColorOverride,
            customTextStyleColors: customTextStyleColors,
            previewMaxHeight: reasoningPreviewMaxHeight,
            enableMarkdown: enableMarkdown,
            enableAdvancedRenderer: enableAdvancedRenderer,
            enableMathRendering: enableMathRendering,
            onCodeBlockHeaderTap: onCodeBlockHeaderTap,
            streamingMarkdownState: messageState.streamingMarkdownState,
            isHostActivelyStreaming: showsStreamingIndicators,
            isSelectionMode: isSelectionMode,
            resolveToolDisplayTitle: { call in
                messageState.toolCallDisplayTitle(for: call.id, isEnabled: mcpManager.toolCallTitleEnabled)
            },
            resolveToolLabel: { call in
                toolDisplayLabel(for: messageState.effectiveToolName(for: call))
            },
            resolveToolStatus: { call in
                toolCallStatus(for: call)
            },
            hasPendingApprovalForCall: { call in
                shouldShowPendingGuidance(for: call)
            },
            onSelectToolCall: { step, call in
                showRawToolResultInDetailSheet = false
                selectedToolCallDetailSheetItem = ToolCallDetailSheetItem(
                    messageID: step.sourceMessage.id,
                    toolCallID: call.id,
                    fallbackToolCall: call
                )
            },
            onOpenConversation: onOpenConversation,
            onLongPressCollapsedGroup: {
                if let onOpenTurnSelectionMore {
                    let initial = group.sourceTurns.last?.message ?? messageState.message
                    onOpenTurnSelectionMore(group.sourceTurns, initial, group.sourceTurns.count > 1)
                } else {
                    onOpenMore?()
                }
            },
            onLongPressStep: { stepMessage in
                if let onOpenTurnSelectionMore {
                    onOpenTurnSelectionMore(group.sourceTurns, stepMessage, false)
                } else {
                    onOpenMore?()
                }
            }
        )
    }
}
