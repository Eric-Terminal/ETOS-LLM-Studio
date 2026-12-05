// ============================================================================
// MCPManagerToolExposureTests.swift
// ============================================================================
// MCPManagerToolExposureTests 测试文件
// - 覆盖 MCP 聊天工具总开关相关行为
// - 保障总开关关闭后不会继续向模型暴露工具
// ============================================================================

import Testing
import Foundation
@testable import ETOSCore

@Suite("MCP 管理器工具暴露测试", .serialized)
struct MCPManagerToolExposureTests {

    @MainActor
    @Test("旧原生目录缓存不会恢复本机不支持的工具")
    func testNativeCachedToolsRespectPlatformAvailability() {
        let manager = MCPManager.shared
        let server = MCPServerConfiguration(
            id: UUID(),
            displayName: "原生媒体目录缓存回归",
            transport: .builtInAppTool(category: .mediaEnvironment),
            isSelectedForChat: true
        )
        let originalServers = manager.servers
        defer {
            manager.servers = originalServers
            manager.serverStatuses.removeValue(forKey: server.id)
            manager.rebuildAggregates()
        }
        manager.servers.append(server)
        var status = MCPServerStatus()
        status.connectionState = .ready
        status.isSelectedForChat = true
        status.tools = MCPNativeMediaToolDefinitions.descriptions
        manager.serverStatuses[server.id] = status
        manager.rebuildAggregates()

        let visibleIDs = Set(manager.status(for: server).tools.map(\.toolId))
        #expect(visibleIDs.contains("weather.current"))
        #expect(visibleIDs.contains("home.list_homes"))
        #if os(watchOS)
        #expect(visibleIDs.isDisjoint(with: ["speech.transcribe_file", "nfc.scan", "nfc.read_ndef", "nfc.write_ndef"]))
        #else
        #expect(visibleIDs.contains("speech.transcribe_file"))
        #endif
        #if targetEnvironment(simulator)
        #expect(!visibleIDs.contains("nfc.scan"))
        #endif

        let routedIDs = Set(manager.routedTools.values.filter { $0.server.id == server.id }.map { $0.tool.toolId })
        #expect(routedIDs == visibleIDs)
    }

    @Test("MCP 默认超时为三分钟且最多重试三次")
    func testMCPRuntimeDefaultsUseThreeMinutesAndThreeRetries() {
        #expect(MCPRuntimeDefaults.requestTimeout == 180)
        #expect(MCPRuntimeDefaults.maxRetryAttempts == 3)
    }

    @Test("MCP 工具可读别名默认不包含服务器 UUID")
    func testReadableMCPToolAliasOmitsServerUUIDWhenUnique() {
        let serverID = UUID(uuidString: "A3DDABC5-1111-2222-3333-444455556666")!
        let server = MCPServerConfiguration(
            id: serverID,
            displayName: "GitHub",
            transport: .http(
                endpoint: URL(string: "https://example.com/mcp")!,
                apiKey: nil,
                additionalHeaders: [:]
            ),
            isSelectedForChat: true
        )
        let tool = MCPToolDescription(
            toolId: "get_pull_request_comments",
            description: nil,
            inputSchema: nil,
            examples: nil
        )
        var usedToolNames = Set<String>()

        let alias = MCPManager.readableToolName(
            for: server,
            tool: tool,
            duplicateToolComponent: false,
            usedToolNames: &usedToolNames
        )

        #expect(alias == "mcp_get_pull_request_comments")
        #expect(!alias.contains("A3DDABC5"))
    }

    @Test("MCP 工具撞名时才加入来源并保持唯一")
    func testReadableMCPToolAliasAddsSourceOnlyForDuplicates() {
        let firstServer = MCPServerConfiguration(
            id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!,
            displayName: "GitHub",
            transport: .http(
                endpoint: URL(string: "https://example.com/first")!,
                apiKey: nil,
                additionalHeaders: [:]
            ),
            isSelectedForChat: true
        )
        let secondServer = MCPServerConfiguration(
            id: UUID(uuidString: "22222222-2222-2222-2222-222222222222")!,
            displayName: "GitHub",
            transport: .http(
                endpoint: URL(string: "https://example.com/second")!,
                apiKey: nil,
                additionalHeaders: [:]
            ),
            isSelectedForChat: true
        )
        let tool = MCPToolDescription(
            toolId: "get.pull-request comments",
            description: nil,
            inputSchema: nil,
            examples: nil
        )
        var usedToolNames = Set<String>()

        let firstAlias = MCPManager.readableToolName(
            for: firstServer,
            tool: tool,
            duplicateToolComponent: true,
            usedToolNames: &usedToolNames
        )
        let secondAlias = MCPManager.readableToolName(
            for: secondServer,
            tool: tool,
            duplicateToolComponent: true,
            usedToolNames: &usedToolNames
        )

        #expect(firstAlias == "mcp_github_get_pull_request_comments")
        #expect(secondAlias == "mcp_github_get_pull_request_comments_2")
    }

