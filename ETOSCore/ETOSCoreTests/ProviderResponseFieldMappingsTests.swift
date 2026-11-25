import Foundation
import Testing
@testable import ETOSCore

@Suite("提供商响应字段与协议解析")
struct ProviderResponseFieldMappingsTests {
    private typealias Object = [String: Any]

    @Test("路径规范化、保序去重与非法输入")
    func paths() throws {
        #expect(try ProviderResponseFieldMappings.normalizePath("choices[0].parts[02][1].text") == "choices.0.parts.2.1.text")
        for invalid in ["", ".foo", "foo.", "foo..bar", "foo[]", "foo[-1]", "foo[1.5]", "foo[abc]",
                        "foo[0", "foo]", "foo[1]bar", "foo.[0]", "foo bar", "foo\nbar", "foo\u{01}"] {
            #expect(throws: ProviderResponsePathError.self) { try ProviderResponseFieldMappings.normalizePath(invalid) }
        }
        var fields = ProviderResponseFieldMappings.empty
        fields[.content] = ["items[0].text", "second", "items.0.text"]
        #expect(fields[.content] == ["items.0.text", "second"])
        fields[.content] = []
        #expect(fields.isEmpty)
    }

    @Test("每条路径先查局部再查根；数组文本按序拼接，整数跳过布尔与无效值")
    func resolution() {
        let local: Object = ["second": "局部", "fragments": [["text": "A"], ["irrelevant": "x"], ["text": "\n"], ["text": " B"]],
                             "counts": [["n": true], ["n": -1], ["n": 1.25], ["n": " 42 "], ["n": 9]]]
        let root: Object = ["first": "根", "second": "根部第二候选", "msg": " \n "]
        var fields = ProviderResponseFieldMappings.empty
        fields[.content] = ["first", "second"]
        fields[.reasoningContent] = ["fragments.text"]
        fields[.promptTokens] = ["counts.n"]
        fields[.errorMessage] = ["msg"]
        let resolver = ProviderResponsePathResolver(root: .init(value: root), mappings: fields)
        let scopes = [[ProviderResponsePathResolver.Node(value: local)]]
        #expect(resolver.text(.content, scopes: scopes)?.value == "根")
        #expect(resolver.text(.reasoningContent, scopes: scopes)?.value == "A\n B")
        #expect(resolver.number(.promptTokens, scopes: scopes) == 42)
        #expect(resolver.text(.errorMessage, scopes: scopes) == nil)
        let invalidValues: [Any] = [NSNumber(value: true), -1, Double.nan, Double.infinity, 1.1,
                                    NSDecimalNumber(string: "1.00000000000000000001"), "-0", "１２", "1e2", "+3"]
        for invalid in invalidValues {
            let resolver = ProviderResponsePathResolver(root: .init(value: ["counts": ["n": invalid]]), mappings: fields)
            #expect(resolver.number(.promptTokens, scopes: []) == nil)
        }
    }

    private enum Format: CaseIterable {
        case chat, responses, anthropic, gemini, interactions

        var adapter: APIAdapter {
            switch self {
            case .chat: OpenAIAdapter()
            case .responses: OpenAIResponsesAdapter()
            case .anthropic: AnthropicAdapter()
            case .gemini: GeminiAdapter()
            case .interactions: GeminiInteractionsAdapter()
            }
        }

