// ============================================================================
// ChatServiceShortcutToolTests.swift
// ============================================================================
// ChatServiceShortcutToolTests 测试文件
// - 覆盖相关模块的行为与回归测试
// - 保障迭代过程中的稳定性
// ============================================================================

import Testing
import Foundation
@testable import ETOSCore

@Suite("聊天服务快捷指令工具测试")
struct ChatServiceShortcutToolTests {

    @MainActor
    @Test("sendAndProcessMessage 会注入已启用的快捷指令工具")
    func testShortcutToolsInjected() async {
        let originalProviders = ConfigLoader.loadProviders()
        let originalShortcutTools = ShortcutToolStore.loadTools()
        let originalGlobalSwitch = ShortcutToolManager.shared.chatToolsEnabled
        let originalMCPGlobalSwitch = MCPManager.shared.chatToolsEnabled

        defer {
            for provider in ConfigLoader.loadProviders() {
                ConfigLoader.deleteProvider(provider)
            }
            for provider in originalProviders {
                ConfigLoader.saveProvider(provider)
            }
            ShortcutToolStore.saveTools(originalShortcutTools)
            ShortcutToolManager.shared.setChatToolsEnabled(originalGlobalSwitch)
            ShortcutToolManager.shared.reloadFromDisk()
            MCPManager.shared.setChatToolsEnabled(originalMCPGlobalSwitch)
        }

        MCPManager.shared.setChatToolsEnabled(false)

        for provider in ConfigLoader.loadProviders() {
            ConfigLoader.deleteProvider(provider)
        }

        let provider = Provider(
            name: "Test Provider",
            baseURL: "https://example.com",
            apiKeys: ["test-key"],
            apiFormat: "openai-compatible",
            models: [
                Model(modelName: "test-model", displayName: "Test Model", isActivated: true)
            ]
        )
        ConfigLoader.saveProvider(provider)

        let shortcutTool = ShortcutToolDefinition(
            name: "Injected Tool",
            isEnabled: true,
            generatedDescription: "for unit test"
        )
        ShortcutToolStore.saveTools([shortcutTool])
        ShortcutToolManager.shared.setChatToolsEnabled(true)
        ShortcutToolManager.shared.reloadFromDisk()

        let adapter = ShortcutInjectionMockAdapter()
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [ShortcutInjectionURLProtocol.self]
        let session = URLSession(configuration: sessionConfig)

        let service = ChatService(
            adapters: ["openai-compatible": adapter],
            memoryManager: MemoryManager(),
            urlSession: session
        )
        service.setSelectedModel(
            RunnableModel(
                provider: provider,
                model: provider.models[0]
            )
        )

        await service.sendAndProcessMessage(
            content: "hello",
            aiTemperature: 0,
            aiTopP: 1,
            systemPrompt: "",
            maxChatHistory: 5,
            enableStreaming: false,
            enhancedPrompt: nil,
            enableMemory: false,
            enableMemoryWrite: false,
            includeSystemTime: false
        )

        let toolNames = adapter.receivedTools?.map(\.name) ?? []
        #expect(toolNames.contains(where: { $0.hasPrefix(ShortcutToolNaming.toolAliasPrefix) }))
    }

    @MainActor
    @Test("聊天总开关关闭时 sendAndProcessMessage 不注入快捷指令工具")
    func testShortcutToolsSkippedWhenGlobalSwitchDisabled() async {
        let originalProviders = ConfigLoader.loadProviders()
        let originalShortcutTools = ShortcutToolStore.loadTools()
        let originalGlobalSwitch = ShortcutToolManager.shared.chatToolsEnabled
        let originalMCPGlobalSwitch = MCPManager.shared.chatToolsEnabled

        defer {
            for provider in ConfigLoader.loadProviders() {
                ConfigLoader.deleteProvider(provider)
            }
            for provider in originalProviders {
                ConfigLoader.saveProvider(provider)
            }
            ShortcutToolStore.saveTools(originalShortcutTools)
            ShortcutToolManager.shared.setChatToolsEnabled(originalGlobalSwitch)
            ShortcutToolManager.shared.reloadFromDisk()
            MCPManager.shared.setChatToolsEnabled(originalMCPGlobalSwitch)
        }

        MCPManager.shared.setChatToolsEnabled(false)

        for provider in ConfigLoader.loadProviders() {
            ConfigLoader.deleteProvider(provider)
        }

        let provider = Provider(
            name: "Test Provider",
            baseURL: "https://example.com",
            apiKeys: ["test-key"],
            apiFormat: "openai-compatible",
            models: [
                Model(modelName: "test-model", displayName: "Test Model", isActivated: true)
            ]
        )
        ConfigLoader.saveProvider(provider)

        let shortcutTool = ShortcutToolDefinition(
            name: "Injected Tool",
            isEnabled: true,
            generatedDescription: "for unit test"
        )
        ShortcutToolStore.saveTools([shortcutTool])
        ShortcutToolManager.shared.setChatToolsEnabled(false)
        ShortcutToolManager.shared.reloadFromDisk()

        let adapter = ShortcutInjectionMockAdapter()
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [ShortcutInjectionURLProtocol.self]
        let session = URLSession(configuration: sessionConfig)

        let service = ChatService(
            adapters: ["openai-compatible": adapter],
            memoryManager: MemoryManager(),
            urlSession: session
        )
        service.setSelectedModel(
            RunnableModel(
                provider: provider,
                model: provider.models[0]
            )
        )

        await service.sendAndProcessMessage(
            content: "hello",
            aiTemperature: 0,
            aiTopP: 1,
            systemPrompt: "",
            maxChatHistory: 5,
            enableStreaming: false,
            enhancedPrompt: nil,
            enableMemory: false,
            enableMemoryWrite: false,
            includeSystemTime: false
        )

        let toolNames = adapter.receivedTools?.map(\.name) ?? []
        #expect(!toolNames.contains(where: { $0.hasPrefix(ShortcutToolNaming.toolAliasPrefix) }))
    }

