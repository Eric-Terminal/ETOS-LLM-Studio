// ============================================================================
// ContextCompressionPlannerTests.swift
// ============================================================================
// ETOS LLM Studio
//
// 验证上下文压缩 Planner 的单次完整输入与最近轮次保留约束。
// ============================================================================

import Foundation
import Testing
@testable import ETOSCore

struct ContextCompressionPlannerTests {
    @Test func completeConversationUsesSingleSummaryInput() throws {
        let messages = [
            ChatMessage(role: .user, content: "简短问题"),
            ChatMessage(role: .assistant, content: "简短回答")
        ]
        let source = ContextCompressionPlanner.prepareTextOnlySourceMessages(from: messages)
        let plan = try ContextCompressionPlanner.makePlan(
            sourceMessages: source,
            retainedRoundCount: 0
        )

        #expect(plan.summaryMessages.map { $0.message.id } == messages.map(\.id))
        #expect(plan.summaryMessages.map(\.semanticContent) == messages.map(\.content))
    }

    @Test func longConversationRemainsOneCompleteSummaryInput() throws {
        let messages = (0..<12).map { index in
            ChatMessage(
                role: index.isMultiple(of: 2) ? .user : .assistant,
                content: "第\(index)条：" + String(repeating: "完整语义单元。", count: 1_000)
            )
        }
        let source = ContextCompressionPlanner.prepareTextOnlySourceMessages(from: messages)
        let plan = try ContextCompressionPlanner.makePlan(
            sourceMessages: source,
            retainedRoundCount: 0
        )

        #expect(plan.summaryMessages.count == messages.count)
        #expect(plan.summaryMessages.map(\.semanticContent) == messages.map(\.content))
    }

