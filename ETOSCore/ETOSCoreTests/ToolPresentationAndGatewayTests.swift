import Foundation
import Testing
@testable import ETOSCore

@Suite("工具呈递与网关", .serialized)
struct ToolPresentationAndGatewayTests {
    private let fields: JSONValue = .dictionary(["type": .string("object"),
        "properties": .dictionary(["text": .dictionary(["type": .string("string"), "description": .string("needle")])]),
        "required": .array([.string("text")])])

    @Test("工具、服务器和全局的优先级与自动阈值边界")
    func precedence() {
        for mode in ToolPresentationMode.allCases {
            let settings = ToolPresentationSettings(mode: mode)
            for server in ToolPresentationOverridePolicy.allCases {
                #expect(ToolCatalogSupport.presentationState(toolPolicy: .eager, serverPolicy: server, candidateCount: 9, settings: settings) == .manualEager)
                #expect(ToolCatalogSupport.presentationState(toolPolicy: .deferred, serverPolicy: server, candidateCount: 1, settings: settings) == .manualDeferred)
            }
            #expect(ToolCatalogSupport.presentationState(toolPolicy: .inherit, serverPolicy: .deferred, candidateCount: 8, settings: settings).isDeferred)
            #expect(!ToolCatalogSupport.presentationState(toolPolicy: .inherit, serverPolicy: .eager, candidateCount: 9, settings: settings).isDeferred)
            #expect(ToolCatalogSupport.presentationState(toolPolicy: .inherit, candidateCount: 8, settings: settings).isDeferred == (mode == .deferred))
            #expect(ToolCatalogSupport.presentationState(toolPolicy: .inherit, candidateCount: 9, settings: settings).isDeferred == (mode != .eager))
        }
        var shortcut = ShortcutToolDefinition(name: "日历")
        shortcut.presentationPolicy = .deferred
        let overview = ToolCatalogSupport.presentationOverview(settings: .init(mode: .eager), alwaysEagerCount: 3,
                                                               mcpTools: [], shortcuts: [shortcut])
        #expect(overview.eagerCount == 3 && overview.deferredCount == 1)
    }

    @Test("核心工具常驻；常驻列表无检索和目录开销")
    func controlTools() {
        let names = ["save_memory", "search_memory", AppToolKind.showWidget.toolName, AppToolKind.askUserInput.toolName,
                     AppToolKind.getSystemTime.toolName, SkillManager.chatToolName, OpenAIResponsesLocalShellProtocol.toolName]
        let tools = names.map { InternalToolDefinition(name: $0, description: "", parameters: fields) }
        for transport in ToolDeferredDeliveryTransport.allCases {
            let plan = RequestToolPresentation(tools: tools, sources: [:], settings: .init(mode: .deferred, transport: transport), supportsNative: true)
            #expect(plan.presentedTools == tools)
            #expect(plan.directory == nil && plan.gatewayEntries.isEmpty)
        }
    }

