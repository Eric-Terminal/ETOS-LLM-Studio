// ============================================================================
// ToolCenterDetailViews.swift
// ============================================================================
// ETOS LLM Studio
//
// watchOS 工具中心页的 MCP、内置工具与快捷指令详情视图。
// ============================================================================

import Foundation
import SwiftUI
import ETOSCore

struct WatchBuiltInToolDetailView: View {
    let kind: ToolCatalogBuiltInToolKind
    let currentSessionMemoryIsolationActive: Bool
    let currentSessionIsolationActive: Bool
    @Binding var enableMemory: Bool
    @Binding var enableMemoryWrite: Bool
    @Binding var enableMemoryActiveRetrieval: Bool
    @Binding var memoryTopK: Int

    @ObservedObject private var appToolManager = AppToolManager.shared

    private var numberFormatter: NumberFormatter {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 0
        return formatter
    }

    private var state: ToolCatalogBuiltInToolState {
        ToolCatalogSupport.builtInToolStates(
            enableMemory: enableMemory,
            enableMemoryWrite: enableMemoryWrite,
            enableMemoryActiveRetrieval: enableMemoryActiveRetrieval,
            memoryTopK: memoryTopK,
            enableWidgetTool: appToolManager.isToolEnabled(.showWidget),
            enableAskUserInputTool: appToolManager.isToolEnabled(.askUserInput),
            enableGetSystemTimeTool: appToolManager.isToolEnabled(.getSystemTime),
            isMemoryIsolated: currentSessionMemoryIsolationActive,
            isToolIsolated: currentSessionIsolationActive
        ).first(where: { $0.kind == kind }) ?? ToolCatalogBuiltInToolState(
            kind: kind,
            isConfiguredEnabled: false,
            isAvailableInCurrentSession: false,
            statusReason: fallbackStatusReason(for: kind)
        )
    }

