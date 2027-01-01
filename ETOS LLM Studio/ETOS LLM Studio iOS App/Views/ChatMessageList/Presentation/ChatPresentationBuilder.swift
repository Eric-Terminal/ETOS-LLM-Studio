import Foundation
import ETOSCore

/// 输入是一次提交的不可变业务快照。分块、工具解析和估宽只在准备队列执行。
nonisolated struct ChatPresentationBuilder: Sendable {
    private struct Piece: Sendable {
        let id: ChatListItem.ID
        let kind: ChatListItem.Kind
        var segment: BubbleSegmentPosition?
        var gap: CGFloat = 0
        var messageID: UUID?

        init(_ id: ChatListItem.ID, _ kind: ChatListItem.Kind, gap: CGFloat = 0) {
            self.id = id
            self.kind = kind
            self.gap = gap
        }
    }

    let source: ChatMessageListSnapshot
    var options = ChatPresentationOptions()
    var previous: ChatPresentationSnapshot?
    private var environment: ChatListEnvironment { options.environment }
    private var isSending: Bool { options.isSending ?? (source.latestAssistantMessage?.isReceivingStream == true) }

    /// 供主线程宿主使用，显式离开调用者的执行器，避免继承主线程隔离。
    @concurrent
    func prepare() async -> ChatPresentationSnapshot {
        build()
    }

    func build() -> ChatPresentationSnapshot {
        let messages = source.visibleMessages
        var range = options.window?.clamped(to: messages.count).range ?? messages.indices
        var visible = messages[range].filter { source.renderableIDSet.contains($0.id) }
        // 窗口与归并结果可能跨版本到达。旧物理切片恰好只剩被吸收步骤时，使用本次索引找回宿主。
        if visible.isEmpty, !source.renderableMessageIDs.isEmpty {
            let aligned = messages[range].first.flatMap { first in
                ChatHistoryWindowSupport.centered(
                    on: first.id, in: messages, maximumWeightedCount: 1, index: source.historyIndex
                )
            } ?? ChatHistoryWindowSupport.trailing(in: messages, weightedLimit: 1, index: source.historyIndex)
            range = aligned.range
            visible = messages[range].filter { source.renderableIDSet.contains($0.id) }
        }
        var pieces = [Piece(.topSpacer, .topSpacer)]
        var rows: [UUID: ChatMessageRow] = [:]
        if let banner = options.banner {
            pieces.append(Piece(.historyBanner, .historyBanner(banner)))
        }
        if let context = options.continuation {
            let id = context.sourceSessionID
            if !context.isSourceSessionLinkHidden {
                pieces.append(Piece(.continuationSourceLink(context.id), .continuationSourceLink(
                    id, name: options.sessionNames[id] ?? context.sourceSessionNameSnapshot,
                    available: options.sessionNames[id] != nil
                )))
            }
            pieces.append(Piece(.continuationSummary(context.id), .continuationSummary(
                context.summary, options.continuationDisclosure
            ), gap: 8))
        }

        var links: [UUID: [ConversationContinuationContext]] = [:]
        var unanchored: [ConversationContinuationContext] = []
        for context in options.outgoing where !context.isContinuationSessionLinkHidden {
            if let host = source.hostMessageID(for: context.sourceThroughMessageID) {
                links[host, default: []].append(context)
            } else {
                unanchored.append(context)
            }
        }
        let vertical: CGFloat = environment.enableNoBubbleUI ? 9 : 3
        for (index, original) in visible.enumerated() {
            let id = original.id
            let input = options.renderInputs[id]
            let preview = source.userContentPreviews[id]
            var message = input?.visual ?? original
            if input == nil, let preview { message.content = preview.content }
            let truncated = input?.truncated ?? preview?.isTruncated ?? false
            let previous = index > 0 ? visible[index - 1] : nil
            let next = index + 1 < visible.count ? visible[index + 1] : nil
            let above = previous.map { ChatResponseAttemptSupport.shouldMergeAdjacentAssistantTurnMessages($0, message) } ?? false
            let below = next.map { ChatResponseAttemptSupport.shouldMergeAdjacentAssistantTurnMessages(message, $0) } ?? false
            let continues = below || (message.role == .user && next?.role == .user
                && message.authorKind == next?.authorKind && message.sourceSessionID == next?.sourceSessionID)
            let outgoing = message.role == .user && message.authorKind == .user
            let bare = environment.enableNoBubbleUI && !outgoing && message.role != .error
            let merged = source.mergedProcessSnapshot.hostPresentations[id]
            let hasGroups = merged?.leadingGroup != nil || merged?.trailingGroup != nil
            let avatar = ChatAvatarTurnPresentation(role: message.role, mergesWithPrevious: above, mergesWithNext: below)
            let avatarVisible = avatar.role == .assistant ? environment.showsAssistantAvatar
                : avatar.role == .user && environment.showsUserAvatar
            let side = avatarVisible && environment.avatars.position == .side
            let speaker = avatar.showsAvatar && message.role == .assistant && environment.groupRoleplay
            let sourceID = message.authorKind == .conversation ? message.sourceSessionID : nil
            let header = ChatMessageHeader(
                avatarRole: avatar.role, showsSideAvatar: side && avatar.showsAvatar,
                showsAboveAvatar: avatarVisible && !side && avatar.showsAvatar && !speaker,
                showsSpeaker: speaker, characterID: message.roleplayCharacterID,
                characterName: message.roleplayCharacterNameSnapshot,
                timestamp: environment.avatars.showsTimestamp ? message.responseMetrics?.requestStartedAt ?? message.requestedAt : nil,
                sourceSessionID: sourceID, sourceName: sourceID.flatMap { options.sessionNames[$0] }
            )
            let interaction = ChatRowInteraction(
                isSelecting: options.selectionMode, isSelected: options.selectedIDs.contains(id),
                isSearchHit: options.searchHitIDs.contains(id),
                searchQuery: options.searchHitIDs.contains(id) ? options.searchQuery : nil,
                allowsMenu: !options.selectionMode, hasTurnChoices: merged?.absorbedMessages.isEmpty == false
            )
            let actions = actionBar(message, outgoing: outgoing, bare: bare)
            let images = message.imageFileNames ?? []
            let files = message.fileFileNames ?? []
            let onlyMedia = !hasGroups && mediaOnly(message, images: images, files: files)
            var prepared: ChatMarkdownBlockSplitter.Prepared?
            var body = onlyMedia ? [] : content(
                for: message, input: input, merged: merged, truncated: truncated, prepared: &prepared
            )
            let timeline = !outgoing && message.role != .error && (hasGroups
                || message.toolCalls?.isEmpty == false || message.reasoningContent?.isEmpty == false)
            let force = ChatBubble.shouldForceBubbleWidth(
                usesNoBubbleStyle: bare, isOutgoing: outgoing, isAssistant: message.role == .assistant,
                hasAudio: message.audioFileName != nil,
                locksStreamingAssistantWidth: original.isReceivingStream || input?.retainsWidth == true,
                mergesWithAdjacentBubble: above || below, rendersReasoningToolTimeline: timeline
            )
            let connect = !options.mergesProcesses && merged == nil && hasTimeline(message)
            let fill: ChatBubbleFill = bare ? .none : environment.enableLiquidGlass ? .liquidGlass
                : (outgoing || message.role == .error ? .gradient : .solid)
            let explicitPreferred = options.preferredBubbleWidths[id]
            rows[id] = ChatMessageRow(
                message: original, preparedBody: prepared, header: header, actions: actions, interaction: interaction,
                outgoing: outgoing, avatarVisible: avatarVisible, mergedAbove: above, mergedBelow: below,
                timelineFromPrevious: connect && above && previous.map(hasTimeline) == true,
                timelineToNext: connect && below && next.map(hasTimeline) == true,
                fill: fill, forcesWidth: force, explicitWidth: explicitPreferred != nil,
                preferredWidth: explicitPreferred ?? estimatedWidth(body),
                font: input?.font ?? preview?.fontSnapshot
            )

            let first = pieces.count
            if !above { pieces[first - 1].gap += vertical }
            if header.needsRow {
                let gap: CGFloat = header.sourceSessionID == nil ? CGFloat(environment.avatars.messageSpacing) : 4
                pieces.append(Piece(.messageHeader(id), .messageHeader(header), gap: gap))
            }
            let trailingImages = !outgoing && !body.isEmpty
            if !files.isEmpty || (!trailingImages && !images.isEmpty) {
                pieces.append(media(id, .leading, images: trailingImages ? [] : images, files: files))
            }
            for i in body.indices {
                body[i].segment = body.count == 1 ? .single : i == 0 ? .first : i == body.count - 1 ? .last : .middle
                body[i].gap = i == body.count - 1 ? 4 : internalGap(before: body[i + 1])
            }
            pieces.append(contentsOf: body)
            if trailingImages && !images.isEmpty { pieces.append(media(id, .trailing, images: images)) }
            if !continues && !actions.items.isEmpty {
                pieces.append(Piece(.messageActionBar(id), .messageActionBar(actions)))
            }
            if pieces.count > first {
                pieces[pieces.count - 1].gap = below ? 0 : vertical
                for i in first..<pieces.count { pieces[i].messageID = id }
            }
            for link in links[id] ?? [] { pieces.append(outgoingLink(link, anchor: id)) }
        }
        for link in unanchored { pieces.append(outgoingLink(link, anchor: nil)) }
        pieces.append(Piece(.bottomSpacer, .bottomSpacer))
        let items = pieces.map { piece -> ChatListItem in
            let interaction = piece.messageID.flatMap { rows[$0]?.interaction }
            if let previous, previous.sessionID == source.sessionID,
               previous.environment.revision == environment.revision,
               let index = previous.indexByItemID[piece.id] {
                let old = previous.items[index]
                if old.segment == piece.segment, old.spacingAfter == piece.gap,
                   old.kind == piece.kind, old.messageID == piece.messageID,
                   interaction == piece.messageID.flatMap({ previous.rows[$0]?.interaction }) {
                    return old
                }
            }
            return ChatListItem(
                id: piece.id, kind: piece.kind, sessionID: source.sessionID, messageID: piece.messageID,
                environment: environment.revision, segment: piece.segment, spacingAfter: piece.gap,
                interaction: interaction
            )
        }
        return ChatPresentationSnapshot(
            source: source, options: options, items: items, rows: rows, hasLaterHistory: range.upperBound < messages.count
        )
    }

    private func outgoingLink(_ link: ConversationContinuationContext, anchor: UUID?) -> Piece {
        let name = options.sessionNames[link.childSessionID]
        var piece = Piece(.outgoingContinuationLink(anchor, contextID: link.id),
                          .outgoingContinuationLink(link.childSessionID, name: name, available: name != nil))
        piece.messageID = anchor
        return piece
    }

    private func hasTimeline(_ message: ChatMessage) -> Bool {
        message.reasoningContent?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            || (message.toolCalls ?? []).contains { $0.toolName != AppToolKind.showWidget.toolName }
    }

    private func media(
        _ id: UUID, _ placement: ChatMediaPlacement, images: [String] = [], files: [String] = [], audio: String? = nil
    ) -> Piece {
        Piece(.mediaAttachments(id, placement: placement),
              .mediaAttachments(ChatMediaAttachments(images: images, files: files, audio: audio)), gap: 4)
    }

    private func mediaOnly(_ message: ChatMessage, images: [String], files: [String]) -> Bool {
        guard !images.isEmpty || !files.isEmpty, message.reasoningContent == nil,
              message.toolCalls == nil, message.audioFileName == nil else { return false }
        let value = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty || ChatMessageAtomicContentSupport.isAttachmentPlaceholder(value)
    }

    private func actionBar(_ message: ChatMessage, outgoing: Bool, bare: Bool) -> ChatMessageActions {
        let config = environment.actionBar
        let role: MessageActionBarRole = outgoing ? .user : .assistant
        let alignment = config.alignment(for: role)
        let versions = source.versionIndex[message.id]
        let retry = (options.retryableIDs ?? (isSending ? source.sendingRetryableMessageIDs
            : source.idleRetryableMessageIDs)).contains(message.id)
        let date = message.responseMetrics?.requestStartedAt ?? message.requestedAt
        let cost = MessageCostResolver.resolvedCost(for: message, providers: options.providers)
        var items = config.items(for: role).filter { item in
            switch item {
            case .quickRetry: return retry
            case .copyMessage: return !message.content.isEmpty
            case .readAloud: return MessageActionBarAvailability.canReadAloud(message)
            case .requestTime: return date != nil
            case .inputTokens: return message.tokenUsage?.promptTokens != nil
            case .outputTokens: return message.tokenUsage?.completionTokens != nil
            case .costEstimate: return cost != nil
            case .versionSwitcher: return versions != nil || message.hasMultipleVersions
            @unknown default: return false
            }
        }
        if alignment == .trailing { items.reverse() }
        return ChatMessageActions(
            items: items, alignment: alignment, fontScale: config.fontScale, showsBorder: !bare && config.showsOuterBorder,
            speech: options.speechMessageID == message.id ? options.speech : .idle,
            versionIndex: versions?.currentIndex ?? message.getCurrentVersionIndex(),
            versionCount: versions?.totalCount ?? message.getAllVersions().count,
            attemptID: versions?.currentAttemptID, requestDate: date,
            usage: message.tokenUsage, cost: cost, canRetry: retry, canCopy: !message.content.isEmpty
        )
    }

    private func content(
        for message: ChatMessage, input: ChatListRenderInput?, merged: ChatHostMergedProcessPresentation?, truncated: Bool,
        prepared: inout ChatMarkdownBlockSplitter.Prepared?
    ) -> [Piece] {
        let id = message.id
        let current = isSending && source.latestAssistantMessage?.id == id
        let live = current && message.isReceivingStream
        let calls = message.toolCalls ?? []
        let before = (message.toolCallsPlacement ?? (message.content.trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty ? .afterReasoning : .afterContent)) == .afterReasoning
        var result: [Piece] = []
        if let group = merged?.leadingGroup {
            result += process(group, host: id, input: input)
        } else if merged == nil, let reasoning = message.reasoningContent?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !reasoning.isEmpty {
            let metrics = message.responseMetrics
            let parts = reasoningParts(
                reasoning, source: message, disclosure: options.reasoningDisclosure[id] ?? .collapsed,
                started: metrics?.reasoningStartedAt ?? (live ? metrics?.requestStartedAt ?? message.requestedAt : nil),
                completed: metrics?.reasoningCompletedAt ?? metrics?.responseCompletedAt, duration: nil,
                summary: metrics?.reasoningSummary, live: live
            )
            for (part, value) in parts.enumerated() {
                result.append(Piece(.inlineReasoning(id, part: part), .inlineReasoning(value)))
            }
        }
        var tools: [Piece] = []
        var seen = Set<String>()
        for call in calls where seen.insert(call.id).inserted {
            let widget = call.toolName == AppToolKind.showWidget.toolName
            if merged != nil && !widget { continue }
            let payload = input?.results.widgetsByCallID[call.id] ?? (message.isReceivingStream ? nil :
                ToolWidgetHistoryResolver.completedPayload(
                    for: call, content: message.role == .tool && calls.count == 1 ? message.content : nil, messageID: id
                ))
            if !widget || payload == nil {
                tools.append(Piece(.toolCallItem(id, toolCallID: call.id),
                                   .toolCallItem(tool(call, from: message, input: input))))
            }
            if let payload, widget || options.expandedToolMessageIDs.contains(id) {
                tools.append(Piece(.widget(id, callID: call.id), .specialContentBlock(.widget(payload))))
            }
        }
        if before || merged != nil { result += tools }
        if let audio = message.audioFileName {
            result.append(media(id, .audio, audio: audio))
        } else if message.role == .tool && calls.isEmpty,
                  let widget = input?.results.standaloneWidget ?? ToolWidgetHistoryResolver.completedPayload(in: message) {
            result.append(Piece(.widget(id, callID: nil), .specialContentBlock(.widget(widget))))
        } else if message.role != .tool || calls.isEmpty {
            result += text(message, input: input, truncated: truncated, live: live, prepared: &prepared)
        }
        let thinking = message.role == .assistant && result.isEmpty && tools.isEmpty && merged?.trailingGroup == nil
        if thinking || message.requestRetryStatus != nil {
            result.append(Piece(.status(id), .status(
                thinking: thinking, shimmering: current && message.responseMetrics?.responseCompletedAt == nil,
                retry: message.requestRetryStatus
            )))
        }
        if !before && merged == nil { result += tools }
        if let group = merged?.trailingGroup { result += process(group, host: id, input: input) }
        return result
    }

    private func text(
        _ message: ChatMessage, input: ChatListRenderInput?, truncated: Bool, live: Bool,
        prepared: inout ChatMarkdownBlockSplitter.Prepared?
    ) -> [Piece] {
        let id = message.id
        let html: RoleplayHTMLExtraction?
        if !truncated, source.sessionID != nil, let extraction = input?.html, extraction.containsHTML {
            html = extraction
        } else if !truncated, input == nil, source.sessionID != nil, source.renderConfiguration.rendersHTML, !live,
                  message.role == .assistant || message.role == .user {
            let extraction = RoleplayHTMLExtractor.extract(from: message.content)
            html = extraction.containsHTML ? extraction : nil
        } else {
            html = nil
        }
        let sourceText = html?.remainingText ?? message.content
        let markdown = !truncated && environment.enableMarkdown
        let advanced = environment.enableAdvancedRenderer
        if let previous, previous.sessionID == source.sessionID,
           let old = previous.rows[id]?.preparedBody, old.markdown == markdown,
           old.advanced == advanced, old.streaming == live, old.source == sourceText {
            prepared = old
        } else {
            prepared = .init(sourceText, markdown: markdown, advanced: advanced, streaming: live)
        }
        let fragments = prepared?.fragments ?? []
        var pieces: [Piece] = []
        for (index, fragment) in fragments.enumerated() {
            let key = ChatListItem.ID.markdownBlock(id, blockIndex: fragment.blockIndex, part: fragment.part)
            var display = fragment
            // 围栏未闭合时只增量显示源码，避免每个分片都销毁并重建一个网页。
            if live && fragment.syntax == .mermaid && !fragment.closesFence {
                display.syntax = .code(language: "mermaid")
            }
            switch display.syntax {
            case .code:
                let first = ChatListItem.ID.markdownBlock(id, blockIndex: fragment.blockIndex)
                display.isCollapsed = options.collapsedCodeBlocks.contains(first)
                if !display.isCollapsed || fragment.part == 0 {
                    pieces.append(Piece(key, .codeBlock(display)))
                }
            case .mermaid:
                pieces.append(Piece(key, .specialContentBlock(.mermaid(fragment))))
            default:
                if message.role == .user {
                    let full = truncated && !options.selectionMode && index == fragments.count - 1
                    pieces.append(Piece(.userMessage(id, part: index), .userMessage(
                        fragment, truncated: truncated, showsFullContent: full
                    )))
                } else {
                    pieces.append(Piece(key, .markdownBlock(fragment)))
                }
            }
        }
        for doc in html?.documents ?? [] {
            pieces.append(Piece(.html(id, documentID: doc.id), .specialContentBlock(
                .roleplayHTML(doc, version: message.getCurrentVersionIndex())
            )))
        }
        return pieces
    }

    private func tool(_ call: InternalToolCall, from message: ChatMessage, input: ChatListRenderInput?) -> ChatToolPresentation {
        let result = (call.result ?? (message.role == .tool ? message.content : ""))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var approvalID: UUID?
        if let request = options.approval, message.role != .user,
           request.sourceSessionID == nil || request.sourceSessionID == source.sessionID {
            let matches = request.toolCallID.map { $0 == call.id } ?? (
                request.toolName == call.toolName && request.arguments.trimmingCharacters(in: .whitespacesAndNewlines)
                    == call.arguments.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            if matches { approvalID = request.id }
        }
        return ChatToolPresentation(
            sourceID: message.id, call: call, effectiveName: input?.effectiveNames[call.id] ?? call.toolName,
            displayTitle: input?.toolTitles[call.id], approvalID: approvalID, result: result,
            isPending: message.role != .tool && result.isEmpty && approvalID == nil
                && input?.results.hasResults != true && !call.wasRejected && !call.executionFailed,
            expanded: options.expandedToolMessageIDs.contains(message.id),
            experimental: environment.enableExperimentalToolResultDisplay
        )
    }

    private func process(_ group: ChatMergedProcessGroup, host: UUID, input: ChatListRenderInput?) -> [Piece] {
        let disclosure = options.processDisclosure[group.id] ?? .collapsed
        var pending: ChatToolPresentation?
        if options.approval != nil {
            for step in group.steps {
                guard case .toolCall(let call) = step.kind else { continue }
                let value = tool(call, from: step.sourceMessage, input: input)
                if value.approvalID != nil {
                    pending = value
                    break
                }
            }
        }
        var preview: String?
        if disclosure == .preview, let step = group.steps.last {
            switch step.kind {
            case .reasoning(let value, _, _, _, _, _): preview = value
            case .toolCall(let call): preview = input?.toolTitles[call.id] ?? call.toolName
            @unknown default: break
            }
        }
        var liveTitle: String?
        if group.isActivelyRunning, !options.thinkingTitles.isEmpty {
            for step in group.steps.reversed() {
                guard case .reasoning = step.kind, let value = options.thinkingTitles[step.sourceMessage.id] else { continue }
                let title = value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty else { continue }
                liveTitle = title
                break
            }
        }
        let activeCall = pending?.call ?? group.activeRunningToolCall
        let header = ChatProcessHeader(
            disclosure: disclosure, count: group.steps.count, reasoningCount: group.reasoningStepCount,
            toolCount: group.totalToolCallCount, failedCount: group.failedToolCallCount,
            activeTool: activeCall, activeToolTitle: activeCall.flatMap { input?.toolTitles[$0.id] },
            liveThinkingTitle: liveTitle, awaitsApproval: pending != nil, running: group.isActivelyRunning,
            seconds: group.completedReasoningSeconds, startedAt: group.activeReasoningReferenceStart,
            summary: group.latestReasoningSummary,
            preview: preview.flatMap { ChatTextFragment.preview($0, live: group.isActivelyRunning) },
            previewHeight: environment.previewHeight,
            pendingCall: disclosure == .expanded ? nil : pending
        )
        var pieces = [Piece(.mergedProcessHeader(host, groupID: group.id), .mergedProcessHeader(header))]
        guard disclosure == .expanded else { return pieces }
        var previousStepWasReasoning = false
        for step in group.steps {
            let message = step.sourceMessage
            let contents: [ChatProcessStepContent]
            switch step.kind {
            case .reasoning(let value, let start, let end, let duration, let summary, let streaming):
                contents = reasoningParts(
                    value, source: message, disclosure: .expanded, started: start, completed: end,
                    duration: duration, summary: summary, live: streaming,
                    showsLeadingIcon: !previousStepWasReasoning
                ).map(ChatProcessStepContent.reasoning)
                previousStepWasReasoning = true
            case .toolCall(let call):
                contents = [.tool(tool(call, from: message, input: input))]
                previousStepWasReasoning = false
            @unknown default: continue
            }
            for (part, content) in contents.enumerated() {
                pieces.append(Piece(
                    .mergedProcessStep(host, groupID: group.id, stepID: step.id, part: part),
                    .mergedProcessStep(source: message.id, number: step.turnStepNumber, content: content)
                ))
            }
        }
        return pieces
    }

    private func reasoningParts(
        _ value: String, source message: ChatMessage, disclosure: ChatDisclosure, started: Date?,
        completed: Date?, duration: TimeInterval?, summary: String?, live: Bool,
        showsLeadingIcon: Bool = true
    ) -> [ChatReasoningPart] {
        let markdown = disclosure == .expanded && environment.enableMarkdown
            && !ChatReasoningRenderPolicy.shouldSuppressReasoningContentRender(message: message, isStreaming: live)
        let fragments: [ChatTextFragment]
        switch disclosure {
        case .collapsed: fragments = []
        case .preview: fragments = ChatTextFragment.preview(value, live: live).map { [$0] } ?? []
        case .expanded:
            fragments = ChatMarkdownBlockSplitter.split(
                value, markdown: markdown, advanced: environment.enableAdvancedRenderer, streaming: live
            )
        }
        return (0..<max(1, fragments.count)).map { index in
            ChatReasoningPart(
                disclosure: disclosure, fragment: fragments.isEmpty ? nil : fragments[index],
                previewHeight: environment.previewHeight, title: options.thinkingTitles[message.id],
                summary: summary, startedAt: started, completedAt: completed, fallbackDuration: duration,
                streaming: live, showsIcon: showsLeadingIcon && index == 0
            )
        }
    }

    private func internalGap(before piece: Piece) -> CGFloat {
        switch piece.kind {
        case .markdownBlock(let fragment), .codeBlock(let fragment), .userMessage(let fragment, _, _):
            return fragment.part == 0 ? 6 : 0
        case .inlineReasoning(let part):
            return (part.fragment?.part ?? 0) == 0 ? 6 : 0
        case .mergedProcessStep(_, _, .reasoning(let part)):
            return (part.fragment?.part ?? 0) == 0 ? 6 : 0
        default: return 6
        }
    }

    private func estimatedWidth(_ body: [Piece]) -> CGFloat {
        var width: CGFloat = 36
        for piece in body {
            switch piece.kind {
            case .userMessage(let fragment, _, let full):
                if let blockWidth = estimatedFragmentBubbleWidth(fragment) {
                    width = max(width, blockWidth, full ? 140 : 0)
                } else {
                    return .greatestFiniteMagnitude
                }
            case .markdownBlock(let fragment):
                if let blockWidth = estimatedFragmentBubbleWidth(fragment) {
                    width = max(width, blockWidth)
                } else {
                    return .greatestFiniteMagnitude
                }
            default: return .greatestFiniteMagnitude
            }
        }
        return width
    }

    private func estimatedFragmentBubbleWidth(_ fragment: ChatTextFragment) -> CGFloat? {
        if fragment.syntax == .table || fragment.syntax == .mermaid || fragment.text.contains("![") { return nil }
        var textWidth = CGFloat(fragment.longestLineUnits) * environment.characterWidth
        switch fragment.syntax {
        case .heading:
            textWidth *= 1.45
        case .quote:
            textWidth += 14
        case .list:
            textWidth += 22
        default:
            break
        }
        // 左右各 12pt 气泡内边距 + 6pt 预测量安全缓冲；TextKit 完成排版后会回写精确字形宽度。
        return textWidth + 30
    }
}
