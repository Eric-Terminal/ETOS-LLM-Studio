// ============================================================================
// ToolCenterView.swift
// ============================================================================
// ToolCenterView 界面 (iOS)
// - 统一预览聊天工具
// - 在同一入口集中调整启用状态与关键设置
// ============================================================================

import SwiftUI
import ETOSCore

struct ToolCenterView: View {
    @EnvironmentObject var viewModel: ChatViewModel

    @StateObject var appToolManager = AppToolManager.shared
    @StateObject var mcpManager = MCPManager.shared
    @StateObject var shortcutManager = ShortcutToolManager.shared
    @StateObject var skillManager = SkillManager.shared
    @StateObject var toolPermissionCenter = ToolPermissionCenter.shared

    @ObservedObject var appConfig = AppConfigStore.shared

    @State var searchText: String = ""
    @State var showEnabledOnly: Bool = false
    @State var isShowingIntroDetails = false
    @State var isShowingBuiltInIntroDetails = false

    var currentSessionIsolationActive: Bool {
        viewModel.currentSession?.isToolContextIsolationActive ?? false
    }

    var currentSessionMemoryIsolationActive: Bool {
        viewModel.currentSession?.isMemoryContextIsolationActive ?? false
    }

    var enableMemory: Bool {
        viewModel.enableMemory
    }

    var enableMemoryWrite: Bool {
        viewModel.enableMemoryWrite
    }

    var enableMemoryActiveRetrieval: Bool {
        viewModel.enableMemoryActiveRetrieval
    }

    var memoryTopK: Int {
        appConfig.memoryTopK
    }

