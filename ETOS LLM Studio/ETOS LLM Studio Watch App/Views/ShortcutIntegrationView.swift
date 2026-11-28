// ============================================================================
// ShortcutIntegrationView.swift
// ============================================================================
// ShortcutIntegrationView 界面 (watchOS)
// - 负责该功能在 watchOS 端的交互与展示
// - 适配手表端交互与布局约束
// ============================================================================

import SwiftUI
import Foundation
import ETOSCore

struct ShortcutIntegrationView: View {
    @Environment(\.openURL) private var openURL
    @StateObject private var manager = ShortcutToolManager.shared
    @StateObject private var toolPermissionCenter = ToolPermissionCenter.shared
    @ObservedObject private var appConfig = AppConfigStore.shared
    @State private var isShowingIntroDetails = false

    var body: some View {
        List {
            Section {
                settingsIntroCard(
                    title: NSLocalizedString("快捷指令工具箱", comment: "Shortcut toolbox intro title"),
                    summary: NSLocalizedString("在手表端查看并管理已同步的快捷指令工具。", comment: "Watch shortcut toolbox intro summary"),
                    details: NSLocalizedString("快捷指令工具箱说明正文", comment: "Shortcut toolbox intro details"),
                    isExpanded: $isShowingIntroDetails
                )
            }

            Section(
                header: Text(NSLocalizedString("聊天工具总开关", comment: "")),
                footer: Text(NSLocalizedString("关闭后不会向模型暴露任何快捷指令工具，但导入和单项配置仍会保留。", comment: ""))
                    .etFont(.footnote)
                    .foregroundStyle(.secondary)
            ) {
                Toggle(NSLocalizedString("向模型暴露快捷指令工具", comment: ""),
                    isOn: Binding(
                        get: { manager.chatToolsEnabled },
                        set: { manager.setChatToolsEnabled($0) }
                    )
                )
            }

            Section(NSLocalizedString("官方导入快捷指令", comment: "")) {
                Text(NSLocalizedString("内置官方快捷指令，可一键下载并触发导入流程。", comment: ""))
                    .etFont(.caption2)
                    .foregroundStyle(.secondary)
                Text(NSLocalizedString("在 iPhone 上点击“检测并运行导入快捷指令”，手表端会自动同步结果。", comment: ""))
                    .etFont(.caption2)
                    .foregroundStyle(.secondary)

                Button {
                    openURL(manager.officialImportShortcutShareURL)
                } label: {
                    Label(NSLocalizedString("下载官方导入快捷指令", comment: ""), systemImage: "square.and.arrow.down")
                }

                Text(
                    String(
                        format: NSLocalizedString("默认名称：%@（可按你的快捷指令名称修改）", comment: ""),
                        manager.officialImportShortcutName
                    )
                )
                .etFont(.caption2)
                .foregroundStyle(.secondary)
            }

            if let officialStatus = manager.lastOfficialTemplateStatusMessage,
               !officialStatus.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Section(NSLocalizedString("当前官方导入状态", comment: "")) {
                    Text(officialStatus)
                        .etFont(.caption2)
                        .foregroundStyle((manager.lastOfficialTemplateRunSucceeded == false) ? .orange : .secondary)
                }
            }

            Section(NSLocalizedString("导入", comment: "")) {
                Text(NSLocalizedString("watchOS 不支持直接读取剪贴板，请在 iPhone 端导入后通过“同步与备份”同步到手表。", comment: ""))
                    .etFont(.caption2)
                    .foregroundStyle(.secondary)
                Text(NSLocalizedString("若 iPhone 端 urlshim / URL Scheme 跳转失败，请在 iPhone 的快捷设定页直接复制清单到剪贴板，再使用“从剪贴板导入清单”。", comment: ""))
                    .etFont(.caption2)
                    .foregroundStyle(.secondary)
                Text(String(format: NSLocalizedString("桥接快捷指令：%@", comment: ""), appConfig.shortcutBridgeShortcutName))
                    .etFont(.caption2)
                    .foregroundStyle(.secondary)

                if manager.isImporting {
                    Text(NSLocalizedString("导入进行中", comment: ""))
                        .etFont(.caption2)
                        .foregroundStyle(.secondary)
                    if manager.isCancellingImport {
                        Text(NSLocalizedString("正在取消导入，请稍候…", comment: ""))
                            .etFont(.caption2)
                            .foregroundStyle(.orange)
                    }

                    if manager.importProgressTotal > 0 {
                        ProgressView(
                            value: Double(manager.importProgressCompleted),
                            total: Double(manager.importProgressTotal)
                        )
                        Text(
                            String(
                                format: NSLocalizedString("解析进度 %d / %d", comment: ""),
                                manager.importProgressCompleted,
                                manager.importProgressTotal
                            )
                        )
                        .etFont(.caption2)
                        .foregroundStyle(.secondary)
                    } else {
                        ProgressView()
                    }

                    if let currentName = manager.importCurrentItemName, !currentName.isEmpty {
                        Text(
                            String(
                                format: NSLocalizedString("正在处理：%@", comment: ""),
                                currentName
                            )
                        )
                        .etFont(.caption2)
                        .foregroundStyle(.secondary)
                    }

                    Button(role: .destructive) {
                        manager.cancelOngoingImport()
                    } label: {
                        Text(NSLocalizedString("取消导入", comment: ""))
                    }
                    .etFont(.caption2)
                    .disabled(manager.isCancellingImport)
                }
            }

            WatchToolApprovalAutomationSection()

            if let summary = manager.lastImportSummary {
                Section(NSLocalizedString("最近导入", comment: "")) {
                    Text(String(format: NSLocalizedString("新增 %d，跳过 %d", comment: ""), summary.importedCount, summary.skippedCount))
                    if !summary.conflictNames.isEmpty {
                        Text(String(format: NSLocalizedString("冲突：%@", comment: ""), summary.conflictNames.joined(separator: NSLocalizedString("，", comment: ""))))
                            .etFont(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section(String(format: NSLocalizedString("快捷指令工具 (%d)", comment: ""), manager.tools.count)) {
                if manager.tools.isEmpty {
                    Text(NSLocalizedString("暂无工具", comment: ""))
                        .foregroundStyle(.secondary)
                } else {
                    if !manager.chatToolsEnabled {
                        Text(NSLocalizedString("当前总开关已关闭，以下快捷指令仅用于管理，不会参与聊天调用。", comment: ""))
                            .etFont(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(manager.tools) { tool in
                        NavigationLink {
                            ShortcutToolDetailView(toolID: tool.id)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(tool.displayName)
                                    Spacer()
                                    Text(
                                        tool.isEnabled
                                        ? NSLocalizedString("已启用", comment: "Shortcut tool enabled status")
                                        : NSLocalizedString("已停用", comment: "Shortcut tool disabled status")
                                    )
                                    .etFont(.caption2)
                                    .foregroundStyle(tool.isEnabled ? .green : .secondary)
                                }
                                Text(tool.effectiveDescription)
                                    .etFont(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                                Text(String(format: NSLocalizedString("运行模式：%@", comment: ""), runModeLabel(for: tool.runModeHint)))
                                    .etFont(.caption2)
                                    .foregroundStyle(.secondary)
                                if let importStatusText = importStatusText(for: tool) {
                                    Text(importStatusText)
                                        .etFont(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                manager.deleteTool(id: tool.id)
                            } label: {
                                Label(NSLocalizedString("删除", comment: ""), systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(NSLocalizedString("快捷指令", comment: ""))
        .guidePageContext(
            descriptor: GuidePageDescriptor(
                id: "shortcut-toolbox",
                title: NSLocalizedString("快捷指令工具箱", comment: "快捷指令向导上下文标题"),
                documents: [GuideDocumentReference(id: "shortcut-tools", title: "Shortcut Toolbox")],
                tools: [
                    GuidePageTool(definition: GuideToolCatalog.updateShortcutPreferences, access: .proposeChange)
                ]
            ),
            snapshot: {
                GuideShortcutPreferencesSupport.snapshot(
                    manager: manager,
                    appConfig: appConfig,
                    permissionCenter: toolPermissionCenter
                )
            },
            buildProposal: { call, snapshot in
                try GuideShortcutPreferencesSupport.buildProposal(
                    call: call,
                    pageID: "shortcut-toolbox",
                    snapshot: snapshot
                )
            },
            execute: { proposal in
                try GuideShortcutPreferencesSupport.execute(
                    proposal,
                    manager: manager,
                    appConfig: appConfig
                )
            }
        )
        .watchGuideEntry()
    }

    private func settingsIntroCard(
        title: String,
        summary: String,
        details: String,
        isExpanded: Binding<Bool>
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(NSLocalizedString(title, comment: "快捷指令介绍卡片标题"))
                .etFont(.footnote.weight(.semibold))
            Text(NSLocalizedString(summary, comment: "快捷指令介绍卡片摘要"))
                .etFont(.caption2)
                .foregroundStyle(.secondary)
            Button {
                isExpanded.wrappedValue = true
            } label: {
                Text(NSLocalizedString("进一步了解…", comment: ""))
                    .etFont(.caption2.weight(.medium))
                    .foregroundStyle(.blue)
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 2)
        .sheet(isPresented: isExpanded) {
            ScrollView {
                Text(NSLocalizedString(details, comment: "快捷指令介绍卡片详情"))
                    .etFont(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
        }
    }

    private func importStatusText(for tool: ShortcutToolDefinition) -> String? {
        guard let importMode = stringMetadata(of: tool, key: "importMode") else { return nil }
        if importMode == "light" {
            return NSLocalizedString("导入方式：轻度导入（仅名称）", comment: "")
        }
        if importMode == "deep" {
            let scanStatus = stringMetadata(of: tool, key: "scanStatus")
            if scanStatus == "parsed" {
                return NSLocalizedString("导入方式：深度导入（已解析流程）", comment: "")
            }
            return NSLocalizedString("导入方式：深度导入（仅链接，未解析）", comment: "")
        }
        return nil
    }

    private func stringMetadata(of tool: ShortcutToolDefinition, key: String) -> String? {
        guard let value = tool.metadata[key],
              case .string(let text) = value else {
            return nil
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func runModeLabel(for runModeHint: ShortcutRunModeHint) -> String {
        switch runModeHint {
        case .direct:
            return NSLocalizedString("直连优先", comment: "")
        case .bridge:
            return NSLocalizedString("桥接优先", comment: "")
        @unknown default:
            return NSLocalizedString("直连优先", comment: "")
        }
    }
}

private struct ShortcutToolDetailView: View {
    let toolID: UUID
    @ObservedObject private var manager = ShortcutToolManager.shared
    @ObservedObject private var mcpManager = MCPManager.shared
    @ObservedObject private var appConfig = AppConfigStore.shared

    private var tool: ShortcutToolDefinition? {
        manager.tools.first(where: { $0.id == toolID })
    }

    var body: some View {
        List {
            if let tool {
                Section(NSLocalizedString("工具信息", comment: "")) {
                    Text(tool.displayName)
                        .etFont(.headline)
                    Text(tool.name)
                        .etFont(.caption2)
                        .foregroundStyle(.secondary)
                    if let importStatusText = importStatusText(for: tool) {
                        Text(importStatusText)
                            .etFont(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Section(NSLocalizedString("启用状态", comment: "")) {
                    Toggle(
                        NSLocalizedString("启用", comment: "Enable"),
                        isOn: Binding(
                            get: { tool.isEnabled },
                            set: { manager.setToolEnabled(id: tool.id, isEnabled: $0) }
                        )
                    )
                }

                Section(
                    header: Text(NSLocalizedString("Tool presentation", comment: "")),
                    footer: Text(
                        NSLocalizedString(
                            "Overrides how this shortcut is exposed to the model. Inherit follows the global mode in Tool Center.",
                            comment: ""
                        )
                    )
                    .etFont(.footnote)
                    .foregroundStyle(.secondary)
                ) {
                    LabeledContent(
                        NSLocalizedString("Effective in chat", comment: ""),
                        value: WatchToolPresentationLiveSummary.shortcutState(
                            tool: tool,
                            appConfig: appConfig,
                            mcpManager: mcpManager,
                            shortcutManager: manager
                        ).displayName
                    )
                    Picker(
                        NSLocalizedString("Presentation policy", comment: ""),
                        selection: Binding(
                            get: { tool.presentationPolicy },
                            set: { policy in
                                Task { try? await manager.setToolPresentationPolicy(id: tool.id, policy: policy) }
                            }
                        )
                    ) {
                        ForEach(ToolPresentationOverridePolicy.allCases, id: \.self) { policy in
                            Text(policy.displayName).tag(policy)
                        }
                    }
                }

                Section(NSLocalizedString("运行设置", comment: "")) {
                    Picker(NSLocalizedString("运行模式", comment: ""),
                        selection: Binding(
                            get: { tool.runModeHint },
                            set: { manager.setRunModeHint(id: tool.id, runModeHint: $0) }
                        )
                    ) {
                        Text(NSLocalizedString("直连优先", comment: "")).tag(ShortcutRunModeHint.direct)
                        Text(NSLocalizedString("桥接优先", comment: "")).tag(ShortcutRunModeHint.bridge)
                    }
                }

                Section(NSLocalizedString("工具描述", comment: "")) {
                    Text(tool.effectiveDescription)
                        .etFont(.caption2)
                        .foregroundStyle(.secondary)

                    Button {
                        Task {
                            await manager.regenerateDescriptionWithLLM(for: tool.id)
                        }
                    } label: {
                        Label(NSLocalizedString("重新生成", comment: ""), systemImage: "arrow.clockwise")
                    }
                }
            } else {
                Text(NSLocalizedString("快捷指令不存在或已被删除。", comment: ""))
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle(NSLocalizedString("工具设置", comment: ""))
        .guidePageContext(
            descriptor: GuidePageDescriptor(
                id: guidePageID,
                title: tool.map {
                    String(
                        format: NSLocalizedString("快捷指令工具：%@", comment: "快捷指令工具向导上下文标题"),
                        $0.displayName
                    )
                } ?? NSLocalizedString("快捷指令工具", comment: "快捷指令工具向导上下文标题"),
                documents: [GuideDocumentReference(id: "shortcut-tools", title: "Shortcut Toolbox")],
                tools: [
                    GuidePageTool(definition: GuideToolCatalog.updateShortcutTool, access: .proposeChange)
                ]
            ),
            snapshot: {
                guard let tool else { return .empty }
                return GuideShortcutToolSettingsSupport.snapshot(tool)
            },
            buildProposal: { call, _ in
                guard let tool else { throw GuideError.invalidToolArguments }
                return try GuideShortcutToolSettingsSupport.buildProposal(
                    call: call,
                    pageID: guidePageID,
                    tool: tool
                )
            },
            execute: { proposal in
                guard let tool else { throw GuideError.invalidToolArguments }
                let application = try GuideShortcutToolSettingsSupport.apply(proposal, tool: tool)
                try await manager.saveSettingsInBackground(
                    original: tool,
                    isEnabled: application.enabled,
                    runMode: application.runMode,
                    userDescription: application.userDescription,
                    presentationPolicy: application.presentationPolicy
                )
                return application.execution
            }
        )
        .watchGuideEntry()
    }

    private var guidePageID: GuidePageID {
        GuidePageID(rawValue: "shortcut-tool-\(toolID.uuidString.lowercased())")
    }

    private func importStatusText(for tool: ShortcutToolDefinition) -> String? {
        guard let importMode = stringMetadata(of: tool, key: "importMode") else { return nil }
        if importMode == "light" {
            return NSLocalizedString("导入方式：轻度导入（仅名称）", comment: "")
        }
        if importMode == "deep" {
            let scanStatus = stringMetadata(of: tool, key: "scanStatus")
            if scanStatus == "parsed" {
                return NSLocalizedString("导入方式：深度导入（已解析流程）", comment: "")
            }
            return NSLocalizedString("导入方式：深度导入（仅链接，未解析）", comment: "")
        }
        return nil
    }

    private func stringMetadata(of tool: ShortcutToolDefinition, key: String) -> String? {
        guard let value = tool.metadata[key],
              case .string(let text) = value else {
            return nil
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
