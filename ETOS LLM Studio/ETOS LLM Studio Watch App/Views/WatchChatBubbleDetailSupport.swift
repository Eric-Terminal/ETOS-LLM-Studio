// ============================================================================
// WatchChatBubbleDetailSupport.swift
// ============================================================================
// ETOS LLM Studio
//
// 本文件收纳 watchOS 聊天气泡的工具调用状态、详情面板与操作辅助逻辑。
// ============================================================================

import Foundation
import ETOSCore
import SwiftUI

enum WatchToolCallTextPreviewConstants {
    nonisolated static let previewLimit = ChatTextPagination.maximumCharactersPerPage
}

func watchFormattedToolCallJSONOrRaw(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "{}" }

    // 手表端优先保证详情页打开速度，超长参数留到二级页按需查看。
    guard trimmed.count <= WatchToolCallTextPreviewConstants.previewLimit else {
        return trimmed
    }

    guard let data = trimmed.data(using: .utf8),
          let object = try? JSONSerialization.jsonObject(with: data),
          JSONSerialization.isValidJSONObject(object),
          let prettyData = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]),
          let prettyText = String(data: prettyData, encoding: .utf8) else {
        return trimmed
    }
    return prettyText
}

struct ToolCallDetailSheetItem: Identifiable, Equatable {
    let messageID: UUID
    let toolCallID: String
    let fallbackToolCall: InternalToolCall

    var id: String {
        "\(messageID.uuidString)-\(toolCallID)"
    }
}

enum ToolCallBubbleStatus: Equatable {
    case pendingApproval
    case running
    case finished
    case failed
    case rejected

    var title: String {
        switch self {
        case .pendingApproval:
            return NSLocalizedString("等待审批", comment: "")
        case .running:
            return NSLocalizedString("执行中", comment: "")
        case .finished:
            return NSLocalizedString("已完成", comment: "")
        case .failed:
            return NSLocalizedString("执行失败", comment: "Tool execution failed status")
        case .rejected:
            return NSLocalizedString("已拒绝", comment: "")
        }
    }

    var iconName: String {
        switch self {
        case .pendingApproval:
            return "hourglass"
        case .running:
            return "clock.arrow.trianglehead.counterclockwise.rotate.90"
        case .finished:
            return "checkmark.circle.fill"
        case .failed, .rejected:
            return "xmark.circle.fill"
        }
    }

    var accentColor: Color {
        switch self {
        case .pendingApproval:
            return .orange
        case .running:
            return .blue
        case .finished:
            return .green
        case .failed, .rejected:
            return .red
        }
    }
}