    @MainActor
    @Test("模型关闭工具能力时 sendAndProcessMessage 不发送任何工具")
    func testToolsSkippedWhenModelToolCapabilityDisabled() async {
        let originalProviders = ConfigLoader.loadProviders()
        let originalShortcutTools = ShortcutToolStore.loadTools()
        let originalGlobalSwitch = ShortcutToolManager.shared.chatToolsEnabled
        let originalMCPGlobalSwitch = MCPManager.shared.chatToolsEnabled

        defer {
            for provider in ConfigLoader.loadProviders() {
                ConfigLoader.deleteProvider(provider)
            }
            for provider in originalProviders {
                ConfigLoader.saveProvider(provider)
            }
            ShortcutToolStore.saveTools(originalShortcutTools)
            ShortcutToolManager.shared.setChatToolsEnabled(originalGlobalSwitch)
            ShortcutToolManager.shared.reloadFromDisk()
            MCPManager.shared.setChatToolsEnabled(originalMCPGlobalSwitch)
        }

        MCPManager.shared.setChatToolsEnabled(false)

        for provider in ConfigLoader.loadProviders() {
            ConfigLoader.deleteProvider(provider)
        }

        let provider = Provider(
            name: "Test Provider",
            baseURL: "https://example.com",
            apiKeys: ["test-key"],
            apiFormat: "openai-compatible",
            models: [
                Model(
                    modelName: "test-model",
                    displayName: "Test Model",
                    isActivated: true,
                    capabilities: [ModelCapability]()
                )
            ]
        )
        ConfigLoader.saveProvider(provider)

        let shortcutTool = ShortcutToolDefinition(
            name: "Injected Tool",
            isEnabled: true,
            generatedDescription: "for unit test"
        )
        ShortcutToolStore.saveTools([shortcutTool])
        ShortcutToolManager.shared.setChatToolsEnabled(true)
        ShortcutToolManager.shared.reloadFromDisk()

        let adapter = ShortcutInjectionMockAdapter()
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [ShortcutInjectionURLProtocol.self]
        let session = URLSession(configuration: sessionConfig)

        let service = ChatService(
            adapters: ["openai-compatible": adapter],
            memoryManager: MemoryManager(),
            urlSession: session
        )
        service.setSelectedModel(
            RunnableModel(
                provider: provider,
                model: provider.models[0]
            )
        )

        await service.sendAndProcessMessage(
            content: "hello",
            aiTemperature: 0,
            aiTopP: 1,
            systemPrompt: "",
            maxChatHistory: 5,
            enableStreaming: false,
            enhancedPrompt: nil,
            enableMemory: false,
            enableMemoryWrite: false,
            includeSystemTime: false
        )

        #expect(adapter.receivedTools == nil)
        #expect(
            adapter.receivedMessages?.contains(where: {
                $0.content.contains("<conversation_runtime>")
            }) != true
        )
    }
}

private final class ShortcutInjectionMockAdapter: APIAdapter {
    let requiresExplicitStreamingTermination = false

    var receivedTools: [InternalToolDefinition]?
    var receivedMessages: [ChatMessage]?

    func buildChatRequest(for model: RunnableModel, commonPayload: [String : Any], messages: [ChatMessage], tools: [InternalToolDefinition]?, audioAttachments: [UUID : AudioAttachment], imageAttachments: [UUID : [ImageAttachment]], fileAttachments: [UUID : [FileAttachment]]) -> URLRequest? {
        receivedTools = tools
        receivedMessages = messages
        return URLRequest(url: URL(string: "https://example.com/chat")!)
    }

    func buildModelListRequest(for provider: Provider) -> URLRequest? {
        URLRequest(url: URL(string: "https://example.com/models")!)
    }

    func parseModelListResponse(data: Data) throws -> [Model] {
        []
    }

    func parseResponse(data: Data) throws -> ChatMessage {
        ChatMessage(role: .assistant, content: "ok")
    }

    func parseStreamingResponse(line: String) -> ChatMessagePart? {
        nil
    }
}

private final class ShortcutInjectionURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
        let data = Data("{}".utf8)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
