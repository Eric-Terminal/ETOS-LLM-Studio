import Foundation
import Testing
@testable import ETOSCore

@Suite("原生延迟工具协议")
struct ToolNativeDeferredAdaptersTests {
    private func model(_ format: String, base: String = "https://example.invalid", overrides: [String: JSONValue] = [:]) -> RunnableModel {
        RunnableModel(provider: Provider(name: "Fixture", baseURL: base, apiKeys: ["one", "two"], apiFormat: format,
            headerOverrides: ["Anthropic-Beta": "custom-beta,custom-beta"]),
            model: Model(modelName: "test", overrideParameters: overrides))
    }

    private func plan(for model: RunnableModel, allDeferred: Bool = false) -> RequestToolPresentation {
        let tools = ["small", "large"].map { name in
            InternalToolDefinition(name: name, description: name == "small" ? "x" : String(repeating: "x", count: 100),
                                   parameters: ToolSchemaCompactor.openObject)
        }
        let sources: [String: ToolPresentationSource] = ["small": .init(name: "S", policy: allDeferred ? .deferred : .eager),
                                                        "large": .init(name: "S", policy: .deferred)]
        return RequestToolPresentation(tools: tools, sources: sources, settings: .init(transport: .providerNative),
                                       supportsNative: RequestToolPresentation.supportsNative(model))
    }

