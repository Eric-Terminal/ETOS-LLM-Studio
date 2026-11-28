import Foundation
import Testing
@testable import ETOSCore

struct ChatMergedProcessSupportTests {
    @Test("连续无正文的思考与工具轮次自动归并进后续最终正文宿主的单一前置框")
    func mergesConsecutiveToolAndReasoningStepsIntoFinalHost() {
        let groupID = UUID()
        let attemptID = UUID()
        let user = ChatMessage(role: .user, content: "帮我检查工程目录并总结")
        let t0 = Date(timeIntervalSince1970: 1_000)

        let step1 = ChatMessage(
            role: .assistant,
            content: "",
            reasoningContent: "先列出根目录",
            toolCalls: [InternalToolCall(id: "call-1", toolName: "list_dir", arguments: "{}", result: "src\nREADME.md")],
            responseMetrics: MessageResponseMetrics(
                reasoningStartedAt: t0,
                reasoningCompletedAt: t0.addingTimeInterval(3)
            ),
            responseGroupID: groupID,
            responseAttemptID: attemptID
        )
        let toolMsg1 = ChatMessage(
            role: .tool,
            content: "src\nREADME.md",
            toolCalls: [InternalToolCall(id: "call-1", toolName: "list_dir", arguments: "{}", result: "src\nREADME.md")],
            responseGroupID: groupID,
            responseAttemptID: attemptID
        )
        let step2 = ChatMessage(
            role: .assistant,
            content: "",
            reasoningContent: "再读取 README.md",
            toolCalls: [InternalToolCall(id: "call-2", toolName: "read_file", arguments: "{\"path\":\"README.md\"}", result: "# ETOS")],
            responseMetrics: MessageResponseMetrics(
                reasoningStartedAt: t0.addingTimeInterval(5),
                reasoningCompletedAt: t0.addingTimeInterval(9)
            ),
            responseGroupID: groupID,
            responseAttemptID: attemptID
        )
        let toolMsg2 = ChatMessage(
            role: .tool,
            content: "# ETOS",
            toolCalls: [InternalToolCall(id: "call-2", toolName: "read_file", arguments: "{\"path\":\"README.md\"}", result: "# ETOS")],
            responseGroupID: groupID,
            responseAttemptID: attemptID
        )
        let finalReply = ChatMessage(
            role: .assistant,
            content: "工程包含 src 目录与 README 文档。",
            reasoningContent: "整理最终结论",
            responseMetrics: MessageResponseMetrics(
                reasoningStartedAt: t0.addingTimeInterval(11),
                reasoningCompletedAt: t0.addingTimeInterval(13),
                reasoningSummary: "检查目录与文档"
            ),
            responseGroupID: groupID,
            responseAttemptID: attemptID
        )

        let messages = [user, step1, toolMsg1, step2, toolMsg2, finalReply]
        let snapshot = ChatMessageListSnapshot(
            messages: messages,
            sessionID: UUID(),
            mergeReasoningAndToolCalls: true
        )

        #expect(snapshot.mergedProcessSnapshot.absorbedMessageIDs == [step1.id, step2.id])
        #expect(snapshot.mergedProcessSnapshot.hostMessageIDByAbsorbedID[step1.id] == finalReply.id)
        #expect(snapshot.mergedProcessSnapshot.hostMessageIDByAbsorbedID[step2.id] == finalReply.id)

        let host = snapshot.mergedProcessSnapshot.hostPresentations[finalReply.id]
        #expect(host != nil)
        #expect(host?.trailingGroup == nil)

        let group = host?.leadingGroup
        #expect(group?.anchorMessageID == step1.id)
        #expect(group?.steps.count == 5)
        #expect(group?.reasoningStepCount == 3)
        #expect(group?.totalToolCallCount == 2)
        #expect(group?.completedReasoningSeconds == 9)
        #expect(group?.latestReasoningSummary == "检查目录与文档")
        #expect(group?.hasFollowingVisibleContent == true)
        #expect(group?.sourceTurns.map(\.id) == [step1.id, step2.id, finalReply.id])

        // 跳转至已被合并吸收的中间步骤时，自动落到承载它的宿主气泡。
        let jumpedID = ChatJumpTargetSupport.messageID(
            at: 1,
            in: messages,
            hiddenToolCallResultIDs: snapshot.toolCallResultIDs,
            absorbedMessageIDs: snapshot.mergedProcessSnapshot.absorbedMessageIDs,
            hostMessageIDByAbsorbedID: snapshot.mergedProcessSnapshot.hostMessageIDByAbsorbedID
        )
        #expect(jumpedID == finalReply.id)
    }

