// ============================================================================
// ContextCompressionPlanner.swift
// ============================================================================
// ETOS LLM Studio
//
// 将当前回复分支划分为一次性摘要输入与最近原文快照。
// ============================================================================

import Foundation

public struct ContextCompressionSourceMessage: Hashable, Sendable {
    public let message: ChatMessage
    public let semanticContent: String
    private let readableAttachments: [ContextCompressionAttachmentContent]

    public init(
        message: ChatMessage,
        attachmentContents: [ContextCompressionAttachmentContent] = []
    ) {
        let readable = attachmentContents.filter {
            !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        var snapshot = message
        let hasAttachments = message.audioFileName != nil
            || !message.modelVisibleImageFileNames.isEmpty
            || !(message.fileFileNames ?? []).isEmpty
        // 纯附件也占据一个对话位置，保留它的 ID 和角色，避免后续回答被并入上一轮。
        if hasAttachments, readable.isEmpty, !ChatMessageAtomicContentSupport.hasSubstantiveContent(message.content) {
            snapshot.content = NSLocalizedString(
                "context_compression.attachment_omitted", value: "[Attachment omitted]",
                comment: "压缩时无法读取且没有正文的附件消息"
            )
        }
        // 续聊只依赖本次提取到的文字，避免后续每次发送都重新读取、识别或上传原文件。
        snapshot.audioFileName = nil
        snapshot.imageFileNames = nil
        snapshot.modelExcludedImageFileNames = nil
        snapshot.fileFileNames = nil
        snapshot.videoAnalysisResults = nil
        self.message = snapshot
        self.readableAttachments = readable
        self.semanticContent = Self.makeSemanticContent(
            message: ToolWidgetContextProjection.message(snapshot),
            attachmentContents: readable
        )
    }

    fileprivate var retainedMessage: ChatMessage {
        guard !readableAttachments.isEmpty else { return message }
        // 摘要输入还含工具调用的序列化内容，不能直接当作保留原文再次发送。
        var retained = message
        retained.content = ([message.content] + readableAttachments.map(\.content))
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
        return retained
    }

    private static func makeSemanticContent(
        message: ChatMessage,
        attachmentContents: [ContextCompressionAttachmentContent]
    ) -> String {
        var sections: [String] = []
        if !message.content.isEmpty {
            sections.append(message.content)
        }

        for toolCall in message.toolCalls ?? [] {
            // 快照已在工具正文中表示。摘要里的第二份参数/结果会重新引入整页源码。
            let isWidget = toolCall.toolName == AppToolKind.showWidget.toolName
            if message.role == .tool, isWidget, !message.content.isEmpty,
               toolCall.result == nil || toolCall.result == message.content { continue }
            var lines = [
                "<tool_call id=\"\(toolCall.id)\" name=\"\(toolCall.toolName)\">",
                "<arguments>",
                toolCall.arguments,
                "</arguments>"
            ]
            if let result = toolCall.result {
                // 部分旧会话仅在助手调用上挂回结果；摘要仍要保留 ID、版本、查询结果和失败原因。
                let receipt = message.role == .assistant && !message.isReceivingStream && isWidget
                    ? ToolWidgetHistoryResolver.completedPayload(for: toolCall, messageID: message.id)
                        .flatMap { try? ToolWidgetContextProjection.encode($0.receipt) } : nil
                lines.append(contentsOf: ["<result>", receipt ?? result, "</result>"])
            }
            lines.append("</tool_call>")
            sections.append(lines.joined(separator: "\n"))
        }

        for attachment in attachmentContents {
            sections.append([
                "<attachment kind=\"\(attachment.kind.rawValue)\" identifier=\"\(attachment.identifier)\">",
                attachment.content,
                "</attachment>"
            ].joined(separator: "\n"))
        }
        return sections.joined(separator: "\n\n")
    }
}

public struct ContextCompressionPlan: Sendable {
    public let summaryMessages: [ContextCompressionSourceMessage]
    public let retainedMessages: [ChatMessage]
    public let retainedRoundCount: Int
    public let sourceThroughMessageID: UUID
    public let sourceMessageCount: Int
    public let summarizedMessageCount: Int
    public let estimatedSourceTokens: Int