        func payload(stream: Bool, usage: Object) -> Object {
            let body: Object = ["type": "text", "text": "原文", "answer": ["piece": "正文"]]
            let thought: Object = ["type": "thinking", "thinking": "原思考", "think": ["words": ["思", "考"]]]
            let delta: Object = ["type": "text_delta", "text": "原文", "answer": body["answer"]!, "think": thought["think"]!]
            switch self {
            case .chat:
                let message: Object = ["content": "原文", "reasoning_content": "原思考", "answer": body["answer"]!, "think": thought["think"]!]
                return ["choices": [[(stream ? "delta" : "message"): message, "end": "stop"]], "usage": usage]
            case .responses:
                if stream { return ["type": "response.output_text.delta", "delta": delta, "response": ["usage": usage, "end": "stop"]] }
                return ["output": [["type": "message", "content": [["type": "output_text", "text": "原文", "answer": body["answer"]!]]],
                                   ["type": "reasoning", "think": thought["think"]!, "summary": [["type": "summary_text", "text": "原思考"]]]],
                        "usage": usage]
            case .anthropic:
                if stream { return ["type": "content_block_delta", "delta": delta.merging(["end": "stop"]) { $1 }, "message": ["usage": usage]] }
                return ["content": [body, thought], "usage": usage]
            case .gemini:
                return ["candidates": [["content": ["parts": [body, ["thought": true, "text": "原思考", "think": thought["think"]!]]], "end": "stop"]],
                        "usageMetadata": usage]
            case .interactions:
                if stream { return ["event_type": "step.delta", "index": 0, "delta": delta, "metadata": ["total_usage": usage],
                                    "interaction": ["end": "stop"]] }
                return ["status": "completed", "steps": [["type": "model_output", "content": [body], "answer": body["answer"]!],
                                                        ["type": "thought", "summary": [["type": "text", "text": "原思考"]], "think": thought["think"]!]],
                        "usage": usage]
            }
        }
    }

    @Test("五种协议的局部锚点、九项用量、结束原因与成功响应中的同名错误键")
    func allAdapters() throws {
        var fields = ProviderResponseFieldMappings.empty
        fields[.content] = ["answer.piece", "unused"]
        fields[.reasoningContent] = ["think.words"]
        fields[.finishReason] = ["end"]
        fields[.errorMessage] = ["msg"]
        fields[.promptTokens] = ["bad", "in"]
        fields[.uncachedInputTokens] = ["miss"]
        fields[.completionTokens] = ["out"]
        fields[.thinkingTokens] = ["reason"]
        fields[.totalTokens] = ["total"]
        fields[.cacheReadTokens] = ["cache_read_input_tokens"]
        fields[.cacheWriteTokens] = ["write"]
        fields[.cacheWriteFiveMinuteTokens] = ["short"]
        fields[.cacheWriteOneHourTokens] = ["long"]
        let usage: Object = ["bad": true, "in": " 20 ", "miss": 8, "out": 4.0, "reason": 1, "total": 24,
                             "cache_read_input_tokens": "12", "short": 2, "long": 3]
        let expected = MessageTokenUsage(promptTokens: 20, completionTokens: 4, totalTokens: 24, thinkingTokens: 1,
                                         cacheWriteTokens: 5, cacheWriteFiveMinuteTokens: 2, cacheWriteOneHourTokens: 3,
                                         cacheReadTokens: 12, uncachedInputTokens: 8)
        for format in Format.allCases {
            for stream in [true, false] {
                var object = format.payload(stream: stream, usage: usage)
                object["msg"] = "ok"
                object["answer"] = ["piece": "错误的锚点"]
                let data = try JSONSerialization.data(withJSONObject: object)
                let adapter = format.adapter
                if stream {
                    let part = try #require(adapter.parseStreamingResponse(line: "data: " + String(decoding: data, as: UTF8.self), responseFieldMappings: fields))
                    #expect(part.content == "正文")
                    #expect(part.reasoningContent == "思考")
                    #expect(part.streamTermination == .completed)
                    #expect(part.tokenUsage == expected)
                } else {
                    let message = try adapter.parseResponse(data: data, responseFieldMappings: fields)
                    #expect(message.content == "正文")
                    #expect(message.reasoningContent == "思考")
                    #expect(message.tokenUsage == expected)
                }
            }
        }
    }

    @Test("上游有直接缓存写入总数时优先；字符串数值或嵌套正文不影响其他原生槽位")
    func mixedNativeTypes() throws {
        let adapter = OpenAIAdapter()
        var fields = ProviderResponseFieldMappings.empty
        fields[.content] = ["content.token"]
        fields[.promptTokens] = ["prompt_tokens"]
        fields[.cacheWriteTokens] = ["write"]
        fields[.cacheWriteFiveMinuteTokens] = ["short"]
        let raw = #"{"choices":[{"message":{"content":{"token":"answer"},"reasoning":"native","tool_calls":[{"id":"c","function":{"name":"fn","arguments":"{}"}}]}}],"usage":{"prompt_tokens":"123","total_tokens":150,"write":"9","short":3}}"#
        let message = try adapter.parseResponse(data: Data(raw.utf8), responseFieldMappings: fields)
        #expect(message.content == "answer")
        #expect(message.reasoningContent == "native")
        #expect(message.toolCalls?.first?.id == "c")
        #expect(message.tokenUsage?.promptTokens == 123)
        #expect(message.tokenUsage?.totalTokens == 150)
        #expect(message.tokenUsage?.cacheWriteTokens == 9)
    }

