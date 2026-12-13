// ============================================================================
// ChatMergedProcessSupport.swift
// ============================================================================
// ETOS LLM Studio
//
// 将同一轮回复中连续的跨轮思考过程与工具调用在视图快照层归并为统一工作流轨迹，
// 保持底层 ChatMessage 存储与协议序列不变，同时保留按单个轮次编辑或删除的映射关系。
// ============================================================================

import Foundation

/// 合并思考与工具框内的单个有序轨迹步骤。
public struct ChatProcessTraceStep: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case reasoning(
            text: String,
            startedAt: Date?,
            completedAt: Date?,
            fallbackDuration: TimeInterval?,
            summary: String?,
            isStreaming: Bool
        )
        case toolCall(InternalToolCall)
    }

    public let id: String
    /// 该步骤归属的原始底层消息，供局部长按直达对应轮次操作。
    public let sourceMessage: ChatMessage
    /// 在当前合并框内的轮次序号（从 1 开始，按来源消息出现顺序递增）。
    public let turnStepNumber: Int
    public let kind: Kind

    public init(
        id: String,
        sourceMessage: ChatMessage,
        turnStepNumber: Int,
        kind: Kind
    ) {
        self.id = id
        self.sourceMessage = sourceMessage
        self.turnStepNumber = turnStepNumber
        self.kind = kind
    }
}

/// 合并框关联的单条底层助手轮次摘要，供折叠态长按面板中的轮次选择器使用。
public struct ChatProcessSourceTurn: Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID { message.id }
    public let stepNumber: Int
    public let message: ChatMessage
    public let summaryTitle: String

    public init(stepNumber: Int, message: ChatMessage, summaryTitle: String) {
        self.stepNumber = stepNumber
        self.message = message
        self.summaryTitle = summaryTitle
    }
}

/// 单个合并后的「思考与工具过程框」快照。
public struct ChatMergedProcessGroup: Identifiable, Equatable, Sendable {
    /// 以首条来源消息 ID 与槽位构成的稳定标识，跨续写轮次交接时保持展开/预览状态不丢失。
    public let id: String
    public let anchorMessageID: UUID
    public let steps: [ChatProcessTraceStep]
    public let sourceTurns: [ChatProcessSourceTurn]
    /// 已结束思考片段的累计秒数。
    public let completedReasoningSeconds: Int?
    /// 若存在正在流式进行的思考，将其起点向前平移已累计耗时，使系统计时器连续递增而不归零。
    public let activeReasoningReferenceStart: Date?
    public let reasoningStepCount: Int
    public let totalToolCallCount: Int
    public let failedToolCallCount: Int
    public let activeRunningToolCall: InternalToolCall?
    public let latestReasoningSummary: String?
    public let isActivelyRunning: Bool
    public let hasFollowingVisibleContent: Bool

    public var hasReasoningSteps: Bool {
        reasoningStepCount > 0
    }

    public var hasToolCallSteps: Bool {
        totalToolCallCount > 0
    }

    public var sourceMessageIDs: [UUID] {
        sourceTurns.map(\.id)
    }
}

/// 单条可见宿主消息上的合并过程挂点。
public struct ChatHostMergedProcessPresentation: Equatable, Sendable {
    /// 正文前展示的合并思考与工具框。
    public let leadingGroup: ChatMergedProcessGroup?
    /// 正文后展示的合并工具框（仅当本条消息含外露正文且后置工具尚未下沉到后续轮次时存在）。
    public let trailingGroup: ChatMergedProcessGroup?
    /// 当前宿主消息自身的非 Widget 工具是否已交由本条或后续轮次的合并框接管，避免原位重复渲染。
    public let suppressesInlineToolCalls: Bool
    /// 当前宿主消息自身的思考过程是否已交由合并框接管。
    public let suppressesInlineReasoning: Bool
    /// 当前宿主行直接吸收隐藏的前序助手消息（按时间顺序排列，不含下沉借出后置工具的外露正文行）。
    public let absorbedMessages: [ChatMessage]

    public var allGroups: [ChatMergedProcessGroup] {
        [leadingGroup, trailingGroup].compactMap { $0 }
    }

    public var allMergedToolCalls: [InternalToolCall] {
        allGroups.flatMap(\.steps).compactMap { step in
            guard case .toolCall(let call) = step.kind else { return nil }
            return call
        }
    }

