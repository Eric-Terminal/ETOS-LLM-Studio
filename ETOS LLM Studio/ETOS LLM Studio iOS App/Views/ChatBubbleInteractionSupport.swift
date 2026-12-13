// ============================================================================
// ChatBubbleInteractionSupport.swift
// ============================================================================
// ETOS LLM Studio
//
// 本文件收纳聊天气泡中的工具交互、详情面板、附件与音频辅助逻辑。
// ============================================================================

import Foundation
import SwiftUI
import ETOSCore
import UIKit

extension ChatBubble {
    // MARK: - Content

    @ViewBuilder
    var separatedToolCallBubbleStack: some View {
        let toolCalls = message.toolCalls ?? []
        let hasMainBubble = hasMainContentWhenToolCallsSeparated
        let totalBubbleCount = toolCalls.count + (hasMainBubble ? 1 : 0)

        VStack(alignment: .leading, spacing: 0) {
            if hasMainBubble {
                connectedToolBubbleContainer(isFirst: true, isLast: totalBubbleCount == 1) {
                    textContentStack(includeToolCalls: false)
                }
            }

            ForEach(Array(toolCalls.enumerated()), id: \.element.id) { offset, call in
                let position = (hasMainBubble ? 1 : 0) + offset
                let isFirst = position == 0
                let isLast = position == (totalBubbleCount - 1)

                connectedToolBubbleContainer(isFirst: isFirst, isLast: isLast) {
                    toolCallBubbleContent(for: call)
                }
            }
        }
    }

    @ViewBuilder
    func textContentStack(includeToolCalls: Bool) -> some View {
        if includeToolCalls, let merged = messageState.mergedProcess {
            mergedTextContentStack(merged)
        } else {
            legacyTextContentStack(includeToolCalls: includeToolCalls)
        }
    }