    @Test("预校验使用原始本地引用，可指出深层必填字段")
    func validateReferencedFields() throws {
        let reference: JSONValue = .dictionary(["$ref": .string("#/$defs/payload")])
        let schema: JSONValue = .dictionary(["type": .string("object"), "$defs": .dictionary(["payload": fields]),
            "required": .array([.string("body")]), "properties": .dictionary(["body": reference])])
        let tool = InternalToolDefinition(name: "tool", description: "", parameters: schema)
        do {
            _ = try DeferredToolGateway.validatedArguments(#"{"body":{"text":1}}"#, for: tool)
            Issue.record("应拒绝原始参数类型不符的调用")
        } catch {
            #expect(error.localizedDescription.contains("body.text"))
            #expect(error.localizedDescription.contains(schema.prettyPrintedCompact()))
        }
        #expect(try DeferredToolGateway.validatedArguments(#"{"body":{"text":"ok"}}"#, for: tool) == #"{"body":{"text":"ok"}}"#)
    }

    @Test("目录按来源稳定排序并在工具过多或超出字节预算时聚合")
    func directories() throws {
        for count in [0, 1, 48, 49, 100] {
            let tools = (0..<count).map { InternalToolDefinition(name: "mcp_tool_\($0)", description: "first\nsecond", parameters: fields) }
            let sources = Dictionary(uniqueKeysWithValues: tools.map { ($0.name, ToolPresentationSource(name: "Server", policy: .inherit)) })
            let settings = ToolPresentationSettings(mode: .deferred)
            let plan = RequestToolPresentation(tools: tools, sources: sources, settings: settings, supportsNative: true)
            #expect(plan.directory == RequestToolPresentation(tools: tools.reversed(), sources: sources, settings: settings, supportsNative: true).directory)
            #expect(plan.presentedTools.map(\.name) == (count == 0 ? [] : ["inspect_tools", "call_tool"]))
            if count > 0 {
                let directory = try #require(plan.directory)
                #expect(directory.utf8.count <= 6000)
                #expect(directory.contains("first") == (count <= 48))
                #expect(!directory.contains("second"))
            } else { #expect(plan.directory == nil) }
        }
        let tools = (0..<48).map { InternalToolDefinition(name: "mcp_\($0)", description: String(repeating: "字", count: 180), parameters: fields) }
        let sources = Dictionary(uniqueKeysWithValues: tools.map { ($0.name, ToolPresentationSource(name: "来源", policy: .deferred)) })
        let plan = RequestToolPresentation(tools: tools, sources: sources, settings: .init(), supportsNative: false)
        let groupedDirectory = try #require(plan.directory)
        #expect(groupedDirectory.utf8.count <= 6000)
        #expect(plan.directory?.contains("字字字") == false)
    }

    @Test("精确别名优先，检索索引参数描述、来源和名称，遵守数量上限")
    func inspection() throws {
        let service = ChatService()
        let tools = (0..<24).map { i in InternalToolDefinition(name: i == 2 ? "mcp://sample/needle" : "mcp_tool_\(i)",
            description: "tool", parameters: i == 1 ? fields : ToolSchemaCompactor.openObject) }
        let entries = tools.map { DeferredToolEntry(tool: $0, source: "local") }
        func names(_ query: String) throws -> [String] {
            let result = try DeferredToolGateway.inspect(query, entries: entries, settings: .init()) {
                service.resolveToolName($0, availableTools: tools)
            }
            let rows = try JSONDecoder().decode([[String: JSONValue]].self, from: Data(result.utf8))
            return rows.compactMap { if case .string(let name) = $0["name"] { return name }; return nil }
        }
        #expect(try names(#"{"names":["mcp___sample_needle"]}"#) == ["mcp://sample/needle"])
        #expect(try names(#"{"query":"needle"}"#) == ["mcp://sample/needle", "mcp_tool_1"])
        #expect(try names(#"{"query":"local","limit":100}"#).count == 20)
        #expect(try names("{}").count == 8)
    }

    @MainActor @Test("工具卡预计算目标、查询摘要和内层标题，保留原始调用")
    func cardTitles() async {
        let call = InternalToolCall(id: "a", toolName: "call_tool",
            arguments: #"{"tool_name":"mcp_read_conversation","arguments":{"__etos_tool_title":"读取历史"}}"#)
        let inspect = InternalToolCall(id: "b", toolName: "inspect_tools", arguments: #"{"query":"日历"}"#)
        let message = ChatMessage(role: .assistant, content: "", toolCalls: [call, inspect])
        let state = ChatMessageRenderState(message: message)
        await state.toolCallTitlePreparationTask?.value
        #expect(state.effectiveToolName(for: call) == "mcp_read_conversation")
        #expect(state.toolCallDisplayTitle(for: call.id, isEnabled: true) == "读取历史")
        #expect(state.toolCallDisplayTitle(for: inspect.id, isEnabled: false)?.contains("日历") == true)
        #expect(state.message == message)
    }

    @Test("服务器、单个 MCP 工具与快捷指令均可提案修改和撤销呈递策略")
    func guidePolicies() throws {
        func call(_ tool: InternalToolDefinition) -> InternalToolCall {
            InternalToolCall(id: tool.name, toolName: tool.name, arguments: #"{"presentation_policy":"deferred"}"#)
        }
        let original = MCPServerConfiguration(displayName: "Fixture", transport: .builtInSearch)
        let proposal = try GuideMCPServerSettingsSupport.buildProposal(call: call(GuideToolCatalog.updateMCPServer), pageID: "server", server: original)
        let change = try GuideMCPServerSettingsSupport.apply(proposal, to: original)
        #expect(change.server.toolPresentationPolicy == .deferred)
        let undoServer = try #require(change.execution.undoProposal)
        #expect(try GuideMCPServerSettingsSupport.apply(undoServer, to: change.server).server == original)

        let tool = MCPToolDescription(toolId: "calendar", description: nil, inputSchema: nil)
        let toolProposal = try GuideMCPToolSettingsSupport.buildProposal(call: call(GuideToolCatalog.updateMCPTool), pageID: "mcp", server: original, tool: tool)
        let toolChange = try GuideMCPToolSettingsSupport.apply(toolProposal, server: original, tool: tool)
        #expect(toolChange.presentationPolicy == .deferred)
        var edited = original
        edited.toolPresentationPolicies[tool.toolId] = toolChange.presentationPolicy
        let undoTool = try #require(toolChange.execution.undoProposal)
        #expect(try GuideMCPToolSettingsSupport.apply(undoTool, server: edited, tool: tool).presentationPolicy == .inherit)
        #expect(GuideMCPToolSettingsSupport.snapshot(server: edited, tool: tool).fields["presentation_policy"]?.value == .string("deferred"))

        var shortcut = ShortcutToolDefinition(name: "日历")
        let shortcutProposal = try GuideShortcutToolSettingsSupport.buildProposal(call: call(GuideToolCatalog.updateShortcutTool), pageID: "shortcut", tool: shortcut)
        let shortcutChange = try GuideShortcutToolSettingsSupport.apply(shortcutProposal, tool: shortcut)
        #expect(shortcutChange.presentationPolicy == .deferred)
        shortcut.presentationPolicy = shortcutChange.presentationPolicy
        let undoShortcut = try #require(shortcutChange.execution.undoProposal)
        #expect(try GuideShortcutToolSettingsSupport.apply(undoShortcut, tool: shortcut).presentationPolicy == .inherit)
    }

    @MainActor @Test("网关在审批前返回原 Schema，内层执行遵守 Skill，回写保留外层身份")
    func gatewayExecution() async throws {
        let service = ChatService()
        let manager = MCPManager.shared
        await manager.waitForInitialLoadIfNeeded()
        let serverID = UUID()
        let toolID = AppToolKind.echoText.toolName
        let server = MCPServerConfiguration(id: serverID, displayName: "Gateway Fixture", transport: .builtInAppTool(category: .interaction),
            isSelectedForChat: true, toolApprovalPolicies: [toolID: .alwaysAllow])
        let description = MCPToolDescription(toolId: toolID, description: "echo", inputSchema: fields, examples: nil)
        let client = MCPClient(transport: MCPBuiltInAppToolTransport(category: .interaction))
        _ = try await client.initialize(clientInfo: .init(name: "Fixture", version: "1"))
        let oldEnabled = manager.chatToolsEnabled
        manager.chatToolsEnabled = true
        manager.servers.append(server)
        manager.serverStatuses[server.id] = MCPServerStatus(connectionState: .ready, tools: [description], isSelectedForChat: true)
        manager.clients[server.id] = client
        manager.rebuildAggregates()
        defer {
            manager.clients[server.id] = nil
            manager.servers.removeAll { $0.id == server.id }
            manager.serverStatuses[server.id] = nil
            manager.chatToolsEnabled = oldEnabled
            manager.rebuildAggregates()
        }
        let alias = try #require(manager.tools.first(where: { $0.server.id == serverID })?.internalName)
        let tool = InternalToolDefinition(name: alias, description: "echo", parameters: fields)
        let source = ToolPresentationSource(name: server.displayName, policy: .deferred, route: .mcp(serverID: server.id, toolID: toolID))
        let plan = RequestToolPresentation(tools: [tool], sources: [alias: source], settings: .init(), supportsNative: false)
        func call(_ arguments: JSONValue) -> InternalToolCall {
            InternalToolCall(id: "gateway-1", toolName: "call_tool",
                arguments: JSONValue.dictionary(["tool_name": .string(alias), "arguments": arguments]).prettyPrintedCompact(),
                providerSpecificFields: ["signature": .string("signed")])
        }
        let malformed: [JSONValue] = [.string("invalid"), .array([]), .dictionary([:]), .dictionary(["text": .bool(false)])]
        for invalid in malformed {
            let outcome = await service.handleToolCall(call(invalid), presentation: plan)
            #expect(outcome.resultDisposition == .failed)
            #expect(outcome.message.content.contains(fields.prettyPrintedCompact()))
        }
        let outer = call(.string(#"{"text":"gateway-ok"}"#))
        let run = UUID()
        await SkillAllowedToolRuntime.shared.activate(skillName: "restricted", allowedTools: ["another_tool"], runID: run)
        let denied = await service.handleToolCall(outer, agentRunID: run, presentation: plan)
        let inspect = InternalToolCall(id: "inspect-denied", toolName: "inspect_tools", arguments: "{}")
        let restricted = await service.handleToolCall(inspect, agentRunID: run, presentation: plan)
        #expect(restricted.message.content == "[]")
        let hiddenSchema = await service.handleToolCall(call(.dictionary([:])), agentRunID: run, presentation: plan)
        #expect(hiddenSchema.resultDisposition == .rejected && !hiddenSchema.message.content.contains(fields.prettyPrintedCompact()))
        await SkillAllowedToolRuntime.shared.finishRun(id: run)
        #expect(denied.resultDisposition == .rejected)
        #expect(denied.message.content.contains(alias))
        let outcome = await service.handleToolCall(outer, presentation: plan)
        #expect(outcome.resultDisposition == .completed)
        #expect(outcome.message.content.contains("gateway-ok"))
        let record = try #require(outcome.message.toolCalls?.first)
        #expect(record.toolName == outer.toolName && record.id == outer.id && record.arguments == outer.arguments)
        #expect(record.providerSpecificFields == outer.providerSpecificFields)
        let direct = InternalToolCall(id: "direct", toolName: alias, arguments: #"{"text":"direct-ok"}"#)
        let directResult = await service.handleToolCall(direct, presentation: plan)
        #expect(directResult.message.content.contains("direct-ok"))
        manager.routedTools[alias] = nil
        let revoked = await service.handleToolCall(outer, presentation: plan)
        #expect(revoked.resultDisposition == .rejected)
        await client.disconnect()
    }
}