    /// 供外露气泡区域或整行操作面板使用的关联轮次列表（吸收的前序轮次 + 当前宿主轮次）。
    public func turnChoices(including hostMessage: ChatMessage) -> [ChatProcessSourceTurn] {
        let ordered = absorbedMessages + [hostMessage]
        guard ordered.count > 1 else {
            return [
                ChatProcessSourceTurn(
                    stepNumber: 1,
                    message: hostMessage,
                    summaryTitle: ChatMergedProcessSupport.turnSummaryTitle(stepNumber: 1, message: hostMessage)
                )
            ]
        }
        return ordered.enumerated().map { offset, item in
            ChatProcessSourceTurn(
                stepNumber: offset + 1,
                message: item,
                summaryTitle: ChatMergedProcessSupport.turnSummaryTitle(stepNumber: offset + 1, message: item)
            )
        }
    }
}

/// 面向整份可见消息序列的合并过程预计算结果。
public struct ChatMergedProcessSnapshot: Equatable, Sendable {
    public static let empty = ChatMergedProcessSnapshot(
        hostPresentations: [:],
        absorbedMessageIDs: [],
        hostMessageIDByAbsorbedID: [:]
    )

    public let hostPresentations: [UUID: ChatHostMergedProcessPresentation]
    public let absorbedMessageIDs: Set<UUID>
    public let hostMessageIDByAbsorbedID: [UUID: UUID]

    public init(
        hostPresentations: [UUID: ChatHostMergedProcessPresentation],
        absorbedMessageIDs: Set<UUID>,
        hostMessageIDByAbsorbedID: [UUID: UUID]
    ) {
        self.hostPresentations = hostPresentations
        self.absorbedMessageIDs = absorbedMessageIDs
        self.hostMessageIDByAbsorbedID = hostMessageIDByAbsorbedID
    }
}

public enum ChatMergedProcessSupport {
    /// 消息准备队列直接读取内存配置缓存，避免流式高频刷新时访问配置数据库。
    public static var isConfiguredEnabled: Bool {
        guard case .bool(let value) = AppConfigStore.cachedValue(for: .mergeReasoningAndToolCalls) else {
            return true
        }
        return value
    }

    /// 判断前后两次宿主合并结构是否仅发生纯文本增量，供流式快车道决定是否跳过整行重绘。
    public static func hasSameStructure(
        _ lhs: ChatHostMergedProcessPresentation?,
        _ rhs: ChatHostMergedProcessPresentation?
    ) -> Bool {
        guard let lhs, let rhs else { return lhs == rhs }
        return hasSameGroupStructure(lhs.leadingGroup, rhs.leadingGroup)
            && hasSameGroupStructure(lhs.trailingGroup, rhs.trailingGroup)
            && lhs.suppressesInlineToolCalls == rhs.suppressesInlineToolCalls
            && lhs.suppressesInlineReasoning == rhs.suppressesInlineReasoning
            && lhs.absorbedMessages.map(\.id) == rhs.absorbedMessages.map(\.id)
    }

    private static func hasSameGroupStructure(
        _ lhs: ChatMergedProcessGroup?,
        _ rhs: ChatMergedProcessGroup?
    ) -> Bool {
        guard let lhs, let rhs else { return lhs == rhs }
        guard lhs.id == rhs.id,
              lhs.isActivelyRunning == rhs.isActivelyRunning,
              lhs.hasFollowingVisibleContent == rhs.hasFollowingVisibleContent,
              lhs.totalToolCallCount == rhs.totalToolCallCount,
              lhs.failedToolCallCount == rhs.failedToolCallCount,
              lhs.activeRunningToolCall == rhs.activeRunningToolCall,
              lhs.steps.count == rhs.steps.count else {
            return false
        }
        return zip(lhs.steps, rhs.steps).allSatisfy { left, right in
            guard left.id == right.id, left.sourceMessage.id == right.sourceMessage.id else {
                return false
            }
            switch (left.kind, right.kind) {
            case (.reasoning(_, _, let lDone, _, let lSum, let lStream),
                  .reasoning(_, _, let rDone, _, let rSum, let rStream)):
                return (lDone != nil) == (rDone != nil) && lSum == rSum && lStream == rStream
            case (.toolCall(let lCall), .toolCall(let rCall)):
                return lCall == rCall
            default:
                return false
            }
        }
    }

