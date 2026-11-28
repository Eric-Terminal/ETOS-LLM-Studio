import Foundation

extension ChatService {
    func makeToolPresentation(_ tools: [InternalToolDefinition]?, supportsNative: Bool, recoveringGateway: Bool = false) async -> RequestToolPresentation? {
        guard let tools, !tools.isEmpty else { return nil }
        let (sources, settings) = await MainActor.run {
            var sources: [String: ToolPresentationSource] = [:]
            for tool in tools {
                if MCPManager.isMCPToolName(tool.name), let route = MCPManager.shared.routedTools[tool.name] {
                    sources[tool.name] = ToolPresentationSource(name: route.server.displayName,
                        policy: recoveringGateway ? .deferred : route.server.resolvedPresentationPolicy(for: route.tool.toolId),
                        route: .mcp(serverID: route.server.id, toolID: route.tool.toolId))
                } else if ShortcutToolManager.isShortcutToolName(tool.name), let shortcut = ShortcutToolManager.shared.routedTools[tool.name], shortcut.isEnabled {
                    sources[tool.name] = ToolPresentationSource(name: NSLocalizedString("Shortcuts", comment: "按需工具来源"),
                                                                policy: recoveringGateway ? .deferred : shortcut.presentationPolicy, route: .shortcut(shortcut.id))
                }
            }
            return (sources, ToolPresentationSettings(store: .shared))
        }
        return await Task.detached(priority: .userInitiated) {
            RequestToolPresentation(tools: tools, sources: sources, settings: settings, supportsNative: supportsNative)
        }.value
    }

    /// 用户在推理期间关闭工具、移除服务器或重新分配名称时，旧调用失效。
    @MainActor
    func hasActiveRoute(_ name: String, in presentation: RequestToolPresentation) -> Bool {
        guard let source = presentation.sources[name] else { return false }
        if MCPManager.isMCPToolName(name), let route = MCPManager.shared.routedTools[name] {
            let current = ToolPresentationRoute.mcp(serverID: route.server.id, toolID: route.tool.toolId)
            return source.route == current && route.server.isToolEnabled(route.tool.toolId)
        }
        if ShortcutToolManager.isShortcutToolName(name), let shortcut = ShortcutToolManager.shared.routedTools[name] {
            return source.route == .shortcut(shortcut.id) && shortcut.isEnabled && ShortcutToolManager.shared.chatToolsEnabled
        }
        return false
    }

    @concurrent
    func handleGatewayCall(_ outer: InternalToolCall, presentation: RequestToolPresentation?,
                           sessionID: UUID?, agentRunID: UUID?, triggeringMessageID: UUID?) async -> ToolCallOutcome {
        func result(_ text: String, disposition: InternalToolCallResultDisposition) -> ToolCallOutcome {
            var record = outer
            record.result = text
            record.resultDisposition = disposition
            return ToolCallOutcome(message: ChatMessage(role: .tool, content: text, toolCalls: [record]),
                                   toolResult: text, resultDisposition: disposition,
                                   shouldAwaitUserSupplement: false, shouldPauseForConversation: false)
        }
        guard let presentation, !presentation.gatewayEntries.isEmpty else {
            return result(NSLocalizedString("The tool gateway is unavailable in this request.", comment: "网关调用错误"), disposition: .rejected)
        }
        let entries = presentation.gatewayEntries
        let definitions = entries.map(\.tool)
        do {
            if outer.toolName == "inspect_tools" {
                var visible = entries
                if let agentRunID {
                    let allowed = await SkillAllowedToolRuntime.shared.filteredTools(definitions, runID: agentRunID)
                    let names = Set(allowed.map(\.name))
                    visible = entries.filter { names.contains($0.tool.name) }
                }
                let text = try DeferredToolGateway.inspect(outer.arguments, entries: visible, settings: presentation.settings) {
                    resolveToolName($0, availableTools: definitions)
                }
                return result(text, disposition: .completed)
            }
            guard let target = DeferredToolGateway.target(of: outer) else {
                throw DeferredToolGateway.Failure(NSLocalizedString("Provide tool_name and an arguments object.", comment: "网关调用错误"))
            }
            let name = resolveToolName(target.toolName, availableTools: definitions)
            guard let tool = definitions.first(where: { $0.name == name }) else {
                let directTools = presentation.presentedTools.filter { $0.name != "inspect_tools" && $0.name != "call_tool" }
                let directName = resolveToolName(target.toolName, availableTools: directTools)
                if directTools.contains(where: { $0.name == directName }) {
                    throw DeferredToolGateway.Failure(
                        String(
                            format: NSLocalizedString("Tool '%@' is already directly available; call '%@' directly instead of using call_tool.", comment: "常驻工具误走网关提示"),
                            directName,
                            directName
                        )
                    )
                }
                throw DeferredToolGateway.Failure(NSLocalizedString("Unknown on-demand tool. Use inspect_tools to find its name.", comment: "网关调用错误"))
            }
            if let agentRunID, !(await SkillAllowedToolRuntime.shared.isToolAllowed(name, runID: agentRunID)) {
                // 白名单可能在模型发出调用后收紧。纠错响应同样不能泄露被隐藏工具的完整 Schema。
                return result(Self.skillDeniedToolMessage(name), disposition: .rejected)
            }
            let arguments = try DeferredToolGateway.validatedArguments(target.arguments, for: tool)
            let inner = InternalToolCall(id: outer.id, toolName: name, arguments: arguments)
            // 审批、命令规则和会话暂停都只处理真实目标。写回协议时恢复外层名称和签名。
            let outcome = await handleToolCall(inner, sessionID: sessionID, agentRunID: agentRunID, triggeringMessageID: triggeringMessageID, presentation: presentation)
            var record = outer
            record.result = outcome.toolResult
            record.resultDisposition = outcome.resultDisposition
            var message = outcome.message
            message.toolCalls = [record]
            return ToolCallOutcome(message: message, toolResult: outcome.toolResult, resultDisposition: outcome.resultDisposition,
                                   shouldAwaitUserSupplement: outcome.shouldAwaitUserSupplement, shouldPauseForConversation: outcome.shouldPauseForConversation)
        } catch {
            return result(error.localizedDescription, disposition: .failed)
        }
    }
}