    @Test("先输出过渡正文再连续调用工具时，过渡正文留在框外，后置工具与后续思考合入下一框")
    func keepsPreambleTextOutsideAndCarriesTrailingToolsIntoNextGroup() {
        let groupID = UUID()
        let attemptID = UUID()

        let preambleTurn = ChatMessage(
            role: .assistant,
            content: "我会读取 PNG 里的文本元数据，看看能否提取出提示词、模型和采样参数。",
            toolCalls: [InternalToolCall(id: "py-1", toolName: "local_shell", arguments: "{\"cmd\":\"python3\"}", result: "IHDR")],
            toolCallsPlacement: .afterContent,
            responseGroupID: groupID,
            responseAttemptID: attemptID
        )
        let silentToolTurn = ChatMessage(
            role: .assistant,
            content: "",
            reasoningContent: "解析出了生成参数，响铃通知并整理表格",
            toolCalls: [InternalToolCall(id: "bel-1", toolName: "local_shell", arguments: "{\"cmd\":\"tput bel\"}", result: "ok")],
            responseGroupID: groupID,
            responseAttemptID: attemptID
        )
        let finalTurn = ChatMessage(
            role: .assistant,
            content: "这张 PNG 保留了生成参数和 ComfyUI 节点记录。",
            reasoningContent: "核对采样种子字段",
            responseGroupID: groupID,
            responseAttemptID: attemptID
        )

        let resolved = ChatMergedProcessSupport.resolve(
            in: [preambleTurn, silentToolTurn, finalTurn],
            hiddenToolCallResultIDs: ["py-1", "bel-1"],
            isEnabled: true
        )

        // 第一步因为含外露过渡正文不被隐藏，且其后置工具已下沉，不在第一步末尾重复挂出。
        #expect(!resolved.absorbedMessageIDs.contains(preambleTurn.id))
        #expect(resolved.absorbedMessageIDs == [silentToolTurn.id])
        #expect(resolved.hostPresentations[preambleTurn.id]?.leadingGroup == nil)
        #expect(resolved.hostPresentations[preambleTurn.id]?.trailingGroup == nil)

        // 第三步的前置合并框完整收纳了：第一步的后置工具 + 第二步的思考与工具 + 第三步的前置思考。
        let mergedGroup = resolved.hostPresentations[finalTurn.id]?.leadingGroup
        #expect(mergedGroup?.steps.count == 4)
        #expect(mergedGroup?.totalToolCallCount == 2)
        #expect(mergedGroup?.reasoningStepCount == 2)
        #expect(mergedGroup?.sourceTurns.map(\.id) == [preambleTurn.id, silentToolTurn.id, finalTurn.id])
    }

    @Test("show_widget 可视化卡片与关闭合并开关时均不吞没外露交付内容")
    func preservesShowWidgetOutsideMergedGroupAndHonorsDisableFlag() {
        let groupID = UUID()
        let attemptID = UUID()

        let widgetTurn = ChatMessage(
            role: .assistant,
            content: "",
            reasoningContent: "构建可视化图表",
            toolCalls: [
                InternalToolCall(id: "w-1", toolName: AppToolKind.showWidget.toolName, arguments: "{\"html\":\"<div>chart</div>\"}", result: "ok")
            ],
            responseGroupID: groupID,
            responseAttemptID: attemptID
        )
        let summaryTurn = ChatMessage(
            role: .assistant,
            content: "图表已在上方生成。",
            responseGroupID: groupID,
            responseAttemptID: attemptID
        )

        let enabled = ChatMergedProcessSupport.resolve(
            in: [widgetTurn, summaryTurn],
            hiddenToolCallResultIDs: ["w-1"],
            isEnabled: true
        )
        #expect(enabled.absorbedMessageIDs.isEmpty)
        #expect(enabled.hostPresentations[widgetTurn.id]?.leadingGroup?.totalToolCallCount == 0)
        #expect(enabled.hostPresentations[widgetTurn.id]?.leadingGroup?.reasoningStepCount == 1)

        let disabled = ChatMergedProcessSupport.resolve(
            in: [widgetTurn, summaryTurn],
            hiddenToolCallResultIDs: ["w-1"],
            isEnabled: false
        )
        #expect(disabled == .empty)
    }