    private struct PendingPiece {
        enum Payload {
            case reasoning(
                text: String,
                startedAt: Date?,
                completedAt: Date?,
                fallbackDuration: TimeInterval?,
                summary: String?,
                isStreaming: Bool
            )
            case toolCall(InternalToolCall)
        }

        let id: String
        let sourceMessage: ChatMessage
        let payload: Payload
    }

    /// 在后台线程对已筛选版本的可见消息序列执行跨轮思考与工具归并。
    public static func resolve(
        in visibleMessages: [ChatMessage],
        hiddenToolCallResultIDs: Set<String> = [],
        isEnabled: Bool
    ) -> ChatMergedProcessSnapshot {
        guard isEnabled, !visibleMessages.isEmpty else {
            return .empty
        }

        // 先按现有隐藏工具结果规则过滤出候选序列，确保相邻助手轮次不被已内联的 .tool 记录打断。
        let candidates = visibleMessages.filter {
            ChatJumpTargetSupport.isRenderedAsBubble($0, hiddenToolCallResultIDs: hiddenToolCallResultIDs)
        }
        guard !candidates.isEmpty else { return .empty }

        var hostPresentations: [UUID: ChatHostMergedProcessPresentation] = [:]
        var absorbedMessageIDs = Set<UUID>()
        var hostMessageIDByAbsorbedID: [UUID: UUID] = [:]

        var index = 0
        while index < candidates.count {
            let first = candidates[index]
            guard first.role == .assistant else {
                index += 1
                continue
            }

            var end = index + 1
            while end < candidates.count, belongsToSameRun(candidates[end - 1], candidates[end]) {
                end += 1
            }

            let run = Array(candidates[index..<end])
            resolveAssistantRun(
                run,
                hostPresentations: &hostPresentations,
                absorbedMessageIDs: &absorbedMessageIDs,
                hostMessageIDByAbsorbedID: &hostMessageIDByAbsorbedID
            )
            index = end
        }

        return ChatMergedProcessSnapshot(
            hostPresentations: hostPresentations,
            absorbedMessageIDs: absorbedMessageIDs,
            hostMessageIDByAbsorbedID: hostMessageIDByAbsorbedID
        )
    }

    private static func belongsToSameRun(_ first: ChatMessage, _ second: ChatMessage) -> Bool {
        first.role == .assistant && second.role == .assistant
            && ChatResponseAttemptSupport.shouldMergeAdjacentAssistantTurnMessages(first, second)
    }

    /// 仅用于分支、角色、工具结果和相邻关系未变的文本更新。前一条消息的后置工具可能借给下一条，
    /// 而空白正文变为可见正文还会拆分宿主，因此必须用与全量路径相同的完整连续组重新归并。
    static func updatingText(
        _ previous: ChatMergedProcessSnapshot,
        in messages: [ChatMessage],
        changedPositions: [Int],
        hiddenToolCallResultIDs: Set<String>
    ) -> (snapshot: ChatMergedProcessSnapshot, hostsChanged: Bool) {
        var hosts = previous.hostPresentations
        var absorbed = previous.absorbedMessageIDs
        var mapping = previous.hostMessageIDByAbsorbedID
        var hostsChanged = false
        var visited = Set<Int>()

        func neighbor(of position: Int, step: Int) -> Int? {
            var candidate = position + step
            while messages.indices.contains(candidate) {
                let message = messages[candidate]
                // 只跨过内联结果。被吸收的助手步骤仍是连续组的输入。
                if ChatJumpTargetSupport.isRenderedAsBubble(message, hiddenToolCallResultIDs: hiddenToolCallResultIDs) {
                    let first = min(position, candidate)
                    let last = max(position, candidate)
                    return belongsToSameRun(messages[first], messages[last]) ? candidate : nil
                }
                candidate += step
            }
            return nil
        }

        for position in changedPositions where !visited.contains(position) {
            var start = position
            while let earlier = neighbor(of: start, step: -1) { start = earlier }
            var run: [ChatMessage] = []
            var cursor: Int? = start
            while let current = cursor {
                visited.insert(current)
                run.append(messages[current])
                cursor = neighbor(of: current, step: 1)
            }

            var localHosts: [UUID: ChatHostMergedProcessPresentation] = [:]
            var localAbsorbed = Set<UUID>()
            var localMapping: [UUID: UUID] = [:]
            resolveAssistantRun(
                run, hostPresentations: &localHosts, absorbedMessageIDs: &localAbsorbed,
                hostMessageIDByAbsorbedID: &localMapping
            )
            for message in run {
                let id = message.id
                // 普通正文追加经常完全不改变展示结构，避免写回相同值触发整份字典的写时复制。
                if hosts[id] != localHosts[id] { hosts[id] = localHosts[id] }
                if mapping[id] != localMapping[id] {
                    mapping[id] = localMapping[id]
                    hostsChanged = true
                    if localAbsorbed.contains(id) {
                        absorbed.insert(id)
                    } else {
                        absorbed.remove(id)
                    }
                }
            }
        }
        return (ChatMergedProcessSnapshot(
            hostPresentations: hosts, absorbedMessageIDs: absorbed, hostMessageIDByAbsorbedID: mapping
        ), hostsChanged)
    }

