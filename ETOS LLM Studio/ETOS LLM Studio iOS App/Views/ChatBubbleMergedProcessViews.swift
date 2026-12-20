// ============================================================================
// ChatBubbleMergedProcessViews.swift
// ============================================================================
// ETOS LLM Studio
//
// iOS 聊天气泡中的「跨轮思考与工具过程合并框」组件：
// - 默认折叠为单行摘要，流式期间支持单行动态状态与定高自动滚动预览；
// - 原地展开后按真实发生顺序穿插渲染多轮思考与紧凑单行工具条目；
// - 折叠条与展开后的单个步骤分别支持长按触发多轮次或指定轮次操作面板。
// ============================================================================

import Foundation
import SwiftUI
import ETOSCore

struct MergedProcessDisclosureView: View {
    let group: ChatMergedProcessGroup
    let hostMessageID: UUID
    let preparedReasoningByMessageID: [UUID: ETPreparedMarkdownRenderPayload]
    let reasoningThinkingTitlesByMessageID: [UUID: String]
    @Binding var isExpanded: Bool
    let isPreviewing: Bool
    let isOutgoing: Bool
    let usesNoBubbleStyle: Bool
    let customTextColor: Color?
    let customTextStyleColors: ChatAppearanceTextStyleColors
    let previewMaxHeight: CGFloat
    let enableMarkdown: Bool
    let enableAdvancedRenderer: Bool
    let enableMathRendering: Bool
    let streamingMarkdownState: ETStreamingMarkdownRenderState?
    let isHostActivelyStreaming: Bool
    let isSelectionMode: Bool
    let resolveToolDisplayTitle: (InternalToolCall) -> String?
    let resolveToolLabel: (InternalToolCall) -> String
    let resolveToolStatus: (InternalToolCall) -> ChatBubble.ToolCallBubbleStatus
    let hasPendingApprovalForCall: (InternalToolCall) -> Bool
    let onSelectToolCall: (ChatProcessTraceStep, InternalToolCall) -> Void
    let onOpenConversation: ((UUID) -> Void)?
    let onLongPressCollapsedGroup: (() -> Void)?
    let onLongPressStep: ((ChatMessage) -> Void)?

    private var isFullyExpanded: Bool {
        isExpanded && !isPreviewing
    }

    private var shouldShowContent: Bool {
        isExpanded || isPreviewing
    }

    private var baseColor: Color {
        if let customTextColor {
            return customTextColor.opacity(0.9)
        }
        if usesNoBubbleStyle {
            return .secondary
        }
        return isOutgoing ? Color.white.opacity(0.9) : .secondary
    }

    private var highlightColor: Color {
        if let customTextColor {
            return customTextColor.opacity(0.95)
        }
        if usesNoBubbleStyle {
            return .primary.opacity(0.86)
        }
        return isOutgoing ? .white : .primary.opacity(0.86)
    }

    private var contentTextColor: Color {
        if let customTextColor {
            return customTextColor.opacity(0.82)
        }
        if usesNoBubbleStyle {
            return .secondary
        }
        return isOutgoing ? Color.white.opacity(0.85) : .secondary
    }

    private var timelineLineColor: Color {
        customTextColor?.opacity(0.26) ?? Color.secondary.opacity(0.3)
    }

    private var pendingApprovalStep: (step: ChatProcessTraceStep, call: InternalToolCall)? {
        for step in group.steps {
            if case .toolCall(let call) = step.kind, hasPendingApprovalForCall(call) {
                return (step, call)
            }
        }
        return nil
    }

    private var headerIconName: String {
        if pendingApprovalStep != nil {
            return "exclamationmark.shield.fill"
        }
        if group.hasReasoningSteps || (!group.hasToolCallSteps && group.isActivelyRunning) {
            return "brain.head.profile"
        }
        return "wrench.and.screwdriver"
    }

    private var headerIconColor: Color {
        if pendingApprovalStep != nil {
            return .orange
        }
        if !group.isActivelyRunning && group.failedToolCallCount > 0 && !group.hasReasoningSteps {
            return .red
        }
        return baseColor
    }

    private var activeToolTitle: String? {
        if let pending = pendingApprovalStep?.call {
            return resolveToolDisplayTitle(pending) ?? resolveToolLabel(pending)
        }
        guard let running = group.activeRunningToolCall else { return nil }
        return resolveToolDisplayTitle(running) ?? resolveToolLabel(running)
    }