    @MainActor
    @Test("MCP 管理器可按绑定回写服务器顺序")
    func testSetServerOrderReordersManagerAndPersists() async {
        let previousPersistenceOverride = enableRelationalPersistence()
        defer { restorePersistenceOverride(previousPersistenceOverride) }

        let manager = MCPManager.shared
        await manager.reloadServersInBackground()
        let originalOrder = manager.servers.map(\.id)
        guard originalOrder.count > 1 else { return }
        let reorderedIDs = [originalOrder[1], originalOrder[0]] + Array(originalOrder.dropFirst(2))

        defer {
            manager.setServerOrder(originalOrder)
            manager.reloadServers()
        }

        manager.setServerOrder(reorderedIDs)
        #expect(manager.servers.map(\.id) == reorderedIDs)

        await manager.reloadServersInBackground()
        #expect(manager.servers.map(\.id) == reorderedIDs)
    }

    @Test("MCP 连接失败通知会合并同一批服务器")
    func testMCPConnectionFailureNotificationBatchAggregatesServers() {
        let batch = MCPConnectionFailureNotificationBatch(failures: [
            MCPConnectionFailureNotificationEvent(serverDisplayName: "服务器A", reason: "握手超时", isTimeout: true),
            MCPConnectionFailureNotificationEvent(serverDisplayName: "服务器B", reason: "握手超时", isTimeout: true),
            MCPConnectionFailureNotificationEvent(serverDisplayName: "服务器C", reason: "握手超时", isTimeout: true)
        ])

        #expect(batch.failures.count == 3)
        #expect(batch.body.contains("服务器A、服务器B、服务器C"))
    }

    @Test("MCP 连接失败通知会保持单服务器文案")
    func testMCPConnectionFailureNotificationBatchKeepsSingleServerBody() {
        let batch = MCPConnectionFailureNotificationBatch(failures: [
            MCPConnectionFailureNotificationEvent(serverDisplayName: "服务器A", reason: "握手超时", isTimeout: true)
        ])

        #expect(batch.failures.count == 1)
        #expect(batch.body.contains("服务器A"))
    }