    /// 生成合并过程框在单行折叠态或流式态的紧凑标题。
    public static func headerTitle(
        for group: ChatMergedProcessGroup,
        referenceDate: Date = Date(),
        liveThinkingTitle: String? = nil,
        activeToolTitle: String? = nil,
        hasPendingApproval: Bool = false
    ) -> String {
        if hasPendingApproval {
            if let activeToolTitle, !activeToolTitle.isEmpty {
                return String(
                    format: NSLocalizedString("等待审批：%@", value: "Awaiting approval: %@", comment: "Merged process header awaiting tool approval"),
                    activeToolTitle
                )
            }
            return NSLocalizedString("等待工具审批", value: "Awaiting tool approval", comment: "Merged process header awaiting approval")
        }

        if group.isActivelyRunning {
            if let activeToolTitle, !activeToolTitle.isEmpty, group.activeRunningToolCall != nil {
                return String(
                    format: NSLocalizedString("正在调用：%@", value: "Running: %@", comment: "Merged process header running tool"),
                    activeToolTitle
                )
            }
            if let liveThinkingTitle = liveThinkingTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
               !liveThinkingTitle.isEmpty {
                if let seconds = elapsedReasoningSeconds(for: group, referenceDate: referenceDate), seconds > 0 {
                    return String(
                        format: NSLocalizedString("%@ · %ds", value: "%@ · %ds", comment: "Live thinking title with elapsed seconds"),
                        liveThinkingTitle,
                        seconds
                    )
                }
                return liveThinkingTitle
            }
            if let seconds = elapsedReasoningSeconds(for: group, referenceDate: referenceDate) {
                if group.totalToolCallCount > 0 {
                    return String(
                        format: NSLocalizedString("思考 %ds · 已调用 %d 次工具", value: "Thought for %ds · %d tool calls", comment: "Streaming reasoning and tool count header"),
                        seconds,
                        group.totalToolCallCount
                    )
                }
                return String(format: NSLocalizedString("已经思考%d秒", comment: ""), seconds)
            }
            if group.totalToolCallCount > 0 {
                return String(
                    format: NSLocalizedString("正在处理 · %d 次工具调用", value: "Working · %d tool calls", comment: "Active tool workflow header"),
                    group.totalToolCallCount
                )
            }
            return NSLocalizedString("正在思考...", comment: "")
        }

        let elapsedSeconds = elapsedReasoningSeconds(for: group, referenceDate: referenceDate)
        let toolCount = group.totalToolCallCount
        let summary = group.latestReasoningSummary?.trimmingCharacters(in: .whitespacesAndNewlines)

        var baseTitle: String
        if group.hasReasoningSteps && toolCount > 0 {
            if let elapsedSeconds {
                baseTitle = String(
                    format: NSLocalizedString("思考 %ds · 调用 %d 次工具", value: "Thought for %ds · %d tool calls", comment: "Completed merged reasoning and tool calls header"),
                    elapsedSeconds,
                    toolCount
                )
            } else {
                baseTitle = String(
                    format: NSLocalizedString("思考过程 · 调用 %d 次工具", value: "Reasoning · %d tool calls", comment: "Completed merged reasoning without timer and tool calls header"),
                    toolCount
                )
            }
        } else if toolCount > 0 {
            baseTitle = String(
                format: NSLocalizedString("调用了 %d 次工具", value: "Used %d tools", comment: "Completed merged tool calls only header"),
                toolCount
            )
        } else if let elapsedSeconds {
            baseTitle = String(format: NSLocalizedString("已经思考%d秒", comment: ""), elapsedSeconds)
        } else {
            baseTitle = NSLocalizedString("思考过程", comment: "")
        }

        if group.failedToolCallCount > 0 {
            baseTitle = String(
                format: NSLocalizedString("%@（%d 项未成功）", value: "%@ (%d failed)", comment: "Merged process header failed tool count suffix"),
                baseTitle,
                group.failedToolCallCount
            )
        }

        if let summary, !summary.isEmpty {
            if group.hasReasoningSteps && toolCount == 0, let elapsedSeconds {
                return String(
                    format: NSLocalizedString("%ds: %@", value: "%ds: %@", comment: "思考耗时与摘要的紧凑标题"),
                    elapsedSeconds,
                    summary
                )
            }
            return String(format: NSLocalizedString("%@：%@", comment: ""), baseTitle, summary)
        }

        return baseTitle
    }

