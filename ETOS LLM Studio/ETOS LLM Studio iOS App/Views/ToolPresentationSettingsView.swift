// ============================================================================
// ToolPresentationSettingsView.swift
// ============================================================================
// ETOS LLM Studio (iOS)
//
// 全局工具呈递、按需加载传输协议与超长 Schema 瘦身设置页，以及当前会话候选工具统计辅助。
// ============================================================================

import ETOSCore
import Foundation
import SwiftUI

enum ToolPresentationLiveSummary {
    static let schemaBytePresets: [Int] = [2_048, 5_000, 8_192, 16_384, 32_768, 65_536]

    @MainActor
    static func candidateCount(
        mcpManager: MCPManager,
        shortcutManager: ShortcutToolManager,
        isToolIsolated: Bool = false,
        isMemoryIsolated: Bool = false
    ) -> Int {
        let mcpCount = eligibleMCPTools(
            mcpManager: mcpManager,
            isToolIsolated: isToolIsolated,
            isMemoryIsolated: isMemoryIsolated
        ).count
        let shortcutCount = eligibleShortcuts(
            shortcutManager: shortcutManager,
            isToolIsolated: isToolIsolated
        ).count
        return mcpCount + shortcutCount
    }

    @MainActor
    static func eligibleMCPTools(
        mcpManager: MCPManager,
        isToolIsolated: Bool,
        isMemoryIsolated: Bool
    ) -> [MCPAvailableTool] {
        guard mcpManager.chatToolsEnabled, !isToolIsolated else { return [] }
        let catalog = ToolCatalogSupport.mcpCatalogTools(
            servers: mcpManager.servers,
            statuses: mcpManager.serverStatuses
        )
        return catalog.filter { available in
            mcpManager.isToolEnabled(serverID: available.server.id, toolId: available.tool.toolId)
                && mcpManager.approvalPolicy(serverID: available.server.id, toolId: available.tool.toolId) != .alwaysDeny
                && !(isMemoryIsolated && MCPBuiltInAppToolServer.category(for: available.server.id) == .memory)
        }
    }

    @MainActor
    static func eligibleShortcuts(
        shortcutManager: ShortcutToolManager,
        isToolIsolated: Bool
    ) -> [ShortcutToolDefinition] {
        guard shortcutManager.chatToolsEnabled, !isToolIsolated else { return [] }
        return shortcutManager.tools.filter(\.isEnabled)
    }

    @MainActor
    static func overview(
        appConfig: AppConfigStore,
        availableBuiltInCount: Int,
        hasAvailableSkills: Bool,
        mcpManager: MCPManager,
        shortcutManager: ShortcutToolManager,
        isToolIsolated: Bool,
        isMemoryIsolated: Bool
    ) -> ToolCatalogPresentationOverview {
        let settings = ToolPresentationSettings(store: appConfig)
        let alwaysEagerCount = availableBuiltInCount + (hasAvailableSkills ? 1 : 0)
        let mcpTools = eligibleMCPTools(
            mcpManager: mcpManager,
            isToolIsolated: isToolIsolated,
            isMemoryIsolated: isMemoryIsolated
        )
        let shortcuts = eligibleShortcuts(
            shortcutManager: shortcutManager,
            isToolIsolated: isToolIsolated
        )
        return ToolCatalogSupport.presentationOverview(
            settings: settings,
            alwaysEagerCount: alwaysEagerCount,
            mcpTools: mcpTools,
            shortcuts: shortcuts
        )
    }

    @MainActor
    static func mcpToolState(
        server: MCPServerConfiguration?,
        toolID: String,
        appConfig: AppConfigStore,
        mcpManager: MCPManager,
        shortcutManager: ShortcutToolManager,
        isToolIsolated: Bool = false,
        isMemoryIsolated: Bool = false
    ) -> ToolCatalogPresentationState {
        let toolPolicy = server?.toolPresentationPolicies[toolID] ?? .inherit
        let serverPolicy = server?.toolPresentationPolicy ?? .inherit
        let count = candidateCount(
            mcpManager: mcpManager,
            shortcutManager: shortcutManager,
            isToolIsolated: isToolIsolated,
            isMemoryIsolated: isMemoryIsolated
        )
        return ToolCatalogSupport.presentationState(
            toolPolicy: toolPolicy,
            serverPolicy: serverPolicy,
            candidateCount: count,
            settings: ToolPresentationSettings(store: appConfig)
        )
    }

    @MainActor
    static func shortcutState(
        tool: ShortcutToolDefinition,
        appConfig: AppConfigStore,
        mcpManager: MCPManager,
        shortcutManager: ShortcutToolManager,
        isToolIsolated: Bool = false,
        isMemoryIsolated: Bool = false
    ) -> ToolCatalogPresentationState {
        let count = candidateCount(
            mcpManager: mcpManager,
            shortcutManager: shortcutManager,
            isToolIsolated: isToolIsolated,
            isMemoryIsolated: isMemoryIsolated
        )
        return ToolCatalogSupport.presentationState(
            toolPolicy: tool.presentationPolicy,
            candidateCount: count,
            settings: ToolPresentationSettings(store: appConfig)
        )
    }

