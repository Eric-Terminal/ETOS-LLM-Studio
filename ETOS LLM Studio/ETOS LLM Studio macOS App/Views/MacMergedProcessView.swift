// ============================================================================
// MacMergedProcessView.swift
// ============================================================================
// ETOS LLM Studio (macOS)
//
// 桌面端「跨轮思考与工具过程合并框」组件：
// - 默认折叠为单行紧凑状态，流式阶段支持单行流光状态与定高自动滚动预览；
// - 原地展开后按真实顺序穿插展示多轮思考与可按需展开详情的单行工具条目；
// - 支持对合并框整体或内部单个步骤右键触发分轮次编辑、重试、分支与删除。
// ============================================================================

import AppKit
import ETOSCore
import SwiftUI

struct MacMergedProcessView: View {
    let presentation: MacMessagePresentation.MergedProcessGroup
    let viewportHeight: CGFloat
    let canModifyHistory: Bool
    let canRetryAnyMessage: Bool
    let onEditTurn: (ChatMessage) -> Void
    let onRetryTurn: (ChatMessage) -> Void
    let onBranchTurn: (ChatMessage, Bool) -> Void
    let onDeleteSingleTurn: (ChatMessage) -> Void
    let onDeleteAllTurns: ([ChatProcessSourceTurn]) -> Void

    @ObservedObject private var configuration = AppConfigStore.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var isExpanded = false
    @State private var userDidOverrideExpansion = false
    @State private var expandedToolIDs: Set<String> = []
    @State private var previewContentHeight: CGFloat = 0

    private var group: ChatMergedProcessGroup {
        presentation.group
    }

    private var shouldAutoPreview: Bool {
        configuration.enableAutoReasoningPreview
            && !userDidOverrideExpansion
            && group.isActivelyRunning
            && !group.hasFollowingVisibleContent
            && (group.hasReasoningSteps || group.hasToolCallSteps)
    }

    private var isShowingBody: Bool {
        isExpanded || shouldAutoPreview
    }

    private var previewHeight: CGFloat {
        let percent = configuration.reasoningPreviewHeightPercent
        let fraction = configuration.enableResponsiveReasoningPreviewHeight
            ? 0.28
            : min(100, max(1, percent)) / 100
        let limit = max(64, viewportHeight * fraction)
        if configuration.enableResponsiveReasoningPreviewHeight, previewContentHeight > 0 {
            return min(max(44, previewContentHeight), limit)
        }
        return limit
    }