    @Test func retainsRecentCompleteRounds() throws {
        let messages = [
            ChatMessage(role: .system, content: "系统前言"),
            ChatMessage(role: .user, content: "第一问"),
            ChatMessage(role: .assistant, content: "第一答"),
            ChatMessage(role: .user, content: "第二问"),
            ChatMessage(role: .assistant, content: "第二答"),
            ChatMessage(role: .tool, content: "第二轮工具结果"),
            ChatMessage(role: .user, content: "第三问"),
            ChatMessage(role: .assistant, content: "第三答")
        ]

        let source = ContextCompressionPlanner.prepareTextOnlySourceMessages(from: messages)
        let plan = try ContextCompressionPlanner.makePlan(
            sourceMessages: source,
            retainedRoundCount: 2
        )

        #expect(plan.retainedRoundCount == 2)
        #expect(plan.retainedMessages.map(\.content) == [
            "第二问", "第二答", "第二轮工具结果", "第三问", "第三答"
        ])
        #expect(plan.summarizedMessageCount == 3)
    }

    @Test func oversizedMessageRemainsIntact() throws {
        let content = Array(repeating: "组合字符 e\u{301}、Emoji 👨‍👩‍👧‍👦。下一句！\n", count: 24).joined()
        let message = ChatMessage(role: .user, content: content)
        let source = ContextCompressionPlanner.prepareTextOnlySourceMessages(from: [message])
        let plan = try ContextCompressionPlanner.makePlan(
            sourceMessages: source,
            retainedRoundCount: 0
        )

        #expect(plan.summaryMessages.count == 1)
        #expect(plan.summaryMessages[0].message.id == message.id)
        #expect(plan.summaryMessages[0].semanticContent == content)
    }

    @Test func keepsSelectedResponseAttemptOnly() {
        let groupID = UUID()
        let firstAttemptID = UUID()
        let selectedAttemptID = UUID()
        let user = ChatMessage(
            id: groupID,
            role: .user,
            content: "问题",
            selectedResponseAttemptID: selectedAttemptID
        )
        let first = ChatMessage(
            role: .assistant,
            content: "未选择的回答",
            responseGroupID: groupID,
            responseAttemptID: firstAttemptID,
            responseAttemptIndex: 0
        )
        let selected = ChatMessage(
            role: .assistant,
            content: "当前回答",
            responseGroupID: groupID,
            responseAttemptID: selectedAttemptID,
            responseAttemptIndex: 1
        )

        let source = ContextCompressionPlanner.prepareTextOnlySourceMessages(
            from: [user, first, selected]
        )

        #expect(source.map { $0.message.id } == [user.id, selected.id])
    }

    @Test("附件不可读时保留正文，纯附件仍能划分最近一轮")
    func unreadableAttachmentsKeepTextAndRoundBoundary() throws {
        let message = ChatMessage(
            role: .user,
            content: "看一下附件",
            imageFileNames: ["photo.png"]
        )
        let audio = ChatMessage(role: .user, content: "", audioFileName: "voice.m4a")
        let reply = ChatMessage(role: .assistant, content: "收到录音")
        let source = ContextCompressionPlanner.prepareTextOnlySourceMessages(
            from: [message, ChatMessage(role: .assistant, content: "上一轮回复"), audio, reply]
        )
        let plan = try ContextCompressionPlanner.makePlan(sourceMessages: source, retainedRoundCount: 1)

        #expect(plan.summaryMessages.map(\.semanticContent) == ["看一下附件", "上一轮回复"])
        #expect(plan.retainedMessages.map(\.id) == [audio.id, reply.id])
        let retained = try #require(plan.retainedMessages.first)
        #expect(!retained.content.isEmpty)
        #expect(!retained.content.contains("voice.m4a"))
        #expect(retained.audioFileName == nil)
        #expect(plan.sourceMessageCount == 4)
        #expect(plan.sourceThroughMessageID == reply.id)
    }

    @Test("混合附件只保留可读文字，工具调用不重复写入原文")
    func partialExtractionKeepsToolsAndReadableText() throws {
        let call = InternalToolCall(id: "call", toolName: "lookup", arguments: "{}", result: "工具结果")
        let message = ChatMessage(
            role: .assistant, content: "正文", toolCalls: [call], audioFileName: "missing.m4a",
            imageFileNames: ["empty.png", "inline.png"], modelExcludedImageFileNames: ["inline.png"],
            fileFileNames: ["note.txt", "missing.pdf"]
        )
        let source = ContextCompressionSourceMessage(message: message, attachmentContents: [
            ContextCompressionAttachmentContent(identifier: "empty.png", kind: .image, content: " \n"),
            ContextCompressionAttachmentContent(identifier: "note.txt", kind: .file, content: "可读内容")
        ])
        #expect(source.semanticContent.contains("可读内容"))
        #expect(source.semanticContent.contains("工具结果"))
        #expect(!source.semanticContent.contains("empty.png"))
        #expect(!source.semanticContent.contains("missing"))

        let user = ContextCompressionSourceMessage(message: ChatMessage(role: .user, content: "问题"))
        let plan = try ContextCompressionPlanner.makePlan(sourceMessages: [user, source], retainedRoundCount: 1)
        let retained = try #require(plan.retainedMessages.last)
        #expect(retained.content == "正文\n\n可读内容")
        #expect(retained.toolCalls == [call])
        #expect(retained.audioFileName == nil)
        #expect(retained.imageFileNames == nil)
        #expect(retained.modelExcludedImageFileNames == nil)
        #expect(retained.fileFileNames == nil)
    }

    @Test func ignoresDisplayOnlyImagesDuringCompression() {
        let message = ChatMessage(
            role: .assistant,
            content: "正文",
            imageFileNames: ["inline.png"],
            modelExcludedImageFileNames: ["inline.png"]
        )

        let source = ContextCompressionPlanner.prepareTextOnlySourceMessages(from: [message])

        #expect(source.map(\.semanticContent) == ["正文"])
        #expect(source.first?.message.imageFileNames == nil)
    }

    @Test func includesToolCallArgumentsAndResults() {
        let call = InternalToolCall(
            id: "call-1",
            toolName: "weather",
            arguments: "{\"city\":\"上海\"}",
            result: "晴，28°C"
        )
        let message = ChatMessage(
            role: .assistant,
            content: "我查一下。",
            toolCalls: [call]
        )
        let source = ContextCompressionPlanner.prepareTextOnlySourceMessages(from: [message])

        #expect(source[0].semanticContent.contains("weather"))
        #expect(source[0].semanticContent.contains("上海"))
        #expect(source[0].semanticContent.contains("晴，28°C"))
    }

    @Test func summaryPromptIncludesEveryCompleteMessage() throws {
        let messages = [
            ChatMessage(role: .user, content: "开头唯一事实"),
            ChatMessage(role: .assistant, content: "中间未决问题"),
            ChatMessage(role: .user, content: "结尾明确约定")
        ]
        let source = ContextCompressionPlanner.prepareTextOnlySourceMessages(from: messages)

        let prompt = try ContextCompressionPromptBuilder.summaryUserPrompt(
            source,
            focusInstruction: "保留所有消息"
        )

        #expect(prompt.contains("开头唯一事实"))
        #expect(prompt.contains("中间未决问题"))
        #expect(prompt.contains("结尾明确约定"))
        #expect(prompt.contains("保留所有消息"))
    }

    @Test func continuationProjectionUsesSpecialHandoffAndExactRecentRoles() {
        let retained = [
            ChatMessage(role: .user, content: "最近问题"),
            ChatMessage(role: .assistant, content: "最近回答")
        ]
        let context = ConversationContinuationContext(
            childSessionID: UUID(),
            sourceSessionID: UUID(),
            sourceSessionNameSnapshot: "来源会话",
            sourceThroughMessageID: retained.last?.id ?? UUID(),
            summary: "交接摘要",
            retainedMessages: retained,
            retainedRoundCount: 1,
            compressionModelIdentifier: "model",
            sourceMessageCount: 6,
            summarizedMessageCount: 4
        )

        let projected = ContextCompressionPromptBuilder.continuationRequestMessages(context)

        #expect(projected.count == 3)
        #expect(projected[0].id == context.id)
        #expect(projected[0].content.contains("<conversation_continuation"))
        #expect(projected[0].content.contains("交接摘要"))
        #expect(projected.dropFirst().map(\.role) == [.user, .assistant])
        #expect(projected.dropFirst().map(\.content) == ["最近问题", "最近回答"])
    }

    @Test func continuationDisplayPairsToolResultWithoutDuplicatingToolMessage() {
        let call = InternalToolCall(
            id: "call-1",
            toolName: "read_file",
            arguments: "{\"path\":\"README.md\"}"
        )
        let messages = [
            ChatMessage(role: .user, content: "读取文件"),
            ChatMessage(role: .assistant, content: "我来读取。", toolCalls: [call]),
            ChatMessage(
                role: .tool,
                content: "文件完整内容",
                toolCalls: [InternalToolCall(
                    id: call.id,
                    toolName: call.toolName,
                    arguments: call.arguments,
                    result: "文件完整内容"
                )]
            ),
            ChatMessage(role: .assistant, content: "读取完成。")
        ]

        let items = ConversationContinuationRetainedContentPlanner.makeItems(from: messages)
        let messageContents = items.compactMap { item -> String? in
            guard case .message(let message) = item else { return nil }
            return message.content
        }
        let tools = items.compactMap { item -> ConversationContinuationRetainedTool? in
            guard case .tool(let tool) = item else { return nil }
            return tool
        }

        #expect(messageContents == ["读取文件", "我来读取。", "读取完成。"])
        guard tools.count == 1, let tool = tools.first else {
            Issue.record("工具调用没有正确合并为单条展示记录")
            return
        }
        #expect(tool.toolCallID == call.id)
        #expect(tool.result == "文件完整内容")
    }

    @Test func continuationDisplayKeepsToolPlacementAndOrphanResults() {
        let call = InternalToolCall(
            id: "call-before-content",
            toolName: "search",
            arguments: "{}",
            result: "搜索结果"
        )
        let assistant = ChatMessage(
            role: .assistant,
            content: "整理后的回答",
            toolCalls: [call],
            toolCallsPlacement: .afterReasoning
        )
        let orphan = ChatMessage(role: .tool, content: "旧数据中的孤立工具结果")

        let items = ConversationContinuationRetainedContentPlanner.makeItems(
            from: [assistant, orphan]
        )

        guard items.count == 3,
              case .tool(let firstTool) = items[0],
              case .message(let message) = items[1],
              case .tool(let orphanTool) = items[2] else {
            Issue.record("展示顺序或类型不符合预期")
            return
        }
        #expect(firstTool.toolName == "search")
        #expect(message.content == "整理后的回答")
        #expect(orphanTool.toolCallID == nil)
        #expect(orphanTool.result == "旧数据中的孤立工具结果")
    }
}