    static func modeFooterText(mode: ToolPresentationMode, threshold: Int) -> String {
        switch mode {
        case .automatic:
            return String(
                format: NSLocalizedString(
                    "Counts MCP and Shortcut tools available in this chat. Up to %d stay in every request; once above %d, tools set to Inherit switch to on-demand loading so tool lists don't crowd the context.",
                    comment: ""
                ),
                threshold,
                threshold
            )
        case .eager:
            return NSLocalizedString(
                "Sends full definitions for all enabled tools in every request. Best when you only keep a few tools enabled or use a model with weak tool search ability.",
                comment: ""
            )
        case .deferred:
            return NSLocalizedString(
                "Loads all Inherit MCP and Shortcut tools on demand even when you only have a few enabled, keeping the request prefix compact and cache-friendly.",
                comment: ""
            )
        }
    }

    static func transportFooterText(_ transport: ToolDeferredDeliveryTransport) -> String {
        switch transport {
        case .gateway:
            return NSLocalizedString(
                "Recommended for most setups, including third-party OpenAI Chat Completions relays, classic Gemini, Anthropic, and local GGUF models. Only inspect_tools and call_tool stay at the top level to protect KV cache reuse, and the model looks up a tool's schema before calling it.",
                comment: ""
            )
        case .providerNative:
            return NSLocalizedString(
                "Uses official hosted tool_search and defer_loading on OpenAI Responses, Anthropic Messages, and Gemini Interactions (other API formats still use the universal gateway). Requests follow your selection strictly without silent fallback—if a relay or older model rejects native tool search, switch back to Universal gateway.",
                comment: ""
            )
        }
    }

    static func compactionFooterText(enabled: Bool, maxBytes: Int) -> String {
        guard enabled else {
            return NSLocalizedString(
                "When turned off, tool JSON Schemas are sent as-is without trimming nested descriptions or definitions.",
                comment: ""
            )
        }
        return String(
            format: NSLocalizedString(
                "Trims deep descriptions, examples, and nested branches when a tool's JSON Schema exceeds %d UTF-8 bytes, while keeping top-level argument names and required fields intact. Before running an on-demand tool, arguments are still checked against the full original schema so the model can self-correct missing required fields.",
                comment: ""
            ),
            maxBytes
        )
    }
}

struct ToolPresentationSettingsView: View {
    let currentSessionIsolationActive: Bool
    let currentSessionMemoryIsolationActive: Bool
    let enableMemory: Bool
    let enableMemoryWrite: Bool
    let enableMemoryActiveRetrieval: Bool

    @ObservedObject private var appConfig = AppConfigStore.shared
    @ObservedObject private var appToolManager = AppToolManager.shared
    @ObservedObject private var mcpManager = MCPManager.shared
    @ObservedObject private var shortcutManager = ShortcutToolManager.shared
    @ObservedObject private var skillManager = SkillManager.shared

    @State private var isShowingIntroDetails = false

    private var plainIntegerFormatter: NumberFormatter {
        let formatter = NumberFormatter()
        formatter.numberStyle = .none
        formatter.maximumFractionDigits = 0
        formatter.minimum = 1_024
        formatter.maximum = 65_536
        return formatter
    }

    private var availableBuiltInCount: Int {
        let states = ToolCatalogSupport.builtInToolStates(
            enableMemory: enableMemory,
            enableMemoryWrite: enableMemoryWrite,
            enableMemoryActiveRetrieval: enableMemoryActiveRetrieval,
            memoryTopK: appConfig.memoryTopK,
            enableWidgetTool: appToolManager.isToolEnabled(.showWidget),
            enableAskUserInputTool: appToolManager.isToolEnabled(.askUserInput),
            enableGetSystemTimeTool: appToolManager.isToolEnabled(.getSystemTime),
            isMemoryIsolated: currentSessionMemoryIsolationActive,
            isToolIsolated: currentSessionIsolationActive
        )
        return ToolCatalogSupport.availableCount(for: states)
    }

    private var hasAvailableSkills: Bool {
        guard skillManager.chatToolsEnabled, !currentSessionIsolationActive else { return false }
        return skillManager.skills.contains { skillManager.isSkillEnabled($0.name) }
    }

    private var overview: ToolCatalogPresentationOverview {
        ToolPresentationLiveSummary.overview(
            appConfig: appConfig,
            availableBuiltInCount: availableBuiltInCount,
            hasAvailableSkills: hasAvailableSkills,
            mcpManager: mcpManager,
            shortcutManager: shortcutManager,
            isToolIsolated: currentSessionIsolationActive,
            isMemoryIsolated: currentSessionMemoryIsolationActive
        )
    }

