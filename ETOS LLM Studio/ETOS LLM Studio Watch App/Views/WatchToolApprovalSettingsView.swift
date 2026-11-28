// ============================================================================
// WatchToolApprovalSettingsView.swift
// ============================================================================
// ETOS LLM Studio (watchOS)
//
// 手表端工具审批自动化设置分区与管理页，严格遵循扁平 List 与单控件单 Row 防粘连规范。
// ============================================================================

import ETOSCore
import Foundation
import SwiftUI

struct WatchToolApprovalAutomationSection: View {
    @ObservedObject private var permissionCenter = ToolPermissionCenter.shared
    @ObservedObject private var modelCatalog = ToolApprovalReviewerModelCatalog.shared
    @State private var showingClearConfirmation = false

    private var countdownNumberFormatter: NumberFormatter {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 0
        return formatter
    }

    var body: some View {
        Section(
            header: Text(NSLocalizedString("审批自动化", comment: "")),
            footer: Text(permissionCenter.approvalMode.summaryText)
                .etFont(.footnote)
                .foregroundStyle(.secondary)
        ) {
            Picker(
                NSLocalizedString("tool.approval.mode.label", value: "Approval Mode", comment: ""),
                selection: Binding(
                    get: { permissionCenter.approvalMode },
                    set: { permissionCenter.setApprovalMode($0) }
                )
            ) {
                ForEach(ToolApprovalAutomationMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }

            if permissionCenter.approvalMode == .smartAuto {
                Picker(
                    NSLocalizedString("tool.approval.reviewerModel.label", value: "Review Model", comment: ""),
                    selection: Binding(
                        get: { permissionCenter.reviewerModelIdentifier },
                        set: { permissionCenter.setReviewerModelIdentifier($0) }
                    )
                ) {
                    Text(
                        NSLocalizedString(
                            "tool.approval.reviewerModel.followSession",
                            value: "Follow Current Session Model",
                            comment: ""
                        )
                    )
                    .tag("")

                    ForEach(modelCatalog.snapshot.items) { item in
                        Text(item.combinedTitle).tag(item.id)
                    }

                    if !permissionCenter.reviewerModelIdentifier.isEmpty,
                       modelCatalog.snapshot.itemsByID[permissionCenter.reviewerModelIdentifier] == nil {
                        Text(
                            NSLocalizedString(
                                "tool.approval.reviewerModel.unavailable",
                                value: "Selected Model Unavailable",
                                comment: ""
                            )
                        )
                        .tag(permissionCenter.reviewerModelIdentifier)
                    }
                }

                Picker(
                    NSLocalizedString("tool.approval.denialPolicy.label", value: "When Review Denies", comment: ""),
                    selection: Binding(
                        get: { permissionCenter.smartDenialPolicy },
                        set: { permissionCenter.setSmartDenialPolicy($0) }
                    )
                ) {
                    ForEach(ToolSmartApprovalDenialPolicy.allCases) { policy in
                        Text(policy.displayName).tag(policy)
                    }
                }
            }

            if permissionCenter.approvalMode == .countdown {
                HStack {
                    Text(NSLocalizedString("倒计时秒数", comment: ""))
                    Spacer()
                    TextField(
                        NSLocalizedString("数量", comment: ""),
                        value: Binding(
                            get: { permissionCenter.autoApproveCountdownSeconds },
                            set: { permissionCenter.setAutoApproveCountdownSeconds($0) }
                        ),
                        formatter: countdownNumberFormatter
                    )
                    .multilineTextAlignment(.trailing)
                    .frame(width: 52)
                }
            }

            if permissionCenter.isAutomationActive {
                let disabledCount = permissionCenter.disabledAutoApproveTools.count
                Text(String(format: NSLocalizedString("已禁用自动批准工具：%d", comment: ""), disabledCount))
                    .etFont(.caption2)
                    .foregroundStyle(.secondary)

                if disabledCount > 0 {
                    Button(NSLocalizedString("清空禁用列表", comment: ""), role: .destructive) {
                        showingClearConfirmation = true
                    }
                }
            }
        }
        .confirmationDialog(
            NSLocalizedString("清空禁用列表", comment: ""),
            isPresented: $showingClearConfirmation,
            titleVisibility: .visible
        ) {
            Button(NSLocalizedString("清空禁用列表", comment: ""), role: .destructive) {
                permissionCenter.clearDisabledAutoApproveTools()
            }
            Button(NSLocalizedString("取消", comment: ""), role: .cancel) {}
        } message: {
            Text(NSLocalizedString("清空后，这些工具会重新使用全局自动批准设置。", comment: ""))
        }
    }
}

struct WatchToolApprovalSettingsView: View {
    @ObservedObject private var permissionCenter = ToolPermissionCenter.shared
    @ObservedObject private var modelCatalog = ToolApprovalReviewerModelCatalog.shared