    public static func elapsedReasoningSeconds(
        for group: ChatMergedProcessGroup,
        referenceDate: Date = Date()
    ) -> Int? {
        if let activeStart = group.activeReasoningReferenceStart {
            let elapsed = max(0, referenceDate.timeIntervalSince(activeStart))
            return elapsed == 0 ? 0 : max(1, Int(elapsed.rounded(.down)))
        }
        return group.completedReasoningSeconds
    }

    /// 为操作面板中的单个轮次生成人类可读摘要标题。
    public static func turnSummaryTitle(stepNumber: Int, message: ChatMessage) -> String {
        var parts: [String] = []
        let trimmedContent = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedContent.isEmpty && !ChatMessageAtomicContentSupport.isAttachmentPlaceholder(trimmedContent) {
            let singleLine = trimmedContent
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let snippet = singleLine.count > 18 ? String(singleLine.prefix(18)) + "…" : singleLine
            parts.append(snippet)
        } else if !(message.reasoningContent ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append(NSLocalizedString("思考过程", comment: ""))
        }

        let toolCount = nonWidgetToolCalls(in: message).count
        if toolCount > 0 {
            parts.append(
                String(
                    format: NSLocalizedString("%d 次工具", value: "%d tools", comment: "Turn step summary tool count"),
                    toolCount
                )
            )
        }

        if parts.isEmpty {
            parts.append(NSLocalizedString("空白回复", value: "Empty step", comment: "Empty assistant step summary"))
        }

        return String(
            format: NSLocalizedString("第 %d 轮：%@", value: "Turn %d: %@", comment: "Turn step selector item title"),
            stepNumber,
            parts.joined(separator: " · ")
        )
    }

    public static func isShowWidgetToolCall(_ call: InternalToolCall) -> Bool {
        call.toolName == AppToolKind.showWidget.toolName && !ToolWidgetHistoryResolver.isRead(call.arguments)
    }

    public static func nonWidgetToolCalls(in message: ChatMessage) -> [InternalToolCall] {
        (message.toolCalls ?? []).filter { !isShowWidgetToolCall($0) }
    }

    public static func hasVisibleBodyText(_ message: ChatMessage) -> Bool {
        guard message.role == .assistant else { return false }
        let trimmed = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return !ChatMessageAtomicContentSupport.isAttachmentPlaceholder(trimmed)
    }

    public static func hasOuterDeliverablePayload(_ message: ChatMessage) -> Bool {
        if hasVisibleBodyText(message) {
            return true
        }
        if message.audioFileName != nil
            || !(message.imageFileNames ?? []).isEmpty
            || !(message.fileFileNames ?? []).isEmpty {
            return true
        }
        return (message.toolCalls ?? []).contains(where: isShowWidgetToolCall)
    }

    // MARK: - 私有归并实现