    private var latestLiveThinkingTitle: String? {
        for step in group.steps.reversed() {
            guard case .reasoning = step.kind else { continue }
            if let title = reasoningThinkingTitlesByMessageID[step.sourceMessage.id]
                ?? preparedReasoningByMessageID[step.sourceMessage.id]?.thinkingTitle,
               !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return title.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return nil
    }

    private var previewContentSignature: String {
        var parts: [String] = ["\(group.steps.count)"]
        if let last = group.steps.last {
            switch last.kind {
            case .reasoning(let text, _, _, _, _, _):
                parts.append("\(last.id)#\(text.count)")
            case .toolCall(let call):
                parts.append("\(last.id)#\(call.result?.count ?? -1)")
            }
        }
        return parts.joined(separator: "|")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerRow

            if !shouldShowContent, let pending = pendingApprovalStep {
                let status = resolveToolStatus(pending.call)
                mergedToolCallRow(
                    step: pending.step,
                    call: pending.call,
                    status: status
                )
                .padding(.top, 6)
            }

            if shouldShowContent {
                ReasoningPreviewContent(
                    isPreviewing: isPreviewing,
                    maxHeight: previewMaxHeight,
                    contentID: previewContentSignature
                ) {
                    stepsTimelineContent
                        .padding(.top, 8)
                }
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.easeInOut(duration: 0.2), value: isFullyExpanded)
        .animation(.easeInOut(duration: 0.2), value: isPreviewing)
    }

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 6) {
            Image(systemName: headerIconName)
                .etFont(.system(size: 12, weight: .semibold))
                .foregroundStyle(headerIconColor)

            headerTitleView
                .layoutPriority(1)

            Spacer(minLength: 4)

            Image(systemName: "chevron.right")
                .etFont(.system(size: 12, weight: .semibold))
                .rotationEffect(.degrees(isFullyExpanded ? 90 : 0))
                .foregroundStyle(baseColor)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture {
            guard !isSelectionMode else { return }
            if isPreviewing {
                isExpanded = true
            } else {
                isExpanded.toggle()
            }
        }
        .onLongPressGesture(minimumDuration: 0.45) {
            guard !isSelectionMode else { return }
            onLongPressCollapsedGroup?()
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: Text(NSLocalizedString("消息操作", comment: ""))) {
            onLongPressCollapsedGroup?()
        }
    }

    @ViewBuilder
    private var headerTitleView: some View {
        if let activeStart = group.activeReasoningReferenceStart, group.isActivelyRunning {
            TimelineView(.periodic(from: activeStart, by: 1)) { context in
                headerTitleLabel(title: resolvedTitle(referenceDate: context.date))
            }
        } else {
            headerTitleLabel(title: resolvedTitle(referenceDate: Date()))
        }
    }

