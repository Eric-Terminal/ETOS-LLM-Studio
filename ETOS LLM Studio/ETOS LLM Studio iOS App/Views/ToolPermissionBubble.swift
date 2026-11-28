// ============================================================================
// ToolPermissionBubble.swift
// ============================================================================
// MCP 工具权限请求气泡
// - 显示工具名称与参数
// - 提供允许与更多操作
// ============================================================================

import SwiftUI
import ETOSCore
import UIKit

struct ToolPermissionBubble: View {
    let request: ToolPermissionRequest
    let enableBackground: Bool
    let enableLiquidGlass: Bool
    let onDecision: (ToolPermissionDecision) -> Void

    private var toolName: String {
        request.displayName ?? request.toolName
    }

    private var trimmedArguments: String {
        let trimmed = request.arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > ToolCallTextPreviewConstants.previewLimit else {
            return trimmed
        }
        return String(trimmed.prefix(ToolCallTextPreviewConstants.previewLimit))
    }

    private var bubbleShape: TelegramBubbleShape {
        TelegramBubbleShape(isOutgoing: false)
    }

    private var decisionRows: [(decision: ToolPermissionDecision, label: String, iconName: String, tint: Color)] {
        [
            (.allowOnce,    NSLocalizedString("允许",     comment: ""), "checkmark.circle.fill", .green),
            (.deny,         NSLocalizedString("拒绝",     comment: ""), "xmark.circle.fill",     .red),
            (.supplement,   NSLocalizedString("补充提示", comment: ""), "text.badge.plus",       .blue),
            (.allowForTool, NSLocalizedString("保持允许", comment: ""), "checkmark.shield.fill", .teal),
            (.allowAll,     NSLocalizedString("完全权限", comment: ""), "shield.fill",            .purple),
        ]
    }

    private var bubbleGradient: some ShapeStyle {
        let assistantOpacity = enableBackground ? 0.75 : 1.0
        let baseColor = enableBackground
            ? Color(uiColor: .secondarySystemBackground).opacity(assistantOpacity)
            : Color(uiColor: .systemBackground)
        return AnyShapeStyle(baseColor)
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                // 头部：工具名称与参数预览
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: "hand.raised.circle.fill")
                            .foregroundStyle(.orange)
                        Text(toolName)
                            .etFont(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                    }
                    if !trimmedArguments.isEmpty {
                        Text(trimmedArguments)
                            .etFont(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                            .textSelection(.enabled)
                    }
                    if let reviewSummary = request.autoReviewSummary {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: request.autoReviewRiskLevel == .high ? "exclamationmark.shield.fill" : "shield.lefthalf.filled.badge.checkmark")
                                .foregroundStyle(request.autoReviewRiskLevel == .high ? .red : .orange)
                                .etFont(.caption)
                            Text(reviewSummary)
                                .etFont(.caption)
                                .foregroundStyle(request.autoReviewRiskLevel == .high ? .red : .orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.top, 2)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 8)

                Divider()
                    .padding(.horizontal, 4)

                // 决策选项行（仿 AskUserInput 逐行排列）
                ForEach(Array(decisionRows.enumerated()), id: \.offset) { index, row in
                    Button {
                        onDecision(row.decision)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: row.iconName)
                                .foregroundStyle(row.tint)
                                .frame(width: 22, alignment: .center)
                            Text(row.label)
                                .etFont(.subheadline)
                                .foregroundStyle(.primary)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if index < decisionRows.count - 1 {
                        Divider()
                            .padding(.leading, 44)
                    }
                }
            }
            .background(bubbleBackground)
            .shadow(color: Color.black.opacity(0.08), radius: 3, y: 1)

            Spacer(minLength: 20)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var bubbleBackground: some View {
        if enableLiquidGlass {
            if #available(iOS 26.0, *) {
                bubbleShape
                    .fill(bubbleGradient)
                    .glassEffect(.clear, in: bubbleShape)
                    .clipShape(bubbleShape)
            } else {
                bubbleShape
                    .fill(bubbleGradient)
            }
        } else {
            bubbleShape
                .fill(bubbleGradient)
        }
    }
}

struct GlobalToolPermissionSheet: View {
    let request: ToolPermissionRequest
    let onDecision: (ToolPermissionDecision) -> Void

    @ObservedObject private var permissionCenter = ToolPermissionCenter.shared

    private var toolName: String {
        request.displayName ?? request.toolName
    }

    private var argumentText: String {
        formattedToolCallJSONOrRaw(request.arguments)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(toolName)
                                .font(.headline)
                            Text(NSLocalizedString("等待你的审批后继续执行。", comment: ""))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            if let reviewSummary = request.autoReviewSummary {
                                Text(reviewSummary)
                                    .font(.caption)
                                    .foregroundStyle(request.autoReviewRiskLevel == .high ? .red : .orange)
                            }
                            if let countdownText {
                                Text(countdownText)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } icon: {
                        Image(systemName: "hand.raised.circle.fill")
                            .foregroundStyle(.orange)
                    }
                }

                Section {
                    ToolCallLongTextPreview(
                        title: NSLocalizedString("工具参数", comment: "Tool detail arguments section title"),
                        text: argumentText,
                        usesMonospacedFont: true
                    )
                } header: {
                    Text(NSLocalizedString("工具参数", comment: "Tool detail arguments section title"))
                }

                Section(NSLocalizedString("审批操作", comment: "")) {
                    ToolPermissionInlineView(request: request, onDecision: onDecision)
                }
            }
            .navigationTitle(NSLocalizedString("调用工具", comment: ""))
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private var countdownText: String? {
        guard let remaining = permissionCenter.autoApproveRemainingSeconds(for: request) else {
            return nil
        }
        return String(format: NSLocalizedString("将在 %ds 后自动允许", comment: ""), remaining)
    }

}
