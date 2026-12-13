import Foundation

public struct ChatMessageRenderConfiguration: Equatable, Sendable {
    public var hasRoleplay: Bool
    public var rendersHTML: Bool

    public init(hasRoleplay: Bool = false, rendersHTML: Bool = false) {
        self.hasRoleplay = hasRoleplay
        self.rendersHTML = rendersHTML
    }

    /// 绑定查询可能等待配置数据库，只在消息预处理队列调用。
    public static func load(sessionID: UUID?) -> Self {
        guard let sessionID, let binding = RoleplayStore.shared.binding(sessionID: sessionID) else {
            return Self()
        }
        return Self(hasRoleplay: !binding.characterIDs.isEmpty, rendersHTML: binding.htmlRenderingEnabled)
    }
}

/// 在串行后台队列准备消息差异、版本与工具索引，主线程只应用当前窗口中的变化。
public struct ChatMessageListSnapshot: Sendable {
    public struct Change: Sendable {
        public let message: ChatMessage
        public let isTextOnly: Bool
    }

    public let sessionID: UUID?
    public let revision: Int
    public let baseRevision: Int?
    public let messages: [ChatMessage]
    public let visibleMessages: [ChatMessage]
    public let visibleIDs: Set<UUID>
    public let historyIndex: ChatHistoryWindowIndex
    public var renderableMessageIDs: [UUID] { historyIndex.renderableMessageIDs }
    public var renderableIDSet: Set<UUID> { historyIndex.renderableIDSet }

    public func hostMessageID(for messageID: UUID) -> UUID? {
        historyIndex.hostMessageID(for: messageID)
    }

    public let hasSameMessageIdentity: Bool
    public let historyStructureChanged: Bool
    public let changes: [Change]
    public let versionIndex: [UUID: ChatResponseAttemptVersionInfo]
    public let versionRevision: Int
    public let latestAssistantMessage: ChatMessage?
    public let toolCallResultIDs: Set<String>
    public let existingToolCallIDs: Set<String>
    public let agentToolPreview: AgentToolExecutionPreviewSnapshot?
    public let mergedProcessSnapshot: ChatMergedProcessSnapshot
    public let renderConfiguration: ChatMessageRenderConfiguration
    public let forceRendering: Bool
    public let canQuickRetry: Bool
    public let idleRetryableMessageIDs: Set<UUID>
    public let sendingRetryableMessageIDs: Set<UUID>
    public let userContentPreviews: [UUID: ChatUserMessagePreview]
    private let previewCharacterLimit: Int
    private let mergeReasoningAndToolCalls: Bool
    private let fontRevision: String
    private let visualRules: [MessageRegexRule]
    private let userPreviewSources: [UUID: String]
    private let visiblePositions: [Int]

    public init(
        messages: [ChatMessage], sessionID: UUID?, previous: Self? = nil,
        renderConfiguration: ChatMessageRenderConfiguration = .init(), forceRendering: Bool = false,
        previewCharacterLimit: Int = ChatUserMessagePreview.defaultCharacterLimit,
        visualRules: [MessageRegexRule] = [],
        mergeReasoningAndToolCalls: Bool = false
    ) {
        self.init(
            input: ChatMessageListInput(messages: messages, sessionID: sessionID, forceRendering: forceRendering),
            previous: previous, renderConfiguration: renderConfiguration, previewCharacterLimit: previewCharacterLimit,
            visualRules: visualRules, mergeReasoningAndToolCalls: mergeReasoningAndToolCalls
        )
    }