    private static func resolveAssistantRun(
        _ run: [ChatMessage],
        hostPresentations: inout [UUID: ChatHostMergedProcessPresentation],
        absorbedMessageIDs: inout Set<UUID>,
        hostMessageIDByAbsorbedID: inout [UUID: UUID]
    ) {
        guard !run.isEmpty else { return }

        var pendingPieces: [PendingPiece] = []
        var pendingAbsorbedMessages: [ChatMessage] = []

        for (offset, message) in run.enumerated() {
            let isLastInRun = offset == run.count - 1
            let hasOuterPayload = hasOuterDeliverablePayload(message)
            let reasoningPiece = makeReasoningPiece(for: message)
            let toolPieces = nonWidgetToolCalls(in: message).map { call in
                PendingPiece(
                    id: "\(message.id.uuidString)#tool#\(call.id)",
                    sourceMessage: message,
                    payload: .toolCall(call)
                )
            }

            // 无外露正文/附件/Widget 的中间步骤直接累积，交由后续同轮宿主统一渲染。
            if !hasOuterPayload && !isLastInRun {
                if let reasoningPiece {
                    pendingPieces.append(reasoningPiece)
                }
                pendingPieces.append(contentsOf: toolPieces)
                pendingAbsorbedMessages.append(message)
                absorbedMessageIDs.insert(message.id)
                continue
            }

            let placement = resolvedPlacement(for: message)
            let leadingGroup: ChatMergedProcessGroup?
            var trailingGroup: ChatMergedProcessGroup? = nil

            if hasOuterPayload && placement == .afterContent {
                var leadingPieces = pendingPieces
                if let reasoningPiece {
                    leadingPieces.append(reasoningPiece)
                }
                leadingGroup = buildGroup(
                    from: leadingPieces,
                    slot: "leading",
                    fallbackAnchorMessageID: message.id,
                    trailingWaitingMessage: nil,
                    hasFollowingVisibleContent: true
                )
                pendingPieces.removeAll(keepingCapacity: true)

                if !toolPieces.isEmpty {
                    if isLastInRun {
                        trailingGroup = buildGroup(
                            from: toolPieces,
                            slot: "trailing",
                            fallbackAnchorMessageID: message.id,
                            trailingWaitingMessage: nil,
                            hasFollowingVisibleContent: false
                        )
                    } else {
                        // 先输出过渡正文再发起工具调用时，后置工具下沉与下一轮思考合并成同一个框。
                        pendingPieces.append(contentsOf: toolPieces)
                    }
                }
            } else {
                var leadingPieces = pendingPieces
                if let reasoningPiece {
                    leadingPieces.append(reasoningPiece)
                }
                leadingPieces.append(contentsOf: toolPieces)
                let waitingTail: ChatMessage? = (!hasOuterPayload && isLastInRun && reasoningPiece == nil && toolPieces.isEmpty)
                    ? message
                    : nil
                leadingGroup = buildGroup(
                    from: leadingPieces,
                    slot: "leading",
                    fallbackAnchorMessageID: message.id,
                    trailingWaitingMessage: waitingTail,
                    hasFollowingVisibleContent: hasOuterPayload
                )
                pendingPieces.removeAll(keepingCapacity: true)
            }

            for absorbed in pendingAbsorbedMessages {
                hostMessageIDByAbsorbedID[absorbed.id] = message.id
            }

            hostPresentations[message.id] = ChatHostMergedProcessPresentation(
                leadingGroup: leadingGroup,
                trailingGroup: trailingGroup,
                suppressesInlineToolCalls: true,
                suppressesInlineReasoning: true,
                absorbedMessages: pendingAbsorbedMessages
            )
            pendingAbsorbedMessages.removeAll(keepingCapacity: true)
        }
    }

    private static func resolvedPlacement(for message: ChatMessage) -> ToolCallsPlacement {
        if let explicit = message.toolCallsPlacement {
            return explicit
        }
        return hasVisibleBodyText(message) ? .afterContent : .afterReasoning
    }

    private static func makeReasoningPiece(for message: ChatMessage) -> PendingPiece? {
        guard let raw = message.reasoningContent?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        let metrics = message.responseMetrics
        let startedAt = metrics?.reasoningStartedAt
            ?? (message.isReceivingStream ? (metrics?.requestStartedAt ?? message.requestedAt) : nil)
        let completedAt = metrics?.reasoningCompletedAt ?? metrics?.responseCompletedAt
        return PendingPiece(
            id: "\(message.id.uuidString)#reasoning",
            sourceMessage: message,
            payload: .reasoning(
                text: raw,
                startedAt: startedAt,
                completedAt: completedAt,
                fallbackDuration: metrics?.reasoningDuration,
                summary: metrics?.reasoningSummary,
                isStreaming: message.isReceivingStream && completedAt == nil
            )
        )
    }

