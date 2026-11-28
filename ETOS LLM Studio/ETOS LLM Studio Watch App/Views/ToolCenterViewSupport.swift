// ============================================================================
// ToolCenterViewSupport.swift
// ============================================================================
// ETOS LLM Studio
//
// watchOS 工具中心页的分类视图与详情视图支撑文件。
// ============================================================================

import Foundation
import SwiftUI
import ETOSCore

struct WatchMCPToolCategoryDetailView: View {
    let currentSessionIsolationActive: Bool
    let currentSessionMemoryIsolationActive: Bool
    let showEnabledOnly: Bool

    @ObservedObject private var manager = MCPManager.shared
    @ObservedObject private var shortcutManager = ShortcutToolManager.shared
    @ObservedObject private var appConfig = AppConfigStore.shared

    private var catalogTools: [MCPAvailableTool] {
        ToolCatalogSupport.mcpCatalogTools(
            servers: manager.servers,
            statuses: manager.serverStatuses
        )
    }

    private var filteredTools: [MCPAvailableTool] {
        ToolCatalogSupport.sortedMCPCatalogTools(catalogTools)
            .filter { available in
                showEnabledOnly
                    ? manager.isToolEnabled(serverID: available.server.id, toolId: available.tool.toolId)
                    : true
            }
    }