    @Test("MCP 自动连接失败通知会等重试耗尽后再发送")
    func testAutoConnectFailureNotificationWaitsUntilRetriesExhausted() {
        #expect(MCPManager.shouldNotifyAutoConnectFailure(
            retryWasScheduled: true,
            retryOnFailure: true,
            keepReadyStateDuringHandshake: false
        ) == false)
        #expect(MCPManager.shouldNotifyAutoConnectFailure(
            retryWasScheduled: false,
            retryOnFailure: true,
            keepReadyStateDuringHandshake: false
        ) == true)
    }

    @MainActor
    @Test("MCP 聊天总开关关闭时 chatToolsForLLM 返回空数组")
    func testChatToolsForLLMReturnsEmptyWhenGlobalSwitchDisabled() async throws {
        let previousPersistenceOverride = enableRelationalPersistence()
        defer { restorePersistenceOverride(previousPersistenceOverride) }

        let manager = MCPManager.shared
        let originalServers = MCPServerStore.loadServers()
        let originalMetadata = Dictionary(uniqueKeysWithValues: originalServers.map { server in
            (server.id, MCPServerStore.loadMetadata(for: server.id))
        })
        let originalGlobalSwitch = manager.chatToolsEnabled
        let originalTitleSwitch = manager.toolCallTitleEnabled

        defer {
            for server in MCPServerStore.loadServers() {
                MCPServerStore.delete(server)
            }
            for server in originalServers {
                MCPServerStore.save(server)
                if let metadata = originalMetadata[server.id] {
                    MCPServerStore.saveMetadata(metadata, for: server.id)
                }
            }
            manager.chatToolsEnabled = originalGlobalSwitch
            manager.toolCallTitleEnabled = originalTitleSwitch
            AppConfigStore.persistSynchronously(.bool(originalGlobalSwitch), for: .mcpChatToolsEnabled)
            AppConfigStore.persistSynchronously(.bool(originalTitleSwitch), for: .mcpToolCallTitleEnabled)
            manager.reloadServers()
        }

        for server in MCPServerStore.loadServers() {
            MCPServerStore.delete(server)
        }
        await manager.reloadServersInBackground()
        manager.setChatToolsEnabled(true)
        manager.setToolCallTitleEnabled(true)

        let server = MCPServerConfiguration(
            displayName: "Test MCP Server",
            transport: .http(
                endpoint: URL(string: "https://example.com/mcp")!,
                apiKey: nil,
                additionalHeaders: [:]
            ),
            isSelectedForChat: true
        )
        MCPServerStore.save(server)
        MCPServerStore.saveMetadata(
            MCPServerMetadataCache(
                info: nil,
                tools: [
                    MCPToolDescription(
                        toolId: "tool.alpha",
                        description: "用于测试的 MCP 工具",
                        inputSchema: .dictionary(["type": .string("object")]),
                        examples: nil
                    )
                ],
                resources: [],
                resourceTemplates: [],
                prompts: [],
                roots: []
            ),
            for: server.id
        )

        await manager.reloadServersInBackground()
        let exposedTools = manager.chatToolsForLLM()
        let exposedTool = try #require(exposedTools.first(where: { $0.name == "mcp_tool_alpha" }))
        #expect(exposedTool.name == "mcp_tool_alpha")
        guard case .dictionary(let titledSchema) = exposedTool.parameters,
              case .dictionary(let titledProperties) = titledSchema["properties"],
              case .array(let titledRequired) = titledSchema["required"] else {
            Issue.record("开启标题后应把 ETOS 保留字段加入 MCP Schema")
            return
        }
        #expect(titledProperties[MCPToolCallTitleMetadata.argumentKey] != nil)
        #expect(titledRequired.contains(.string(MCPToolCallTitleMetadata.argumentKey)))

        manager.setToolCallTitleEnabled(false)
        let untitledTool = try #require(manager.chatToolsForLLM().first(where: { $0.name == "mcp_tool_alpha" }))
        if case .dictionary(let untitledSchema) = untitledTool.parameters,
           case .dictionary(let untitledProperties) = untitledSchema["properties"] {
            #expect(untitledProperties[MCPToolCallTitleMetadata.argumentKey] == nil)
        }

        manager.setChatToolsEnabled(false)
        #expect(manager.chatToolsForLLM().isEmpty)
        #expect(manager.approvalPolicy(for: exposedTool.name) == .alwaysDeny)
    }

    @Test("MCP 标题元数据只保留在 ETOS 并从执行参数移除")
    func testToolCallTitleMetadataIsRemovedFromExecutionArguments() throws {
        #expect(AppConfigKey.mcpToolCallTitleEnabled.defaultValue == .bool(true))

        let parsed = MCPToolCallTitleMetadata.parse(
            argumentsJSON: #"{"__etos_tool_title":"  搜索相关问题  ","query":"Linux"}"#
        )
        #expect(parsed.title == "搜索相关问题")

        let data = try #require(parsed.argumentsJSON.data(using: .utf8))
        let dictionary = try #require(
            JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        #expect(dictionary[MCPToolCallTitleMetadata.argumentKey] == nil)
        #expect(dictionary["query"] as? String == "Linux")
    }

    @MainActor
    @Test("本地 stdio MCP 仅在 Agent 启用本地 Linux 时暴露")
    func testLocalStdioToolsRequireLocalLinuxCapability() async throws {
        let previousPersistenceOverride = enableRelationalPersistence()
        defer { restorePersistenceOverride(previousPersistenceOverride) }

        let manager = MCPManager.shared
        let originalServers = MCPServerStore.loadServers()
        let originalMetadata = Dictionary(uniqueKeysWithValues: originalServers.map { server in
            (server.id, MCPServerStore.loadMetadata(for: server.id))
        })
        let originalGlobalSwitch = manager.chatToolsEnabled

        defer {
            for server in MCPServerStore.loadServers() {
                MCPServerStore.delete(server)
            }
            for server in originalServers {
                MCPServerStore.save(server)
                if let metadata = originalMetadata[server.id] {
                    MCPServerStore.saveMetadata(metadata, for: server.id)
                }
            }
            manager.chatToolsEnabled = originalGlobalSwitch
            AppConfigStore.persistSynchronously(.bool(originalGlobalSwitch), for: .mcpChatToolsEnabled)
            manager.reloadServers()
        }

        for server in MCPServerStore.loadServers() {
            MCPServerStore.delete(server)
        }
        await manager.reloadServersInBackground()
        manager.setChatToolsEnabled(true)

        let remoteServer = MCPServerConfiguration(
            displayName: "Remote MCP Server",
            transport: .http(
                endpoint: URL(string: "https://example.com/mcp")!,
                apiKey: nil,
                additionalHeaders: [:]
            ),
            isSelectedForChat: true
        )
        let localServer = MCPServerConfiguration(
            displayName: "Local MCP Server",
            transport: .localStdio(
                configuration: MCPLocalStdioConfiguration(
                    command: "mcp-server-test",
                    launchPolicy: .manual
                )
            ),
            isSelectedForChat: true
        )
        let metadata = MCPServerMetadataCache(
            info: nil,
            tools: [
                MCPToolDescription(
                    toolId: "tool.alpha",
                    description: "用于测试模式隔离的 MCP 工具",
                    inputSchema: .dictionary(["type": .string("object")]),
                    examples: nil
                )
            ],
            resources: [],
            resourceTemplates: [],
            prompts: [],
            roots: []
        )
        for server in [remoteServer, localServer] {
            MCPServerStore.save(server)
            MCPServerStore.saveMetadata(metadata, for: server.id)
        }

        await manager.reloadServersInBackground()
        let chatToolDescriptions = manager.chatToolsForLLM().map(\.description)
        #expect(chatToolDescriptions.contains(where: { $0.contains("Remote MCP Server") }))
        #if os(macOS)
        #expect(chatToolDescriptions.contains(where: { $0.contains("Local MCP Server") }))
        #else
        #expect(!chatToolDescriptions.contains(where: { $0.contains("Local MCP Server") }))
        #endif

        let agentTools = manager.chatToolsForLLM(includeLocalLinuxTools: true)
        let agentToolDescriptions = agentTools.map(\.description)
        #expect(agentToolDescriptions.contains(where: { $0.contains("Remote MCP Server") }))
        #expect(agentToolDescriptions.contains(where: { $0.contains("Local MCP Server") }))

        let localTool = try #require(
            agentTools.first(where: { $0.description.contains("Local MCP Server") })
        )
        await #expect(throws: LocalLinuxRuntimeError.self) {
            try await manager.executeToolFromChat(
                toolName: localTool.name,
                argumentsJSON: "{}",
                sourceSessionID: UUID(),
                sourceToolCallID: "chat-local-mcp",
                sourceAgentRunID: UUID()
            )
        }
    }

    @MainActor
    @Test("Chat 保留普通工具但不暴露本地 Linux 工具")
    func testNonLinuxBuiltInsRemainChatTools() async throws {
        let previousPersistenceOverride = enableRelationalPersistence()
        defer { restorePersistenceOverride(previousPersistenceOverride) }

        let manager = MCPManager.shared
        let originalServers = MCPServerStore.loadServers()
        let originalMetadata = Dictionary(uniqueKeysWithValues: originalServers.map { server in
            (server.id, MCPServerStore.loadMetadata(for: server.id))
        })
        let originalGlobalSwitch = manager.chatToolsEnabled
        let originalStatuses = manager.serverStatuses

        defer {
            for server in MCPServerStore.loadServers() {
                MCPServerStore.delete(server)
            }
            for server in originalServers {
                MCPServerStore.save(server)
                if let metadata = originalMetadata[server.id] {
                    MCPServerStore.saveMetadata(metadata, for: server.id)
                }
            }
            manager.chatToolsEnabled = originalGlobalSwitch
            AppConfigStore.persistSynchronously(.bool(originalGlobalSwitch), for: .mcpChatToolsEnabled)
            manager.serverStatuses = originalStatuses
            manager.reloadServers()
        }

        for server in MCPServerStore.loadServers() {
            MCPServerStore.delete(server)
        }
        await manager.reloadServersInBackground()
        manager.setChatToolsEnabled(true)

        let browserServer = MCPBuiltInAppToolServer.defaultConfiguration(for: .browser)
        let conversationServer = MCPBuiltInAppToolServer.defaultConfiguration(for: .conversation)
        let linuxServer = MCPBuiltInAppToolServer.defaultConfiguration(for: .linux)
        for server in [browserServer, conversationServer, linuxServer] {
            // 直接写入存储的目录需要从新状态加载，不能复用单例中已有的 ready 连接目录。
            manager.serverStatuses.removeValue(forKey: server.id)
            let category = try #require(MCPBuiltInAppToolServer.category(for: server.id))
            MCPServerStore.save(server)
            MCPServerStore.saveMetadata(
                MCPServerMetadataCache(
                    info: nil,
                    tools: MCPBuiltInAppToolServer.appToolDescriptions(for: category),
                    resources: [],
                    resourceTemplates: [],
                    prompts: [],
                    roots: []
                ),
                for: server.id
            )
        }

        await manager.reloadServersInBackground()
        let chatTools = manager.chatToolsForLLM(
            includeConversationAgentTools: true,
            includeBrowserAgentTools: true
        )
        #expect(chatTools.contains(where: { $0.description.contains(browserServer.displayName) }))
        #expect(chatTools.contains(where: { $0.description.contains(conversationServer.displayName) }))
        #expect(!chatTools.contains(where: { $0.description.contains(linuxServer.displayName) }))

        let agentTools = manager.chatToolsForLLM(
            includeConversationAgentTools: true,
            includeLocalLinuxTools: true,
            includeBrowserAgentTools: true
        )
        #expect(agentTools.contains(where: { $0.description.contains(linuxServer.displayName) }))

        manager.setChatToolsEnabled(false)
        let disabledTools = manager.chatToolsForLLM(
            includeConversationAgentTools: true,
            includeBrowserAgentTools: true
        )
        #expect(disabledTools.isEmpty)
    }

    @MainActor
    @Test("MCP 聊天总开关关闭时不会按缓存乐观恢复并自动连接")
    func testDisabledGlobalSwitchSkipsLaunchAutoConnect() async {
        let previousPersistenceOverride = enableRelationalPersistence()
        defer { restorePersistenceOverride(previousPersistenceOverride) }

        let manager = MCPManager.shared
        let originalServers = MCPServerStore.loadServers()
        let originalMetadata = Dictionary(uniqueKeysWithValues: originalServers.map { server in
            (server.id, MCPServerStore.loadMetadata(for: server.id))
        })
        let originalGlobalSwitch = manager.chatToolsEnabled

        defer {
            for server in MCPServerStore.loadServers() {
                MCPServerStore.delete(server)
            }
            for server in originalServers {
                MCPServerStore.save(server)
                if let metadata = originalMetadata[server.id] {
                    MCPServerStore.saveMetadata(metadata, for: server.id)
                }
            }
            manager.chatToolsEnabled = originalGlobalSwitch
            AppConfigStore.persistSynchronously(.bool(originalGlobalSwitch), for: .mcpChatToolsEnabled)
            manager.reloadServers()
        }

        for server in MCPServerStore.loadServers() {
            MCPServerStore.delete(server)
        }
        await manager.reloadServersInBackground()
        manager.setChatToolsEnabled(false)

        let server = MCPServerConfiguration(
            displayName: "Disabled Auto Connect Server",
            transport: .http(
                endpoint: URL(string: "https://example.com/mcp")!,
                apiKey: nil,
                additionalHeaders: [:]
            ),
            isSelectedForChat: true
        )
        MCPServerStore.save(server)
        MCPServerStore.saveMetadata(
            MCPServerMetadataCache(
                info: nil,
                tools: [
                    MCPToolDescription(
                        toolId: "tool.cached",
                        description: "用于验证关闭总开关时不自动连接",
                        inputSchema: .dictionary(["type": .string("object")]),
                        examples: nil
                    )
                ],
                resources: [],
                resourceTemplates: [],
                prompts: [],
                roots: []
            ),
            for: server.id
        )

        await manager.reloadServersInBackground()
        #expect(manager.status(for: server).connectionState == .idle)

        manager.connectSelectedServersIfNeeded()
        #expect(manager.inFlightConnections[server.id] == nil)
        #expect(manager.clients[server.id] == nil)
        #expect(manager.status(for: server).connectionState == .idle)
    }

    private func enableRelationalPersistence() -> Bool? {
        let previousOverride = Persistence.grdbEnabledOverrideForTests
        Persistence.grdbEnabledOverrideForTests = true
        Persistence.resetGRDBStoreForTests()
        return previousOverride
    }

    private func restorePersistenceOverride(_ previousOverride: Bool?) {
        Persistence.grdbEnabledOverrideForTests = previousOverride
        Persistence.resetGRDBStoreForTests()
    }
}