    private func request(_ adapter: APIAdapter, _ model: RunnableModel, messages: [ChatMessage] = [], allDeferred: Bool = false) throws -> URLRequest {
        try #require(adapter.buildChatRequest(for: model, commonPayload: [requestLogSuppressionControlKey: true,
            OpenAIAdapter.responsesForceFullInputControlKey: true], messages: messages, tools: plan(for: model, allDeferred: allDeferred).presentedTools,
            audioAttachments: [:], imageAttachments: [:], fileAttachments: [:]))
    }

    private func payload(_ request: URLRequest) throws -> [String: Any] {
        let body = try #require(request.httpBody)
        return try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
    }

    @Test("按实际协议选择引擎，六条链路保持明确")
    func transports() throws {
        for runnable in [model("openai-compatible"), model("gemini"), model(LocalModelProviderBridge.apiFormat)] {
            let result = plan(for: runnable)
            #expect(result.presentedTools.map(\.name) == ["small", "inspect_tools", "call_tool"])
            #expect(result.directory != nil)
        }
        let traditional = try payload(request(GeminiAdapter(), model("gemini")))
        let groups = try #require(traditional["tools"] as? [[String: Any]])
        let declarations = try #require(groups.first?["function_declarations"] as? [[String: Any]])
        let gateway = try #require(declarations.first { $0["name"] as? String == "call_tool" })
        let schema = try #require(gateway["parametersJsonSchema"] as? [String: Any])
        let properties = try #require(schema["properties"] as? [String: [String: Any]])
        #expect(properties["arguments"]?["additionalProperties"] as? Bool == true)
        let responses = model("openai-compatible", overrides: ["openai_api": .string("responses")])
        let supported: [(APIAdapter, RunnableModel)] = [(OpenAIAdapter(), responses),
            (OpenAIResponsesAdapter(), model("openai-responses")), (GeminiInteractionsAdapter(), model("gemini-interactions"))]
        for (adapter, runnable) in supported {
            let result = plan(for: runnable)
            #expect(result.directory == nil && result.gatewayEntries.isEmpty)
            let body = try payload(request(adapter, runnable))
            let tools = try #require(body["tools"] as? [[String: Any]])
            #expect(tools.filter { $0["type"] as? String == "tool_search" }.count == 1)
            #expect(tools.first { $0["name"] as? String == "large" }?["defer_loading"] as? Bool == true)
            #expect(tools.first { $0["name"] as? String == "small" }?["defer_loading"] == nil)
        }
    }

    @Test("Anthropic 合并 beta、保留最小常驻工具并按原序回放服务端块")
    func anthropic() throws {
        let adapter = AnthropicAdapter()
        let runnable = model("anthropic")
        let data = Data(#"{"content":[{"type":"server_tool_use","name":"tool_search_tool_bm25","id":"s","input":{"query":"large"}},{"type":"tool_search_tool_result","tool_use_id":"s","content":[{"type":"tool_reference","tool_name":"large"}]},{"type":"tool_use","name":"large","id":"f","input":{}}]}"#.utf8)
        let message = try adapter.parseResponse(data: data)
        #expect(message.toolCalls?.map(\.id) == ["f"])
        let req = try request(adapter, runnable, messages: [message], allDeferred: true)
        let flags = req.value(forHTTPHeaderField: "anthropic-beta")
        #expect(flags == "custom-beta,advanced-tool-use-2025-11-20")
        let rotated = runnable.provider.rotatingAPIKey(in: req, apiFormat: "anthropic")
        #expect(rotated.request.value(forHTTPHeaderField: "anthropic-beta") == flags)
        let body = try payload(req)
        let tools = try #require(body["tools"] as? [[String: Any]])
        #expect(tools.first?["name"] as? String == "tool_search_tool_bm25")
        #expect(tools.first { $0["name"] as? String == "small" }?["defer_loading"] == nil)
        #expect(tools.first { $0["name"] as? String == "large" }?["defer_loading"] as? Bool == true)
        let history = try #require((body["messages"] as? [[String: Any]])?.first?["content"])
        let raw = try JSONDecoder().decode([String: JSONValue].self, from: data)
        #expect(try JSONDecoder().decode(JSONValue.self, from: JSONSerialization.data(withJSONObject: history)) == raw["content"])

        var parser = ProviderResponseStreamParser(adapter: adapter, provider: runnable.provider)
        let events = [#"{"type":"content_block_start","index":0,"content_block":{"type":"server_tool_use","id":"s","name":"tool_search_tool_bm25","input":{}}}"#,
                      #"{"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"{\"query\":\"large\"}"}}"#,
                      #"{"type":"content_block_start","index":1,"content_block":{"type":"tool_search_tool_result","tool_use_id":"s","content":[{"type":"tool_reference","tool_name":"large"}]}}"#,
                      #"{"type":"message_stop"}"#]
        let parts = events.compactMap { parser.parse("data: " + $0) }
        #expect(parts.allSatisfy { $0.toolCallDeltas == nil })
        guard case .array(let captured) = parts.last?.providerResponseMetadata?[AnthropicSearchReplay.key],
              case .array(let original) = raw["content"] else {
            Issue.record("流结束后应保留已完成的服务端块")
            return
        }
        #expect(captured == Array(original.prefix(2)))
    }

    @Test("Responses 合并交错的匿名输出并在下一次完整 input 中回放")
    func responsesReplay() throws {
        let adapter = OpenAIResponsesAdapter()
        let service = ChatService()
        let items = [#"{"type":"tool_search_call","arguments":{"query":"large"}}"#,
                     #"{"type":"tool_search_output","tools":[{"name":"large","type":"function"}]}"#]
        var metadata: [String: JSONValue]?
        for (event, index) in [("added", 1), ("added", 0), ("done", 0), ("done", 1)] {
            let line = "data: {\"type\":\"response.output_item.\(event)\",\"output_index\":\(index),\"item\":\(items[index])}"
            let part = try #require(adapter.parseStreamingResponse(line: line))
            metadata = service.mergeProviderResponseMetadata(existing: metadata, incoming: try #require(part.providerResponseMetadata))
            #expect(part.toolCallDeltas == nil)
        }
        let data = Data(("{\"output\":[" + items.joined(separator: ",") + "]}").utf8)
        let full = try adapter.parseResponse(data: data)
        #expect(metadata?[OpenAIAdapter.responsesOutputItemsKey] == full.providerResponseMetadata?[OpenAIAdapter.responsesOutputItemsKey])
        for message in [full, ChatMessage(role: .assistant, content: "", providerResponseMetadata: metadata)] {
            let body = try payload(request(adapter, model("openai-responses"), messages: [message]))
            let input = try #require(body["input"] as? [[String: Any]])
            #expect(input.compactMap { $0["type"] as? String } == ["tool_search_call", "tool_search_output"])
        }
    }

    @Test("Interactions 默认 beta、尊重显式版本并保留检索步骤及签名")
    func interactions() throws {
        let adapter = GeminiInteractionsAdapter()
        for (base, path) in [("https://example.invalid", "/v1beta/interactions"),
                             ("https://example.invalid/proxy", "/proxy/v1beta/interactions"),
                             ("https://example.invalid/v1", "/v1/interactions")] {
            #expect(try request(adapter, model("gemini-interactions", base: base)).url?.path == path)
        }
        let steps = [#"{"type":"tool_search_call","id":"s","arguments":{"function_names":["large"]},"signature":"signed"}"#,
                     #"{"type":"tool_search_result","call_id":"s","result":[],"signature":"signed-result"}"#]
        let message = try adapter.parseResponse(data: Data(("{\"status\":\"completed\",\"steps\":[" + steps.joined(separator: ",") + "]}").utf8))
        var streamed = ChatMessage(role: .assistant, content: "")
        let service = ChatService()
        for (index, step) in steps.enumerated() {
            let part = try #require(adapter.parseStreamingResponse(line: "data: {\"event_type\":\"step.start\",\"index\":\(index),\"step\":\(step)}"))
            streamed.providerResponseMetadata = service.mergeProviderResponseMetadata(existing: streamed.providerResponseMetadata,
                incoming: try #require(part.providerResponseMetadata))
        }
        var parser = ProviderResponseStreamParser(adapter: adapter, provider: model("gemini-interactions").provider)
        _ = parser.parse("data: {\"event_type\":\"step.start\",\"index\":0,\"step\":\(steps[0])}")
        let parsedDelta = parser.parse(#"data: {"event_type":"step.delta","index":0,"delta":{"type":"arguments_delta","arguments":"{}"}}"#)
        let delta = try #require(parsedDelta)
        #expect(delta.toolCallDeltas == nil && delta.providerResponseMetadata != nil)
        for response in [streamed, message] {
            let input = try #require(try payload(request(adapter, model("gemini-interactions"), messages: [response]))["input"] as? [[String: Any]])
            #expect(input.compactMap { $0["signature"] as? String } == ["signed", "signed-result"])
            #expect(input.compactMap { $0["type"] as? String } == ["tool_search_call", "tool_search_result"])
        }
    }
}