    private static func buildGroup(
        from pieces: [PendingPiece],
        slot: String,
        fallbackAnchorMessageID: UUID,
        trailingWaitingMessage: ChatMessage?,
        hasFollowingVisibleContent: Bool
    ) -> ChatMergedProcessGroup? {
        guard !pieces.isEmpty else { return nil }

        var turnNumberByMessageID: [UUID: Int] = [:]
        var orderedSourceMessages: [ChatMessage] = []
        var steps: [ChatProcessTraceStep] = []
        steps.reserveCapacity(pieces.count)

        var completedDuration: TimeInterval = 0
        var hasAnyDuration = false
        var activeStreamingStart: Date?
        var reasoningStepCount = 0
        var totalToolCallCount = 0
        var failedToolCallCount = 0
        var activeRunningToolCall: InternalToolCall?
        var latestSummary: String?
        var isAnyPieceRunning = false

        for piece in pieces {
            let stepNumber: Int
            if let existing = turnNumberByMessageID[piece.sourceMessage.id] {
                stepNumber = existing
                orderedSourceMessages[existing - 1] = piece.sourceMessage
            } else {
                stepNumber = orderedSourceMessages.count + 1
                turnNumberByMessageID[piece.sourceMessage.id] = stepNumber
                orderedSourceMessages.append(piece.sourceMessage)
            }

            switch piece.payload {
            case .reasoning(let text, let startedAt, let completedAt, let fallbackDuration, let summary, let isStreaming):
                reasoningStepCount += 1
                if let summary = summary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
                    latestSummary = summary
                }
                if isStreaming {
                    isAnyPieceRunning = true
                    if let startedAt {
                        activeStreamingStart = startedAt
                    }
                } else if let startedAt, let completedAt {
                    completedDuration += max(0, completedAt.timeIntervalSince(startedAt))
                    hasAnyDuration = true
                } else if let fallbackDuration {
                    completedDuration += max(0, fallbackDuration)
                    hasAnyDuration = true
                }
                steps.append(
                    ChatProcessTraceStep(
                        id: piece.id,
                        sourceMessage: piece.sourceMessage,
                        turnStepNumber: stepNumber,
                        kind: .reasoning(
                            text: text,
                            startedAt: startedAt,
                            completedAt: completedAt,
                            fallbackDuration: fallbackDuration,
                            summary: summary,
                            isStreaming: isStreaming
                        )
                    )
                )

            case .toolCall(let call):
                totalToolCallCount += 1
                let trimmedResult = (call.result ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmedResult.isEmpty {
                    isAnyPieceRunning = true
                    if activeRunningToolCall == nil {
                        activeRunningToolCall = call
                    }
                } else if call.executionFailed || call.wasRejected {
                    failedToolCallCount += 1
                }
                steps.append(
                    ChatProcessTraceStep(
                        id: piece.id,
                        sourceMessage: piece.sourceMessage,
                        turnStepNumber: stepNumber,
                        kind: .toolCall(call)
                    )
                )
            }
        }

        if let trailingWaitingMessage {
            if turnNumberByMessageID[trailingWaitingMessage.id] == nil {
                orderedSourceMessages.append(trailingWaitingMessage)
            }
            if trailingWaitingMessage.isReceivingStream || trailingWaitingMessage.responseMetrics?.responseCompletedAt == nil {
                isAnyPieceRunning = true
                if activeStreamingStart == nil,
                   let waitStart = trailingWaitingMessage.responseMetrics?.requestStartedAt ?? trailingWaitingMessage.requestedAt {
                    activeStreamingStart = waitStart
                }
            }
        }

        let anchorID = pieces.first?.sourceMessage.id ?? fallbackAnchorMessageID
        let adjustedActiveStart = activeStreamingStart?.addingTimeInterval(-completedDuration)
        let completedSeconds: Int? = if hasAnyDuration {
            completedDuration == 0 ? 0 : max(1, Int(completedDuration.rounded(.down)))
        } else {
            nil
        }

        let sourceTurns = orderedSourceMessages.enumerated().map { idx, msg in
            ChatProcessSourceTurn(
                stepNumber: idx + 1,
                message: msg,
                summaryTitle: turnSummaryTitle(stepNumber: idx + 1, message: msg)
            )
        }

        return ChatMergedProcessGroup(
            id: "\(anchorID.uuidString)#\(slot)",
            anchorMessageID: anchorID,
            steps: steps,
            sourceTurns: sourceTurns,
            completedReasoningSeconds: completedSeconds,
            activeReasoningReferenceStart: adjustedActiveStart,
            reasoningStepCount: reasoningStepCount,
            totalToolCallCount: totalToolCallCount,
            failedToolCallCount: failedToolCallCount,
            activeRunningToolCall: activeRunningToolCall,
            latestReasoningSummary: latestSummary,
            isActivelyRunning: isAnyPieceRunning,
            hasFollowingVisibleContent: hasFollowingVisibleContent
        )
    }
}
