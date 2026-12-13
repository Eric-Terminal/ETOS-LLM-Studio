import Foundation
import Testing
@testable import ETOSCore

struct ChatHistoryHostWindowTests {
    @Test("长工具链只消耗一个宿主预算，前后逐条移动和居中跳转均保留正确气泡", arguments: [30, 40, 50])
    func longToolRun(stepCount: Int) throws {
        let prefix = (0..<45).map { ChatMessage(role: .user, content: "历史问题 \($0)") }
        let suffix = (0..<4).map { ChatMessage(role: .user, content: "后续消息 \($0)") }
        let attempt = UUID()
        let group = try #require(prefix.last?.id)
        var steps: [ChatMessage] = []
        var results: [ChatMessage] = []
        var messages = prefix
        for i in 0..<stepCount {
            let call = InternalToolCall(id: "call-\(i)", toolName: "search", arguments: "{}", result: "完成")
            let step = ChatMessage(
                role: .assistant, content: "", reasoningContent: "推理 \(i)", toolCalls: [call],
                responseGroupID: group, responseAttemptID: attempt
            )
            let result = ChatMessage(
                role: .tool, content: "完成", toolCalls: [call], responseGroupID: group, responseAttemptID: attempt
            )
            steps.append(step)
            results.append(result)
            messages.append(contentsOf: [step, result])
        }
        let host = ChatMessage(role: .assistant, content: "结论", responseGroupID: group, responseAttemptID: attempt)
        messages.append(host)
        messages.append(contentsOf: suffix)
        let snapshot = ChatMessageListSnapshot(messages: messages, sessionID: UUID(), mergeReasoningAndToolCalls: true)
        let index = snapshot.historyIndex
        let expectedIDs = (prefix + [host] + suffix).map(\.id)
        #expect(snapshot.renderableMessageIDs == expectedIDs)
        #expect(snapshot.renderableIDSet == Set(expectedIDs))
        #expect(snapshot.hostMessageID(for: UUID()) == nil)
        #expect(snapshot.mergedProcessSnapshot.absorbedMessageIDs == Set(steps.map(\.id)))
        #expect(ChatHistoryWindowSupport.weightedCount(in: messages, index: index) == expectedIDs.count)
        #expect(index.weights == ChatHistoryWindowSupport.weights(
            in: messages, absorbedMessageIDs: snapshot.mergedProcessSnapshot.absorbedMessageIDs,
            hiddenToolCallResultIDs: snapshot.toolCallResultIDs,
            hostMessageIDByAbsorbedID: snapshot.mergedProcessSnapshot.hostMessageIDByAbsorbedID
        ))
        for hidden in steps + results {
            let physical = try #require(index.positions[hidden.id])
            #expect(index.weights[physical] == 0)
            #expect(snapshot.hostMessageID(for: hidden.id) == host.id)
        }

        func rendered(_ window: ChatHistoryWindow) -> [UUID] {
            ChatHistoryWindowSupport.messages(in: window, from: messages).filter {
                ChatJumpTargetSupport.isRenderedAsBubble(
                    $0, hiddenToolCallResultIDs: snapshot.toolCallResultIDs,
                    absorbedMessageIDs: snapshot.mergedProcessSnapshot.absorbedMessageIDs
                )
            }.map(\.id)
        }

        for capacity in [25, 37] {
            let first = ChatHistoryWindowSupport.leading(in: messages, weightedLimit: capacity, index: index)
            let tail = ChatHistoryWindowSupport.trailing(in: messages, weightedLimit: capacity, index: index)
            #expect(rendered(first) == Array(expectedIDs.prefix(capacity)))
            #expect(rendered(tail) == Array(expectedIDs.suffix(capacity)))
            let prev = ChatHistoryWindowSupport.expandingEarlier(
                tail, in: messages, weightedBatchSize: 1, maximumWeightedCount: capacity, index: index
            )
            #expect(rendered(prev) == Array(expectedIDs.dropLast().suffix(capacity)))
            #expect(rendered(prev).contains(host.id))
            let next = ChatHistoryWindowSupport.expandingLater(
                prev, in: messages, weightedBatchSize: 1, maximumWeightedCount: capacity, index: index
            )
            #expect(rendered(next) == rendered(tail))
            let target = try #require(ChatHistoryWindowSupport.centered(
                on: host.id, in: messages, maximumWeightedCount: capacity, index: index
            ))
            #expect(rendered(target).contains(host.id))
            for step in [steps[0], steps[stepCount / 2], steps[stepCount - 1]] {
                #expect(ChatHistoryWindowSupport.centered(
                    on: step.id, in: messages, maximumWeightedCount: capacity, index: index
                ) == target)
                #expect(ChatHistoryWindowSupport.position(of: step.id, in: messages, window: first, index: index) == .later)
                #expect(ChatHistoryWindowSupport.position(of: step.id, in: messages, window: tail, index: index) == .visible)
                #expect(ChatHistoryWindowSupport.distance(to: step.id, in: messages, window: first, index: index)
                    == ChatHistoryWindowSupport.distance(to: host.id, in: messages, window: first, index: index))
            }

            // 逐条走完全程，尤其覆盖宿主移出窗口而一长串零权重步骤仍留在切片内的那一步。
            var window = tail
            for end in stride(from: expectedIDs.count - 1, through: capacity, by: -1) {
                window = ChatHistoryWindowSupport.expandingEarlier(
                    window, in: messages, weightedBatchSize: 1, maximumWeightedCount: capacity, index: index
                )
                #expect(rendered(window) == Array(expectedIDs[(end - capacity)..<end]))
            }
            for start in 1...(expectedIDs.count - capacity) {
                window = ChatHistoryWindowSupport.expandingLater(
                    window, in: messages, weightedBatchSize: 1, maximumWeightedCount: capacity, index: index
                )
                #expect(rendered(window) == Array(expectedIDs[start..<(start + capacity)]))
            }
        }

        let hiddenWindow = ChatHistoryWindow(lowerBound: prefix.count, upperBound: prefix.count + 25)
        let rebased = try #require(ChatHistoryWindowSupport.rebased(
            hiddenWindow, from: messages, to: messages, previousIndex: .init(messages: messages), index: index
        ))
        #expect(rendered(rebased) == [host.id])
        #expect(ChatHistoryWindowSupport.position(of: steps[0].id, in: messages, window: hiddenWindow, index: index) == .later)
        #expect(ChatHistoryWindowSupport.position(of: host.id, in: messages, window: hiddenWindow, index: index) == .later)
    }

    @Test("只有一个真实宿主时首尾和边界翻页都不能落入纯隐藏区间")
    func soleHost() throws {
        let steps = (0..<42).map { ChatMessage(role: .assistant, content: "", reasoningContent: "思考 \($0)") }
        let host = ChatMessage(role: .assistant, content: "唯一正文")
        let messages = steps + [host]
        let snapshot = ChatMessageListSnapshot(messages: messages, sessionID: nil, mergeReasoningAndToolCalls: true)
        let index = snapshot.historyIndex
        #expect(snapshot.renderableMessageIDs == [host.id])
        let stale = ChatHistoryWindow(lowerBound: 5, upperBound: 30)
        for limit in [1, 25, 37] {
            let centered = try #require(ChatHistoryWindowSupport.centered(
                on: steps[0].id, in: messages, maximumWeightedCount: limit, index: index
            ))
            let windows = [
                ChatHistoryWindowSupport.leading(in: messages, weightedLimit: limit, index: index),
                ChatHistoryWindowSupport.trailing(in: messages, weightedLimit: limit, index: index),
                ChatHistoryWindowSupport.expandingEarlier(
                    stale, in: messages, weightedBatchSize: 1, maximumWeightedCount: limit, index: index
                ),
                ChatHistoryWindowSupport.expandingLater(
                    stale, in: messages, weightedBatchSize: 1, maximumWeightedCount: limit, index: index
                ),
                centered
            ]
            for window in windows {
                #expect(window.range.contains(steps.count))
                #expect(ChatHistoryWindowSupport.weightedCount(in: messages, window: window, index: index) == 1)
            }
        }
    }

    @Test("内联结果和独立工具均为零权重，只有仍可见的工具可以作为跳转目标")
    func hiddenResultAndVisibleZeroWeightRows() throws {
        let call = InternalToolCall(id: "a", toolName: "search", arguments: "{}", result: "内容")
        let hidden = ChatMessage(role: .tool, content: "内容", toolCalls: [call])
        let visible = ChatMessage(role: .tool, content: "独立消息")
        let messages = [hidden, visible]
        let index = ChatHistoryWindowIndex(messages: messages, hiddenToolCallResultIDs: [call.id])
        #expect(index.weights == [0, 0])
        #expect(index.renderableMessageIDs == [visible.id])
        #expect(index.hostMessageID(for: hidden.id) == visible.id)
        let restored = try #require(ChatHistoryWindowSupport.rebased(
            ChatHistoryWindow(lowerBound: 0, upperBound: 1), from: messages, to: messages, index: index
        ))
        #expect(restored.range.contains(1))
        let empty = ChatHistoryWindowIndex(messages: [hidden], hiddenToolCallResultIDs: [call.id])
        #expect(empty.hostMessageID(for: hidden.id) == nil)
        #expect(empty.renderableIDSet.isEmpty)
    }
}