    @ViewBuilder
    private func headerTitleLabel(title: String) -> some View {
        if group.isActivelyRunning || pendingApprovalStep != nil {
            ShimmeringText(
                text: title,
                font: .subheadline.weight(.medium),
                baseColor: pendingApprovalStep != nil ? .orange.opacity(0.82) : baseColor,
                highlightColor: pendingApprovalStep != nil ? .orange : highlightColor
            )
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text(title)
                .etFont(.subheadline.weight(.medium))
                .foregroundStyle(baseColor)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func resolvedTitle(referenceDate: Date) -> String {
        ChatMergedProcessSupport.headerTitle(
            for: group,
            referenceDate: referenceDate,
            liveThinkingTitle: group.isActivelyRunning ? latestLiveThinkingTitle : nil,
            activeToolTitle: activeToolTitle,
            hasPendingApproval: pendingApprovalStep != nil
        )
    }

    @ViewBuilder
    private var stepsTimelineContent: some View {
        let total = group.steps.count
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(group.steps.enumerated()), id: \.element.id) { index, step in
                let isFirst = index == 0
                let isLast = index == total - 1
                let previousIsReasoning: Bool = {
                    guard index > 0 else { return false }
                    if case .reasoning = group.steps[index - 1].kind { return true }
                    return false
                }()
                switch step.kind {
                case .reasoning(let text, _, let completedAt, _, _, let stepStreaming):
                    AssistantTimelineStepShell(
                        iconName: "lightbulb",
                        iconColor: baseColor,
                        lineColor: timelineLineColor,
                        iconSize: 11,
                        iconFrameSize: 20,
                        iconColumnWidth: 22,
                        contentSpacing: 7,
                        iconTopPadding: 3,
                        contentVerticalPadding: 4,
                        lineTopY: 4,
                        lineBottomY: 19,
                        isFirst: isFirst,
                        isLast: isLast,
                        extendsLineThroughContent: !isLast,
                        showsIcon: !previousIsReasoning
                    ) {
                        reasoningStepContent(
                            step: step,
                            text: text,
                            isStreamingStep: stepStreaming
                                && step.sourceMessage.id == hostMessageID
                                && isHostActivelyStreaming
                                && completedAt == nil
                        )
                    }

                case .toolCall(let call):
                    let status = resolveToolStatus(call)
                    AssistantTimelineStepShell(
                        iconName: "wrench.and.screwdriver",
                        iconColor: status.accentColor,
                        lineColor: timelineLineColor,
                        iconSize: 11,
                        iconFrameSize: 20,
                        iconColumnWidth: 22,
                        contentSpacing: 7,
                        iconTopPadding: 4,
                        contentVerticalPadding: 4,
                        lineTopY: 5,
                        lineBottomY: 19,
                        isFirst: isFirst,
                        isLast: isLast,
                        extendsLineThroughContent: false
                    ) {
                        VStack(alignment: .leading, spacing: 4) {
                            mergedToolCallRow(step: step, call: call, status: status)
                            ConversationToolRuntimeCard(
                                toolCall: call,
                                onOpenConversation: onOpenConversation
                            )
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func reasoningStepContent(
        step: ChatProcessTraceStep,
        text: String,
        isStreamingStep: Bool
    ) -> some View {
        let suppressMarkdown = ChatReasoningRenderPolicy.shouldSuppressReasoningContentRender(
            message: step.sourceMessage,
            isStreaming: isStreamingStep
        )
        ReasoningMarkdownContentView(
            reasoning: text,
            preparedReasoningContent: preparedReasoningByMessageID[step.sourceMessage.id],
            enableMarkdown: enableMarkdown && !suppressMarkdown,
            enableAdvancedRenderer: enableAdvancedRenderer,
            enableMathRendering: enableMathRendering,
            isOutgoing: isOutgoing,
            textColor: contentTextColor,
            customTextStyleColors: customTextStyleColors,
            font: .subheadline,
            streamingMarkdownState: step.sourceMessage.id == hostMessageID ? streamingMarkdownState : nil,
            isStreaming: isStreamingStep
        )
        .contentShape(Rectangle())
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.45)
                .onEnded { _ in
                    guard !isSelectionMode else { return }
                    onLongPressStep?(step.sourceMessage)
                }
        )
        .accessibilityAction(named: Text(NSLocalizedString("消息操作", comment: ""))) {
            onLongPressStep?(step.sourceMessage)
        }
    }

    private func mergedToolCallRow(
        step: ChatProcessTraceStep,
        call: InternalToolCall,
        status: ChatBubble.ToolCallBubbleStatus
    ) -> some View {
        let label = resolveToolLabel(call)
        let displayTitle = resolveToolDisplayTitle(call)
        let titleText = displayTitle ?? String(
            format: NSLocalizedString("%@：%@", comment: ""),
            NSLocalizedString("调用工具", comment: "Tool call timeline title"),
            label
        )
        let pendingGuidance = hasPendingApprovalForCall(call)

        return HStack(alignment: .center, spacing: 6) {
            if pendingGuidance {
                ToolCallPendingGuidanceLabel(text: titleText, color: highlightColor)
            } else {
                Text(titleText)
                    .etFont(.subheadline.weight(.medium))
                    .foregroundStyle(highlightColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 4)

            HStack(spacing: 4) {
                Image(systemName: status.iconName)
                    .etFont(.system(size: 10, weight: .semibold))
                    .foregroundStyle(status.accentColor)
                if status != .finished {
                    Text(status.title)
                        .etFont(.caption2)
                        .foregroundStyle(contentTextColor)
                        .lineLimit(1)
                }
                Image(systemName: "chevron.right")
                    .etFont(.caption2.weight(.semibold))
                    .foregroundStyle(contentTextColor)
            }
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture {
            guard !isSelectionMode else { return }
            onSelectToolCall(step, call)
        }
        .onLongPressGesture(minimumDuration: 0.45) {
            guard !isSelectionMode else { return }
            onLongPressStep?(step.sourceMessage)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: Text(NSLocalizedString("消息操作", comment: ""))) {
            onLongPressStep?(step.sourceMessage)
        }
    }
}