    var builtInStates: [ToolCatalogBuiltInToolState] {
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
        )
    }

    var configuredBuiltInCount: Int {
        ToolCatalogSupport.configuredEnabledCount(for: builtInStates)
    }

    var availableBuiltInCount: Int {
        ToolCatalogSupport.availableCount(for: builtInStates)
    }

    var filteredBuiltInStates: [ToolCatalogBuiltInToolState] {
        let matchesGroup = matchesSearch(
            for: [
                NSLocalizedString("内置工具", comment: "Built-in tools section title"),
                NSLocalizedString("启用记忆系统", comment: "Enable long-term memory"),
                NSLocalizedString("内置工具会直接影响聊天时是否向模型暴露记忆能力、网页卡片渲染能力与结构化问答能力。", comment: "Built-in tools footer")
            ]
        )
        return builtInStates.filter { state in
            guard matchesGroup || matchesSearch(for: builtInKeywords(for: state.kind)) else { return false }
            if showEnabledOnly {
                return state.isConfiguredEnabled
            }
            return true
        }
    }

    var isBuiltInSectionVisible: Bool {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty {
            return true
        }
        if !filteredBuiltInStates.isEmpty {
            return true
        }
        return matchesSearch(
            for: [
                NSLocalizedString("内置工具", comment: "Built-in tools section title"),
                NSLocalizedString("启用记忆系统", comment: "Enable long-term memory"),
                NSLocalizedString("内置工具会直接影响聊天时是否向模型暴露记忆能力、网页卡片渲染能力与结构化问答能力。", comment: "Built-in tools footer")
            ]
        )
    }

    var mcpCatalogTools: [MCPAvailableTool] {
        ToolCatalogSupport.mcpCatalogTools(
            servers: mcpManager.servers,
            statuses: mcpManager.serverStatuses
        )
    }

    var filteredMCPTools: [MCPAvailableTool] {
        ToolCatalogSupport.sortedMCPCatalogTools(mcpCatalogTools)
            .filter { available in
                let keywords = [
                    available.tool.toolId,
                    available.server.displayName,
                    available.tool.description ?? "",
                    available.internalName
                ]
                guard matchesSearch(for: keywords) else { return false }
                if showEnabledOnly {
                    return mcpManager.isToolEnabled(serverID: available.server.id, toolId: available.tool.toolId)
                }
                return true
        }
    }

    var isMCPSectionVisible: Bool {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty {
            return true
        }
        if !filteredMCPTools.isEmpty {
            return true
        }
        return matchesSearch(
            for: [
                NSLocalizedString("MCP 工具", comment: "MCP tools section title"),
                NSLocalizedString("向模型暴露 MCP 工具", comment: "Expose MCP tools to model")
            ]
        )
    }

    var filteredShortcutTools: [ShortcutToolDefinition] {
        shortcutManager.tools
            .sorted {
                $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
            }
            .filter { tool in
                let keywords = [
                    tool.displayName,
                    tool.name,
                    tool.effectiveDescription
                ]
                guard matchesSearch(for: keywords) else { return false }
                if showEnabledOnly {
                    return tool.isEnabled
                }
                return true
            }
    }

    var filteredSkills: [SkillMetadata] {
        skillManager.skills
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            .filter { skill in
                let keywords = [
                    skill.name,
                    skill.description,
                    skill.compatibility ?? "",
                    "Agent Skills",
                    "use_skill"
                ]
                guard matchesSearch(for: keywords) else { return false }
                if showEnabledOnly {
                    return skillManager.isSkillEnabled(skill.name)
                }
                return true
            }
    }

    var isSkillsSectionVisible: Bool {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty {
            return true
        }
        if !filteredSkills.isEmpty {
            return true
        }
        return matchesSearch(
            for: [
                "Agent Skills",
                "use_skill",
                NSLocalizedString("向模型暴露 Agent Skills（use_skill）", comment: "Expose Agent Skills to model")
            ]
        )
    }

    var isShortcutSectionVisible: Bool {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty {
            return true
        }
        if !filteredShortcutTools.isEmpty {
            return true
        }
        return matchesSearch(
            for: [
                NSLocalizedString("快捷指令工具", comment: "Shortcut tools section title"),
                NSLocalizedString("向模型暴露快捷指令工具", comment: "Expose shortcut tools to model")
            ]
        )
    }

    var configuredMCPCount: Int {
        mcpCatalogTools.filter {
            mcpManager.isToolEnabled(serverID: $0.server.id, toolId: $0.tool.toolId)
        }.count
    }

    var availableMCPCount: Int {
        guard mcpManager.chatToolsEnabled, !currentSessionIsolationActive else { return 0 }
        return mcpCatalogTools.filter {
            mcpManager.isToolEnabled(serverID: $0.server.id, toolId: $0.tool.toolId)
            && mcpManager.approvalPolicy(serverID: $0.server.id, toolId: $0.tool.toolId) != .alwaysDeny
            && !isBlockedMemoryManagementTool($0)
        }.count
    }

    func isBlockedMemoryManagementTool(_ available: MCPAvailableTool) -> Bool {
        currentSessionMemoryIsolationActive
            && MCPBuiltInAppToolServer.category(for: available.server.id) == .memory
    }

    var configuredShortcutCount: Int {
        shortcutManager.tools.filter(\.isEnabled).count
    }

    var configuredSkillCount: Int {
        skillManager.skills.filter { skillManager.isSkillEnabled($0.name) }.count
    }

    var availableShortcutCount: Int {
        guard shortcutManager.chatToolsEnabled, !currentSessionIsolationActive else { return 0 }
        return configuredShortcutCount
    }

    var availableSkillCount: Int {
        guard skillManager.chatToolsEnabled, !currentSessionIsolationActive else { return 0 }
        return configuredSkillCount
    }

    var presentationOverview: ToolCatalogPresentationOverview {
        ToolPresentationLiveSummary.overview(
            appConfig: appConfig,
            availableBuiltInCount: availableBuiltInCount,
            hasAvailableSkills: availableSkillCount > 0,
            mcpManager: mcpManager,
            shortcutManager: shortcutManager,
            isToolIsolated: currentSessionIsolationActive,
            isMemoryIsolated: currentSessionMemoryIsolationActive
        )
    }

    var isPresentationOptimizationActive: Bool {
        appConfig.toolPresentationMode != .eager
            || appConfig.toolSchemaCompactionEnabled
            || presentationOverview.deferredCount > 0
    }

    var isPresentationSectionVisible: Bool {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return !showEnabledOnly || isPresentationOptimizationActive }
        let matched = matchesSearch(
            for: [
                NSLocalizedString("Tool presentation & context", comment: ""),
                NSLocalizedString("Tool presentation", comment: ""),
                appConfig.toolPresentationMode.displayName,
                appConfig.toolDeferredDeliveryTransport.displayName,
                NSLocalizedString("Compact large schemas", comment: ""),
                "inspect_tools",
                "call_tool",
                "tool_search",
                "Schema"
            ]
        )
        guard matched else { return false }
        return !showEnabledOnly || isPresentationOptimizationActive
    }

    var hasVisibleTools: Bool {
        isPresentationSectionVisible
        || isApprovalSectionVisible
        || isBuiltInSectionVisible
        || isMCPSectionVisible
        || isSkillsSectionVisible
        || isShortcutSectionVisible
    }

    var isApprovalSectionVisible: Bool {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return !showEnabledOnly || toolPermissionCenter.isAutomationActive }
        let matched = matchesSearch(
            for: [
                NSLocalizedString("审批自动化", comment: ""),
                ToolApprovalAutomationMode.smartAuto.displayName,
                ToolApprovalAutomationMode.countdown.displayName,
                ToolApprovalAutomationMode.manual.displayName
            ]
        )
        guard matched else { return false }
        return !showEnabledOnly || toolPermissionCenter.isAutomationActive
    }

    var body: some View {
        List {
            Section {
                settingsIntroCard(
                    title: NSLocalizedString("工具中心", comment: "Tool center intro title"),
                    summary: NSLocalizedString("先看当前会话能用什么，再按工具来源进入细分设置。", comment: "Tool center intro summary"),
                    details: NSLocalizedString("工具中心新版说明正文", comment: "Tool center intro details"),
                    isExpanded: $isShowingIntroDetails
                )
            }

            filterSection
            if isPresentationSectionVisible {
                toolPresentationOverviewSection
            }
            if isApprovalSectionVisible {
                approvalAutomationOverviewSection
            }
            if isBuiltInSectionVisible {
                builtInSection
            }
            if isMCPSectionVisible {
                mcpSection
            }
            if isSkillsSectionVisible {
                skillsSection
            }
            if isShortcutSectionVisible {
                shortcutSection
            }

            if !hasVisibleTools {
                Section {
                    Text(NSLocalizedString("当前没有匹配的工具。", comment: "No matching tools in tool center"))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle(NSLocalizedString("工具中心", comment: "Tool center title"))
        .searchable(
            text: $searchText,
            placement: .navigationBarDrawer(displayMode: .automatic),
            prompt: Text(NSLocalizedString("搜索工具", comment: "Search tools prompt"))
        )
        .onAppear {
            skillManager.reloadFromDisk()
        }
        .guideSettingsPageContext(
            id: "tool-center",
            title: NSLocalizedString("工具中心", comment: "工具中心向导上下文标题"),
            documents: [GuideDocumentReference(id: "settings-tools", title: "Tool Center")],
            settings: guideSettings
        )
    }

    private var guideSettings: [GuidePageSetting] {
        [
            .bool("built_in_tools_enabled", label: NSLocalizedString("向模型暴露内置工具", comment: "向导设置字段"), get: { appToolManager.chatToolsEnabled }, set: { appToolManager.setChatToolsEnabled($0) }),
            .bool("mcp_tools_enabled", label: NSLocalizedString("向模型暴露 MCP 工具", comment: "向导设置字段"), get: { mcpManager.chatToolsEnabled }, set: { mcpManager.setChatToolsEnabled($0) }),
            .bool("shortcut_tools_enabled", label: NSLocalizedString("向模型暴露快捷指令工具", comment: "向导设置字段"), get: { shortcutManager.chatToolsEnabled }, set: { shortcutManager.setChatToolsEnabled($0) }),
            .bool("agent_skills_enabled", label: NSLocalizedString("向模型暴露 Agent Skills", comment: "向导设置字段"), get: { skillManager.chatToolsEnabled }, set: { skillManager.setChatToolsEnabled($0) }),
            .string(
                "approval_mode",
                label: NSLocalizedString("tool.approval.mode.label", value: "Approval Mode", comment: "向导设置字段"),
                allowedValues: ToolApprovalAutomationMode.allCases.map(\.rawValue),
                allowsEmpty: false,
                get: { toolPermissionCenter.approvalMode.rawValue },
                set: {
                    if let mode = ToolApprovalAutomationMode.normalized($0) {
                        toolPermissionCenter.setApprovalMode(mode)
                    }
                }
            )
        ]
        + GuideToolPresentationSettingsSupport.settings(store: appConfig)
        + [
            .readOnly("session_tool_isolation", label: NSLocalizedString("当前会话工具隔离", comment: "向导设置字段"), value: { .bool(currentSessionIsolationActive) }),
            .readOnly("always_present_tool_count", label: NSLocalizedString("Always-present tools", comment: "向导设置字段"), value: { .int(presentationOverview.eagerCount) }),
            .readOnly("on_demand_tool_count", label: NSLocalizedString("On-demand tools", comment: "向导设置字段"), value: { .int(presentationOverview.deferredCount) }),
            .readOnly("configured_builtin_count", label: NSLocalizedString("已启用内置工具数", comment: "向导设置字段"), value: { .int(configuredBuiltInCount) }),
            .readOnly("configured_mcp_count", label: NSLocalizedString("已启用 MCP 工具数", comment: "向导设置字段"), value: { .int(configuredMCPCount) }),
            .readOnly("configured_shortcut_count", label: NSLocalizedString("已启用快捷指令工具数", comment: "向导设置字段"), value: { .int(configuredShortcutCount) }),
            .readOnly("configured_skill_count", label: NSLocalizedString("已启用 Agent Skill 数", comment: "向导设置字段"), value: { .int(configuredSkillCount) })
        ]
    }
}