    @Test("跨轮流式思考计时起点向前平移已完成耗时，保持秒数连续不归零")
    func shiftsActiveStreamingStartByCompletedReasoningDuration() {
        let groupID = UUID()
        let attemptID = UUID()
        let t0 = Date(timeIntervalSince1970: 2_000)

        let finishedStep = ChatMessage(
            role: .assistant,
            content: "",
            reasoningContent: "第一轮分析",
            toolCalls: [InternalToolCall(id: "c-1", toolName: "search", arguments: "{}", result: "hit")],
            responseMetrics: MessageResponseMetrics(
                reasoningStartedAt: t0,
                reasoningCompletedAt: t0.addingTimeInterval(5)
            ),
            responseGroupID: groupID,
            responseAttemptID: attemptID
        )
        var streamingStep = ChatMessage(
            role: .assistant,
            content: "",
            reasoningContent: "第二轮继续推理",
            responseMetrics: MessageResponseMetrics(
                reasoningStartedAt: t0.addingTimeInterval(10)
            ),
            responseGroupID: groupID,
            responseAttemptID: attemptID
        )
        streamingStep.isReceivingStream = true

        let resolved = ChatMergedProcessSupport.resolve(
            in: [finishedStep, streamingStep],
            hiddenToolCallResultIDs: ["c-1"],
            isEnabled: true
        )
        let group = resolved.hostPresentations[streamingStep.id]?.leadingGroup
        #expect(group?.isActivelyRunning == true)
        #expect(group?.hasFollowingVisibleContent == false)
        // t0 + 12 时，第二轮刚进行 2s，加上第一轮已完成的 5s，累计应为 7s。
        let elapsed = group.flatMap {
            ChatMergedProcessSupport.elapsedReasoningSeconds(for: $0, referenceDate: t0.addingTimeInterval(12))
        }
        #expect(elapsed == 7)
    }
}

extension ChatServiceTests {
    @Test("单轮步骤删除仅清理选定轮次及其配对工具返回记录，保留同一回复中的其余轮次")
    func singleTurnStepDeletionCleansPairedToolResultWithoutDeletingWholeAttempt() throws {
        let session = chatService.createSavedSession(name: "分轮次删除测试")
        let attemptID = UUID()
        let user = ChatMessage(role: .user, content: "执行两步检查", selectedResponseAttemptID: attemptID)

        let step1 = ChatMessage(
            role: .assistant,
            content: "",
            reasoningContent: "第一步",
            toolCalls: [InternalToolCall(id: "tc-1", toolName: "cmd", arguments: "{}", result: "r1")],
            responseGroupID: user.id,
            responseAttemptID: attemptID,
            responseAttemptIndex: 0
        )
        let tool1 = ChatMessage(
            role: .tool,
            content: "r1",
            toolCalls: [InternalToolCall(id: "tc-1", toolName: "cmd", arguments: "{}", result: "r1")],
            responseGroupID: user.id,
            responseAttemptID: attemptID,
            responseAttemptIndex: 0
        )
        let step2 = ChatMessage(
            role: .assistant,
            content: "最终汇总结论",
            reasoningContent: "第二步",
            responseGroupID: user.id,
            responseAttemptID: attemptID,
            responseAttemptIndex: 0
        )

        chatService.updateMessages([user, step1, tool1, step2], for: session.id)
        #expect(chatService.deleteHistoryMessage(step1, sessionID: session.id, kind: .singleTurnStep))

        let remaining = chatService.messagesSnapshot(for: session.id)
        #expect(remaining.map(\.id) == [user.id, step2.id])
    }
}
