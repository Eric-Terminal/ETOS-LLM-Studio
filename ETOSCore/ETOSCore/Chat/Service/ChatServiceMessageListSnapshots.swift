import Combine
import Dispatch
import Foundation

extension Array where Element == ChatMessage {
    /// 两份数组在比较期间同时存活，任何写时复制都会使快速路径失效。地址不离开借用范围。
    func sharesMessageStorage(with other: [ChatMessage]) -> Bool {
        guard count == other.count else { return false }
        return withUnsafeBufferPointer { current in
            other.withUnsafeBufferPointer { previous in
                current.baseAddress == previous.baseAddress
            }
        }
    }

    func streamingIndex(of id: UUID, hint: Int? = nil) -> Int? {
        if let hint, indices.contains(hint), self[hint].id == id { return hint }
        return lastIndex { $0.id == id }
    }
}

/// 只有从确切基线替换一条消息的生产者可以声明单行差异。计数或尾部 ID 相同不足以证明中间没有编辑。
struct ChatStreamingMessageReplacement: Sendable {
    let base: [ChatMessage]
    let messages: [ChatMessage]
    let position: Int

    init?(replacing message: ChatMessage, in base: [ChatMessage], hint: Int?) {
        guard let position = base.streamingIndex(of: message.id, hint: hint) else { return nil }
        self.base = base
        self.position = position
        var updated = base
        updated[position] = message
        messages = updated
    }

    /// 只在同步发送时传递给调度前的 map。独立请求、重入发送和直接写入 Subject 均须再核对数组。
    @TaskLocal static var current: ChatStreamingMessageReplacement?
}

struct ChatMessageListInput: Sendable {
    let messages: [ChatMessage]
    let sessionID: UUID?
    let forceRendering: Bool
    private let replacement: ChatStreamingMessageReplacement?

    init(messages: [ChatMessage], sessionID: UUID?, forceRendering: Bool = false) {
        self.messages = messages
        self.sessionID = sessionID
        self.forceRendering = forceRendering
        if !forceRendering, let change = ChatStreamingMessageReplacement.current,
           messages.sharesMessageStorage(with: change.messages) {
            replacement = change
        } else {
            replacement = nil
        }
    }

    func changedPosition(since previous: ChatMessageListSnapshot) -> Int? {
        guard let replacement, previous.sessionID == sessionID,
              previous.messages.sharesMessageStorage(with: replacement.base) else { return nil }
        return replacement.position
    }
}

extension ChatService {
    /// 在切换到串行预处理队列前捕获变更来源，保留原 Subject 的首次回放和外部直接发布语义。
    public func messageListSnapshots(
        on queue: DispatchQueue,
        refreshing refresh: PassthroughSubject<Void, Never>
    ) -> AnyPublisher<ChatMessageListSnapshot, Never> {
        let session = currentSessionSubject
        let source = messagesForSessionSubject
        return source
            .map { ChatMessageListInput(messages: $0, sessionID: session.value?.id) }
            .merge(with: refresh.map { _ in
                ChatMessageListInput(messages: source.value, sessionID: session.value?.id, forceRendering: true)
            })
            .receive(on: queue)
            .scan(Optional<ChatMessageListSnapshot>.none) { @Sendable previous, input in
                ChatMessageListSnapshot(
                    input: input, previous: previous, renderConfiguration: .load(sessionID: input.sessionID),
                    previewCharacterLimit: ChatUserMessagePreview.configuredCharacterLimit,
                    visualRules: MessageRegexRuleStore.currentRules(),
                    mergeReasoningAndToolCalls: ChatMergedProcessSupport.isConfiguredEnabled
                )
            }
            .compactMap { @Sendable snapshot in snapshot }
            .eraseToAnyPublisher()
    }
}