extension ChatBubble {
    func toolDisplayLabel(for toolName: String) -> String {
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

    func resolvedToolResultText(for call: InternalToolCall) -> String {
        let fallback = message.role == .tool ? message.content : ""
        return (call.result ?? fallback).trimmingCharacters(in: .whitespacesAndNewlines)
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

    var chatBubbleLocalPresentationBlockerID: String {
        "watch.chat.bubble-presentation.\(messageState.message.id.uuidString)"
    }

    var hasChatBubbleLocalPresentation: Bool {
        imagePreview != nil
            || filePreview != nil
            || selectedToolCallDetailSheetItem != nil
            || webHTMLPageItem != nil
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

    var toolCallAutoPresentationSignature: String {
        let allCalls = (message.toolCalls ?? []) + (messageState.mergedProcess?.allMergedToolCalls ?? [])
        let callIDs = allCalls.map(\.id).joined(separator: "|")
        let activeRequestID = toolPermissionCenter.activeRequest?.id.uuidString ?? ""
        return "\(message.id.uuidString)#\(callIDs)#\(activeRequestID)"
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
            WatchToolCallSummaryBubbleRow(
                label: label,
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
    func toolPermissionInlineView(
        request: ToolPermissionRequest,
        onDecision: @escaping (ToolPermissionDecision) -> Void
    ) -> some View {
        ToolPermissionBubble(
            request: request,
            enableBackground: enableBackground,
            enableLiquidGlass: enableLiquidGlass,
            onDecision: onDecision
        )
            .padding(.bottom, 5)
    }

    @ViewBuilder
    func toolCallDetailSheet(for item: ToolCallDetailSheetItem) -> some View {
        let call = resolvedToolCall(for: item)
        let displayName = messageState.toolCallDisplayTitle(for: call.id, isEnabled: mcpManager.toolCallTitleEnabled)
            ?? toolDisplayLabel(for: messageState.effectiveToolName(for: call))
        let status = toolCallStatus(for: call)
        let argumentText = watchFormattedToolCallJSONOrRaw(call.arguments)
        let resultText = resolvedToolResultText(for: call)
        let permissionRequest = activeToolPermissionRequest(for: call)
        let argumentSectionTitle = NSLocalizedString("工具参数", comment: "工具详情小节标题")

        NavigationStack {
            List {
                Section {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "wrench.and.screwdriver.fill")
                            .foregroundStyle(status.accentColor)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(displayName)
                                .etFont(.headline)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(status.title)
                                .etFont(.caption2)
                                .foregroundStyle(.secondary)
                            if let permissionRequest {
                                Text(NSLocalizedString("等待你的审批后继续执行。", comment: ""))
                                    .etFont(.caption2)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                if let reviewSummary = permissionRequest.autoReviewSummary {
                                    Text(reviewSummary)
                                        .etFont(.caption2)
                                        .foregroundStyle(permissionRequest.autoReviewRiskLevel == .high ? .red : .orange)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                }

                Section(argumentSectionTitle) {
                    WatchToolCallLongTextPreview(
                        title: argumentSectionTitle,
                        text: argumentText,
                        usesMonospacedFont: true
                    )
                }

                if permissionRequest == nil {
                    Section(NSLocalizedString("工具结果", comment: "工具详情小节标题")) {
                        toolResultSheetContent(
                            status: status,
                            resultText: resultText
                        )
                    }
                }

                if let permissionRequest {
                    Section(NSLocalizedString("审批操作", comment: "")) {
                        toolPermissionDecisionButton(
                            title: NSLocalizedString("允许一次", comment: ""),
                            systemImage: "checkmark.circle.fill",
                            tint: .green,
                            requestID: permissionRequest.id,
                            decision: .allowOnce
                        )
                        toolPermissionDecisionButton(
                            title: NSLocalizedString("拒绝", comment: ""),
                            systemImage: "xmark.circle.fill",
                            tint: .red,
                            role: .destructive,
                            requestID: permissionRequest.id,
                            decision: .deny
                        )
                        toolPermissionDecisionButton(
                            title: NSLocalizedString("补充提示", comment: ""),
                            systemImage: "text.badge.plus",
                            tint: .blue,
                            requestID: permissionRequest.id,
                            decision: .supplement
                        )
                        toolPermissionDecisionButton(
                            title: NSLocalizedString("保持允许", comment: ""),
                            systemImage: "checkmark.shield.fill",
                            tint: .teal,
                            requestID: permissionRequest.id,
                            decision: .allowForTool
                        )
                        toolPermissionDecisionButton(
                            title: NSLocalizedString("完全权限", comment: ""),
                            systemImage: "shield.fill",
                            tint: .purple,
                            requestID: permissionRequest.id,
                            decision: .allowAll
                        )
                    }

                    if toolPermissionCenter.isAutomationActive && !permissionRequest.forcePrompt {
                        Section(NSLocalizedString("自动批准", comment: "")) {
                            Toggle(
                                NSLocalizedString("允许该工具自动批准", comment: ""),
                                isOn: toolAutoApproveBinding(for: permissionRequest)
                            )

                            if let countdownText = toolPermissionCountdownText(for: permissionRequest) {
                                Label(countdownText, systemImage: "timer")
                                    .etFont(.caption2)
                                    .foregroundStyle(.secondary)
                            }

                            if toolPermissionCenter.isAutoApproveDisabled(for: permissionRequest.toolName) {
                                Text(NSLocalizedString("该工具已从自动批准名单中排除。", comment: ""))
                                    .etFont(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle(NSLocalizedString("调用工具", comment: ""))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(NSLocalizedString("关闭", comment: "")) {
                        selectedToolCallDetailSheetItem = nil
                    }
                }
            }
        }
    }

    @ViewBuilder
    func toolDetailSection<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(NSLocalizedString(title, comment: "工具详情小节标题"))
                .etFont(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            content()
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.06))
        )
    }

    @ViewBuilder
    private func toolResultSheetContent(
        status: ToolCallBubbleStatus,
        resultText: String
    ) -> some View {
        if resultText.isEmpty {
            Text(status == .pendingApproval ? NSLocalizedString("等待你的审批后继续执行。", comment: "") : NSLocalizedString("暂无返回结果。", comment: ""))
                .etFont(.caption2)
                .foregroundStyle(.secondary)
        } else if ChatTextPagination.requiresPaging(resultText) {
            WatchToolCallLongTextPreview(
                title: NSLocalizedString("工具结果", comment: "工具详情小节标题"),
                text: resultText,
                usesMonospacedFont: true
            )
        } else if enableExperimentalToolResultDisplay {
            let displayModel = MCPToolResultFormatter.displayModel(from: resultText)
            let primaryContent = displayModel.primaryContentText?.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasPrimaryContent = !(primaryContent ?? "").isEmpty
            let canToggleRaw = hasPrimaryContent && displayModel.shouldShowRawSection
            let showRaw = canToggleRaw && showRawToolResultInDetailSheet

            VStack(alignment: .leading, spacing: 6) {
                if showRaw || !hasPrimaryContent {
                    WatchToolCallLongTextPreview(
                        title: NSLocalizedString("工具结果", comment: "工具详情小节标题"),
                        text: displayModel.rawDisplayText,
                        usesMonospacedFont: true
                    )
                } else if let primaryContent {
                    WatchToolCallLongTextPreview(
                        title: NSLocalizedString("工具结果", comment: "工具详情小节标题"),
                        text: primaryContent,
                        usesMonospacedFont: false
                    )
                }

                if canToggleRaw {
                    Button(showRawToolResultInDetailSheet ? NSLocalizedString("显示整理结果", comment: "") : NSLocalizedString("显示原文", comment: "")) {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showRawToolResultInDetailSheet.toggle()
                        }
                    }
                }
            }
        } else {
            WatchToolCallLongTextPreview(
                title: NSLocalizedString("工具结果", comment: "工具详情小节标题"),
                text: resultText,
                usesMonospacedFont: true
            )
        }
    }

    @ViewBuilder
    private func toolPermissionDecisionButton(
        title: String,
        systemImage: String,
        tint: Color,
        role: ButtonRole? = nil,
        requestID: UUID,
        decision: ToolPermissionDecision
    ) -> some View {
        Button(role: role) {
            resolveToolPermission(decision, requestID: requestID)
        } label: {
            Label {
                Text(title)
            } icon: {
                Image(systemName: systemImage)
                    .foregroundStyle(tint)
            }
        }
    }

    private func resolveToolPermission(_ decision: ToolPermissionDecision, requestID: UUID) {
        toolPermissionCenter.resolveRequest(withID: requestID, decision: decision)
        selectedToolCallDetailSheetItem = nil
    }

    private func toolAutoApproveBinding(for request: ToolPermissionRequest) -> Binding<Bool> {
        Binding(
            get: { !toolPermissionCenter.isAutoApproveDisabled(for: request.toolName) },
            set: { isEnabled in
                toolPermissionCenter.setAutoApproveDisabled(!isEnabled, for: request.toolName)
            }
        )
    }

    private func toolPermissionCountdownText(for request: ToolPermissionRequest) -> String? {
        guard let remaining = toolPermissionCenter.autoApproveRemainingSeconds(for: request) else {
            return nil
        }
        return String(format: NSLocalizedString("将在 %ds 后自动允许", comment: ""), remaining)
    }

}

struct WatchToolCallLongTextPreview: View {
    let title: String
    let text: String
    let usesMonospacedFont: Bool
    let displayedText: String
    let textCharacterCount: Int?
    let needsExpansion: Bool
    let lineLimit: Int?
    let customTextColor: Color?

    init(
        title: String,
        text: String,
        usesMonospacedFont: Bool,
        lineLimit: Int? = nil,
        customTextColor: Color? = nil
    ) {
        self.title = title
        self.text = text
        self.usesMonospacedFont = usesMonospacedFont
        self.lineLimit = lineLimit
        let expands = text.index(text.startIndex, offsetBy: WatchToolCallTextPreviewConstants.previewLimit + 1, limitedBy: text.endIndex) != nil
        self.textCharacterCount = nil
        self.needsExpansion = expands
        self.displayedText = expands ? String(text.prefix(WatchToolCallTextPreviewConstants.previewLimit)) : text
        self.customTextColor = customTextColor
    }

    init(
        title: String,
        text: String,
        usesMonospacedFont: Bool,
        displayedText: String,
        textCharacterCount: Int,
        needsExpansion: Bool,
        lineLimit: Int? = nil,
        customTextColor: Color? = nil
    ) {
        self.title = title
        self.text = text
        self.usesMonospacedFont = usesMonospacedFont
        self.displayedText = displayedText
        self.textCharacterCount = textCharacterCount
        self.needsExpansion = needsExpansion
        self.lineLimit = lineLimit
        self.customTextColor = customTextColor
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            previewText

            if needsExpansion {
                if let textCharacterCount {
                    Text(String(format: NSLocalizedString("已显示前 %d 个字符，共 %d 个字符。", comment: ""), WatchToolCallTextPreviewConstants.previewLimit, textCharacterCount))
                        .etFont(.caption2)
                        .foregroundStyle(customTextColor ?? .secondary)
                } else {
                    Text(String(format: NSLocalizedString("已预览前 %d 个字符，完整内容请分页查看。", comment: "Watch tool preview truncated hint"), WatchToolCallTextPreviewConstants.previewLimit))
                        .etFont(.caption2)
                        .foregroundStyle(customTextColor ?? .secondary)
                }

                NavigationLink {
                    WatchToolCallPagedTextView(title: title, text: text)
                } label: {
                    Text(NSLocalizedString("显示完整内容", comment: ""))
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private var previewText: some View {
        if usesMonospacedFont {
            Text(displayedText)
                .etFont(.caption2.monospaced())
                .foregroundStyle(customTextColor ?? .secondary)
                .lineLimit(lineLimit)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text(displayedText)
                .etFont(.caption2)
                .foregroundStyle(customTextColor ?? .secondary)
                .lineLimit(lineLimit)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct WatchToolCallPagedTextView: View {
    let title: String
    let text: String

    var body: some View {
        WatchBottomBarPagedTextView(
            text: text,
            font: .caption2.monospaced(),
            paddingEdges: .horizontal
        )
        .navigationTitle(title)
    }
}

struct WatchBottomBarPagedTextView: View {
    let text: String
    let font: ETFont
    let foregroundStyle: Color?
    let paddingEdges: Edge.Set

    @StateObject private var model = ChatTextPaginationModel()
    private let topAnchorID = "watchBottomBarPagedTop"

    init(
        text: String,
        font: ETFont = .body,
        foregroundStyle: Color? = nil,
        paddingEdges: Edge.Set = .all
    ) {
        self.text = text
        self.font = font
        self.foregroundStyle = foregroundStyle
        self.paddingEdges = paddingEdges
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Color.clear
                    .frame(height: 0)
                    .id(topAnchorID)

                Group {
                    if !ChatTextPagination.requiresPaging(text) {
                        pageTextView(text)
                    } else if let page = model.currentPage {
                        pageTextView(page.text)
                            .id(model.selectedPageIndex)
                    } else {
                        ProgressView()
                            .controlSize(.small)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(paddingEdges)
            }
            .onChange(of: model.selectedPageIndex) { _, _ in
                withAnimation(.easeOut(duration: 0.18)) {
                    proxy.scrollTo(topAnchorID, anchor: .top)
                }
            }
        }
        .task(id: text) {
            guard ChatTextPagination.requiresPaging(text) else { return }
            await model.prepare(text: text)
        }
        .toolbar {
            if model.pageCount > 1 {
                ToolbarItem(placement: .bottomBar) {
                    bottomPaginationBar
                }
            }
        }
    }

    @ViewBuilder
    private func pageTextView(_ pageText: String) -> some View {
        let base = Text(verbatim: pageText)
            .etFont(font, sampleText: pageText)
        if let foregroundStyle {
            base.foregroundStyle(foregroundStyle)
        } else {
            base
        }
    }

    private var bottomPaginationBar: some View {
        HStack(spacing: 8) {
            Button {
                model.selectPage(model.selectedPageIndex - 1)
            } label: {
                Image(systemName: "chevron.left")
            }
            .disabled(model.selectedPageIndex <= 0)
            .accessibilityLabel(NSLocalizedString("上一页", comment: ""))

            Spacer(minLength: 4)

            Text(
                String(
                    format: NSLocalizedString("第 %d / %d 页", comment: ""),
                    model.selectedPageIndex + 1,
                    model.pageCount
                )
            )
            .etFont(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
            .allowsHitTesting(false)
            .frame(maxWidth: .infinity)

            Spacer(minLength: 4)

            Button {
                model.selectPage(model.selectedPageIndex + 1)
            } label: {
                Image(systemName: "chevron.right")
            }
            .disabled(model.selectedPageIndex + 1 >= model.pageCount)
            .accessibilityLabel(NSLocalizedString("下一页", comment: ""))
        }
    }
}
