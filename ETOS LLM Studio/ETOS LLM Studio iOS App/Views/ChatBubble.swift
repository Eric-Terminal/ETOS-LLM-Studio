// ============================================================================
// ChatBubble.swift
// ============================================================================
// ETOS LLM Studio
//
// 本视图作为聊天消息气泡的入口，负责组织气泡布局、附件入口、
// 工具详情入口与消息正文渲染流程。
// ============================================================================

import SwiftUI
import Foundation
import MarkdownUI
import ETOSCore
import UIKit
import AVFoundation
import Combine
import WebKit

struct ChatBubble: View {
    @ObservedObject var messageState: ChatMessageRenderState
    let roleplaySessionID: UUID?
    let roleplayMessages: [ChatMessage]
    let layoutWidth: CGFloat
    let reasoningPreviewMaxHeight: CGFloat
    let preparedMarkdownPayload: ETPreparedMarkdownRenderPayload?
    let preparedReasoningMarkdownPayload: ETPreparedMarkdownRenderPayload?
    let preparedReasoningByMessageID: [UUID: ETPreparedMarkdownRenderPayload]
    let reasoningThinkingTitle: String?
    let reasoningThinkingTitlesByMessageID: [UUID: String]
    @Binding var isReasoningExpanded: Bool
    let isReasoningAutoPreview: Bool
    let mergedProcessExpandedState: (String) -> Bool
    let setMergedProcessExpanded: (String, Bool) -> Void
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
    let responseAttemptVersionInfo: ChatResponseAttemptVersionInfo?
    let hasAutoOpenedPendingToolCall: (String) -> Bool
    let markPendingToolCallAutoOpened: (String) -> Void
    let canRetry: Bool
    let onRetry: () -> Void
    let onCopy: () -> Void
    let onSwitchToPreviousVersion: () -> Void
    let onSwitchToNextVersion: () -> Void
    let isSelectionMode: Bool
    let isSelected: Bool
    let onToggleSelection: () -> Void
    let onOpenMore: ((ChatMessage) -> Void)?
    let onOpenTurnSelectionMore: (([ChatProcessSourceTurn], ChatMessage, Bool) -> Void)?
    let onOpenFullContent: ((ChatMessage) -> Void)?
    let onDownloadImageAttachment: ((String) -> Void)?
    let onDeleteImageAttachment: ((String) -> Void)?
    let sourceConversationName: String?
    let onOpenSourceConversation: (() -> Void)?
    let onOpenConversation: ((UUID) -> Void)?
    let sendFlightTarget: ChatSendFlightTarget?
    let sendFlightContentOpacity: Double
    let reportsLayoutIntegrityFrame: Bool
    let layoutRecoveryRevision: UInt
    let providers: [Provider]
    
