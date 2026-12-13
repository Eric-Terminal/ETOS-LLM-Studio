import Combine
import Dispatch
import Foundation
import Testing
@testable import ETOSCore

struct ChatMessageListIncrementalTests {
    /// 全量构建没有上一版，修订号、变更集和失效标志另行校验。所有可展示的派生字段都应独立相等。
    private func expectFullSnapshot(_ updated: ChatMessageListSnapshot) {
        let full = ChatMessageListSnapshot(
            messages: updated.messages, sessionID: updated.sessionID, mergeReasoningAndToolCalls: true
        )
        #expect(updated.visibleMessages == full.visibleMessages)
        #expect(updated.visibleIDs == full.visibleIDs)
        #expect(updated.versionIndex == full.versionIndex)
        #expect(updated.latestAssistantMessage == full.latestAssistantMessage)
        #expect(updated.toolCallResultIDs == full.toolCallResultIDs)
        #expect(updated.existingToolCallIDs == full.existingToolCallIDs)
        #expect(updated.agentToolPreview == full.agentToolPreview)
        #expect(updated.userContentPreviews == full.userContentPreviews)
        #expect(updated.mergedProcessSnapshot.hostPresentations == full.mergedProcessSnapshot.hostPresentations)
        #expect(updated.mergedProcessSnapshot.absorbedMessageIDs == full.mergedProcessSnapshot.absorbedMessageIDs)
        #expect(updated.mergedProcessSnapshot.hostMessageIDByAbsorbedID == full.mergedProcessSnapshot.hostMessageIDByAbsorbedID)
        #expect(updated.historyIndex == full.historyIndex)
        #expect(updated.renderableMessageIDs == full.renderableMessageIDs)
        #expect(updated.renderableIDSet == full.renderableIDSet)
        #expect(updated.idleRetryableMessageIDs == full.idleRetryableMessageIDs)
        #expect(updated.sendingRetryableMessageIDs == full.sendingRetryableMessageIDs)
        #expect(updated.canQuickRetry == full.canQuickRetry)
        #expect(updated.renderConfiguration == full.renderConfiguration)
    }

    @Test("500 条消息流式单点更新、同组多点及跨组更新与从零构建逐字段一致")
    func streamingEquivalence() throws {
        let session = UUID()
        var messages: [ChatMessage] = []
        for i in 0..<100 {
            let question = ChatMessage(role: .user, content: "问题 \(i)")
            let attempt = UUID()
            let call = InternalToolCall(id: "call-\(i)", toolName: "search", arguments: "{}", result: "完成")
            let preamble = ChatMessage(
                role: .assistant, content: "查找资料", toolCalls: [call], toolCallsPlacement: .afterContent,
                responseGroupID: question.id, responseAttemptID: attempt
            )
            let result = ChatMessage(role: .tool, content: "完成", toolCalls: [call])
            let step = ChatMessage(
                role: .assistant, content: "", reasoningContent: "分析", responseGroupID: question.id,
                responseAttemptID: attempt
            )
            var host = ChatMessage(
                role: .assistant, content: "正文", reasoningContent: "归纳", responseGroupID: question.id,
                responseAttemptID: attempt
            )
            host.isReceivingStream = i == 99
            messages.append(contentsOf: [question, preamble, result, step, host])
        }
        let initial = ChatMessageListSnapshot(messages: messages, sessionID: session, mergeReasoningAndToolCalls: true)
        #expect(initial.messages.count == 500)
        #expect(initial.renderableMessageIDs.count == 300)
        var tail = messages[499]
        tail.content += "，继续生成"
        tail.reasoningContent = "归纳与校对"
        let replacement = try #require(ChatStreamingMessageReplacement(replacing: tail, in: messages, hint: 499))
        let input = ChatStreamingMessageReplacement.$current.withValue(replacement) {
            ChatMessageListInput(messages: replacement.messages, sessionID: session)
        }
        #expect(input.changedPosition(since: initial) == 499)
        let streamed = ChatMessageListSnapshot(input: input, previous: initial, mergeReasoningAndToolCalls: true)
        #expect(streamed.hasSameMessageIdentity)
        #expect(!streamed.historyStructureChanged)
        #expect(!streamed.forceRendering)
        #expect(streamed.baseRevision == initial.revision)
        #expect(streamed.versionRevision == initial.versionRevision)
        #expect(streamed.changes.count == 1)
        #expect(streamed.changes.first?.isTextOnly == true)
        #expect(streamed.latestAssistantMessage == tail)
        #expect(streamed.historyIndex == initial.historyIndex)
        #expect(streamed.visibleMessages.sharesMessageStorage(with: replacement.messages))
        expectFullSnapshot(streamed)

        var edited = streamed.messages
        edited[1].content += "并整理"
        edited[3].reasoningContent = "更新被吸收的思考"
        edited[253].reasoningContent = "跨组修改"
        edited[499].content += "。"
        let multi = ChatMessageListSnapshot(
            messages: edited, sessionID: session, previous: streamed, mergeReasoningAndToolCalls: true
        )
        #expect(multi.changes.count == 4)
        #expect(multi.changes.allSatisfy { $0.isTextOnly })
        #expect(multi.historyIndex == streamed.historyIndex)
        #expect(multi.userContentPreviews == streamed.userContentPreviews)
        #expect(multi.mergedProcessSnapshot.hostPresentations[edited[4].id]?.leadingGroup?.steps.first?.sourceMessage == edited[1])
        expectFullSnapshot(multi)
    }