    init(
        input: ChatMessageListInput, previous: Self?,
        renderConfiguration: ChatMessageRenderConfiguration = .init(),
        previewCharacterLimit: Int = ChatUserMessagePreview.defaultCharacterLimit,
        visualRules: [MessageRegexRule] = [],
        mergeReasoningAndToolCalls: Bool = false
    ) {
        let messages = input.messages
        let sessionID = input.sessionID
        self.messages = messages
        self.sessionID = sessionID
        self.mergeReasoningAndToolCalls = mergeReasoningAndToolCalls
        revision = (previous?.revision ?? 0) &+ 1
        let previous = previous?.sessionID == sessionID ? previous : nil
        self.renderConfiguration = renderConfiguration
        FontLibrary.preloadRuntimeCache()
        let fontRevision = FontLibrary.adapterCacheToken()
        self.fontRevision = fontRevision
        self.forceRendering = input.forceRendering || previous?.renderConfiguration != renderConfiguration
            || previous?.previewCharacterLimit != previewCharacterLimit || previous?.visualRules != visualRules
            || previous?.fontRevision != fontRevision
            || previous?.mergeReasoningAndToolCalls != mergeReasoningAndToolCalls
        baseRevision = previous?.revision
        let oldMessages = previous?.messages ?? []
        // 普通数组可能包含任意位置的编辑，只有发布者与消费者同时确认同一份基线才能跳过全量对比。
        let changedPosition = previous.flatMap { input.changedPosition(since: $0) }
        var sameIdentity = previous != nil && oldMessages.count == messages.count
        var changes: [Change] = []
        var topologyChanged = !sameIdentity
        var toolsChanged = !sameIdentity
        if sameIdentity, !oldMessages.sharesMessageStorage(with: messages) {
            let range = changedPosition.map { $0..<($0 + 1) } ?? messages.indices
            for position in range {
                let old = oldMessages[position]
                let new = messages[position]
                guard old.id == new.id else {
                    sameIdentity = false
                    topologyChanged = true
                    toolsChanged = true
                    changes.removeAll()
                    break
                }
                guard old != new else { continue }
                changes.append(Change(
                    message: new,
                    isTextOnly: ETStreamingMessageUpdatePolicy.isTextOnlyChange(from: old, to: new)
                ))
                topologyChanged = topologyChanged || old.role != new.role
                    || old.roleplayCharacterID != new.roleplayCharacterID
                    || old.roleplayCharacterNameSnapshot != new.roleplayCharacterNameSnapshot
                    || old.responseGroupID != new.responseGroupID
                    || old.responseAttemptID != new.responseAttemptID
                    || old.responseAttemptIndex != new.responseAttemptIndex
                    || old.selectedResponseAttemptID != new.selectedResponseAttemptID
                toolsChanged = toolsChanged || old.toolCalls != new.toolCalls
            }
        }
        hasSameMessageIdentity = sameIdentity
        self.changes = changes

        if let previous, !topologyChanged {
            // Token 和倒计时不改变分支选择，复用可见位置和版本索引。
            visiblePositions = previous.visiblePositions
            visibleIDs = previous.visibleIDs
            if visiblePositions.count == messages.count {
                visibleMessages = messages
            } else {
                var visible = previous.visibleMessages
                for change in changes {
                    if let position = previous.historyIndex.positions[change.message.id] {
                        visible[position] = change.message
                    }
                }
                visibleMessages = visible
            }
            if let id = previous.latestAssistantMessage?.id, let position = previous.historyIndex.positions[id] {
                latestAssistantMessage = visibleMessages[position]
            } else {
                latestAssistantMessage = nil
            }
            versionIndex = previous.versionIndex
            versionRevision = previous.versionRevision
            idleRetryableMessageIDs = previous.idleRetryableMessageIDs
            sendingRetryableMessageIDs = previous.sendingRetryableMessageIDs
        } else {
            let visible = ChatResponseAttemptSupport.visibleMessages(from: messages)
            let ids = Set(visible.map(\.id))
            visibleMessages = visible.count == messages.count ? messages : visible
            visibleIDs = ids
            visiblePositions = messages.indices.filter { ids.contains(messages[$0].id) }
            latestAssistantMessage = visible.last { $0.role == .assistant }
            versionIndex = ChatResponseAttemptSupport.versionInfoByMessageID(in: messages)
            versionRevision = (previous?.versionRevision ?? 0) &+ 1
            // 重试遵循完整会话而非分页窗口；发送状态切换只选择已准备的集合。
            idleRetryableMessageIDs = MessageActionBarAvailability.retryableMessageIDs(
                in: messages, isSending: false
            )
            sendingRetryableMessageIDs = MessageActionBarAvailability.retryableMessageIDs(
                in: messages, isSending: true
            )
        }
        self.previewCharacterLimit = previewCharacterLimit
        self.visualRules = visualRules
        let canReuseDerivedState = !topologyChanged && !toolsChanged && !self.forceRendering
        if let previous, canReuseDerivedState, !changes.contains(where: { $0.message.role == .user }) {
            userContentPreviews = previous.userContentPreviews
            userPreviewSources = previous.userPreviewSources
        } else {
            let canReusePreviews = !self.forceRendering && (!renderConfiguration.hasRoleplay || !topologyChanged)
            let resolvedRoleplay = renderConfiguration.hasRoleplay ? sessionID.flatMap {
                RoleplayRuntime.resolve(sessionID: $0, messages: messages, store: .shared)
            } : nil
            var previews: [UUID: ChatUserMessagePreview] = [:]
            var previewSources: [UUID: String] = [:]
            for (position, message) in visibleMessages.enumerated() where message.role == .user {
                previewSources[message.id] = message.content
                if canReusePreviews, previous?.userPreviewSources[message.id] == message.content,
                   let cached = previous?.userContentPreviews[message.id],
                   cached.fontSnapshot.revision == fontRevision {
                    previews[message.id] = cached
                    continue
                }
                var visual = ChatService.visualMessage(from: message, rules: visualRules)
                if let resolvedRoleplay {
                    visual.content = RoleplayRuntime.visualContent(
                        visual.content, resolved: resolvedRoleplay, placement: .userInput,
                        depth: max(0, messages.count - visiblePositions[position] - 1)
                    )
                }
                previews[message.id] = ChatUserMessagePreview(content: visual.content, characterLimit: previewCharacterLimit)
            }
            userContentPreviews = previews
            userPreviewSources = previewSources
        }
        canQuickRetry = ChatQuickRetrySupport.canRetryLatestMessage(
            visibleMessages.last, hasUserMessage: !userContentPreviews.isEmpty
        )

        if let previous, !topologyChanged, !toolsChanged {
            toolCallResultIDs = previous.toolCallResultIDs
            existingToolCallIDs = previous.existingToolCallIDs
            agentToolPreview = previous.agentToolPreview
        } else {
            var resultIDs = Set<String>()
            var callIDs = Set<String>()
            var preview = AgentToolExecutionPreviewAccumulator()
            for message in messages {
                for call in message.toolCalls ?? [] {
                    callIDs.insert("\(message.id.uuidString)#\(call.id)")
                }
            }
            for message in visibleMessages {
                if message.role != .tool {
                    for call in message.toolCalls ?? [] where !(call.result ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        resultIDs.insert(call.id)
                    }
                }
                preview.append(message)
            }
            toolCallResultIDs = resultIDs
            existingToolCallIDs = callIDs
            agentToolPreview = preview.preferred
        }

        let hostsChanged: Bool
        if !mergeReasoningAndToolCalls {
            mergedProcessSnapshot = .empty
            hostsChanged = previous?.mergedProcessSnapshot.absorbedMessageIDs.isEmpty == false
        } else if let previous, canReuseDerivedState, changes.allSatisfy(\.isTextOnly) {
            let result = ChatMergedProcessSupport.updatingText(
                previous.mergedProcessSnapshot, in: visibleMessages,
                changedPositions: changes.compactMap { previous.historyIndex.positions[$0.message.id] },
                hiddenToolCallResultIDs: toolCallResultIDs
            )
            mergedProcessSnapshot = result.snapshot
            hostsChanged = result.hostsChanged
        } else if let previous, canReuseDerivedState, changes.allSatisfy({ $0.message.role != .assistant }) {
            mergedProcessSnapshot = previous.mergedProcessSnapshot
            hostsChanged = false
        } else {
            mergedProcessSnapshot = ChatMergedProcessSupport.resolve(
                in: visibleMessages,
                hiddenToolCallResultIDs: toolCallResultIDs,
                isEnabled: true
            )
            hostsChanged = previous?.mergedProcessSnapshot.hostMessageIDByAbsorbedID
                != mergedProcessSnapshot.hostMessageIDByAbsorbedID
        }

        // 正文从空白变成有效内容时，即使原始 ID 不变，宿主集合和窗口边界也可能同时改变。
        if let previous, !topologyChanged, !hostsChanged, !toolsChanged {
            historyIndex = previous.historyIndex
            historyStructureChanged = false
        } else {
            let index = ChatHistoryWindowIndex(
                messages: visibleMessages,
                absorbedMessageIDs: mergedProcessSnapshot.absorbedMessageIDs,
                hiddenToolCallResultIDs: toolCallResultIDs,
                hostMessageIDByAbsorbedID: mergedProcessSnapshot.hostMessageIDByAbsorbedID
            )
            historyIndex = index
            historyStructureChanged = topologyChanged || hostsChanged
                || previous?.historyIndex.renderableMessageIDs != index.renderableMessageIDs
        }
    }
}