    var body: some View {
        List {
            Section {
                ToolCenterIntroCard(
                    title: "Tool presentation & context",
                    summary: "Control when tools stay in every request or load on demand, and trim oversized parameter schemas.",
                    details: "tool.presentation.intro.details",
                    isExpanded: $isShowingIntroDetails
                )
            }

            Section(
                header: Text(NSLocalizedString("In this chat", comment: "")),
                footer: Text(
                    currentSessionIsolationActive
                        ? NSLocalizedString("当前会话已屏蔽相关上下文，因此不会实际启用该工具。", comment: "")
                        : NSLocalizedString("Built-in control tools stay directly available. Counts reflect tools eligible in the current chat.", comment: "")
                )
                .etFont(.footnote)
                .foregroundStyle(.secondary)
            ) {
                LabeledContent(
                    NSLocalizedString("Always-present tools", comment: ""),
                    value: "\(overview.eagerCount)"
                )
                LabeledContent(
                    NSLocalizedString("On-demand tools", comment: ""),
                    value: "\(overview.deferredCount)"
                )
            }

            Section(
                header: Text(NSLocalizedString("Tool presentation", comment: "")),
                footer: Text(
                    ToolPresentationLiveSummary.modeFooterText(
                        mode: appConfig.toolPresentationMode,
                        threshold: appConfig.toolPresentationAutoThreshold
                    )
                )
                .etFont(.footnote)
                .foregroundStyle(.secondary)
            ) {
                Picker(
                    NSLocalizedString("Presentation mode", comment: ""),
                    selection: $appConfig.toolPresentationMode
                ) {
                    ForEach(ToolPresentationMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }

                if appConfig.toolPresentationMode == .automatic {
                    Stepper(
                        value: $appConfig.toolPresentationAutoThreshold,
                        in: 1...64
                    ) {
                        Text(
                            String(
                                format: NSLocalizedString("Direct tool limit: %d", comment: ""),
                                appConfig.toolPresentationAutoThreshold
                            )
                        )
                    }
                }
            }

            Section(
                header: Text(NSLocalizedString("On-demand transport", comment: "")),
                footer: Text(ToolPresentationLiveSummary.transportFooterText(appConfig.toolDeferredDeliveryTransport))
                    .etFont(.footnote)
                    .foregroundStyle(.secondary)
            ) {
                Picker(
                    NSLocalizedString("On-demand transport", comment: ""),
                    selection: $appConfig.toolDeferredDeliveryTransport
                ) {
                    ForEach(ToolDeferredDeliveryTransport.allCases, id: \.self) { transport in
                        Text(transport.displayName).tag(transport)
                    }
                }
            }

            Section(
                header: Text(NSLocalizedString("Schema compaction", comment: "")),
                footer: Text(
                    ToolPresentationLiveSummary.compactionFooterText(
                        enabled: appConfig.toolSchemaCompactionEnabled,
                        maxBytes: appConfig.toolSchemaCompactionMaxBytes
                    )
                )
                .etFont(.footnote)
                .foregroundStyle(.secondary)
            ) {
                Toggle(
                    NSLocalizedString("Compact large schemas", comment: ""),
                    isOn: $appConfig.toolSchemaCompactionEnabled
                )

                if appConfig.toolSchemaCompactionEnabled {
                    Menu {
                        ForEach(ToolPresentationLiveSummary.schemaBytePresets, id: \.self) { bytes in
                            Button {
                                appConfig.toolSchemaCompactionMaxBytes = bytes
                            } label: {
                                if bytes == 5_000 {
                                    Text(NSLocalizedString("Default (5,000 B)", comment: ""))
                                } else {
                                    Text(String(format: NSLocalizedString("%d bytes", comment: ""), bytes))
                                }
                            }
                        }
                    } label: {
                        LabeledContent(
                            NSLocalizedString("Presets", comment: ""),
                            value: String(
                                format: NSLocalizedString("%d bytes", comment: ""),
                                appConfig.toolSchemaCompactionMaxBytes
                            )
                        )
                    }

                    HStack {
                        Text(NSLocalizedString("Size limit (bytes)", comment: ""))
                        Spacer()
                        TextField(
                            "5000",
                            value: $appConfig.toolSchemaCompactionMaxBytes,
                            formatter: plainIntegerFormatter
                        )
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 96)
                    }
                }
            }
        }
        .navigationTitle(NSLocalizedString("Tool presentation & context", comment: ""))
        .guideSettingsPageContext(
            id: "tool-presentation-settings",
            title: NSLocalizedString("Tool presentation & context", comment: ""),
            documents: [GuideDocumentReference(id: "settings-tools", title: "Tool Center")],
            settings: GuideToolPresentationSettingsSupport.settings(store: appConfig) + [
                .readOnly(
                    "always_present_tool_count",
                    label: NSLocalizedString("Always-present tools", comment: ""),
                    value: { .int(overview.eagerCount) }
                ),
                .readOnly(
                    "on_demand_tool_count",
                    label: NSLocalizedString("On-demand tools", comment: ""),
                    value: { .int(overview.deferredCount) }
                ),
                .readOnly(
                    "session_tool_isolation",
                    label: NSLocalizedString("当前会话工具隔离", comment: ""),
                    value: { .bool(currentSessionIsolationActive) }
                )
            ]
        )
    }
}
