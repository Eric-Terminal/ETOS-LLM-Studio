import ETOSCore
import SwiftUI

struct MacToolApprovalSettingsView: View {
    let isActive: Bool
    @ObservedObject var model: MacToolApprovalModel
    @ObservedObject private var modelCatalog = ToolApprovalReviewerModelCatalog.shared
    @EnvironmentObject private var workspace: MacWorkspaceModel
    @State private var clearing = false
    private var active: Bool { isActive && workspace.canManageLocalModels && !model.isSuspended }
    private var pageID: GuidePageID { GuidePageID(rawValue: "mac-tool-approval-\(model.epoch)") }

    private var tool: InternalToolDefinition {
        InternalToolDefinition(
            name: "propose_mac_tool_approval",
            description: NSLocalizedString("审批自动化", comment: ""),
            parameters: .dictionary([
                "type": .string("object"),
                "properties": .dictionary([
                    "mode": .dictionary([
                        "type": .string("string"),
                        "enum": .array(ToolApprovalAutomationMode.allCases.map { .string($0.rawValue) })
                    ]),
                    "enabled": .dictionary(["type": .string("boolean")]),
                    "reviewer_model": .dictionary(["type": .string("string")]),
                    "denial_policy": .dictionary([
                        "type": .string("string"),
                        "enum": .array(ToolSmartApprovalDenialPolicy.allCases.map { .string($0.rawValue) })
                    ]),
                    "countdown": .dictionary([
                        "type": .string("integer"),
                        "minimum": .int(1),
                        "maximum": .int(30)
                    ])
                ]),
                "additionalProperties": .bool(false),
                "minProperties": .int(1)
            ])
        )
    }