    @ViewBuilder
    private func mergedTextContentStack(_ merged: ChatHostMergedProcessPresentation) -> some View {
        let inlineCards = messageState.toolResults.inlineCards
        if let leadingGroup = merged.leadingGroup {
            mergedProcessGroupView(leadingGroup)
        }

        ForEach(inlineCards) { card in
            ToolWidgetRendererCard(payload: card.payload)
        }

        if let standaloneShowWidgetPayload {
            ToolWidgetRendererCard(payload: standaloneShowWidgetPayload)
        } else if !message.content.isEmpty, message.role != .tool || (message.toolCalls?.isEmpty ?? true) {
            Group {
                if let audioFileName = message.audioFileName {
                    audioPlayerView(fileName: audioFileName)
                } else {
                    renderContent(message.content)
                        .etFont(.body, sampleText: message.content)
                        .foregroundStyle(textForegroundColor)
                        .textSelection(.enabled)
                }
            }
            .modifier(
                ChatBubbleOpenMoreGestureModifier(
                    isSelectionMode: false,
                    onToggleSelection: {},
                    onOpenMore: isSelectionMode ? nil : openMoreAction
                )
            )
        } else if message.role == .assistant,
                  merged.allGroups.isEmpty,
                  inlineCards.isEmpty {
            Group {
                if shouldShimmerThinkingPlaceholder {
                    ShimmeringText(
                        text: message.requestRetryStatus?.thinkingText ?? NSLocalizedString("正在思考...", comment: ""),
                        font: .subheadline,
                        baseColor: resolvedSecondaryTextColor(default: Color.secondary, customOpacity: 0.75),
                        highlightColor: resolvedTextColor(default: Color.primary.opacity(0.85))
                    )
                    .monospacedDigit()
                } else {
                    Text(message.requestRetryStatus?.thinkingText ?? NSLocalizedString("正在思考...", comment: ""))
                        .etFont(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(resolvedSecondaryTextColor(default: Color.secondary, customOpacity: 0.75))
                }
            }
            .modifier(
                ChatBubbleOpenMoreGestureModifier(
                    isSelectionMode: false,
                    onToggleSelection: {},
                    onOpenMore: isSelectionMode ? nil : openMoreAction
                )
            )
        }

        if let retryStatus = message.requestRetryStatus,
           !message.content.isEmpty || !merged.allGroups.isEmpty {
            Text(retryStatus.thinkingText)
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }

        if let trailingGroup = merged.trailingGroup {
            mergedProcessGroupView(trailingGroup)
        }
    }

    private func mergedProcessGroupView(_ group: ChatMergedProcessGroup) -> some View {
        var reasoningMap = preparedReasoningByMessageID
        if let localPayload = preparedReasoningMarkdownPayload {
            reasoningMap[message.id] = localPayload
        }
        var titleMap = reasoningThinkingTitlesByMessageID
        if let localTitle = reasoningThinkingTitle {
            titleMap[message.id] = localTitle
        }
        return MergedProcessDisclosureView(
            group: group,
            hostMessageID: message.id,
            preparedReasoningByMessageID: reasoningMap,
            reasoningThinkingTitlesByMessageID: titleMap,
            isExpanded: Binding(
                get: { mergedProcessExpandedState(group.id) },
                set: { newValue in setMergedProcessExpanded(newValue, group.id) }
            ),
            isPreviewing: isMergedProcessAutoPreview(group.id),
            isOutgoing: isOutgoing,
            usesNoBubbleStyle: usesNoBubbleStyle,
            customTextColor: customTextColorOverride,
            customTextStyleColors: customTextStyleColors,
            previewMaxHeight: reasoningPreviewMaxHeight,
            enableMarkdown: enableMarkdown,
            enableAdvancedRenderer: enableAdvancedRenderer,
            enableMathRendering: enableMathRendering,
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
                    onOpenMore?(group.sourceTurns.last?.message ?? messageState.message)
                }
            },
            onLongPressStep: { stepMessage in
                if let onOpenTurnSelectionMore {
                    onOpenTurnSelectionMore(group.sourceTurns, stepMessage, false)
                } else {
                    onOpenMore?(stepMessage)
                }
            }
        )
    }

    @ViewBuilder
    private func legacyTextContentStack(includeToolCalls: Bool) -> some View {
        let toolCalls = message.toolCalls ?? []
        let reasoning = message.reasoningContent?.trimmingCharacters(in: .whitespacesAndNewlines)
        let canUseTimeline = shouldRenderReasoningToolTimeline && includeToolCalls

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
                ReasoningDisclosureView(
                    reasoning: reasoning,
                    preparedReasoningContent: preparedReasoningMarkdownPayload,
                    reasoningThinkingTitle: reasoningThinkingTitle,
                    isExpanded: $isReasoningExpanded,
                    isPreviewing: isReasoningAutoPreview,
                    suppressContentRender: shouldSuppressReasoningContentRender,
                    isOutgoing: isOutgoing,
                    usesNoBubbleStyle: usesNoBubbleStyle,
                    isShimmering: shouldShimmerReasoningHeader,
                    customTextColor: customTextColorOverride,
                    customTextStyleColors: customTextStyleColors,
                    previewMaxHeight: reasoningPreviewMaxHeight,
                    enableMarkdown: enableMarkdown,
                    enableAdvancedRenderer: enableAdvancedRenderer,
                    enableMathRendering: enableMathRendering,
                    reasoningStartedAt: reasoningStartedAt,
                    reasoningCompletedAt: reasoningCompletedAt,
                    reasoningSummary: message.responseMetrics?.reasoningSummary,
                    streamingMarkdownState: messageState.streamingMarkdownState,
                    isStreaming: showsStreamingIndicators
                )
            }

            if includeToolCalls && shouldShowToolCallsBeforeContent {
                toolCallsSection
            }
        }

        if let standaloneShowWidgetPayload {
            ToolWidgetRendererCard(payload: standaloneShowWidgetPayload)
        } else if !message.content.isEmpty, message.role != .tool || (message.toolCalls?.isEmpty ?? true) {
            if let audioFileName = message.audioFileName {
                audioPlayerView(fileName: audioFileName)
            } else {
                renderContent(message.content)
                    .etFont(.body, sampleText: message.content)
                    .foregroundStyle(textForegroundColor)
                    .textSelection(.enabled)
            }
        } else if message.role == .assistant,
                  (message.reasoningContent ?? "").isEmpty,
                  (message.toolCalls ?? []).isEmpty {
            if shouldShimmerThinkingPlaceholder {
                ShimmeringText(
                    text: message.requestRetryStatus?.thinkingText ?? NSLocalizedString("正在思考...", comment: ""),
                    font: .subheadline,
                    baseColor: resolvedSecondaryTextColor(default: Color.secondary, customOpacity: 0.75),
                    highlightColor: resolvedTextColor(default: Color.primary.opacity(0.85))
                )
                .monospacedDigit()
            } else {
                Text(message.requestRetryStatus?.thinkingText ?? NSLocalizedString("正在思考...", comment: ""))
                    .etFont(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(resolvedSecondaryTextColor(default: Color.secondary, customOpacity: 0.75))
            }
        }

        if let retryStatus = message.requestRetryStatus,
           !message.content.isEmpty || !(message.reasoningContent ?? "").isEmpty || !(message.toolCalls ?? []).isEmpty {
            Text(retryStatus.thinkingText)
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }

        if canUseTimeline {
            if shouldShowToolCallsAfterContent {
                reasoningToolTimeline(reasoning: nil, toolCalls: toolCalls)
            }
        } else if includeToolCalls && shouldShowToolCallsAfterContent {
            toolCallsSection
        }
    }

    @ViewBuilder
    func reasoningToolTimeline(reasoning: String?, toolCalls: [InternalToolCall]) -> some View {
        let trimmedReasoning = reasoning?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasReasoning = !(trimmedReasoning ?? "").isEmpty
        let trimmedBodyContent = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasVisibleBodyContent = message.role != .tool
            && !trimmedBodyContent.isEmpty
            && !Self.imagePlaceholders.contains(trimmedBodyContent)
        let toolPresentations = timelineToolCallPresentations(for: toolCalls, hasReasoning: hasReasoning)
        let visibleToolStepCount = toolPresentations.filter { $0.stepIndex != nil }.count
        let shouldShowDoneStep = shouldShowTimelineDoneStep(
            hasReasoning: hasReasoning,
            hasVisibleBodyContent: hasVisibleBodyContent,
            isReasoningExpanded: isReasoningExpanded,
            toolPresentations: toolPresentations
        )
        let stepCount = (hasReasoning ? 1 : 0) + visibleToolStepCount + (shouldShowDoneStep ? 1 : 0)
        let doneStepIndex = stepCount - 1
        let usesCompactReasoningTimeline = hasReasoning && toolPresentations.isEmpty
        let timelineVerticalPadding: CGFloat = usesCompactReasoningTimeline ? 0 : 2
        let externalLineBridge = bubbleContentVerticalPadding + timelineVerticalPadding

        if stepCount > 0 || !toolPresentations.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                if let trimmedReasoning, hasReasoning {
                    AssistantTimelineStepShell(
                        iconName: "lightbulb",
                        iconColor: timelineAccentColor,
                        lineColor: timelineLineColor,
                        iconSize: 12,
                        iconFrameSize: 22,
                        iconColumnWidth: 24,
                        contentSpacing: 8,
                        iconTopPadding: 3,
                        contentVerticalPadding: 2,
                        lineTopY: 4,
                        lineBottomY: 20,
                        isFirst: !connectsTimelineFromPrevious,
                        isLast: stepCount == 1 && !connectsTimelineToNext,
                        extendsLineThroughContent: isReasoningExpanded || isReasoningAutoPreview,
                        lineTopExtension: connectsTimelineFromPrevious ? externalLineBridge : 0,
                        lineBottomExtension: stepCount == 1 && connectsTimelineToNext ? externalLineBridge : 0
                    ) {
                        TimelineReasoningStepView(
                            reasoning: trimmedReasoning,
                            preparedReasoningContent: preparedReasoningMarkdownPayload,
                            reasoningThinkingTitle: reasoningThinkingTitle,
                            isExpanded: $isReasoningExpanded,
                            isPreviewing: isReasoningAutoPreview,
                            suppressContentRender: shouldSuppressReasoningContentRender,
                            isShimmering: shouldShimmerReasoningHeader,
                            customTextColor: customTextColorOverride,
                            customTextStyleColors: customTextStyleColors,
                            previewMaxHeight: reasoningPreviewMaxHeight,
                            usesNoBubbleStyle: usesNoBubbleStyle,
                            enableMarkdown: enableMarkdown,
                            enableAdvancedRenderer: enableAdvancedRenderer,
                            enableMathRendering: enableMathRendering,
                            reasoningStartedAt: reasoningStartedAt,
                            reasoningCompletedAt: reasoningCompletedAt,
                            reasoningSummary: message.responseMetrics?.reasoningSummary,
                            streamingMarkdownState: messageState.streamingMarkdownState,
                            isStreaming: showsStreamingIndicators
                        )
                    }
                }

                ForEach(toolPresentations) { presentation in
                    if let payload = presentation.widgetPayload {
                        timelineWidgetContent(payload: payload)
                    } else if let stepIndex = presentation.stepIndex {
                        let status = toolCallStatus(for: presentation.call)
                        AssistantTimelineStepShell(
                            iconName: "wrench.and.screwdriver",
                            iconColor: status.accentColor,
                            lineColor: timelineLineColor,
                            isFirst: stepIndex == 0 && !connectsTimelineFromPrevious,
                            isLast: stepIndex == stepCount - 1 && !connectsTimelineToNext,
                            lineTopExtension: stepIndex == 0 && connectsTimelineFromPrevious ? externalLineBridge : 0,
                            lineBottomExtension: stepIndex == stepCount - 1 && connectsTimelineToNext ? externalLineBridge : 0
                        ) {
                            timelineToolCallRow(for: presentation.call, status: status)
                        }
                    }
                }

                if shouldShowDoneStep {
                    AssistantTimelineStepShell(
                        iconName: "checkmark.circle",
                        iconColor: timelineDoneColor,
                        lineColor: timelineLineColor,
                        isFirst: doneStepIndex == 0 && !connectsTimelineFromPrevious,
                        isLast: !connectsTimelineToNext,
                        lineTopExtension: doneStepIndex == 0 && connectsTimelineFromPrevious ? externalLineBridge : 0,
                        lineBottomExtension: connectsTimelineToNext ? externalLineBridge : 0
                    ) {
                        Text(NSLocalizedString("Done", comment: "Assistant timeline done step"))
                            .etFont(.subheadline.weight(.semibold))
                            .foregroundStyle(timelineDoneColor)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(.vertical, timelineVerticalPadding)
        }
    }

    private func shouldShowTimelineDoneStep(
        hasReasoning: Bool,
        hasVisibleBodyContent: Bool,
        isReasoningExpanded: Bool,
        toolPresentations: [TimelineToolCallPresentation]
    ) -> Bool {
        guard hasReasoning,
              hasVisibleBodyContent,
              isReasoningExpanded,
              reasoningCompletedAt != nil else {
            return false
        }
        return toolPresentations.allSatisfy { presentation in
            guard presentation.stepIndex != nil else { return true }
            let status = toolCallStatus(for: presentation.call)
            return status != .pendingApproval && status != .running
        }
    }
    private struct TimelineToolCallPresentation: Identifiable {
        let call: InternalToolCall
        let widgetPayload: ToolWidgetPayload?
        let stepIndex: Int?

        var id: String {
            call.id
        }
    }

    private func timelineToolCallPresentations(
        for toolCalls: [InternalToolCall],
        hasReasoning: Bool
    ) -> [TimelineToolCallPresentation] {
        var nextStepIndex = hasReasoning ? 1 : 0
        return toolCalls.map { call in
            if let payload = showWidgetPayload(for: call) {
                return TimelineToolCallPresentation(call: call, widgetPayload: payload, stepIndex: nil)
            }
            let stepIndex = nextStepIndex
            nextStepIndex += 1
            return TimelineToolCallPresentation(call: call, widgetPayload: nil, stepIndex: stepIndex)
        }
    }

    private var timelineAccentColor: Color {
        customTextColorOverride?.opacity(0.9) ?? (usesNoBubbleStyle ? Color.primary.opacity(0.82) : Color.secondary)
    }

    private var timelineLineColor: Color {
        customTextColorOverride?.opacity(0.28) ?? Color.secondary.opacity(0.34)
    }

    private var timelineDoneColor: Color {
        customTextColorOverride?.opacity(0.86) ?? Color.secondary
    }

    @ViewBuilder
    private func timelineToolCallRow(for call: InternalToolCall, status: ToolCallBubbleStatus) -> some View {
        let label = toolDisplayLabel(for: messageState.effectiveToolName(for: call))
        Button {
            showRawToolResultInDetailSheet = false
            selectedToolCallDetailSheetItem = ToolCallDetailSheetItem(
                messageID: message.id,
                toolCallID: call.id,
                fallbackToolCall: call
            )
        } label: {
            TimelineToolCallStepContent(
                label: label,
                displayTitle: messageState.toolCallDisplayTitle(for: call.id, isEnabled: mcpManager.toolCallTitleEnabled),
                statusTitle: status.title,
                statusIconName: status.iconName,
                statusColor: status.accentColor,
                showPendingGuidance: shouldShowPendingGuidance(for: call),
                customTextColor: customTextColorOverride
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func timelineWidgetContent(payload: ToolWidgetPayload) -> some View {
        ToolWidgetRendererCard(payload: payload)
            .padding(.vertical, 4)
    }

    @ViewBuilder
    private var toolCallsSection: some View {
        if let toolCalls = message.toolCalls,
           !toolCalls.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(toolCalls, id: \.id) { call in
                    toolCallBubbleContent(for: call)
                }
            }
        }
    }

    @ViewBuilder
    private func toolCallBubbleContent(for call: InternalToolCall) -> some View {
        if let payload = showWidgetPayload(for: call) {
            ToolWidgetRendererCard(payload: payload)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                toolCallSummaryRow(for: call)
                ConversationToolRuntimeCard(
                    toolCall: call,
                    onOpenConversation: onOpenConversation
                )
            }
        }
    }

    func resolvedToolResultText(for call: InternalToolCall) -> String {
        let fallback = message.role == .tool ? message.content : ""
        return (call.result ?? fallback).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func isPendingToolResult(for call: InternalToolCall) -> Bool {
        if showWidgetPayload(for: call) != nil {
            return false
        }
        return hasPendingToolResults && resolvedToolResultText(for: call).isEmpty
    }

    func shouldShowToolResult(for call: InternalToolCall) -> Bool {
        if showWidgetPayload(for: call) != nil {
            return false
        }
        return !resolvedToolResultText(for: call).isEmpty || isPendingToolResult(for: call)
    }

    func activeToolPermissionRequest(for call: InternalToolCall) -> ToolPermissionRequest? {
        guard message.role != .user,
              let request = toolPermissionCenter.activeRequest else {
            return nil
        }
        if let sourceSessionID = request.sourceSessionID,
           sourceSessionID != roleplaySessionID {
            return nil
        }
        if let toolCallID = request.toolCallID {
            return call.id == toolCallID ? request : nil
        }
        let trimmedArgs = request.arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        let callArgs = call.arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        let isMatch = call.toolName == request.toolName && callArgs == trimmedArgs
        return isMatch ? request : nil
    }

    func pendingToolCallPresentationID(_ toolCallID: String) -> String {
        "\(message.id.uuidString)#\(toolCallID)"
    }

    var toolCallAutoPresentationSignature: String {
        let allCalls = (message.toolCalls ?? []) + (messageState.mergedProcess?.allMergedToolCalls ?? [])
        let callIDs = allCalls.map(\.id).joined(separator: "|")
        let activeRequestID = toolPermissionCenter.activeRequest?.id.uuidString ?? ""
        return "\(message.id.uuidString)#\(callIDs)#\(activeRequestID)"
    }

    var chatBubbleLocalPresentationBlockerID: String {
        "ios.chat.bubble-presentation.\(messageState.message.id.uuidString)"
    }

    var hasChatBubbleLocalPresentation: Bool {
        imagePreview != nil || filePreview != nil || selectedToolCallDetailSheetItem != nil
    }

    func setChatBubbleLocalPresentationBlocked(_ blocked: Bool) {
        toolPermissionCenter.setAutoPresentationBlocked(blocked, reason: chatBubbleLocalPresentationBlockerID)
    }

    func refreshChatBubbleLocalPresentationBlocker() {
        setChatBubbleLocalPresentationBlocked(hasChatBubbleLocalPresentation)
    }

    func autoPresentPendingToolCallIfNeeded() {
        guard toolPermissionCenter.canAutoPresentRequestDetails else { return }
        guard selectedToolCallDetailSheetItem == nil else { return }
        guard let pendingCall = pendingToolCallForAutoPresentation else { return }
        markPendingToolCallAutoOpened(pendingToolCallPresentationID(pendingCall.id))
        showRawToolResultInDetailSheet = false
        selectedToolCallDetailSheetItem = ToolCallDetailSheetItem(
            messageID: message.id,
            toolCallID: pendingCall.id,
            fallbackToolCall: pendingCall
        )
    }

    func resolvedToolCall(for item: ToolCallDetailSheetItem) -> InternalToolCall {
        messageState.resolvedToolCall(
            id: item.toolCallID,
            messageID: item.messageID,
            fallback: item.fallbackToolCall
        )
    }

    func toolDisplayLabel(for toolName: String) -> String {
        Self.resolvedToolDisplayLabel(for: toolName)
    }

    static func resolvedToolDisplayLabel(for toolName: String) -> String {
        if toolName == "save_memory" {
            return NSLocalizedString("添加记忆", comment: "Tool label for saving memory.")
        }
        if toolName == "inspect_tools" {
            return NSLocalizedString("Inspect tools", comment: "Tool label for inspecting on-demand tools.")
        }
        if toolName == "call_tool" {
            return NSLocalizedString("On-demand tool", comment: "Fallback label for calling an on-demand tool.")
        }
        if let label = MCPManager.shared.displayLabel(for: toolName) {
            return label
        }
        if let label = ShortcutToolManager.shared.displayLabel(for: toolName) {
            return label
        }
        if let label = SkillManager.shared.displayLabel(for: toolName) {
            return label
        }
        if let label = AppToolManager.shared.displayLabel(for: toolName) {
            return label
        }
        return toolName
    }

    func toolCallStatus(for call: InternalToolCall) -> ToolCallBubbleStatus {
        if activeToolPermissionRequest(for: call) != nil {
            return .pendingApproval
        }
        let resolvedResult = resolvedToolResultText(for: call)
        if resolvedResult.isEmpty {
            return .running
        }
        if call.wasRejected {
            return .rejected
        }
        if call.executionFailed {
            return .failed
        }
        return .finished
    }

    func shouldShowPendingGuidance(for call: InternalToolCall) -> Bool {
        activeToolPermissionRequest(for: call) != nil
    }

    @ViewBuilder
    func toolCallSummaryRow(for call: InternalToolCall) -> some View {
        let label = messageState.toolCallDisplayTitle(for: call.id, isEnabled: mcpManager.toolCallTitleEnabled)
            ?? toolDisplayLabel(for: messageState.effectiveToolName(for: call))
        let status = toolCallStatus(for: call)
        Button {
            showRawToolResultInDetailSheet = false
            selectedToolCallDetailSheetItem = ToolCallDetailSheetItem(
                messageID: message.id,
                toolCallID: call.id,
                fallbackToolCall: call
            )
        } label: {
            ToolCallSummaryBubbleRow(
                label: label,
                statusTitle: status.title,
                statusIconName: status.iconName,
                statusColor: status.accentColor,
                showPendingGuidance: shouldShowPendingGuidance(for: call),
                isOutgoing: isOutgoing,
                customTextColor: customTextColorOverride
            )
        }
        .buttonStyle(.plain)
    }

}