    var body: some View {
        List {
            Section(
                header: Text(NSLocalizedString("启用状态", comment: "Enable status")),
                footer: Text(mcpToolGroupFooterText)
                    .etFont(.caption2)
                    .foregroundStyle(.secondary)
            ) {
                Toggle(
                    NSLocalizedString("向模型暴露 MCP 工具", comment: "Expose MCP tools to model"),
                    isOn: Binding(
                        get: { manager.chatToolsEnabled },
                        set: { manager.setChatToolsEnabled($0) }
                    )
                )
            }

            Section(header: Text(NSLocalizedString("MCP 工具", comment: "MCP tools section title"))) {
                if filteredTools.isEmpty {
                    Text(NSLocalizedString("当前没有匹配的工具。", comment: "No matching tools in tool center"))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(filteredTools) { available in
                        NavigationLink {
                            WatchMCPToolCenterDetailView(
                                serverID: available.server.id,
                                tool: available.tool,
                                currentSessionIsolationActive: isBlockedBySessionPolicy(available)
                            )
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(available.tool.toolId)
                                Text(available.server.displayName)
                                    .etFont(.caption2)
                                    .foregroundStyle(.secondary)
                                Text(mcpStatusText(for: available))
                                    .etFont(.caption2)
                                    .foregroundStyle(mcpStatusColor(for: available))
                                if let schemaSummary = ToolCatalogSupport.schemaSummary(for: available.tool.inputSchema, fieldLimit: 4) {
                                    Text(schemaSummary)
                                        .etFont(.caption2)
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(2)
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(NSLocalizedString("MCP 工具", comment: "MCP tools section title"))
        .guideSettingsPageContext(
            id: "watch-tool-center-mcp-tools",
            title: NSLocalizedString("MCP 工具", comment: "MCP 工具向导上下文标题"),
            documents: [GuideDocumentReference(id: "mcp-tools", title: "MCP Toolbox")],
            settings: [
                .bool("chat_tools_enabled", label: NSLocalizedString("向模型暴露 MCP 工具", comment: "向导设置字段"), get: { manager.chatToolsEnabled }, set: { manager.setChatToolsEnabled($0) }),
                .readOnly("current_session_isolation_active", label: NSLocalizedString("当前会话屏蔽工具上下文", comment: "向导设置字段"), value: { .bool(currentSessionIsolationActive) }),
                .readOnly("current_session_memory_isolation_active", label: NSLocalizedString("当前会话屏蔽记忆上下文", comment: "向导设置字段"), value: { .bool(currentSessionMemoryIsolationActive) }),
                .readOnly("visible_tools", label: NSLocalizedString("MCP 工具", comment: "向导设置字段"), value: {
                    let count = WatchToolPresentationLiveSummary.candidateCount(
                        mcpManager: manager,
                        shortcutManager: shortcutManager,
                        isToolIsolated: currentSessionIsolationActive,
                        isMemoryIsolated: currentSessionMemoryIsolationActive
                    )
                    let settings = ToolPresentationSettings(store: appConfig)
                    return .array(filteredTools.map { available in
                        let state = ToolCatalogSupport.presentationState(
                            toolPolicy: manager.toolPresentationPolicy(serverID: available.server.id, toolId: available.tool.toolId),
                            serverPolicy: available.server.toolPresentationPolicy,
                            candidateCount: count,
                            settings: settings
                        )
                        return .dictionary([
                            "server_id": .string(available.server.id.uuidString),
                            "server_name": .string(available.server.displayName),
                            "tool_id": .string(available.tool.toolId),
                            "description": .string(available.tool.description ?? ""),
                            "enabled": .bool(manager.isToolEnabled(serverID: available.server.id, toolId: available.tool.toolId)),
                            "approval_policy": .string(manager.approvalPolicy(serverID: available.server.id, toolId: available.tool.toolId).rawValue),
                            "presentation_policy": .string(manager.toolPresentationPolicy(serverID: available.server.id, toolId: available.tool.toolId).rawValue),
                            "effective_presentation": .string(state.isDeferred ? "deferred" : "eager"),
                            "blocked_by_session": .bool(isBlockedBySessionPolicy(available))
                        ])
                    })
                })
            ]
        )
        .watchGuideEntry()
    }

    private var mcpToolGroupFooterText: String {
        var lines = [NSLocalizedString("统一查看各个 MCP Server 公布的聊天工具，并集中调整启用状态与审批策略。", comment: "MCP tools footer")]
        if !manager.chatToolsEnabled {
            lines.append(NSLocalizedString("总开关关闭后，下面的单项配置会保留，但聊天时不会实际暴露这些工具。", comment: "Global switch off explanation"))
        }
        return lines.joined(separator: "\n\n")
    }

    private func mcpStatusText(for available: MCPAvailableTool) -> String {
        let isEnabled = manager.isToolEnabled(serverID: available.server.id, toolId: available.tool.toolId)
        let policy = manager.approvalPolicy(serverID: available.server.id, toolId: available.tool.toolId)

        if isBlockedBySessionPolicy(available) {
            return NSLocalizedString("当前会话已屏蔽相关上下文，因此不会实际启用该工具。", comment: "Tool unavailable due to session isolation")
        }
        if !manager.chatToolsEnabled {
            return NSLocalizedString("总开关关闭后，下面的单项配置会保留，但聊天时不会实际暴露这些工具。", comment: "Global switch off explanation")
        }
        if !isEnabled {
            return NSLocalizedString("已停用。", comment: "Tool disabled status")
        }
        if policy == .alwaysDeny {
            return NSLocalizedString("当前审批策略为始终拒绝，聊天时不会调用该工具。", comment: "Tool always deny status")
        }
        let state = WatchToolPresentationLiveSummary.mcpToolState(
            server: available.server,
            toolID: available.tool.toolId,
            appConfig: appConfig,
            mcpManager: manager,
            shortcutManager: shortcutManager,
            isToolIsolated: currentSessionIsolationActive,
            isMemoryIsolated: currentSessionMemoryIsolationActive
        )
        return "\(policy.displayName) · \(state.displayName)"
    }

    private func mcpStatusColor(for available: MCPAvailableTool) -> Color {
        let isEnabled = manager.isToolEnabled(serverID: available.server.id, toolId: available.tool.toolId)
        let policy = manager.approvalPolicy(serverID: available.server.id, toolId: available.tool.toolId)
        if isBlockedBySessionPolicy(available) || !manager.chatToolsEnabled || !isEnabled || policy == .alwaysDeny {
            return .secondary
        }
        return .green
    }

    private func isBlockedBySessionPolicy(_ available: MCPAvailableTool) -> Bool {
        currentSessionIsolationActive
            || (currentSessionMemoryIsolationActive
                && MCPBuiltInAppToolServer.category(for: available.server.id) == .memory)
    }
}

// 详情视图已拆分到 `ToolCenterDetailViews.swift`。