    @Test("动态 JSON 回退也不能将 Token 字段中的布尔值读成整数")
    func booleanUsage() throws {
        var fields = ProviderResponseFieldMappings.empty
        fields[.totalTokens] = ["total_tokens"]
        for format in [Format.responses, .interactions] {
            let raw = try JSONSerialization.data(withJSONObject: format.payload(stream: false, usage: ["total_tokens": true]))
            #expect(try format.adapter.parseResponse(data: raw, responseFieldMappings: fields).tokenUsage?.totalTokens == nil)
        }
    }

    @Test("纯自定义帧、空白增量、空白结束原因与错误路径")
    func rootOnly() throws {
        var fields = ProviderResponseFieldMappings.empty
        fields[.content] = ["s"]
        fields[.reasoningContent] = ["r"]
        fields[.finishReason] = ["end"]
        fields[.errorMessage] = ["msg"]
        let success = #"{"s":" ","r":"\n","msg":"ok","end":"  "}"#
        for format in Format.allCases {
            let adapter = format.adapter
            let part = try #require(adapter.parseStreamingResponse(line: "data: " + success, responseFieldMappings: fields))
            #expect(part.content == " ")
            #expect(part.reasoningContent == "\n")
            #expect(part.streamTermination == nil)
            let message = try adapter.parseResponse(data: Data(success.utf8), responseFieldMappings: fields)
            #expect(message.content == " ")
            #expect(message.reasoningContent == "\n")
            let failure = #"{"error":{"msg":" detail "},"msg":"root"}"#
            #expect(adapter.parseStreamingResponse(line: "data: " + failure, responseFieldMappings: fields)?.streamTermination == .failed(reason: "detail"))
            for raw in [failure, #"{"msg":"detail"}"#] {
                do {
                    _ = try adapter.parseResponse(data: Data(raw.utf8), responseFieldMappings: fields)
                    Issue.record("错误响应应抛出可读详情")
                } catch { #expect(error.localizedDescription == "detail") }
            }
        }
    }

    @Test("生命周期汇总不重播正文或思考，保留结束和用量")
    func lifecycle() throws {
        var fields = ProviderResponseFieldMappings.empty
        fields[.content] = ["full"]
        fields[.reasoningContent] = ["full"]
        fields[.totalTokens] = ["count"]
        let cases: [(APIAdapter, Object)] = [
            (OpenAIResponsesAdapter(), ["type": "response.created", "response": ["usage": ["count": 9]]]),
            (OpenAIAdapter(), ["type": "response.completed", "response": ["usage": ["count": 9]]]),
            (OpenAIResponsesAdapter(), ["type": "response.output_item.done", "item": ["type": "message"], "count": 9]),
            (AnthropicAdapter(), ["type": "message_start", "message": ["usage": ["count": 9]]]),
            (AnthropicAdapter(), ["type": "message_delta", "count": 9]),
            (AnthropicAdapter(), ["type": "message_stop", "count": 9]),
            (GeminiInteractionsAdapter(), ["event_type": "interaction.completed", "interaction": ["status": "completed", "usage": ["count": 9]]])
        ]
        for (adapter, object) in cases {
            var object = object
            object["full"] = "已收到的完整文本"
            let data = try JSONSerialization.data(withJSONObject: object)
            let part = try #require(adapter.parseStreamingResponse(line: "data: " + String(decoding: data, as: UTF8.self), responseFieldMappings: fields))
            #expect(part.content == nil)
            #expect(part.reasoningContent == nil)
            #expect(part.tokenUsage?.totalTokens == 9)
        }
    }

    @Test("Gemini 按实际 part 节点避免跨通道重复，相同字符串的其他 part 保留")
    func geminiSources() throws {
        var fields = ProviderResponseFieldMappings.empty
        fields[.reasoningContent] = ["parts.0.text"]
        let raw = #"{"candidates":[{"content":{"parts":[{"text":"a"},{"text":"a"},{"text":"b"}]}}]}"#
        let adapter = GeminiAdapter()
        let message = try adapter.parseResponse(data: Data(raw.utf8), responseFieldMappings: fields)
        #expect(message.content == "ab")
        #expect(message.reasoningContent == "a")
        let part = try #require(adapter.parseStreamingResponse(line: "data: " + raw, responseFieldMappings: fields))
        #expect(part.content == "ab")
        #expect(part.reasoningContent == "a")
    }

    @Test("失败生命周期优先读取协议错误锚点，不把自定义结束标志解释为成功")
    func failureEvents() throws {
        var fields = ProviderResponseFieldMappings.empty
        fields[.errorMessage] = ["detail"]
        fields[.finishReason] = ["status"]
        fields[.totalTokens] = ["tokens"]
        let cases: [(APIAdapter, String)] = [
            (OpenAIAdapter(), #"{"type":"response.failed","response":{"status":"failed","error":{"detail":"failure"}}}"#),
            (OpenAIResponsesAdapter(), #"{"type":"response.incomplete","response":{"incomplete_details":{"detail":"failure"}}}"#),
            (AnthropicAdapter(), #"{"type":"error","error":{"detail":"failure"}}"#),
            (GeminiAdapter(), #"{"error":{"detail":"failure"}}"#),
            (GeminiInteractionsAdapter(), #"{"event_type":"interaction.completed","interaction":{"status":"cancelled","errors":[{"detail":"failure"}]}}"#)
        ]
        for (adapter, text) in cases {
            var object = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? Object)
            object["detail"] = "根"
            object["tokens"] = 11
            let data = try JSONSerialization.data(withJSONObject: object)
            let part = try #require(adapter.parseStreamingResponse(line: "data: " + String(decoding: data, as: UTF8.self), responseFieldMappings: fields))
            #expect(part.streamTermination == .failed(reason: "failure"))
            #expect(part.tokenUsage?.totalTokens == 11)
        }
    }

    @Test("批处理与兼容适配器自动转入 Responses 时保留自定义路径")
    func responsesForwardingAndBatch() throws {
        var fields = ProviderResponseFieldMappings.empty
        fields[.reasoningContent] = ["think"]
        let response = #"{"output":[{"type":"reasoning","think":"custom"}]}"#
        #expect(try OpenAIAdapter().parseResponse(data: Data(response.utf8), responseFieldMappings: fields).reasoningContent == "custom")
        let source = Provider(name: "批处理", baseURL: "https://example.com", apiKeys: [], apiFormat: "openai-compatible", responseFieldMappings: fields)
        let line = #"{"custom_id":"row","response":{"status_code":200,"body":\#(response)}}"#
        let rows = try OpenAIBatchSupport.parseResults(Data(line.utf8), knownIDs: ["row"], provider: source)
        #expect(rows.first?.reasoning == "custom")
    }

    @Test("未命中自定义字段时返回各协议原始结果")
    func builtInFallback() throws {
        var fields = ProviderResponseFieldMappings.empty
        for kind in ProviderResponseFieldKind.allCases { fields[kind] = ["missing"] }
        for format in Format.allCases {
            let adapter = format.adapter
            let data = try JSONSerialization.data(withJSONObject: format.payload(stream: false, usage: [:]))
            let original = try adapter.parseResponse(data: data)
            let mapped = try adapter.parseResponse(data: data, responseFieldMappings: fields)
            #expect(mapped.content == original.content)
            #expect(mapped.reasoningContent == original.reasoningContent)
            #expect(mapped.providerResponseMetadata == original.providerResponseMetadata)
            let stream = try JSONSerialization.data(withJSONObject: format.payload(stream: true, usage: [:]))
            let line = "data: " + String(decoding: stream, as: UTF8.self)
            let native = adapter.parseStreamingResponse(line: line)
            let part = adapter.parseStreamingResponse(line: line, responseFieldMappings: fields)
            #expect(part?.content == native?.content)
            #expect(part?.reasoningContent == native?.reasoningContent)
            #expect(part?.streamTermination == native?.streamTermination)
        }
    }
}
