import Combine
import Foundation
import Testing
#if os(iOS) || os(macOS)
import WebKit
#endif
@testable import ETOSCore

struct ToolWidgetProtocolTests {
    private func result(_ json: String, id: String = "call", arguments: String = "{}") -> ChatMessage {
        let call = InternalToolCall(id: id, toolName: AppToolKind.showWidget.toolName, arguments: arguments,
                                    result: json, resultDisposition: .completed)
        return ChatMessage(role: .tool, content: json, toolCalls: [call])
    }

    private func fields(_ json: String) throws -> [String: JSONValue] {
        try JSONDecoder().decode([String: JSONValue].self, from: Data(json.utf8))
    }

    @Test("创建、逐条精确替换、仅改元数据与同 ID 全量重写分别保留历史快照")
    func versions() throws {
        let code = "  a\r\n  a\r\n"
        let create = try ToolWidgetEngine.execute(#"{"widget_id":"w","widget_code":"  a\r\n  a\r\n","inline_aspect_ratio":"1:2","loading_messages":["…"],"title":"标题","presentation":"floating"}"#, messages: [])
        let first = result(create.json)
        #expect(create.snapshot?.version == 1)
        #expect(create.snapshot?.widgetCode == code)
        let edit = try ToolWidgetEngine.execute(#"{"action":"edit","widget_id":"w","edits":[{"old_text":"  a\r\n","new_text":" b\n","replace_all":true},{"old_text":" b\n b","new_text":"  x"}]}"#, messages: [first])
        let edited = try #require(edit.snapshot)
        #expect(edited.widgetCode == "  x\n")
        #expect(edited.version == 2 && edited.appliedEdits == 2)
        #expect(edited.presentation == .inline)
        #expect(edited.title == "标题" && edited.loadingMessages == ["…"] && edited.inlineAspectRatio.rawValue == "1:2")
        let second = result(edit.json, id: "edit")
        let retitle = try ToolWidgetEngine.execute(#"{"action":"edit","widget_id":"w","title":"新标题"}"#, messages: [first, second])
        #expect(retitle.snapshot?.version == 3 && retitle.snapshot?.appliedEdits == 0)
        let rewrite = try ToolWidgetEngine.execute(#"{"widget_id":"w","widget_code":"新源码"}"#, messages: [first, second, result(retitle.json, id: "meta")])
        #expect(rewrite.snapshot?.version == 4 && rewrite.snapshot?.title == nil)
        #expect(CompletedToolWidget(message: first)?.payload.widgetCode == code)
        #expect(CompletedToolWidget(message: second)?.payload == edited)
        let generated = try #require(ToolWidgetEngine.execute(#"{"widget_id":"  ","widget_code":"x"}"#, messages: []).snapshot)
        #expect(generated.widgetID.hasPrefix("w_") && generated.inlineAspectRatio == .standard)
    }

    @Test("无效编辑原子失败，匹配按字面文本区分组合字符")
    func invalidEdits() throws {
        let first = result(#"{"widget_id":"w","title":"列表","widget_code":"aba e\u0301"}"#)
        for arguments in [
            #"{"widget_code":"  "}"#,
            #"{"widget_code":"x","inline_aspect_ratio":"0:1"}"#,
            #"{"action":"edit","widget_id":"w","widget_code":"full"}"#,
            #"{"action":"edit","widget_id":"w","title":"列表","edits":[]}"#,
            #"{"action":"edit","widget_id":"w","edits":[{"old_text":"","new_text":"x"}]}"#,
            #"{"action":"edit","widget_id":"w","edits":[{"old_text":"é","new_text":"x"}]}"#,
            #"{"action":"edit","widget_id":"w","edits":[{"old_text":"b","new_text":"c"},{"old_text":"a","new_text":""}]}"#,
            #"{"action":"create","presentation":"sheet","widget_code":"x"}"#
        ] {
            #expect(throws: AppToolExecutionError.self) { try ToolWidgetEngine.execute(arguments, messages: [first]) }
        }
        do {
            _ = try ToolWidgetEngine.execute(#"{"action":"edit","title":"改名"}"#, messages: [first])
            Issue.record("缺少 widget_id 应报错")
        } catch {
            #expect(error.localizedDescription.contains("w") && error.localizedDescription.contains("列表"))
        }
        #expect(ToolWidgetHistoryResolver.latest(in: [first])["w"]?.version == 1)
    }

    @Test("旧卡片沿用调用 ID；列表不含源码，分行读取保留 CR 和末尾空行")
    func readLegacy() throws {
        let source = result(#"{"widget_code":"  一\r\n二\n","title":"旧卡片"}"#, id: "w-old")
        let list = try ToolWidgetEngine.execute(#"{"action":"read"}"#, messages: [source])
        let summaries = try JSONDecoder().decode([[String: JSONValue]].self, from: Data(list.json.utf8))
        #expect(summaries.count == 1)
        #expect(summaries.first?["widget_id"] == .string("w-old"))
        #expect(summaries.first?["line_count"] == .int(3))
        #expect(summaries.first?["widget_code"] == nil)
        #expect(CompletedToolWidget(message: source)?.payload.widgetID == "w-old")
        for (start, end, lower, upper, text) in [(1, 1, 1, 1, "  一\r"), (2, 4, 2, 3, "二\n"), (9, 10, 3, 3, "")] {
            let json = #"{"action":"read","widget_id":"w-old","start_line":\#(start),"end_line":\#(end)}"#
            let read = try fields(ToolWidgetEngine.execute(json, messages: [source]).json)
            #expect(read["widget_code"] == .string(text))
            #expect(read["total_lines"] == .int(3) && read["start_line"] == .int(lower) && read["end_line"] == .int(upper))
        }
        for range in [#""start_line":0"#, #""start_line":2,"end_line":1"#] {
            #expect(throws: AppToolExecutionError.self) {
                try ToolWidgetEngine.execute(#"{"action":"read","widget_id":"w-old",\#(range)}"#, messages: [source])
            }
        }
        let readArgs = #"{"action":"read","widget_id":"w-old"}"#
        let read = result(try ToolWidgetEngine.execute(readArgs, messages: [source]).json, arguments: readArgs)
        #expect(ToolWidgetPayloadParser.parse(from: read.content) == nil)
        #expect(!ChatMergedProcessSupport.isShowWidgetToolCall(try #require(read.toolCalls?.first)))
        #expect(ToolWidgetContextProjection.message(read) == read)
        #expect(ToolWidgetHistoryResolver.latest(in: [read]).isEmpty)
    }

    @Test("投影仅修改成功工具消息的发送副本，续聊及压缩不重复源码")
    func projection() throws {
        let args = #"{"widget_code":"<p>local-only</p>","loading_messages":["等待"]}"#
        let output = try ToolWidgetEngine.execute(args, messages: [])
        let message = result(output.json, arguments: args)
        let assistant = ChatMessage(role: .assistant, content: "", toolCalls: message.toolCalls)
        #expect(ToolWidgetContextProjection.message(assistant) == assistant)
        let projected = ToolWidgetContextProjection.message(message)
        #expect(projected.toolCalls?.first?.result == projected.content)
        let receipt = try fields(projected.content)
        #expect(receipt["widget_code"] == nil && receipt["loading_messages"] == nil)
        #expect(receipt["status"] == .string("rendered") && receipt["char_count"] == .int("<p>local-only</p>".count))
        #expect(try fields(message.content)["widget_code"] == .string("<p>local-only</p>"))
        let compressed = ContextCompressionSourceMessage(message: message)
        #expect(!compressed.semanticContent.contains("local-only"))
        #expect(compressed.message == message)
        let context = ConversationContinuationContext(childSessionID: UUID(), sourceSessionID: UUID(), sourceSessionNameSnapshot: "来源",
                                                      sourceThroughMessageID: message.id, summary: "摘要", retainedMessages: [assistant, message],
                                                      retainedRoundCount: 1, compressionModelIdentifier: "model", sourceMessageCount: 2, summarizedMessageCount: 0)
        let continuation = ContextCompressionPromptBuilder.continuationRequestMessages(context)
        #expect(continuation.last?.content == projected.content)
        #expect(continuation.dropFirst().first?.toolCalls == assistant.toolCalls)
        #expect(ContextCompressionPromptBuilder.continuationSourceMessages(context).last?.content == message.content)
        for disposition in [InternalToolCallResultDisposition.failed, .rejected] {
            var failed = message
            failed.toolCalls?[0].resultDisposition = disposition
            #expect(ToolWidgetContextProjection.message(failed) == failed)
            #expect(CompletedToolWidget(message: failed) == nil)
        }
        var streaming = message
        streaming.isReceivingStream = true
        #expect(ToolWidgetContextProjection.message(streaming) == streaming)
        #expect(ToolWidgetHistoryResolver.latest(in: [streaming]).isEmpty)
    }

    @Test("仅可见分支及同轮已完成的助手结果可作为编辑基准")
    func branchHistory() throws {
        let a = UUID(), b = UUID()
        var user = ChatMessage(role: .user, content: "创建")
        var first = result(#"{"widget_id":"w","widget_code":"A","version":1}"#, id: "a")
        first.responseGroupID = user.id
        first.responseAttemptID = a
        var second = result(#"{"widget_id":"w","widget_code":"B","version":9}"#, id: "b")
        second.responseGroupID = user.id
        second.responseAttemptID = b
        user.selectedResponseAttemptID = a
        #expect(ToolWidgetHistoryResolver.latest(in: [user, first, second])["w"]?.widgetCode == "A")
        user.selectedResponseAttemptID = b
        #expect(ToolWidgetHistoryResolver.latest(in: [user, first, second])["w"]?.widgetCode == "B")
        let assistant = ChatMessage(role: .assistant, content: "", toolCalls: first.toolCalls)
        let edit = try ToolWidgetEngine.execute(#"{"action":"edit","widget_id":"w","title":"同轮修改"}"#, messages: [assistant])
        #expect(edit.snapshot?.version == 2)
    }

    @MainActor
    @Test("主时间线只发布已完成的快照，按调用顺序展示，同 ID 切换失败或读取时撤下旧卡片")
    func preparedBubbleResults() async throws {
        let args = #"{"widget_code":"<script>pending()</script>"}"#
        var call = InternalToolCall(id: "legacy", toolName: AppToolKind.showWidget.toolName, arguments: args)
        var message = ChatMessage(role: .assistant, content: "", toolCalls: [call])
        let state = ChatMessageRenderState(message: message)
        await state.widgetPreparationTask?.value
        #expect(!state.toolResults.hasResults && state.toolResults.inlineCards.isEmpty)

        call.result = #"{"widget_code":"v1"}"#
        call.resultDisposition = .completed
        let edit = InternalToolCall(id: "edit", toolName: call.toolName, arguments: #"{"action":"edit","widget_id":"legacy"}"#,
                                    result: #"{"action":"edit","widget_id":"legacy","version":2,"widget_code":"v2"}"#,
                                    resultDisposition: .completed)
        message.toolCalls = [call, edit]
        state.update(with: message)
        await state.widgetPreparationTask?.value
        #expect(state.toolResults.inlineCards.map(\.id) == ["legacy", "edit"])
        #expect(state.toolResults.widgetsByCallID["legacy"]?.widgetID == "legacy")
        #expect(state.toolResults.widgetsByCallID["edit"]?.widgetCode == "v2")
        let toolResult = ChatMessage(role: .tool, content: args, toolCalls: [edit])
        let toolState = ChatMessageRenderState(message: toolResult)
        await toolState.waitForToolResults()
        #expect(toolState.toolResults.inlineCards.first?.payload.version == 2)
        #expect(toolState.toolResults.inlineCards.first?.payload.widgetCode == "v2")

        message.toolCalls?[0].resultDisposition = .failed
        message.toolCalls?[1].resultDisposition = .rejected
        state.update(with: message)
        #expect(state.toolResults.inlineCards.isEmpty)
        await state.widgetPreparationTask?.value
        #expect(state.toolResults.hasResults && state.toolResults.widgetsByCallID.isEmpty)

        message.toolCalls = [call]
        state.update(with: message)
        let outstanding = state.widgetPreparationTask
        message.toolCalls = [InternalToolCall(id: call.id, toolName: call.toolName,
                                              arguments: #"{"action":"read","widget_id":"legacy"}"#,
                                              result: call.result, resultDisposition: .completed)]
        state.update(with: message)
        await outstanding?.value
        await state.widgetPreparationTask?.value
        #expect(state.toolResults.widgetsByCallID.isEmpty)
        #expect(state.toolResults.hasResults)

        var orphan = ChatMessage(role: .tool, content: #"{"widget_code":"standalone"}"#)
        let orphanState = ChatMessageRenderState(message: orphan)
        await orphanState.widgetPreparationTask?.value
        #expect(orphanState.toolResults.standaloneWidget?.widgetID == orphan.id.uuidString)
        orphan.isReceivingStream = true
        orphanState.update(with: orphan)
        #expect(orphanState.toolResults.standaloneWidget == nil)
    }

    #if os(iOS) || os(macOS)
    @Test("被替换和重复关闭的浮窗释放网页注册，残留宿主无法重新载入")
    @MainActor
    func closingRetainedWebSessionIsFinal() async throws {
        let controller = ToolWidgetFloatingController()
        let sessionID = UUID(), messageID = UUID()
        let first = try #require(CompletedToolWidget(message: result(#"{"widget_id":"a","widget_code":"旧页"}"#))?.payload)
        let second = try #require(CompletedToolWidget(message: result(#"{"widget_id":"b","widget_code":"新页"}"#))?.payload)
        await controller.open(payload: first, sessionID: sessionID)
        let old = try #require(controller.states[sessionID]?.webSession)
        old.content.messageID = messageID
        let registry = InlineHTMLContentRegistry.shared
        #expect(registry.contents(messageID: messageID, versionIndex: 0) == [old.content])
        await controller.open(payload: second, sessionID: sessionID)
        #expect(registry.contents(messageID: messageID, versionIndex: 0).isEmpty)
        #expect(old.webView.navigationDelegate == nil)
        let active = try #require(controller.states[sessionID]?.webSession)
        active.content.messageID = messageID
        active.close()
        controller.close(sessionID: sessionID)
        controller.close(sessionID: sessionID)
        active.close()
        active.update(payload: first, html: "不得重新加载")
        active.reload()
        #expect(controller.states[sessionID] == nil)
        #expect(!active.isLoading && active.content.code == second.widgetCode)
        #expect(active.content.capturePNG == nil && active.content.readText == nil)
        #expect(active.webView.configuration.userContentController.userScripts.isEmpty)
        #expect(registry.contents(messageID: messageID, versionIndex: 0).isEmpty)
    }

    @Test("浮窗按会话跟随可见版本，最小化和展开复用同一个网页")
    @MainActor
    func floating() async throws {
        let controller = ToolWidgetFloatingController()
        let a = UUID(), b = UUID()
        let first = result(#"{"widget_id":"w","version":1,"widget_code":"1"}"#)
        let next = result(#"{"widget_id":"w","version":2,"widget_code":"2","action":"edit","presentation":"floating"}"#, id: "next")
        let v1 = try #require(CompletedToolWidget(message: first)?.payload)
        let v2 = try #require(CompletedToolWidget(message: next)?.payload)
        await controller.open(payload: v1, sessionID: a)
        let web = try #require(controller.states[a]?.webSession)
        controller.setMinimized(true, sessionID: a)
        await controller.syncWithVisibleMessages([first, next], sessionID: a)
        #expect(controller.states[a]?.payload == v2 && controller.states[a]?.isMinimized == true)
        controller.setMiniWindowScale(1.32, sessionID: a)
        #expect(abs((controller.states[a]?.miniWindowScale ?? 0) - 1.32) < 0.0001)
        controller.setExpanded(true, sessionID: a)
        #expect(controller.states[a]?.webSession.webView === web.webView)
        #expect(controller.states[a]?.isMinimized == false)
        await controller.syncWithVisibleMessages([first], sessionID: a)
        #expect(controller.states[a]?.payload == v1)
        #expect(abs((controller.states[a]?.miniWindowScale ?? 0) - 1.32) < 0.0001)
        controller.requestPresentation(.init(sessionID: b, sourceMessageID: nil, payload: v2))
        await controller.syncWithVisibleMessages([], sessionID: b)
        #expect(controller.states[b] == nil)
        await controller.syncWithVisibleMessages([next], sessionID: b)
        #expect(controller.states[b]?.payload == v2)
        await controller.syncWithVisibleMessages([], sessionID: a)
        #expect(controller.states[a] == nil && controller.states[b] != nil)
        #expect(web.webView.navigationDelegate == nil && web.content.readText == nil)
        controller.close(sessionID: b)
    }
    #endif
}

extension ChatServiceTests {
    @MainActor
    @Test("后台会话结果实时更新已打开的浮窗，不改变前台消息列表")
    func backgroundWidgetPublication() async throws {
        let background = UUID()
        let front = ChatSession(id: UUID(), name: "前台")
        let foregroundMessage = ChatMessage(role: .user, content: "前台消息")
        chatService.currentSessionSubject.send(front)
        chatService.publishMessagesIfCurrentSession([foregroundMessage], for: front.id)
        let first = ChatMessage(role: .tool, content: #"{"widget_id":"w","version":1,"widget_code":"1"}"#)
        let second = ChatMessage(role: .tool, content: #"{"widget_id":"w","version":2,"widget_code":"2"}"#)
        let controller = ToolWidgetFloatingController()
        controller.observe(chatService)
        chatService.storeRuntimeMessagesSnapshot([first], for: background)
        defer {
            chatService.clearRuntimeMessagesSnapshot(for: background)
            controller.close(sessionID: background)
        }
        await controller.open(payload: try #require(CompletedToolWidget(message: first)?.payload), sessionID: background)
        #expect(controller.states[background]?.payload.version == 1)
        chatService.publishMessagesIfCurrentSession([first, second], for: background)
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while controller.states[background]?.payload.version != 2 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(controller.states[background]?.payload.widgetCode == "2")
        #expect(controller.states[front.id] == nil)
        #expect(chatService.messagesForSessionSubject.value == [foregroundMessage])
    }

    @Test("普通请求在工具链配对后发送轻量回执，完整保留助手调用及 read 结果")
    func widgetReceiptsInPreparedHistory() throws {
        let args = #"{"widget_id":"report","widget_code":"<p>正文</p>"}"#
        let creation = try ToolWidgetEngine.execute(args, messages: [])
        let createCall = InternalToolCall(id: "create", toolName: AppToolKind.showWidget.toolName, arguments: args,
                                          result: creation.json, resultDisposition: .completed)
        let assistant = ChatMessage(role: .assistant, content: "", toolCalls: [createCall])
        let result = ChatMessage(role: .tool, content: creation.json, toolCalls: [createCall])
        let readArgs = #"{"action":"read","widget_id":"report"}"#
        let read = try ToolWidgetEngine.execute(readArgs, messages: [result])
        let readCall = InternalToolCall(id: "read", toolName: AppToolKind.showWidget.toolName, arguments: readArgs,
                                        result: read.json, resultDisposition: .completed)
        let readRequest = ChatMessage(role: .assistant, content: "", toolCalls: [readCall])
        let readResponse = ChatMessage(role: .tool, content: read.json, toolCalls: [readCall])
        let messages = chatService.preparedMessagesForRequest(from: [assistant, result, readRequest, readResponse],
                                                             loadingMessageID: UUID(), session: nil)
        #expect(messages.count == 4)
        #expect(messages.first?.toolCalls == assistant.toolCalls)
        let receipt = try #require(messages.first(where: { $0.id == result.id }))
        #expect(receipt.content == receipt.toolCalls?.first?.result)
        #expect(!receipt.content.contains("widget_code") && receipt.content.contains("rendered"))
        #expect(messages.last == readResponse)
    }
}