    private var headerIconName: String {
        if group.hasReasoningSteps || (!group.hasToolCallSteps && group.isActivelyRunning) {
            return "brain.head.profile"
        }
        return "wrench.and.screwdriver"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            headerButton
                .contextMenu {
                    turnChoicesMenuContent(turns: group.sourceTurns)
                }

            if isShowingBody {
                if shouldAutoPreview && !isExpanded {
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 6) {
                                stepsList
                                Color.clear.frame(height: 1).id("mac-merged-preview-bottom")
                            }
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { previewContentHeight = $0 }
                        }
                        .frame(height: previewHeight)
                        .onAppear {
                            proxy.scrollTo("mac-merged-preview-bottom", anchor: .bottom)
                        }
                        .onChange(of: presentation.steps.count) { _, _ in
                            withAnimation(.easeOut(duration: 0.16)) {
                                proxy.scrollTo("mac-merged-preview-bottom", anchor: .bottom)
                            }
                        }
                    }
                } else {
                    stepsList
                }
            }
        }
        .onChange(of: shouldAutoPreview) { wasPreviewing, nowPreviewing in
            if wasPreviewing && !nowPreviewing && !userDidOverrideExpansion {
                isExpanded = false
            }
        }
    }

    private var headerButton: some View {
        Button {
            if shouldAutoPreview && !isExpanded {
                userDidOverrideExpansion = true
                isExpanded = true
            } else {
                userDidOverrideExpansion = true
                isExpanded.toggle()
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: (isExpanded && !shouldAutoPreview) ? "chevron.down" : "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 10)

                if group.isActivelyRunning && scenePhase == .active {
                    ThinkingSweepForeground(baseColor: .secondary, highlightColor: .primary.opacity(0.86)) {
                        headerLabelContent
                    }
                    .environment(\.thinkingSweepUsesRainbow, presentation.usesRainbow)
                } else {
                    headerLabelContent
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 4)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var headerLabelContent: some View {
        HStack(spacing: 6) {
            Image(systemName: headerIconName)
                .font(.callout)
            Text(
                ChatMergedProcessSupport.headerTitle(
                    for: group,
                    activeToolTitle: presentation.activeToolTitle
                )
            )
            .font(.callout)
            .lineLimit(1)
            .truncationMode(.tail)

            if let liveStart = group.activeReasoningReferenceStart,
               group.isActivelyRunning,
               presentation.activeToolTitle == nil,
               scenePhase == .active {
                Text(liveStart, style: .timer)
                    .font(.callout.monospacedDigit())
            }
        }
    }

    private var stepsList: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(presentation.steps.enumerated()), id: \.element.id) { index, step in
                let previousIsReasoning: Bool = {
                    guard index > 0 else { return false }
                    if case .reasoning = presentation.steps[index - 1].kind { return true }
                    return false
                }()
                HStack(alignment: .top, spacing: 8) {
                    stepLeadingIndicator(for: step, hidesRepeatedBulb: previousIsReasoning)
                        .frame(width: 16, alignment: .center)
                        .padding(.top, 2)

                    stepBody(for: step)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contextMenu {
                    singleTurnMenuItems(for: step.sourceMessage)
                }
            }
        }
        .padding(.leading, 6)
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(Color.secondary.opacity(0.22))
                .frame(width: 1.5)
                .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private func stepLeadingIndicator(
        for step: MacMessagePresentation.MergedProcessStep,
        hidesRepeatedBulb: Bool
    ) -> some View {
        switch step.kind {
        case .reasoning:
            if hidesRepeatedBulb {
                Color.clear.frame(height: 1)
            } else {
                Image(systemName: "lightbulb")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .tool(let call):
            Image(systemName: "wrench.and.screwdriver")
                .font(.caption)
                .foregroundStyle(call.isFailed ? .red : (call.isRunning ? .blue : .secondary))
        }
    }

    @ViewBuilder
    private func stepBody(for step: MacMessagePresentation.MergedProcessStep) -> some View {
        switch step.kind {
        case .reasoning(let text, let isStreaming):
            Group {
                if isStreaming {
                    Text(text.plain)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    MacMessageTextView(text: text, fallback: .secondary)
                        .font(.callout)
                }
            }
            .textSelection(.enabled)

        case .tool(let call):
            let toolExpanded = expandedToolIDs.contains(step.id)
            VStack(alignment: .leading, spacing: 4) {
                Button {
                    if toolExpanded {
                        expandedToolIDs.remove(step.id)
                    } else {
                        expandedToolIDs.insert(step.id)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(call.title)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.primary.opacity(0.86))
                            .lineLimit(1)
                            .truncationMode(.tail)

                        if call.isRunning {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: call.isFailed ? "xmark.circle.fill" : "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(call.isFailed ? .red : .green)
                        }

                        Spacer(minLength: 4)

                        Image(systemName: toolExpanded ? "chevron.down" : "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if toolExpanded {
                    VStack(alignment: .leading, spacing: 6) {
                        if !call.arguments.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text(NSLocalizedString("工具参数", comment: ""))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                            ETPagedTextContent(text: call.arguments) { page in
                                Text(page)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                        }
                        if let result = call.result, !result.isEmpty {
                            Text(NSLocalizedString("工具结果", comment: ""))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                            ETPagedTextContent(text: result) { page in
                                Text(page)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.secondary.opacity(0.08))
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func turnChoicesMenuContent(turns: [ChatProcessSourceTurn]) -> some View {
        if turns.count == 1, let single = turns.first {
            singleTurnMenuItems(for: single.message)
        } else if turns.count > 1 {
            ForEach(turns) { turn in
                Menu(turn.summaryTitle) {
                    singleTurnMenuItems(for: turn.message)
                }
            }
            Divider()
            Button(
                String(
                    format: NSLocalizedString("删除这 %d 个轮次", comment: ""),
                    turns.count
                ),
                role: .destructive
            ) {
                onDeleteAllTurns(turns)
            }
            .disabled(!canModifyHistory)
        }
    }

    @ViewBuilder
    private func singleTurnMenuItems(for turnMessage: ChatMessage) -> some View {
        Button(NSLocalizedString("编辑", comment: "")) {
            onEditTurn(turnMessage)
        }
        .disabled(!canModifyHistory)

        Button(NSLocalizedString("重新生成", comment: "")) {
            onRetryTurn(turnMessage)
        }
        .disabled(!canModifyHistory || !canRetryAnyMessage)

        Menu(NSLocalizedString("从此处创建分支", comment: "")) {
            Button(NSLocalizedString("仅复制消息历史", comment: "")) {
                onBranchTurn(turnMessage, false)
            }
            Button(NSLocalizedString("复制消息历史和提示词", comment: "")) {
                onBranchTurn(turnMessage, true)
            }
        }
        .disabled(!canModifyHistory)

        Divider()

        Button(NSLocalizedString("删除此轮步骤", comment: ""), role: .destructive) {
            onDeleteSingleTurn(turnMessage)
        }
        .disabled(!canModifyHistory)
    }
}