    @Test("纯文本从空白变为正文再收回时，旧映射和旧宿主均被完整移除")
    func textChangesHostTopology() throws {
        let first = ChatMessage(role: .assistant, content: "", reasoningContent: "第一步")
        var middle = ChatMessage(role: .assistant, content: " ", reasoningContent: "第二步")
        let last = ChatMessage(role: .assistant, content: "最后一条")
        let initial = ChatMessageListSnapshot(
            messages: [first, middle, last], sessionID: nil, mergeReasoningAndToolCalls: true
        )
        #expect(initial.hostMessageID(for: first.id) == last.id)
        middle.content = "已产生正文"
        let split = ChatMessageListSnapshot(
            messages: [first, middle, last], sessionID: nil, previous: initial, mergeReasoningAndToolCalls: true
        )
        #expect(split.changes.first?.isTextOnly == true)
        #expect(split.historyStructureChanged)
        #expect(split.hostMessageID(for: first.id) == middle.id)
        #expect(split.renderableMessageIDs == [middle.id, last.id])
        expectFullSnapshot(split)

        middle.content = "\n"
        let joined = ChatMessageListSnapshot(
            messages: [first, middle, last], sessionID: nil, previous: split, mergeReasoningAndToolCalls: true
        )
        #expect(joined.historyStructureChanged)
        #expect(joined.hostMessageID(for: first.id) == last.id)
        #expect(joined.mergedProcessSnapshot.hostPresentations[middle.id] == nil)
        expectFullSnapshot(joined)
        let reading = try #require(ChatHistoryWindowSupport.rebased(
            .init(lowerBound: 1, upperBound: 2), from: split.visibleMessages, to: joined.visibleMessages,
            previousIndex: split.historyIndex, index: joined.historyIndex
        ))
        #expect(reading.range.contains(2))
    }

    @Test("隐藏分支、独立工具、角色与不同回复组共同限制增量归并范围")
    func respectsVisibleBranchAndRunBoundaries() {
        let selected = UUID()
        let user = ChatMessage(role: .user, content: "版本选择", selectedResponseAttemptID: selected)
        var hidden = ChatMessage(
            role: .assistant, content: "旧分支", responseGroupID: user.id, responseAttemptID: UUID()
        )
        let active = ChatMessage(
            role: .assistant, content: "", reasoningContent: "当前分支", responseGroupID: user.id, responseAttemptID: selected
        )
        var other = ChatMessage(role: .assistant, content: "其他组", responseGroupID: UUID(), responseAttemptID: UUID())
        let tool = ChatMessage(role: .tool, content: "独立结果")
        let speaker = ChatMessage(role: .assistant, content: "", reasoningContent: "思考", roleplayCharacterID: UUID())
        var next = ChatMessage(role: .assistant, content: "换人回复", roleplayCharacterID: UUID())
        let initial = ChatMessageListSnapshot(
            messages: [user, hidden, active, other, tool, speaker, next], sessionID: nil, mergeReasoningAndToolCalls: true
        )
        hidden.content += "修改"
        other.content += "继续"
        next.content += "继续"
        let updated = ChatMessageListSnapshot(
            messages: [user, hidden, active, other, tool, speaker, next], sessionID: nil,
            previous: initial, mergeReasoningAndToolCalls: true
        )
        #expect(updated.changes.count == 3)
        #expect(updated.changes.allSatisfy { $0.isTextOnly })
        #expect(updated.hostMessageID(for: hidden.id) == nil)
        #expect(updated.renderableMessageIDs == [user.id, active.id, other.id, tool.id, speaker.id, next.id])
        expectFullSnapshot(updated)
    }

    @Test("同长度数组的中间编辑和跳过的基线不得套用尾部单行差异")
    func rejectsStaleOrUnrelatedReplacement() throws {
        let session = UUID()
        let user = ChatMessage(role: .user, content: "初始")
        let reply = ChatMessage(role: .assistant, content: "回复")
        let original = ChatMessageListSnapshot(
            messages: [user, reply], sessionID: session, mergeReasoningAndToolCalls: true
        )
        var edited = user
        edited.content = "更改问题"
        var tail = reply
        tail.content += "增长"
        let change = try #require(ChatStreamingMessageReplacement(replacing: tail, in: [edited, reply], hint: 0))
        let input = ChatStreamingMessageReplacement.$current.withValue(change) {
            ChatMessageListInput(messages: change.messages, sessionID: session)
        }
        #expect(input.changedPosition(since: original) == nil)
        let updated = ChatMessageListSnapshot(input: input, previous: original, mergeReasoningAndToolCalls: true)
        #expect(updated.changes.count == 2)
        #expect(updated.userContentPreviews[user.id]?.content == edited.content)
        expectFullSnapshot(updated)
        let unrelated = ChatStreamingMessageReplacement.$current.withValue(change) {
            ChatMessageListInput(messages: original.messages, sessionID: session)
        }
        #expect(unrelated.changedPosition(since: updated) == nil)
    }

    @Test("工具完成后隐藏结果并跨过它归并，撤回结果后恢复独立气泡")
    func inlineResultChangesTheWindow() {
        let call = InternalToolCall(id: "tool", toolName: "search", arguments: "{}")
        var step = ChatMessage(role: .assistant, content: "", toolCalls: [call])
        let result = ChatMessage(role: .tool, content: "结果", toolCalls: [call])
        let host = ChatMessage(role: .assistant, content: "结论")
        let initial = ChatMessageListSnapshot(
            messages: [step, result, host], sessionID: nil, mergeReasoningAndToolCalls: true
        )
        #expect(initial.renderableMessageIDs == [step.id, result.id, host.id])
        step.toolCalls?[0].result = "完成"
        let finished = ChatMessageListSnapshot(
            messages: [step, result, host], sessionID: nil, previous: initial, mergeReasoningAndToolCalls: true
        )
        #expect(finished.historyStructureChanged)
        #expect(finished.renderableMessageIDs == [host.id])
        #expect(finished.hostMessageID(for: result.id) == host.id)
        expectFullSnapshot(finished)
        let restored = ChatMessageListSnapshot(
            messages: initial.messages, sessionID: nil, previous: finished, mergeReasoningAndToolCalls: true
        )
        #expect(restored.historyStructureChanged)
        #expect(restored.historyIndex == initial.historyIndex)
        expectFullSnapshot(restored)
    }

    @Test("真实发布保留中途插入和测速清理，节流只推迟界面，强制发布与尾帧冲刷均不丢失", .timeLimit(.minutes(1)))
    @MainActor
    func servicePublication() async throws {
        let service = ChatService(adapters: [:])
        let sessionID = try #require(service.currentSessionSubject.value?.id)
        let metrics = MessageResponseMetrics(speedSamples: [.init(elapsedSecond: 1, tokenPerSecond: 5)])
        let history = ChatMessage(role: .assistant, content: "旧回答", responseMetrics: metrics)
        var reply = ChatMessage(role: .assistant, content: "新", responseMetrics: metrics)
        reply.isReceivingStream = true
        service.messagesForSessionSubject.send([history, reply])
        let refresh = PassthroughSubject<Void, Never>()
        let events = AsyncStream<ChatMessageListSnapshot>.makeStream()
        let subscription = service.messageListSnapshots(
            on: DispatchQueue(label: "com.etos.tests.streaming-snapshot"), refreshing: refresh
        ).sink { @Sendable snapshot in
            events.continuation.yield(snapshot)
        }
        defer {
            subscription.cancel()
            events.continuation.finish()
        }
        var iterator = events.stream.makeAsyncIterator()
        let replay = await iterator.next()
        #expect(replay?.messages == [history, reply])
        var coalescer = StreamingUIPublishCoalescer(interval: 3_600)
        reply.content += "一"
        _ = service.publishStreamingMessage(reply, sessionID: sessionID, coalescer: &coalescer)
        let first = await iterator.next()
        #expect(first?.messages.first?.responseMetrics?.speedSamples == nil)
        #expect(first?.messages.last == reply)
        let firstText = reply.content
        reply.content += "二"
        _ = service.publishStreamingMessage(reply, sessionID: sessionID, coalescer: &coalescer)
        #expect(service.runtimeMessagesSnapshot(for: sessionID)?.last == reply)
        #expect(service.messagesForSessionSubject.value.last?.content == firstText)
        #expect(coalescer.hasPendingUpdate)
        reply.content += "三"
        _ = service.publishStreamingMessage(reply, sessionID: sessionID, coalescer: &coalescer, force: true)
        let forced = await iterator.next()
        #expect(forced?.baseRevision == first?.revision)
        #expect(forced?.messages.last == reply)
        #expect(forced?.changes.count == 1)
        #expect(forced?.changes.first?.isTextOnly == true)
        #expect(!coalescer.hasPendingUpdate)

        let steering = ChatMessage(role: .user, content: "追加指令")
        let inserted = ChatMessage(role: .user, content: "前置消息")
        service.messagesForSessionSubject.send([inserted, history, reply, steering])
        let insertion = await iterator.next()
        #expect(insertion?.messages.last == steering)
        reply.content += "四"
        let pending = service.publishStreamingMessage(reply, sessionID: sessionID, coalescer: &coalescer)
        #expect(coalescer.loadingIndex == 2)
        #expect(pending == [inserted, history, reply, steering])
        _ = service.flushPendingStreamingMessages(
            pending, loadingMessageID: reply.id, sessionID: sessionID, coalescer: &coalescer
        )
        let flushed = await iterator.next()
        #expect(flushed?.messages.map(\.id) == pending.map(\.id))
        #expect(flushed?.messages.first(where: { $0.id == reply.id }) == reply)
        #expect(!coalescer.hasPendingUpdate)
        refresh.send(())
        let refreshed = await iterator.next()
        #expect(refreshed?.forceRendering == true)
        #expect(refreshed?.messages == flushed?.messages)
        service.messagesForSessionSubject.send([steering])
        let afterDeletion = service.publishStreamingMessage(reply, sessionID: sessionID, coalescer: &coalescer, force: true)
        #expect(afterDeletion == [steering])
        #expect(service.runtimeMessagesSnapshot(for: sessionID) == [steering])
    }

    @Test("运行时快照比较和写入保持原子性，过期提交不能覆盖并发插入、等长编辑或复活已清理的会话")
    func commitAgainstExactBaseline() {
        let service = ChatService(adapters: [:])
        let sessionID = UUID()
        let user = ChatMessage(role: .user, content: "问题")
        let old = ChatMessage(role: .assistant, content: "生成中")
        let base = [user, old]
        service.storeRuntimeMessagesSnapshot(base, for: sessionID)
        var reply = old
        reply.content = "更新"
        let next = [user, reply]
        let committed = service.replaceRuntimeMessagesSnapshot(next, for: sessionID, ifUnchangedFrom: base)
        #expect(committed)
        var edited = user
        edited.content = "修改问题"
        service.storeRuntimeMessagesSnapshot([edited, reply], for: sessionID)
        let stale = service.replaceRuntimeMessagesSnapshot(base, for: sessionID, ifUnchangedFrom: next)
        #expect(!stale)
        #expect(service.runtimeMessagesSnapshot(for: sessionID) == [edited, reply])
        let steering = ChatMessage(role: .user, content: "新指令")
        let inserted = [edited, steering, reply]
        service.storeRuntimeMessagesSnapshot(inserted, for: sessionID)
        let staleInsert = service.replaceRuntimeMessagesSnapshot(base, for: sessionID, ifUnchangedFrom: next)
        #expect(!staleInsert)
        #expect(service.runtimeMessagesSnapshot(for: sessionID) == inserted)
        service.clearRuntimeMessagesSnapshot(for: sessionID)
        let retired = service.replaceRuntimeMessagesSnapshot(base, for: sessionID, ifUnchangedFrom: inserted)
        #expect(!retired)
        #expect(service.runtimeMessagesSnapshot(for: sessionID) == nil)
    }
}