    @StateObject var audioPlayer = AudioPlayerManager()
    @State var imagePreview: ImagePreviewPayload?
    @Namespace var imagePreviewNamespace
    @State var filePreview: FileAttachmentPreviewPayload?
    @State var selectedToolCallDetailSheetItem: ToolCallDetailSheetItem?
    @State var showRawToolResultInDetailSheet: Bool = false
    @ObservedObject var toolPermissionCenter = ToolPermissionCenter.shared
    @ObservedObject var mcpManager = MCPManager.shared
    @ObservedObject var appearanceProfileManager = ChatAppearanceProfileManager.shared
    @ObservedObject var appConfig = AppConfigStore.shared
    @ObservedObject var avatarModel = ChatAvatarModel.shared
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.displayScale) var displayScale

    init(
        messageState: ChatMessageRenderState,
        roleplaySessionID: UUID? = nil,
        roleplayMessages: [ChatMessage] = [],
        layoutWidth: CGFloat,
        reasoningPreviewMaxHeight: CGFloat = 177,
        preparedMarkdownPayload: ETPreparedMarkdownRenderPayload? = nil,
        preparedReasoningMarkdownPayload: ETPreparedMarkdownRenderPayload? = nil,
        preparedReasoningByMessageID: [UUID: ETPreparedMarkdownRenderPayload] = [:],
        reasoningThinkingTitle: String? = nil,
        reasoningThinkingTitlesByMessageID: [UUID: String] = [:],
        isReasoningExpanded: Binding<Bool>,
        isReasoningAutoPreview: Bool = false,
        mergedProcessExpandedState: @escaping (String) -> Bool = { _ in false },
        setMergedProcessExpanded: @escaping (String, Bool) -> Void = { _, _ in },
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
        responseAttemptVersionInfo: ChatResponseAttemptVersionInfo? = nil,
        hasAutoOpenedPendingToolCall: @escaping (String) -> Bool = { _ in false },
        markPendingToolCallAutoOpened: @escaping (String) -> Void = { _ in },
        canRetry: Bool = false,
        onRetry: @escaping () -> Void = {},
        onCopy: @escaping () -> Void = {},
        onSwitchToPreviousVersion: @escaping () -> Void,
        onSwitchToNextVersion: @escaping () -> Void,
        isSelectionMode: Bool = false,
        isSelected: Bool = false,
        onToggleSelection: @escaping () -> Void = {},
        onOpenMore: ((ChatMessage) -> Void)? = nil,
        onOpenTurnSelectionMore: (([ChatProcessSourceTurn], ChatMessage, Bool) -> Void)? = nil,
        onOpenFullContent: ((ChatMessage) -> Void)? = nil,
        onDownloadImageAttachment: ((String) -> Void)? = nil,
        onDeleteImageAttachment: ((String) -> Void)? = nil,
        sourceConversationName: String? = nil,
        onOpenSourceConversation: (() -> Void)? = nil,
        onOpenConversation: ((UUID) -> Void)? = nil,
        sendFlightTarget: ChatSendFlightTarget? = nil,
        sendFlightContentOpacity: Double = 1,
        reportsLayoutIntegrityFrame: Bool = false,
        layoutRecoveryRevision: UInt = 0,
        providers: [Provider] = []
    ) {
        self.messageState = messageState
        self.roleplaySessionID = roleplaySessionID
        self.roleplayMessages = roleplayMessages
        self.layoutWidth = layoutWidth
        self.reasoningPreviewMaxHeight = reasoningPreviewMaxHeight
        self.preparedMarkdownPayload = preparedMarkdownPayload
        self.preparedReasoningMarkdownPayload = preparedReasoningMarkdownPayload
        self.preparedReasoningByMessageID = preparedReasoningByMessageID
        self.reasoningThinkingTitle = reasoningThinkingTitle
        self.reasoningThinkingTitlesByMessageID = reasoningThinkingTitlesByMessageID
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
        self.responseAttemptVersionInfo = responseAttemptVersionInfo
        self.hasAutoOpenedPendingToolCall = hasAutoOpenedPendingToolCall
        self.markPendingToolCallAutoOpened = markPendingToolCallAutoOpened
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
        self.onDownloadImageAttachment = onDownloadImageAttachment
        self.onDeleteImageAttachment = onDeleteImageAttachment
        self.sourceConversationName = sourceConversationName
        self.onOpenSourceConversation = onOpenSourceConversation
        self.onOpenConversation = onOpenConversation
        self.sendFlightTarget = sendFlightTarget
        self.sendFlightContentOpacity = sendFlightContentOpacity
        self.reportsLayoutIntegrityFrame = reportsLayoutIntegrityFrame
        self.layoutRecoveryRevision = layoutRecoveryRevision
        self.providers = providers
    }
    
    var message: ChatMessage {
        messageState.visualMessage
    }

    var openMoreAction: (() -> Void)? {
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
        guard let onOpenMore else { return nil }
        return {
            onOpenMore(messageState.message)
        }
    }

    var usesSegmentedMergedProcessGestures: Bool {
        !(messageState.mergedProcess?.allGroups.isEmpty ?? true)
    }

    /// 流式视图内部持有已经准备好的 Markdown Block。静态内容就绪前必须保留同一个
    /// 视图实例，否则重建后的首帧会因 Block 缓存为空而短暂显示 Markdown 源码。
    var isStaticMarkdownHandoffInProgress: Bool {
        guard enableMarkdown, !showsStreamingIndicators else { return false }
        let renderState = messageState.streamingMarkdownState
        return renderState.isAwaitingStaticHandoff(channel: .content)
            || renderState.isAwaitingStaticHandoff(channel: .reasoning)
    }

    var avatarPresentation: ChatAvatarTurnPresentation {
        ChatAvatarTurnPresentation(role: message.role, mergesWithPrevious: mergeWithPrevious, mergesWithNext: mergeWithNext)
    }

    var body: some View {
        // 头像锚定消息顶部，不能随长正文或底部操作栏下沉。
        HStack(alignment: .top, spacing: 0) {
            // 无头像的无气泡模式仍居中；显示头像后让整组消息贴近对应侧边。
            if isOutgoing || (usesNoBubbleStyle && !avatarModel.isVisible(role: avatarPresentation.role)) {
                Spacer(minLength: rowSideSpacerMinLength)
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
                        .opacity(sendFlightContentOpacity)
                    } else if avatarModel.showsHeader(role: avatarPresentation.role) {
                        ChatAvatarHeader(
                            role: avatarPresentation.role,
                            sessionID: roleplaySessionID,
                            message: message,
                            date: message.responseMetrics?.requestStartedAt ?? message.requestedAt,
                            outgoing: isOutgoing
                        )
                            .opacity(sendFlightContentOpacity)
                    }
                }
                VStack(alignment: isOutgoing ? .trailing : .leading, spacing: 4) {
                    sourceConversationLabel
                        .opacity(sendFlightContentOpacity)

                    // 图片附件 - 作为气泡显示
                    if !shouldPlaceImagesAfterText,
                       let imageFileNames = message.imageFileNames,
                       !imageFileNames.isEmpty {
                        imageAttachmentsView(fileNames: imageFileNames)
                    }

                    // 文件附件 - 作为气泡显示
                    if let fileFileNames = message.fileFileNames, !fileFileNames.isEmpty {
                        fileAttachmentsView(fileNames: fileFileNames)
                    }

                    // 气泡内容（仅当有非图片内容时显示）
                    if shouldShowTextBubble {
                        if shouldRenderToolCallsAsSeparateBubbles {
                            separatedToolCallBubbleStack
                                .id(bubbleContentLayoutIdentity)
                                .opacity(sendFlightContentOpacity)
                                .modifier(
                                    ChatBubbleOpenMoreGestureModifier(
                                        isSelectionMode: false,
                                        onToggleSelection: {},
                                        onOpenMore: isSelectionMode ? nil : openMoreAction
                                    )
                                )
                        } else {
                            bubbleContainer {
                                textContentStack(includeToolCalls: true)
                            }
                            .modifier(
                                ChatBubbleOpenMoreGestureModifier(
                                    isSelectionMode: false,
                                    onToggleSelection: {},
                                    onOpenMore: (isSelectionMode || usesSegmentedMergedProcessGestures) ? nil : openMoreAction
                                )
                            )
                            .modifier(ChatSendFlightContentModifier(
                                layoutIdentity: bubbleContentLayoutIdentity,
                                opacity: sendFlightContentOpacity,
                                target: sendFlightTarget
                            ))
                        }
                    }

                    if shouldPlaceImagesAfterText,
                       let imageFileNames = message.imageFileNames,
                       !imageFileNames.isEmpty {
                        imageAttachmentsView(fileNames: imageFileNames)
                    }

                    if shouldShowMessageActionBar {
                        messageActionBarRow
                            .opacity(sendFlightContentOpacity)
                    }
                }
            }
            .frame(width: usesNoBubbleStyle ? bubbleMaxWidth : nil, alignment: .leading)
            .frame(maxWidth: usesNoBubbleStyle ? nil : bubbleMaxWidth, alignment: isOutgoing ? .trailing : .leading)
            .background {
                if reportsLayoutIntegrityFrame {
                    ChatMessageRenderedContentFrameReporter(messageID: messageState.id)
                }
            }
            
            // 用户头像跟在消息之后，保证左右两侧都使用相同的可调间距。
            if isOutgoing, avatarModel.showsSideAvatar(role: avatarPresentation.role) {
                ChatMessageAvatar(role: avatarPresentation.role, sessionID: roleplaySessionID, showsImage: avatarPresentation.showsAvatar)
                    .padding(.leading, CGFloat(avatarModel.layout.messageSpacing))
            }
            if !isOutgoing || (usesNoBubbleStyle && !avatarModel.isVisible(role: avatarPresentation.role)) {
                Spacer(minLength: rowSideSpacerMinLength)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, rowHorizontalPadding)
        .padding(.top, mergeWithPrevious ? 0 : rowVerticalPadding)
        .padding(.bottom, mergeWithNext ? 0 : rowVerticalPadding)
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color.red, lineWidth: 2)
                    .opacity(sendFlightContentOpacity)
                    .allowsHitTesting(false)
            }
        }
        .modifier(
            ChatBubbleOpenMoreGestureModifier(
                isSelectionMode: isSelectionMode,
                onToggleSelection: onToggleSelection,
                // 含图片的混合行也由图片原生菜单接管长按，避免与预览按钮竞争。
                onOpenMore: hasOnlyFiles && (message.imageFileNames?.isEmpty ?? true) ? openMoreAction : nil
            )
        )
        .fullScreenCover(item: $imagePreview, onDismiss: {
            refreshChatBubbleLocalPresentationBlocker()
        }) { payload in
            ChatAttachmentImagePreview(payload: payload)
                .modifier(ChatAttachmentImagePreviewTransition(
                    sourceID: payload.fileName,
                    namespace: imagePreviewNamespace
                ))
        }
        .sheet(item: $filePreview, onDismiss: {
            refreshChatBubbleLocalPresentationBlocker()
        }) { payload in
            ChatFileAttachmentPreviewSheet(payload: payload)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $selectedToolCallDetailSheetItem, onDismiss: {
            refreshChatBubbleLocalPresentationBlocker()
        }) { item in
            toolCallDetailSheet(for: item)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .onAppear {
            refreshChatBubbleLocalPresentationBlocker()
            autoPresentPendingToolCallIfNeeded()
        }
        .environment(\.inlineHTMLMessageIdentity, InlineHTMLMessageIdentity(
            messageID: message.id, versionIndex: message.getCurrentVersionIndex()
        ))
        .environment(\.thinkingSweepUsesRainbow, messageState.message.usesRainbowThinkingSweep)
        .environment(\.etTextFontSnapshot, messageState.textFontSnapshot)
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
        .onChange(
            of: showsStreamingIndicators || isStaticMarkdownHandoffInProgress,
            initial: true
        ) { _, preservesStreamingLayout in
            guard preservesStreamingLayout else { return }
            messageState.retainStreamingAssistantWidth()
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
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .disabled(onOpenSourceConversation == nil)
        }
    }

    /// 布局变化只重建渲染内容；发送的开始与结束不能改变内容身份或拆除其外的承载层。
    var bubbleContentLayoutIdentity: ChatBubbleLayoutIdentity {
        ChatBubbleLayoutIdentity(
            messageID: messageState.id,
            structuralRevision: messageState.layoutRevision,
            layoutRecoveryRevision: layoutRecoveryRevision,
            isStreaming: showsStreamingIndicators,
            isStaticMarkdownHandoffInProgress: isStaticMarkdownHandoffInProgress,
            hasPreparedMarkdown: preparedMarkdownPayload != nil,
            hasPreparedReasoningMarkdown: preparedReasoningMarkdownPayload != nil,
            usesNoBubbleStyle: usesNoBubbleStyle,
            contentRenderer: ChatBubbleRendererIdentity.resolved(
                hasContent: !message.content.isEmpty,
                enableMarkdown: enableMarkdown,
                isStreaming: showsStreamingIndicators,
                isAwaitingStaticHandoff: messageState.streamingMarkdownState
                    .isAwaitingStaticHandoff(channel: .content),
                hasPreparedMarkdown: preparedMarkdownPayload != nil,
                usesWebRenderer: enableAdvancedRenderer && preparedMarkdownPayload?.containsMermaidContent == true,
                hasRoleplayHTML: messageState.roleplayHTML?.containsHTML == true
            ),
            reasoningRenderer: ChatBubbleRendererIdentity.resolved(
                hasContent: !(message.reasoningContent?.isEmpty ?? true),
                enableMarkdown: enableMarkdown,
                isStreaming: showsStreamingIndicators,
                isAwaitingStaticHandoff: messageState.streamingMarkdownState
                    .isAwaitingStaticHandoff(channel: .reasoning),
                hasPreparedMarkdown: preparedReasoningMarkdownPayload != nil,
                usesWebRenderer: enableAdvancedRenderer && preparedReasoningMarkdownPayload?.containsMermaidContent == true
            ),
            layoutWidthBucket: ChatBubbleLayoutIdentity.widthBucket(for: layoutWidth)
        )
    }

}
