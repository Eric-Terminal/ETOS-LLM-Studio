// ============================================================================
// WatchMessageRowView.swift
// ============================================================================
// ETOS LLM Studio
//
// 本文件负责 watchOS 聊天气泡行的渲染、滑动操作与权限状态判断。
// ============================================================================

import SwiftUI
import WatchKit
import ETOSCore

struct WatchMessageRowView: View {
    @ObservedObject var viewModel: ChatViewModel
    @ObservedObject var toolPermissionCenter: ToolPermissionCenter
    @ObservedObject private var appConfig = AppConfigStore.shared

    let state: ChatMessageRenderState
    let mergeWithPrevious: Bool
    let mergeWithNext: Bool
    let messageActionBarContinuesToNext: Bool
    let connectsTimelineFromPrevious: Bool
    let connectsTimelineToNext: Bool
    let isLiquidGlassEnabled: Bool
    let canRetry: Bool
    let isSelectionMode: Bool
    let isSelected: Bool
    let onToggleSelection: () -> Void
    let onOpenMore: () -> Void
    let onOpenTurnSelectionMore: (([ChatProcessSourceTurn], ChatMessage, Bool) -> Void)?
    let onOpenFullContent: (ChatMessage) -> Void

    private var message: ChatMessage {
        state.message
    }

    private var isReasoningExpandedBinding: Binding<Bool> {
        Binding(
            get: { viewModel.reasoningExpandedState[message.id, default: false] },
            set: { viewModel.setReasoningExpanded($0, for: message.id) }
        )
    }

    private var isToolCallsExpandedBinding: Binding<Bool> {
        Binding(
            get: { viewModel.toolCallsExpandedState[message.id, default: false] },
            set: { viewModel.toolCallsExpandedState[message.id] = $0 }
        )
    }

    private var hasActivePermission: Bool {
        guard let request = toolPermissionCenter.activeRequest,
              request.sourceSessionID == nil || request.sourceSessionID == viewModel.currentSession?.id else {
            return false
        }
        let toolCalls = (message.toolCalls ?? []) + (state.mergedProcess?.allMergedToolCalls ?? [])
        guard !toolCalls.isEmpty else {
            return false
        }
        if let toolCallID = request.toolCallID {
            return toolCalls.contains(where: { $0.id == toolCallID })
        }
        let normalizedRequestArguments = request.arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        return toolCalls.contains { call in
            call.toolName == request.toolName
                && call.arguments.trimmingCharacters(in: .whitespacesAndNewlines) == normalizedRequestArguments
        }
    }

    private var responsiveReasoningPreviewMaxHeight: CGFloat {
        let screenHeight = max(1, WKInterfaceDevice.current().screenBounds.height)
        guard appConfig.enableResponsiveReasoningPreviewHeight else {
            let percent = appConfig.reasoningPreviewHeightPercent
            let safePercent = percent.isFinite ? max(0, percent) : 0
            return screenHeight * CGFloat(safePercent / 100)
        }
        let scaledHeight = screenHeight * 0.28
        return min(max(scaledHeight, 56), 72)
    }

    var body: some View {
        let bubble = ChatBubble(
            messageState: state,
            roleplaySessionID: viewModel.currentSession?.id,
            roleplayMessages: viewModel.allMessagesForSession,
            preparedMarkdownPayload: viewModel.preparedMarkdownByMessageID[message.id],
            preparedReasoningMarkdownPayload: viewModel.preparedReasoningMarkdownByMessageID[message.id],
            preparedReasoningByMessageID: viewModel.preparedReasoningMarkdownByMessageID,
            reasoningThinkingTitle: viewModel.reasoningThinkingTitleByMessageID[message.id],
            reasoningThinkingTitlesByMessageID: viewModel.reasoningThinkingTitleByMessageID,
            reasoningPreviewMaxHeight: responsiveReasoningPreviewMaxHeight,
            isReasoningExpanded: isReasoningExpandedBinding,
            isReasoningAutoPreview: viewModel.isAutoReasoningPreview(for: message.id),
            mergedProcessExpandedState: { groupID in
                viewModel.mergedProcessExpandedState[groupID, default: false]
            },
            setMergedProcessExpanded: { isExpanded, groupID in
                viewModel.setMergedProcessExpanded(isExpanded, for: groupID)
            },
            isMergedProcessAutoPreview: { groupID in
                viewModel.isAutoMergedProcessPreview(for: groupID)
            },
            isToolCallsExpanded: isToolCallsExpandedBinding,
            enableMarkdown: viewModel.enableMarkdown,
            enableBackground: viewModel.enableBackground,
            enableLiquidGlass: isLiquidGlassEnabled,
            enableNoBubbleUI: viewModel.enableNoBubbleUI,
            enableAdvancedRenderer: viewModel.enableAdvancedRenderer,
            enableExperimentalToolResultDisplay: true,
            enableMathRendering: viewModel.isMathRenderingEnabled(for: message.id),
            isCurrentResponse: viewModel.isSendingMessage
                && viewModel.latestAssistantMessageID == state.id,
            mergeWithPrevious: mergeWithPrevious,
            mergeWithNext: mergeWithNext,
            messageActionBarContinuesToNext: messageActionBarContinuesToNext,
            connectsTimelineFromPrevious: connectsTimelineFromPrevious,
            connectsTimelineToNext: connectsTimelineToNext,
            hasAutoOpenedPendingToolCall: { toolCallID in
                viewModel.hasAutoOpenedPendingToolCall(toolCallID)
            },
            markPendingToolCallAutoOpened: { toolCallID in
                viewModel.markPendingToolCallAutoOpened(toolCallID)
            },
            onCodeBlockHeaderTap: { content in
                viewModel.appendCodeBlockContentToInput(content)
            },
            responseAttemptVersionInfo: viewModel.responseAttemptVersionInfo(for: message),
            canRetry: canRetry,
            onRetry: {
                viewModel.retryMessage(message)
            },
            onCopy: {
                viewModel.applyToolInputDraftRequest(
                    AppToolInputDraftRequest(text: state.message.content, mode: .append)
                )
            },
            onSwitchToPreviousVersion: {
                viewModel.switchToPreviousVersion(of: message)
            },
            onSwitchToNextVersion: {
                viewModel.switchToNextVersion(of: message)
            },
            isSelectionMode: isSelectionMode,
            isSelected: isSelected,
            onToggleSelection: onToggleSelection,
            onOpenMore: hasActivePermission ? nil : onOpenMore,
            onOpenTurnSelectionMore: hasActivePermission ? nil : onOpenTurnSelectionMore,
            onOpenFullContent: hasActivePermission ? nil : onOpenFullContent,
            sourceConversationName: message.sourceSessionID.flatMap { sourceSessionID in
                viewModel.chatSessions.first(where: { $0.id == sourceSessionID })?.name
            },
            onOpenSourceConversation: message.sourceSessionID.map { sourceSessionID in
                { _ = viewModel.setCurrentSessionIfExists(sessionID: sourceSessionID) }
            },
            onOpenConversation: { sessionID in
                _ = viewModel.setCurrentSessionIfExists(sessionID: sessionID)
            },
            providers: viewModel.providers
        )
        .id(state.id)
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)

        if hasActivePermission || isSelectionMode {
            bubble
        } else {
            bubble.swipeActions(edge: .leading) {
                Button {
                    onOpenMore()
                } label: {
                    Label(NSLocalizedString("更多", comment: ""), systemImage: "ellipsis")
                }
                .tint(.gray)
            }
        }
    }
}