    public init(
        summaryMessages: [ContextCompressionSourceMessage],
        retainedMessages: [ChatMessage],
        retainedRoundCount: Int,
        sourceThroughMessageID: UUID,
        sourceMessageCount: Int,
        summarizedMessageCount: Int,
        estimatedSourceTokens: Int
    ) {
        self.summaryMessages = summaryMessages
        self.retainedMessages = retainedMessages
        self.retainedRoundCount = retainedRoundCount
        self.sourceThroughMessageID = sourceThroughMessageID
        self.sourceMessageCount = sourceMessageCount
        self.summarizedMessageCount = summarizedMessageCount
        self.estimatedSourceTokens = estimatedSourceTokens
    }
}

public enum ContextCompressionPlanner {
    public static func prepareTextOnlySourceMessages(
        from messages: [ChatMessage]
    ) -> [ContextCompressionSourceMessage] {
        ChatResponseAttemptSupport.visibleMessages(from: messages)
            .filter { $0.role != .error }
            .map { ContextCompressionSourceMessage(message: $0) }
            .filter { !$0.semanticContent.isEmpty }
    }

    public static func makePlan(
        sourceMessages: [ContextCompressionSourceMessage],
        retainedRoundCount: Int
    ) throws -> ContextCompressionPlan {
        guard let sourceThroughMessageID = sourceMessages.last?.message.id else {
            throw ContextCompressionError.noCompressibleMessages
        }

        let units = makeUnits(from: sourceMessages)
        let retainedUnitIDs = retainedUnitIDs(
            in: units,
            retainedRoundCount: max(0, retainedRoundCount)
        )
        let summaryUnits = units.filter { !retainedUnitIDs.contains($0.id) }
        let retainedUnits = units.filter { retainedUnitIDs.contains($0.id) }

        return ContextCompressionPlan(
            summaryMessages: summaryUnits.flatMap(\.messages),
            retainedMessages: retainedUnits.flatMap { $0.messages.map(\.retainedMessage) },
            retainedRoundCount: retainedUnits.filter(\.isDialogueRound).count,
            sourceThroughMessageID: sourceThroughMessageID,
            sourceMessageCount: sourceMessages.count,
            summarizedMessageCount: summaryUnits.reduce(0) { $0 + $1.messages.count },
            estimatedSourceTokens: sourceMessages.reduce(0) {
                $0 + ContextCompressionReminderEstimator.estimate(text: $1.semanticContent)
            }
        )
    }

    private struct CompressionUnit {
        let id: UUID
        let messages: [ContextCompressionSourceMessage]
        let isDialogueRound: Bool
    }

    private static func makeUnits(
        from messages: [ContextCompressionSourceMessage]
    ) -> [CompressionUnit] {
        var units: [CompressionUnit] = []
        var currentMessages: [ContextCompressionSourceMessage] = []
        var currentIsDialogueRound = false

        func finishCurrentUnit() {
            guard !currentMessages.isEmpty else { return }
            units.append(CompressionUnit(
                id: UUID(),
                messages: currentMessages,
                isDialogueRound: currentIsDialogueRound
            ))
            currentMessages.removeAll(keepingCapacity: true)
        }

        for message in messages {
            if message.message.role == .user {
                finishCurrentUnit()
                currentIsDialogueRound = true
            } else if currentMessages.isEmpty {
                currentIsDialogueRound = false
            }
            currentMessages.append(message)
        }
        finishCurrentUnit()
        return units
    }

    private static func retainedUnitIDs(
        in units: [CompressionUnit],
        retainedRoundCount: Int
    ) -> Set<UUID> {
        guard retainedRoundCount > 0 else { return [] }
        return Set(
            units.reversed()
                .filter(\.isDialogueRound)
                .prefix(retainedRoundCount)
                .map(\.id)
        )
    }
}