    var body: some View {
        Form {
            Section {
                MacSettingsIntroCard(
                    id: "tool-approval",
                    title: NSLocalizedString("审批自动化", comment: ""),
                    details: NSLocalizedString("Mac 工具审批使用说明", comment: ""),
                    documentID: "settings-tools",
                    isActive: active
                )

                Picker(
                    NSLocalizedString("tool.approval.mode.label", value: "Approval Mode", comment: ""),
                    selection: Binding(get: { model.mode }, set: { update(.mode($0)) })
                ) {
                    ForEach(ToolApprovalAutomationMode.allCases) { item in
                        Text(item.displayName).tag(item)
                    }
                }

                if model.mode == .smartAuto {
                    Picker(
                        NSLocalizedString("tool.approval.reviewerModel.label", value: "Review Model", comment: ""),
                        selection: Binding(
                            get: { model.reviewerModelIdentifier },
                            set: { update(.reviewerModelIdentifier($0)) }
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

                        if !model.reviewerModelIdentifier.isEmpty,
                           modelCatalog.snapshot.itemsByID[model.reviewerModelIdentifier] == nil {
                            Text(
                                NSLocalizedString(
                                    "tool.approval.reviewerModel.unavailable",
                                    value: "Selected Model Unavailable",
                                    comment: ""
                                )
                            )
                            .tag(model.reviewerModelIdentifier)
                        }
                    }

                    Picker(
                        NSLocalizedString("tool.approval.denialPolicy.label", value: "When Review Denies", comment: ""),
                        selection: Binding(
                            get: { model.denialPolicy },
                            set: { update(.denialPolicy($0)) }
                        )
                    ) {
                        ForEach(ToolSmartApprovalDenialPolicy.allCases) { policy in
                            Text(policy.displayName).tag(policy)
                        }
                    }
                }

                if model.mode == .countdown {
                    Stepper(value: Binding(get: { model.countdown }, set: { update(.countdown($0)) }), in: 1...30) {
                        Text(String(format: NSLocalizedString("倒计时：%ds", comment: ""), model.countdown))
                    }
                }

                if model.isWorking || !model.isLoaded {
                    ProgressView(NSLocalizedString("处理中", comment: ""))
                }
            } footer: {
                Text(model.mode.summaryText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section {
                Text(String(format: NSLocalizedString("已禁用自动批准工具：%d", comment: ""), model.disabledTools.count))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                ForEach(model.disabledTools, id: \.self) { name in
                    Text(name).textSelection(.enabled)
                }
                Button(NSLocalizedString("清空禁用列表", comment: ""), role: .destructive) { clearing = true }
                    .disabled(model.disabledTools.isEmpty)
            }
            if let error = model.error {
                Text(error).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle(NSLocalizedString("审批自动化", comment: ""))
        .disabled(!active || !model.canWrite)
        .task { await model.start() }
        .confirmationDialog(NSLocalizedString("清空禁用列表", comment: ""), isPresented: $clearing) {
            Button(NSLocalizedString("清空禁用列表", comment: ""), role: .destructive) { update(.clearDisabledTools) }
            Button(NSLocalizedString("取消", comment: ""), role: .cancel) {}
        } message: {
            Text(NSLocalizedString("清空后，这些工具会重新使用全局自动批准设置。", comment: ""))
        }
        .onChange(of: model.epoch) { _, _ in clearing = false; model.error = nil }
        .onChange(of: isActive) { _, value in if !value { clearing = false } }
        .guidePageContext(
            descriptor: GuidePageDescriptor(
                id: pageID,
                title: NSLocalizedString("审批自动化", comment: ""),
                documents: [GuideDocumentReference(id: "settings-tools", title: "Tool Center")],
                tools: [GuidePageTool(definition: tool, access: .proposeChange)]
            ),
            isActive: active && model.canWrite && !clearing,
            snapshot: {
                GuidePageSnapshot(fields: [
                    "mode": GuideSnapshotField(
                        label: NSLocalizedString("tool.approval.mode.label", value: "Approval Mode", comment: ""),
                        value: .string(model.mode.rawValue)
                    ),
                    "enabled": GuideSnapshotField(
                        label: NSLocalizedString("启用倒计时自动批准", comment: ""),
                        value: .bool(model.enabled)
                    ),
                    "reviewer_model": GuideSnapshotField(
                        label: NSLocalizedString("tool.approval.reviewerModel.label", value: "Review Model", comment: ""),
                        value: .string(model.reviewerModelIdentifier)
                    ),
                    "denial_policy": GuideSnapshotField(
                        label: NSLocalizedString("tool.approval.denialPolicy.label", value: "When Review Denies", comment: ""),
                        value: .string(model.denialPolicy.rawValue)
                    ),
                    "countdown": GuideSnapshotField(
                        label: NSLocalizedString("倒计时自动批准", comment: ""),
                        value: .int(model.countdown)
                    ),
                    "disabled_count": GuideSnapshotField(
                        label: NSLocalizedString("工具", comment: ""),
                        value: .int(model.disabledTools.count),
                        access: .readOnly
                    )
                ])
            },
            buildProposal: { call, _ in
                guard call.toolName == tool.name else { throw GuideError.unsupportedTool(call.toolName) }
                let arguments = try GuideToolArguments.decode(call.arguments)
                try GuideToolArguments.requireOnlyKeys(["mode", "enabled", "reviewer_model", "denial_policy", "countdown"], in: arguments)
                var changes: [GuideSettingMutation] = []

                if let rawMode = arguments["mode"] {
                    guard case .string(let modeStr) = rawMode,
                          let parsedMode = ToolApprovalAutomationMode.normalized(modeStr) else {
                        throw GuideError.invalidToolArguments
                    }
                    if parsedMode != model.mode {
                        changes.append(GuideSettingMutation(
                            path: "mode",
                            label: NSLocalizedString("tool.approval.mode.label", value: "Approval Mode", comment: ""),
                            oldValue: .string(model.mode.rawValue),
                            newValue: .string(parsedMode.rawValue)
                        ))
                    }
                } else if let rawEnabled = arguments["enabled"] {
                    guard case .bool(let enabled) = rawEnabled else { throw GuideError.invalidToolArguments }
                    if enabled != model.enabled {
                        changes.append(GuideSettingMutation(
                            path: "enabled",
                            label: NSLocalizedString("启用倒计时自动批准", comment: ""),
                            oldValue: .bool(model.enabled),
                            newValue: rawEnabled
                        ))
                    }
                }

                if let rawModel = arguments["reviewer_model"] {
                    guard case .string(let modelID) = rawModel else { throw GuideError.invalidToolArguments }
                    let trimmed = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard modelCatalog.snapshot.allowedIDsIncludingDefault.contains(trimmed) else {
                        throw GuideError.invalidToolArguments
                    }
                    if trimmed != model.reviewerModelIdentifier {
                        changes.append(GuideSettingMutation(
                            path: "reviewer_model",
                            label: NSLocalizedString("tool.approval.reviewerModel.label", value: "Review Model", comment: ""),
                            oldValue: .string(model.reviewerModelIdentifier),
                            newValue: .string(trimmed)
                        ))
                    }
                }

                if let rawPolicy = arguments["denial_policy"] {
                    guard case .string(let policyStr) = rawPolicy,
                          let parsedPolicy = ToolSmartApprovalDenialPolicy(rawValue: policyStr) else {
                        throw GuideError.invalidToolArguments
                    }
                    if parsedPolicy != model.denialPolicy {
                        changes.append(GuideSettingMutation(
                            path: "denial_policy",
                            label: NSLocalizedString("tool.approval.denialPolicy.label", value: "When Review Denies", comment: ""),
                            oldValue: .string(model.denialPolicy.rawValue),
                            newValue: .string(parsedPolicy.rawValue)
                        ))
                    }
                }

                if let rawCountdown = arguments["countdown"] {
                    guard case .int(let count) = rawCountdown, (1...30).contains(count) else { throw GuideError.invalidToolArguments }
                    if count != model.countdown {
                        changes.append(GuideSettingMutation(
                            path: "countdown",
                            label: NSLocalizedString("倒计时自动批准", comment: ""),
                            oldValue: .int(model.countdown),
                            newValue: rawCountdown
                        ))
                    }
                }

                guard !changes.isEmpty else { throw GuideError.invalidToolArguments }
                return GuideActionProposal(
                    pageID: pageID,
                    toolCallID: call.id,
                    toolName: call.toolName,
                    summary: NSLocalizedString("审批自动化", comment: ""),
                    mutations: changes,
                    arguments: arguments
                )
            },
            execute: { proposal in
                guard active, proposal.pageID == pageID else { throw GuideError.pageChanged }
                var enabled: Bool?
                var targetMode: ToolApprovalAutomationMode?
                var reviewerModel: String?
                var denialPolicy: ToolSmartApprovalDenialPolicy?
                var countdown: Int?

                for change in proposal.mutations {
                    switch (change.path, change.newValue) {
                    case ("mode", .string(let value)):
                        guard change.oldValue == .string(model.mode.rawValue),
                              let parsed = ToolApprovalAutomationMode.normalized(value) else {
                            throw GuideError.invalidToolArguments
                        }
                        targetMode = parsed
                    case ("enabled", .bool(let value)):
                        guard change.oldValue == .bool(model.enabled) else { throw GuideError.invalidToolArguments }
                        enabled = value
                    case ("reviewer_model", .string(let value)):
                        guard change.oldValue == .string(model.reviewerModelIdentifier) else { throw GuideError.invalidToolArguments }
                        reviewerModel = value
                    case ("denial_policy", .string(let value)):
                        guard change.oldValue == .string(model.denialPolicy.rawValue),
                              let parsed = ToolSmartApprovalDenialPolicy(rawValue: value) else {
                            throw GuideError.invalidToolArguments
                        }
                        denialPolicy = parsed
                    case ("countdown", .int(let value)):
                        guard change.oldValue == .int(model.countdown) else { throw GuideError.invalidToolArguments }
                        countdown = value
                    default:
                        throw GuideError.invalidToolArguments
                    }
                }

                // 同一次确认可同时修改模式、审查模型、拒绝策略与倒计时，后台以单个事务原子提交。
                try await model.update(
                    .automation(
                        enabled: enabled,
                        mode: targetMode,
                        countdown: countdown,
                        denialPolicy: denialPolicy,
                        reviewerModelIdentifier: reviewerModel
                    ),
                    expectedEpoch: model.epoch
                )
                return GuideActionExecution(message: NSLocalizedString("已保存配置。", comment: ""))
            }
        )
    }

    private func update(_ change: ToolApprovalPreferenceChange) {
        let token = model.epoch
        Task {
            do { try await model.update(change, expectedEpoch: token) }
            catch { if token == model.epoch { model.error = error.localizedDescription } }
        }
    }
}