    var body: some View {
        List {
            Section(NSLocalizedString("工具信息", comment: "Tool info section")) {
                Text(title)
                Text(subtitle)
                    .etFont(.caption2)
                    .foregroundStyle(.secondary)
            }

            Section(NSLocalizedString("当前状态", comment: "Current status section")) {
                Text(statusText(for: state))
                    .etFont(.caption2)
                    .foregroundStyle(state.isAvailableInCurrentSession ? .green : .secondary)
            }

            switch kind {
            case .memoryWrite:
                Section(NSLocalizedString("启用状态", comment: "Enable status")) {
                    Toggle(
                        NSLocalizedString("启用记忆系统", comment: "Enable long-term memory"),
                        isOn: $enableMemory
                    )
                    Toggle(
                        NSLocalizedString("允许写入新的记忆", comment: "Allow memory writing"),
                        isOn: $enableMemoryWrite
                    )
                    .disabled(!enableMemory)
                }
            case .memorySearch:
                Section(NSLocalizedString("启用状态", comment: "Enable status")) {
                    Toggle(
                        NSLocalizedString("启用记忆系统", comment: "Enable long-term memory"),
                        isOn: $enableMemory
                    )
                    Toggle(
                        NSLocalizedString("主动检索", comment: "Active retrieval toggle title"),
                        isOn: $enableMemoryActiveRetrieval
                    )
                    .disabled(!enableMemory)
                    HStack {
                        Text(NSLocalizedString("Top K", comment: "Memory search top k label"))
                        Spacer()
                        TextField(
                            "0",
                            value: $memoryTopK,
                            formatter: numberFormatter
                        )
                        .multilineTextAlignment(.trailing)
                        .frame(width: 52)
                    }
                }
            case .widgetCard:
                Section(NSLocalizedString("启用状态", comment: "Enable status")) {
                    Toggle(
                        NSLocalizedString("启用显示网页卡片工具", comment: "Enable show widget built-in tool"),
                        isOn: Binding(
                            get: { appToolManager.isToolEnabled(.showWidget) },
                            set: { appToolManager.setToolEnabled(kind: .showWidget, isEnabled: $0) }
                        )
                    )
                }
            case .askUserInput:
                Section(NSLocalizedString("启用状态", comment: "Enable status")) {
                    Toggle(
                        NSLocalizedString("启用询问用户选项工具", comment: "Enable ask user input built-in tool"),
                        isOn: Binding(
                            get: { appToolManager.isToolEnabled(.askUserInput) },
                            set: { appToolManager.setToolEnabled(kind: .askUserInput, isEnabled: $0) }
                        )
                    )
                }
            case .getSystemTime:
                Section(NSLocalizedString("启用状态", comment: "Enable status")) {
                    Toggle(
                        NSLocalizedString("启用获取系统时间工具", comment: "Enable get system time built-in tool"),
                        isOn: Binding(
                            get: { appToolManager.isToolEnabled(.getSystemTime) },
                            set: { appToolManager.setToolEnabled(kind: .getSystemTime, isEnabled: $0) }
                        )
                    )
                }
            @unknown default:
                Section(NSLocalizedString("当前状态", comment: "Current status section")) {
                    Text(NSLocalizedString("该工具类型暂未提供可编辑设置。", comment: "Unknown built-in tool settings fallback"))
                        .etFont(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle(NSLocalizedString("工具设置", comment: "Tool settings title"))
    }

    private var title: String {
        switch kind {
        case .memoryWrite:
            return NSLocalizedString("记忆系统写入", comment: "Memory write tool title")
        case .memorySearch:
            return NSLocalizedString("记忆系统主动检索", comment: "Memory search tool title")
        case .widgetCard:
            return NSLocalizedString("显示网页卡片", comment: "Built-in widget tool title")
        case .askUserInput:
            return NSLocalizedString("询问用户选项", comment: "Built-in ask user input tool title")
        case .getSystemTime:
            return NSLocalizedString("获取系统时间", comment: "Get system time tool title")
        @unknown default:
            return NSLocalizedString("内置工具", comment: "Built-in tool fallback title")
        }
    }

    private var subtitle: String {
        switch kind {
        case .memoryWrite:
            return NSLocalizedString("允许模型调用 save_memory，将有长期价值的信息写入记忆。", comment: "Memory write tool subtitle")
        case .memorySearch:
            return NSLocalizedString("允许模型调用 search_memory，在回答前主动检索记忆。", comment: "Memory search tool subtitle")
        case .widgetCard:
            return NSLocalizedString("允许模型调用 show_widget，在对话中渲染 HTML 网页卡片。", comment: "Built-in widget tool subtitle")
        case .askUserInput:
            return NSLocalizedString("允许模型调用 ask_user_input，在回答前向用户发起结构化问答。", comment: "Built-in ask user input tool subtitle")
        case .getSystemTime:
            return NSLocalizedString("允许模型调用 get_system_time，免审批获取当前设备时间，解决 KV 缓存时间感知问题。", comment: "Get system time tool subtitle")
        @unknown default:
            return NSLocalizedString("该内置工具当前可按配置参与聊天。", comment: "Built-in tool fallback subtitle")
        }
    }

    private func fallbackStatusReason(for kind: ToolCatalogBuiltInToolKind) -> ToolCatalogBuiltInToolStatusReason {
        switch kind {
        case .widgetCard:
            return .widgetDisabled
        case .askUserInput:
            return .askUserInputDisabled
        case .getSystemTime:
            return .getSystemTimeDisabled
        case .memoryWrite, .memorySearch:
            return .memoryDisabled
        @unknown default:
            return .memoryDisabled
        }
    }

    private func statusText(for state: ToolCatalogBuiltInToolState) -> String {
        if state.statusReason == .isolatedBySession {
            return NSLocalizedString("当前会话已屏蔽相关上下文，因此不会实际启用该工具。", comment: "Tool unavailable due to session isolation")
        }
        switch state.kind {
        case .memoryWrite:
            switch state.statusReason {
            case .enabled:
                return NSLocalizedString("已允许写入新的记忆。", comment: "Memory write enabled")
            case .memoryDisabled:
                return NSLocalizedString("记忆系统总开关已关闭。", comment: "Memory system disabled")
            case .memoryWriteDisabled:
                return NSLocalizedString("当前未允许写入新的记忆。", comment: "Memory write disabled")
            case .isolatedBySession:
                return NSLocalizedString("当前会话已屏蔽相关上下文，因此不会实际启用该工具。", comment: "Tool unavailable due to session isolation")
            case .activeRetrievalDisabled, .zeroTopK, .widgetDisabled, .askUserInputDisabled, .getSystemTimeDisabled:
                return NSLocalizedString("当前未允许写入新的记忆。", comment: "Memory write fallback")
            @unknown default:
                return NSLocalizedString("当前未允许写入新的记忆。", comment: "Memory write unknown status fallback")
            }
        case .memorySearch:
            switch state.statusReason {
            case .enabled:
                return String(
                    format: NSLocalizedString("已允许主动检索，Top K = %d。", comment: "Memory search enabled with top k"),
                    state.memoryTopK
                )
            case .memoryDisabled:
                return NSLocalizedString("记忆系统总开关已关闭。", comment: "Memory system disabled")
            case .activeRetrievalDisabled:
                return NSLocalizedString("当前未允许主动检索。", comment: "Memory search disabled")
            case .zeroTopK:
                return NSLocalizedString("当前 Top K 为 0，聊天时不会暴露检索工具。", comment: "Memory search top k zero")
            case .isolatedBySession:
                return NSLocalizedString("当前会话已屏蔽相关上下文，因此不会实际启用该工具。", comment: "Tool unavailable due to session isolation")
            case .memoryWriteDisabled, .widgetDisabled, .askUserInputDisabled, .getSystemTimeDisabled:
                return NSLocalizedString("当前未允许主动检索。", comment: "Memory search fallback")
            @unknown default:
                return NSLocalizedString("当前未允许主动检索。", comment: "Memory search unknown status fallback")
            }
        case .widgetCard:
            switch state.statusReason {
            case .enabled:
                return NSLocalizedString("已启用网页卡片渲染能力。", comment: "Built-in widget enabled status")
            case .widgetDisabled:
                return NSLocalizedString("当前未启用网页卡片渲染能力。", comment: "Built-in widget disabled status")
            case .memoryDisabled, .memoryWriteDisabled, .activeRetrievalDisabled, .zeroTopK, .isolatedBySession, .askUserInputDisabled, .getSystemTimeDisabled:
                return NSLocalizedString("当前未启用网页卡片渲染能力。", comment: "Built-in widget disabled status fallback")
            @unknown default:
                return NSLocalizedString("当前未启用网页卡片渲染能力。", comment: "Built-in widget unknown status fallback")
            }
        case .askUserInput:
            switch state.statusReason {
            case .enabled:
                return NSLocalizedString("已启用结构化问答能力。", comment: "Built-in ask user input enabled status")
            case .askUserInputDisabled:
                return NSLocalizedString("当前未启用结构化问答能力。", comment: "Built-in ask user input disabled status")
            case .memoryDisabled, .memoryWriteDisabled, .activeRetrievalDisabled, .zeroTopK, .isolatedBySession, .widgetDisabled, .getSystemTimeDisabled:
                return NSLocalizedString("当前未启用结构化问答能力。", comment: "Built-in ask user input disabled status fallback")
            @unknown default:
                return NSLocalizedString("当前未启用结构化问答能力。", comment: "Built-in ask user input unknown status fallback")
            }
        case .getSystemTime:
            switch state.statusReason {
            case .enabled:
                return NSLocalizedString("已启用系统时间获取能力。", comment: "Get system time enabled status")
            case .getSystemTimeDisabled:
                return NSLocalizedString("当前未启用获取系统时间工具。", comment: "Get system time disabled status")
            case .memoryDisabled, .memoryWriteDisabled, .activeRetrievalDisabled, .zeroTopK, .isolatedBySession, .widgetDisabled, .askUserInputDisabled:
                return NSLocalizedString("当前未启用获取系统时间工具。", comment: "Get system time disabled status fallback")
            @unknown default:
                return NSLocalizedString("当前未启用获取系统时间工具。", comment: "Get system time unknown status fallback")
            }
        @unknown default:
            return NSLocalizedString("该工具当前状态未知。", comment: "Built-in tool unknown kind fallback")
        }
    }
}

struct WatchMCPToolCenterDetailView: View {
    let serverID: UUID
    let tool: MCPToolDescription
    let currentSessionIsolationActive: Bool

    @ObservedObject private var manager = MCPManager.shared
    @ObservedObject private var shortcutManager = ShortcutToolManager.shared
    @ObservedObject private var appConfig = AppConfigStore.shared

    var body: some View {
        List {
            Section(NSLocalizedString("工具信息", comment: "Tool info section")) {
                Text(tool.toolId)
                if let desc = tool.description, !desc.isEmpty {
                    Text(desc)
                        .etFont(.caption2)
                        .foregroundStyle(.secondary)
                }
                if let schemaSummary = ToolCatalogSupport.schemaSummary(for: tool.inputSchema, fieldLimit: 4) {
                    Text(String(format: NSLocalizedString("Schema: %@", comment: "Tool schema summary"), schemaSummary))
                        .etFont(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }

            Section(NSLocalizedString("当前状态", comment: "Current status section")) {
                Text(currentStatusText)
                    .etFont(.caption2)
                    .foregroundStyle(currentStatusColor)
            }

            Section(NSLocalizedString("启用状态", comment: "Enable status")) {
                Toggle(NSLocalizedString("启用", comment: "Enable"), isOn: toolBinding)
            }

            Section(
                header: Text(NSLocalizedString("Tool presentation", comment: "")),
                footer: Text(
                    NSLocalizedString(
                        "Overrides how this tool is exposed to the model. Inherit uses the server setting, then the global mode in Tool Center.",
                        comment: ""
                    )
                )
                .etFont(.footnote)
                .foregroundStyle(.secondary)
            ) {
                LabeledContent(
                    NSLocalizedString("Effective in chat", comment: ""),
                    value: effectivePresentationState.displayName
                )
                Picker(
                    NSLocalizedString("Presentation policy", comment: ""),
                    selection: toolPresentationPolicyBinding
                ) {
                    ForEach(ToolPresentationOverridePolicy.allCases, id: \.self) { policy in
                        Text(policy.displayName).tag(policy)
                    }
                }
            }

            Section(
                header: Text(NSLocalizedString("审批策略", comment: "Approval policy")),
                footer: Text(NSLocalizedString("默认每次询问，可在这里按工具单独调整。", comment: "Approval policy footer"))
                    .etFont(.footnote)
                    .foregroundStyle(.secondary)
            ) {
                Picker(NSLocalizedString("审批策略", comment: "Approval policy"), selection: toolApprovalPolicyBinding) {
                    ForEach(MCPToolApprovalPolicy.allCases, id: \.self) { policy in
                        Text(policy.displayName).tag(policy)
                    }
                }
            }
        }
        .navigationTitle(NSLocalizedString("工具设置", comment: "Tool settings title"))
        .guidePageContext(
            descriptor: GuidePageDescriptor(
                id: guidePageID,
                title: String(format: NSLocalizedString("MCP 工具：%@", comment: "MCP 工具向导上下文标题"), tool.toolId),
                documents: [GuideDocumentReference(id: "mcp-tools", title: "MCP Toolbox")],
                tools: [GuidePageTool(definition: GuideToolCatalog.updateMCPTool, access: .proposeChange)]
            ),
            snapshot: {
                guard let server = currentServer else { return .empty }
                return GuideMCPToolSettingsSupport.snapshot(server: server, tool: tool)
            },
            buildProposal: { call, _ in
                guard let server = currentServer else { throw GuideError.invalidToolArguments }
                return try GuideMCPToolSettingsSupport.buildProposal(call: call, pageID: guidePageID, server: server, tool: tool)
            },
            execute: { proposal in
                guard let server = currentServer else { throw GuideError.invalidToolArguments }
                let application = try GuideMCPToolSettingsSupport.apply(proposal, server: server, tool: tool)
                manager.setToolEnabled(serverID: serverID, toolId: tool.toolId, isEnabled: application.enabled)
                manager.setToolApprovalPolicy(serverID: serverID, toolId: tool.toolId, policy: application.approvalPolicy)
                try await manager.setToolPresentationPolicy(
                    serverID: serverID,
                    toolId: tool.toolId,
                    policy: application.presentationPolicy
                )
                return application.execution
            }
        )
        .watchGuideEntry()
    }

    private var currentServer: MCPServerConfiguration? {
        manager.servers.first(where: { $0.id == serverID })
    }

    private var effectivePresentationState: ToolCatalogPresentationState {
        WatchToolPresentationLiveSummary.mcpToolState(
            server: currentServer,
            toolID: tool.toolId,
            appConfig: appConfig,
            mcpManager: manager,
            shortcutManager: shortcutManager,
            isToolIsolated: currentSessionIsolationActive
        )
    }

    private var toolPresentationPolicyBinding: Binding<ToolPresentationOverridePolicy> {
        Binding {
            manager.toolPresentationPolicy(serverID: serverID, toolId: tool.toolId)
        } set: { newValue in
            Task {
                try? await manager.setToolPresentationPolicy(
                    serverID: serverID,
                    toolId: tool.toolId,
                    policy: newValue
                )
            }
        }
    }

    private var guidePageID: GuidePageID {
        GuidePageID(rawValue: "watch-tool-center-mcp-tool-\(serverID.uuidString.lowercased())-\(tool.toolId)")
    }

    private var currentStatusText: String {
        if currentSessionIsolationActive {
            return NSLocalizedString("当前会话已屏蔽相关上下文，因此不会实际启用该工具。", comment: "Tool unavailable due to session isolation")
        }
        if !manager.chatToolsEnabled {
            return NSLocalizedString("总开关关闭后，下面的单项配置会保留，但聊天时不会实际暴露这些工具。", comment: "Global switch off explanation")
        }
        if !manager.isToolEnabled(serverID: serverID, toolId: tool.toolId) {
            return NSLocalizedString("已停用。", comment: "Tool disabled status")
        }
        if manager.approvalPolicy(serverID: serverID, toolId: tool.toolId) == .alwaysDeny {
            return NSLocalizedString("当前审批策略为始终拒绝，聊天时不会调用该工具。", comment: "Tool always deny status")
        }
        return NSLocalizedString("该工具当前可参与聊天。", comment: "Tool available in chat")
    }

    private var currentStatusColor: Color {
        if currentSessionIsolationActive
            || !manager.chatToolsEnabled
            || !manager.isToolEnabled(serverID: serverID, toolId: tool.toolId)
            || manager.approvalPolicy(serverID: serverID, toolId: tool.toolId) == .alwaysDeny {
            return .secondary
        }
        return .green
    }

    private var toolBinding: Binding<Bool> {
        Binding {
            manager.isToolEnabled(serverID: serverID, toolId: tool.toolId)
        } set: { newValue in
            manager.setToolEnabled(serverID: serverID, toolId: tool.toolId, isEnabled: newValue)
        }
    }

    private var toolApprovalPolicyBinding: Binding<MCPToolApprovalPolicy> {
        Binding {
            manager.approvalPolicy(serverID: serverID, toolId: tool.toolId)
        } set: { newValue in
            manager.setToolApprovalPolicy(serverID: serverID, toolId: tool.toolId, policy: newValue)
        }
    }
}

struct WatchSkillToolCategoryDetailView: View {
    let currentSessionIsolationActive: Bool
    let showEnabledOnly: Bool

    @ObservedObject private var manager = SkillManager.shared

    private var filteredSkills: [SkillMetadata] {
        manager.skills
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            .filter { skill in
                showEnabledOnly ? manager.isSkillEnabled(skill.name) : true
            }
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(NSLocalizedString("Agent Skills", comment: "Agent Skills detail title"))
                    Text(NSLocalizedString("把已安装技能通过 use_skill 暴露给模型。", comment: "Agent Skills intro summary"))
                        .etFont(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Section(
                header: Text(NSLocalizedString("启用状态", comment: "Enable status")),
                footer: Text(skillGroupFooterText)
                    .etFont(.caption2)
                    .foregroundStyle(.secondary)
            ) {
                Toggle(NSLocalizedString("向模型暴露 Agent Skills（use_skill）", comment: ""),
                    isOn: Binding(
                        get: { manager.chatToolsEnabled },
                        set: { manager.setChatToolsEnabled($0) }
                    )
                )
            }

            Section(header: Text(NSLocalizedString("技能", comment: "Skills section title"))) {
                if manager.skills.isEmpty {
                    Text(NSLocalizedString("当前还没有已安装技能，可在 Agent Skills 页面添加。", comment: "没有已安装技能提示"))
                        .foregroundStyle(.secondary)
                } else if filteredSkills.isEmpty {
                    Text(NSLocalizedString("当前没有匹配的工具。", comment: "No matching tools in tool center"))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(filteredSkills) { skill in
                        HStack(alignment: .top, spacing: 8) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(skill.name)
                                Text(skill.description)
                                    .etFont(.caption2)
                                    .foregroundStyle(.secondary)
                                Text(skillStatusText(for: skill))
                                    .etFont(.caption2)
                                    .foregroundStyle(skillStatusColor(for: skill))
                            }
                            Spacer(minLength: 4)
                            Toggle(
                                "",
                                isOn: Binding(
                                    get: { manager.isSkillEnabled(skill.name) },
                                    set: { manager.setSkillEnabled(name: skill.name, isEnabled: $0) }
                                )
                            )
                            .labelsHidden()
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .navigationTitle(NSLocalizedString("Agent Skills", comment: "Agent Skills navigation title"))
    }

    private var skillGroupFooterText: String {
        var lines = [NSLocalizedString("统一查看已安装技能，并集中调整聊天暴露与单项启用状态。", comment: "Agent Skills 工具中心页脚")]
        if !manager.chatToolsEnabled {
            lines.append(NSLocalizedString("总开关关闭后，下面的单项启用状态会保留，但聊天时不会实际暴露这些技能。", comment: "Agent Skills 总开关关闭提示"))
        }
        return lines.joined(separator: "\n\n")
    }

    private func skillStatusText(for skill: SkillMetadata) -> String {
        if currentSessionIsolationActive {
            return NSLocalizedString("当前会话已屏蔽相关上下文，因此不会实际启用该工具。", comment: "工具因会话隔离不可用原因")
        }
        if !manager.chatToolsEnabled {
            return NSLocalizedString("总开关关闭后，下面的单项启用状态会保留，但聊天时不会实际暴露这些技能。", comment: "Agent Skills 总开关关闭提示")
        }
        return manager.isSkillEnabled(skill.name)
            ? NSLocalizedString("该技能当前可参与聊天。", comment: "Agent Skills 可参与聊天状态")
            : NSLocalizedString("已停用。", comment: "工具已停用状态")
    }

    private func skillStatusColor(for skill: SkillMetadata) -> Color {
        if currentSessionIsolationActive || !manager.chatToolsEnabled || !manager.isSkillEnabled(skill.name) {
            return .secondary
        }
        return .green
    }
}

struct WatchShortcutToolCategoryDetailView: View {
    let currentSessionIsolationActive: Bool
    let showEnabledOnly: Bool

    @ObservedObject private var manager = ShortcutToolManager.shared
    @ObservedObject private var mcpManager = MCPManager.shared
    @ObservedObject private var appConfig = AppConfigStore.shared

    private var filteredTools: [ShortcutToolDefinition] {
        manager.tools
            .sorted {
                $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
            }
            .filter { tool in
                showEnabledOnly ? tool.isEnabled : true
            }
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(NSLocalizedString("快捷指令工具", comment: "Shortcut tools section title"))
                    Text(NSLocalizedString("把已导入的 Siri 快捷指令作为聊天工具使用。", comment: "Shortcut tools intro summary"))
                        .etFont(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Section(
                header: Text(NSLocalizedString("启用状态", comment: "Enable status")),
                footer: Text(shortcutGroupFooterText)
                    .etFont(.caption2)
                    .foregroundStyle(.secondary)
            ) {
                Toggle(
                    NSLocalizedString("向模型暴露快捷指令工具", comment: "Expose shortcut tools to model"),
                    isOn: Binding(
                        get: { manager.chatToolsEnabled },
                        set: { manager.setChatToolsEnabled($0) }
                    )
                )
            }

            Section(header: Text(NSLocalizedString("快捷指令工具", comment: "Shortcut tools section title"))) {
                if manager.tools.isEmpty {
                    Text(NSLocalizedString("当前还没有已导入的快捷指令工具。", comment: "No imported shortcut tools"))
                        .foregroundStyle(.secondary)
                } else if filteredTools.isEmpty {
                    Text(NSLocalizedString("当前没有匹配的工具。", comment: "No matching tools in tool center"))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(filteredTools) { tool in
                        NavigationLink {
                            WatchShortcutToolCenterDetailView(
                                toolID: tool.id,
                                currentSessionIsolationActive: currentSessionIsolationActive
                            )
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(tool.displayName)
                                Text(tool.name)
                                    .etFont(.caption2)
                                    .foregroundStyle(.secondary)
                                Text(shortcutStatusText(for: tool))
                                    .etFont(.caption2)
                                    .foregroundStyle(shortcutStatusColor(for: tool))
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(NSLocalizedString("快捷指令工具", comment: "Shortcut tools section title"))
        .guideSettingsPageContext(
            id: "watch-tool-center-shortcut-tools",
            title: NSLocalizedString("快捷指令工具", comment: "快捷指令工具向导上下文标题"),
            documents: [GuideDocumentReference(id: "shortcut-tools", title: "Shortcut Toolbox")],
            settings: [
                .bool("chat_tools_enabled", label: NSLocalizedString("向模型暴露快捷指令工具", comment: "向导设置字段"), get: { manager.chatToolsEnabled }, set: { manager.setChatToolsEnabled($0) }),
                .readOnly("current_session_isolation_active", label: NSLocalizedString("当前会话屏蔽工具上下文", comment: "向导设置字段"), value: { .bool(currentSessionIsolationActive) }),
                .readOnly("visible_tools", label: NSLocalizedString("快捷指令工具", comment: "向导设置字段"), value: {
                    let count = WatchToolPresentationLiveSummary.candidateCount(
                        mcpManager: mcpManager,
                        shortcutManager: manager,
                        isToolIsolated: currentSessionIsolationActive
                    )
                    let settings = ToolPresentationSettings(store: appConfig)
                    return .array(filteredTools.map { tool in
                        let state = ToolCatalogSupport.presentationState(
                            toolPolicy: tool.presentationPolicy,
                            candidateCount: count,
                            settings: settings
                        )
                        return .dictionary([
                            "id": .string(tool.id.uuidString),
                            "shortcut_name": .string(tool.name),
                            "display_name": .string(tool.displayName),
                            "description": .string(tool.effectiveDescription),
                            "enabled": .bool(tool.isEnabled),
                            "run_mode": .string(tool.runModeHint.rawValue),
                            "presentation_policy": .string(tool.presentationPolicy.rawValue),
                            "effective_presentation": .string(state.isDeferred ? "deferred" : "eager")
                        ])
                    })
                })
            ]
        )
        .watchGuideEntry()
    }

    private var shortcutGroupFooterText: String {
        var lines = [NSLocalizedString("统一查看已导入的快捷指令工具，并集中调整启用状态、运行模式与描述。", comment: "Shortcut tools footer")]
        if !manager.chatToolsEnabled {
            lines.append(NSLocalizedString("总开关关闭后，下面的单项配置会保留，但聊天时不会实际暴露这些工具。", comment: "Global switch off explanation"))
        }
        return lines.joined(separator: "\n\n")
    }

    private func shortcutStatusText(for tool: ShortcutToolDefinition) -> String {
        if currentSessionIsolationActive {
            return NSLocalizedString("当前会话已屏蔽相关上下文，因此不会实际启用该工具。", comment: "Tool unavailable due to session isolation")
        }
        if !manager.chatToolsEnabled {
            return NSLocalizedString("总开关关闭后，下面的单项配置会保留，但聊天时不会实际暴露这些工具。", comment: "Global switch off explanation")
        }
        guard tool.isEnabled else {
            return NSLocalizedString("已停用。", comment: "Tool disabled status")
        }
        let state = WatchToolPresentationLiveSummary.shortcutState(
            tool: tool,
            appConfig: appConfig,
            mcpManager: mcpManager,
            shortcutManager: manager,
            isToolIsolated: currentSessionIsolationActive
        )
        return "\(NSLocalizedString("已启用", comment: "")) · \(state.displayName)"
    }

    private func shortcutStatusColor(for tool: ShortcutToolDefinition) -> Color {
        if currentSessionIsolationActive || !manager.chatToolsEnabled || !tool.isEnabled {
            return .secondary
        }
        return .green
    }
}

struct WatchShortcutToolCenterDetailView: View {
    let toolID: UUID
    let currentSessionIsolationActive: Bool

    @ObservedObject private var manager = ShortcutToolManager.shared
    @ObservedObject private var mcpManager = MCPManager.shared
    @ObservedObject private var appConfig = AppConfigStore.shared
    @State private var descriptionDraft: String = ""

    private var tool: ShortcutToolDefinition? {
        manager.tools.first(where: { $0.id == toolID })
    }

    var body: some View {
        List {
            if let tool {
                Section(NSLocalizedString("工具信息", comment: "Tool info section")) {
                    Text(tool.displayName)
                    Text(tool.name)
                        .etFont(.caption2)
                        .foregroundStyle(.secondary)
                    if let importStatusText = importStatusText(for: tool) {
                        Text(importStatusText)
                            .etFont(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Section(NSLocalizedString("当前状态", comment: "Current status section")) {
                    Text(currentStatusText(for: tool))
                        .etFont(.caption2)
                        .foregroundStyle(currentStatusColor(for: tool))
                }

                Section(NSLocalizedString("启用状态", comment: "Enable status")) {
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
                            shortcutManager: manager,
                            isToolIsolated: currentSessionIsolationActive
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

                Section(NSLocalizedString("运行模式", comment: "Run mode section title")) {
                    Picker(
                        NSLocalizedString("运行模式", comment: "Run mode picker title"),
                        selection: Binding(
                            get: { tool.runModeHint },
                            set: { manager.setRunModeHint(id: tool.id, runModeHint: $0) }
                        )
                    ) {
                        Text(NSLocalizedString("直连优先", comment: "Shortcut run mode direct preferred"))
                            .tag(ShortcutRunModeHint.direct)
                        Text(NSLocalizedString("桥接优先", comment: "Shortcut run mode bridge preferred"))
                            .tag(ShortcutRunModeHint.bridge)
                    }
                }

                Section(NSLocalizedString("自定义描述", comment: "Custom description section")) {
                    TextField(
                        NSLocalizedString("自定义描述", comment: "Custom description section"),
                        text: $descriptionDraft
                    )
                    Button(NSLocalizedString("保存", comment: "Save")) {
                        manager.updateUserDescription(id: tool.id, description: descriptionDraft)
                    }
                    Button(NSLocalizedString("重新生成", comment: "Regenerate description")) {
                        Task {
                            await manager.regenerateDescriptionWithLLM(for: tool.id)
                        }
                    }
                }
            } else {
                Text(NSLocalizedString("快捷指令不存在或已被删除。", comment: "Shortcut tool missing"))
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle(NSLocalizedString("工具设置", comment: "Tool settings title"))
        .guidePageContext(
            descriptor: GuidePageDescriptor(
                id: guidePageID,
                title: tool.map {
                    String(format: NSLocalizedString("快捷指令工具：%@", comment: "快捷指令工具向导上下文标题"), $0.displayName)
                } ?? NSLocalizedString("快捷指令工具", comment: "快捷指令工具向导上下文标题"),
                documents: [GuideDocumentReference(id: "shortcut-tools", title: "Shortcut Toolbox")],
                tools: [GuidePageTool(definition: GuideToolCatalog.updateShortcutTool, access: .proposeChange)]
            ),
            snapshot: {
                guard let tool else { return .empty }
                return GuideShortcutToolSettingsSupport.snapshot(tool)
            },
            buildProposal: { call, _ in
                guard let tool else { throw GuideError.invalidToolArguments }
                return try GuideShortcutToolSettingsSupport.buildProposal(call: call, pageID: guidePageID, tool: tool)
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
                descriptionDraft = application.userDescription
                return application.execution
            }
        )
        .watchGuideEntry()
        .onAppear {
            descriptionDraft = tool?.userDescription ?? ""
        }
    }

    private var guidePageID: GuidePageID {
        GuidePageID(rawValue: "watch-tool-center-shortcut-tool-\(toolID.uuidString.lowercased())")
    }

    private func currentStatusText(for tool: ShortcutToolDefinition) -> String {
        if currentSessionIsolationActive {
            return NSLocalizedString("当前会话已屏蔽相关上下文，因此不会实际启用该工具。", comment: "Tool unavailable due to session isolation")
        }
        if !manager.chatToolsEnabled {
            return NSLocalizedString("总开关关闭后，下面的单项配置会保留，但聊天时不会实际暴露这些工具。", comment: "Global switch off explanation")
        }
        return tool.isEnabled
            ? NSLocalizedString("该工具当前可参与聊天。", comment: "Tool available in chat")
            : NSLocalizedString("已停用。", comment: "Tool disabled status")
    }

    private func currentStatusColor(for tool: ShortcutToolDefinition) -> Color {
        if currentSessionIsolationActive || !manager.chatToolsEnabled || !tool.isEnabled {
            return .secondary
        }
        return .green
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