    var body: some View {
        List {
            WatchToolApprovalAutomationSection()

            if !permissionCenter.disabledAutoApproveTools.isEmpty {
                Section(
                    header: Text(
                        NSLocalizedString(
                            "tool.approval.excludedTools.section",
                            value: "Excluded Tools",
                            comment: ""
                        )
                    ),
                    footer: Text(
                        NSLocalizedString(
                            "tool.approval.excludedTools.footer",
                            value: "Excluded tools always pause for manual confirmation regardless of smart review or countdown settings.",
                            comment: ""
                        )
                    )
                    .etFont(.footnote)
                    .foregroundStyle(.secondary)
                ) {
                    ForEach(permissionCenter.disabledAutoApproveTools, id: \.self) { toolName in
                        Text(toolName)
                            .etFont(.caption2.monospaced())
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    permissionCenter.setAutoApproveDisabled(false, for: toolName)
                                } label: {
                                    Label(
                                        NSLocalizedString("恢复", comment: ""),
                                        systemImage: "arrow.uturn.backward"
                                    )
                                }
                            }
                    }
                }
            }
        }
        .navigationTitle(NSLocalizedString("审批自动化", comment: ""))
        .guideSettingsPageContext(
            id: "watch-tool-approval-settings",
            title: NSLocalizedString("审批自动化", comment: ""),
            documents: [GuideDocumentReference(id: "settings-tools", title: "Tool Center")],
            settings: [
                .string(
                    "approval_mode",
                    label: NSLocalizedString("tool.approval.mode.label", value: "Approval Mode", comment: ""),
                    allowedValues: ToolApprovalAutomationMode.allCases.map(\.rawValue),
                    allowsEmpty: false,
                    get: { permissionCenter.approvalMode.rawValue },
                    set: {
                        if let mode = ToolApprovalAutomationMode.normalized($0) {
                            permissionCenter.setApprovalMode(mode)
                        }
                    }
                ),
                .string(
                    "reviewer_model_identifier",
                    label: NSLocalizedString("tool.approval.reviewerModel.label", value: "Review Model", comment: ""),
                    allowedValues: modelCatalog.snapshot.allowedIDsIncludingDefault,
                    allowsEmpty: true,
                    get: { permissionCenter.reviewerModelIdentifier },
                    set: { permissionCenter.setReviewerModelIdentifier($0) }
                ),
                .string(
                    "smart_denial_policy",
                    label: NSLocalizedString("tool.approval.denialPolicy.label", value: "When Review Denies", comment: ""),
                    allowedValues: ToolSmartApprovalDenialPolicy.allCases.map(\.rawValue),
                    allowsEmpty: false,
                    get: { permissionCenter.smartDenialPolicy.rawValue },
                    set: { permissionCenter.setSmartDenialPolicy(ToolSmartApprovalDenialPolicy.normalized($0)) }
                ),
                .integer(
                    "auto_approve_countdown_seconds",
                    label: NSLocalizedString("倒计时自动批准", comment: ""),
                    range: 1...30,
                    get: { permissionCenter.autoApproveCountdownSeconds },
                    set: { permissionCenter.setAutoApproveCountdownSeconds($0) }
                ),
                .readOnly(
                    "disabled_auto_approve_tool_count",
                    label: NSLocalizedString("已禁用自动批准工具数量", comment: ""),
                    value: { .int(permissionCenter.disabledAutoApproveTools.count) }
                )
            ]
        )
        .watchGuideEntry()
    }
}
