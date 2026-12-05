import Combine
import Foundation

/// 三端面板共用一次编辑草稿。向导只修改这里的选项，真正切换会话仍需点击面板的确认按钮。
@MainActor
public final class DailyPulseContinuationEditor: ObservableObject {
    public enum DestinationMode: String, CaseIterable, Sendable {
        case newSession
        case existingSession
    }

    /// 即使再次打开同一张卡片，也不能复用上次编辑草稿的向导提案。
    public let presentationID = UUID()
    private let candidateLimit: Int
    @Published public private(set) var content: DailyPulseContinuationContent?
    @Published public private(set) var selectedIDs = Set<String>()
    @Published public private(set) var candidates: [DailyPulseSessionCandidate] = []
    @Published public private(set) var hasAnyEligibleSessions = false
    @Published public private(set) var destinationMode = DestinationMode.newSession
    @Published public var target = DailyPulseContinuationTarget.new {
        didSet {
            failed = false
            if case .existing = target {
                if destinationMode != .existingSession { destinationMode = .existingSession }
            } else if destinationMode != .newSession {
                destinationMode = .newSession
            }
        }
    }
    @Published public var query = "" { didSet { refreshCandidates() } }
    @Published public var additionalPrompt = "" { didSet { refreshText() } }
    @Published public private(set) var text: DailyPulseContinuationText?
    @Published public private(set) var isSubmitting = false
    @Published public private(set) var failed = false

    private var card: DailyPulseCard?
    private var allIDs = Set<String>()
    private var candidateIDs = Set<UUID>()
    private var service: ChatService?
    private var observation: AnyCancellable?
    private var search: Task<Void, Never>?
    private var composition: Task<Void, Never>?

    public init(candidateLimit: Int = 20) { self.candidateLimit = candidateLimit }

    public var isAllSelected: Bool { selectedIDs.count == allIDs.count }
    public var targetIsMissing: Bool {
        if case .existing(let id) = target { return !candidateIDs.contains(id) }
        return false
    }
    public var canSubmit: Bool { text != nil && !isSubmitting && !targetIsMissing }

    public var draftAddition: String { target == .new ? text?.newSessionDraft ?? "" : text?.existingSessionDraft ?? "" }

    public func prepare(card: DailyPulseCard, prepared: DailyPulseContinuationContent? = nil, service: ChatService) async {
        guard content == nil else { return }
        let sessions = service.chatSessionsSubject.value, currentID = service.currentSessionSubject.value?.id
        let limit = candidateLimit
        let parsed = await Task.detached(priority: .userInitiated) {
            let content = prepared ?? DailyPulseContinuationContent(card: card)
            let hasEligible = sessions.contains(where: DailyPulseSessionCandidate.isEligible)
            let candidates = DailyPulseSessionCandidate.list(sessions: sessions, currentID: currentID, linkedID: card.savedSessionID, limit: limit)
            return (content: content, ids: Set(content.segments.map(\.id)), candidates: candidates, hasEligible: hasEligible)
        }.value
        guard !Task.isCancelled else { return }
        self.card = card
        self.service = service
        hasAnyEligibleSessions = parsed.hasEligible
        candidates = parsed.candidates
        candidateIDs = Set(candidates.map(\.id))
        if let linked = candidates.first(where: \.isLinked) { target = .existing(linked.id) }
        content = parsed.content
        allIDs = parsed.ids
        selectedIDs = allIDs
        refreshText()
        observation = service.chatSessionsSubject.combineLatest(service.currentSessionSubject)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _, _ in self?.refreshCandidates() }
    }

    private func refreshCandidates() {
        guard let service, let card else { return }
        search?.cancel()
        let sessions = service.chatSessionsSubject.value, currentID = service.currentSessionSubject.value?.id
        let query = query, selectedTarget = target, limit = candidateLimit
        search = Task { [weak self] in
            let matches = await Task.detached(priority: .userInitiated) {
                let hasEligible = sessions.contains(where: DailyPulseSessionCandidate.isEligible)
                var result = DailyPulseSessionCandidate.list(sessions: sessions, currentID: currentID,
                    linkedID: card.savedSessionID, query: query, limit: limit)
                // 搜索时保留当前选项，确认按钮不会指向一个看不见的会话。
                if case .existing(let id) = selectedTarget, !result.contains(where: { $0.id == id }),
                   let selected = sessions.first(where: { $0.id == id && DailyPulseSessionCandidate.isEligible($0) }) {
                    result.insert(.init(id: id, title: selected.name, isCurrent: id == currentID, isLinked: id == card.savedSessionID), at: 0)
                }
                return (result, Set(result.map(\.id)), hasEligible)
            }.value
            guard let self, !Task.isCancelled else { return }
            if target != selectedTarget { refreshCandidates(); return }
            hasAnyEligibleSessions = matches.2
            candidateIDs = matches.1
            candidates = matches.0
            if case .existing(let id) = target, !candidateIDs.contains(id) { failed = true }
        }
    }

    public func selectDestinationMode(_ mode: DestinationMode) {
        switch mode {
        case .newSession:
            destinationMode = .newSession
            target = .new
        case .existingSession:
            guard hasAnyEligibleSessions else {
                destinationMode = .newSession
                target = .new
                return
            }
            destinationMode = .existingSession
            if case .existing = target { return }
            if let preferred = candidates.first(where: \.isLinked) ?? candidates.first(where: \.isCurrent) ?? candidates.first {
                target = .existing(preferred.id)
            } else if !query.isEmpty, let service, let card {
                query = ""
                let fallback = DailyPulseSessionCandidate.list(
                    sessions: service.chatSessionsSubject.value,
                    currentID: service.currentSessionSubject.value?.id,
                    linkedID: card.savedSessionID,
                    limit: candidateLimit
                )
                candidates = fallback
                candidateIDs = Set(fallback.map(\.id))
                if let preferred = fallback.first(where: \.isLinked) ?? fallback.first(where: \.isCurrent) ?? fallback.first {
                    target = .existing(preferred.id)
                }
            }
        }
    }

    public func setSelected(_ id: String, included: Bool) {
        guard allIDs.contains(id) else { return }
        if included { selectedIDs.insert(id) }
        else if selectedIDs.count > 1 { selectedIDs.remove(id) }
        refreshText()
    }

    public func selectAll() {
        selectedIDs = allIDs
        refreshText()
    }

    private func refreshText() {
        guard let content else { return }
        composition?.cancel()
        text = nil
        let ids = selectedIDs, prompt = additionalPrompt
        composition = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                content.compose(selectedIDs: ids, additionalPrompt: prompt)
            }.value
            guard !Task.isCancelled else { return }
            self?.text = result
        }
    }

    @discardableResult
    public func submit(_ action: @MainActor (DailyPulseCard, DailyPulseContinuationTarget, DailyPulseContinuationText) async -> UUID?) async -> UUID? {
        guard canSubmit, let card, let text else { return nil }
        isSubmitting = true
        defer { isSubmitting = false }
        let sessionID = await action(card, target, text)
        failed = sessionID == nil
        if failed { refreshCandidates() }
        return sessionID
    }

    public var guideSettings: [GuidePageSetting] {
        [
            .readOnly("card", label: NSLocalizedString("卡片", value: "Card", comment: "脉冲向导字段")) {
                .dictionary(["id": .string(self.card?.id.uuidString ?? ""), "title": .string(self.card?.title ?? "")])
            },
            .string("session_query", label: DailyPulseContinuationLabels.search, get: { self.query }, set: { self.query = $0 }),
            .readOnly("candidates", label: NSLocalizedString("最近会话", value: "Recent conversations", comment: "脉冲向导字段")) {
                .array(self.candidates.map { .dictionary(["id": .string($0.id.uuidString), "name": .string($0.title),
                    "current": .bool($0.isCurrent), "linked": .bool($0.isLinked)]) })
            },
            .json("target", label: DailyPulseContinuationLabels.target, schema: .dictionary(["type": .string("string")]),
                  get: {
                      if case .existing(let id) = self.target { return .string(id.uuidString) }
                      return .string("new")
                  }, normalize: { value in
                      guard case .string(let raw) = value, raw == "new" || UUID(uuidString: raw).map(self.candidateIDs.contains) == true
                      else { throw GuideError.invalidToolArguments }
                      return value
                  }, set: { value in
                      guard case .string(let raw) = value else { throw GuideError.invalidToolArguments }
                      if raw == "new" { self.target = .new }
                      else if let id = UUID(uuidString: raw), self.candidateIDs.contains(id) { self.target = .existing(id) }
                      else { throw GuideError.invalidToolArguments }
                  }),
            .readOnly("segments", label: DailyPulseContinuationLabels.content) {
                .array(self.content?.segments.map { .dictionary(["id": .string($0.id), "label": .string($0.label), "text": .string($0.text)]) } ?? [])
            },
            .json("selected_segments", label: DailyPulseContinuationLabels.selection,
                  schema: .dictionary(["type": .string("array"), "items": .dictionary(["type": .string("string")]), "minItems": .int(1)]),
                  get: { .array(self.selectedIDs.sorted().map(JSONValue.string)) },
                  normalize: { value in
                      guard case .array(let items) = value, !items.isEmpty, items.allSatisfy({
                          if case .string(let id) = $0 { return self.allIDs.contains(id) }
                          return false
                      }) else { throw GuideError.invalidToolArguments }
                      return value
                  }, set: { value in
                      guard case .array(let items) = value else { throw GuideError.invalidToolArguments }
                      self.selectedIDs = Set(items.compactMap { if case .string(let id) = $0 { return id }; return nil })
                      self.refreshText()
                  }),
            .string("additional_prompt", label: DailyPulseContinuationLabels.prompt, get: { self.additionalPrompt }, set: { self.additionalPrompt = $0 }),
            .readOnly("draft_addition", label: DailyPulseContinuationLabels.preview) { .string(self.draftAddition) },
            .readOnly("archive_preview", label: DailyPulseContinuationLabels.archive) {
                .string(self.target == .new ? self.text?.archive ?? "" : "")
            },
            .readOnly("confirmation", label: DailyPulseContinuationLabels.confirm) { .string(DailyPulseContinuationLabels.review) }
        ]
    }
}

public enum DailyPulseContinuationLabels {
    public static var title: String { NSLocalizedString("pulse.continuation.title", value: "Choose conversation and content", comment: "脉冲继续聊选择面板") }
    public static var target: String { NSLocalizedString("pulse.continuation.target", value: "Destination", comment: "目标会话") }
    public static var newSession: String { NSLocalizedString("新建会话", value: "New conversation", comment: "新建脉冲会话") }
    public static var existingSession: String { NSLocalizedString("pulse.continuation.existing", value: "Existing conversation", comment: "接入已有聊天会话") }
    public static var recentSessions: String { NSLocalizedString("最近会话", value: "Recent conversations", comment: "最近会话分组标题") }
    public static var search: String { NSLocalizedString("搜索会话", value: "Search conversations", comment: "脉冲会话搜索") }
    public static var noMatchingSessions: String { NSLocalizedString("pulse.continuation.no_matches", value: "No matching conversations.", comment: "会话搜索无结果提示") }
    public static var noEligibleSessions: String { NSLocalizedString("pulse.continuation.no_sessions", value: "No existing conversations yet. A new conversation will be created.", comment: "暂无可接入的已有会话提示") }
    public static var newSessionHint: String { NSLocalizedString("pulse.continuation.new_session_hint", value: "Archives the selected excerpts as the first message in a new conversation.", comment: "新建脉冲会话说明") }
    public static var existingSessionHint: String { NSLocalizedString("pulse.continuation.existing_session_hint", value: "Appends the selected excerpts to that conversation’s draft without overwriting unsent text.", comment: "接入已有会话说明") }
    public static var content: String { NSLocalizedString("pulse.continuation.content", value: "Card content", comment: "可勾选的脉冲片段") }
    public static var selection: String { NSLocalizedString("pulse.continuation.selection", value: "Selected excerpts", comment: "向导已选片段字段") }
    public static var all: String { NSLocalizedString("全选", value: "Select all", comment: "勾选所有脉冲片段") }
    public static var minimumSelection: String { NSLocalizedString("pulse.continuation.minimum_selection", value: "Keep at least one item to bring into the conversation.", comment: "至少保留一项脉冲内容提示") }
    public static var prompt: String { NSLocalizedString("pulse.continuation.prompt", value: "Additional question (optional)", comment: "用户自定义追问") }
    public static var previewSection: String { NSLocalizedString("pulse.continuation.preview_section", value: "Preview", comment: "继续对话内容预览分组标题") }
    public static var preview: String { NSLocalizedString("pulse.continuation.preview", value: "Text to append to your draft", comment: "仅预览将要追加的内容") }
    public static var archive: String { NSLocalizedString("pulse.continuation.archive", value: "First message in the new conversation", comment: "新会话归档预览") }
    public static var emptyDraft: String { NSLocalizedString("pulse.continuation.empty_draft", value: "No text to append.", comment: "只归档所选卡片内容") }
    public static var review: String { NSLocalizedString("pulse.continuation.review", value: "Open the conversation to review and send your draft.", comment: "面板确认只填入草稿") }
    public static var missing: String { NSLocalizedString("pulse.continuation.missing", value: "Conversation unavailable", comment: "已选会话被删除") }
    public static var unavailable: String { NSLocalizedString("pulse.continuation.unavailable", value: "Couldn’t open this conversation. Check the card and destination, then try again.", comment: "目标或卡片已变化") }
    public static var confirm: String { NSLocalizedString("pulse.continuation.confirm", value: "Open conversation", comment: "确认选择并打开输入框") }
}

public extension DailyPulseManager {
    func cardGuideSettings(cardID: UUID, runID: UUID) -> [GuidePageSetting] {
        [
            .readOnly("card_id", label: NSLocalizedString("卡片", value: "Card", comment: "脉冲向导字段")) { .string(cardID.uuidString) },
            .readOnly("title", label: NSLocalizedString("标题", value: "Title", comment: "脉冲向导字段")) {
                .string(self.card(cardID: cardID, runID: runID)?.title ?? "")
            },
            .readOnly("feedback", label: NSLocalizedString("反馈", value: "Feedback", comment: "脉冲向导字段")) {
                .string(self.card(cardID: cardID, runID: runID)?.feedback.rawValue ?? "")
            },
            .readOnly("saved_session_id", label: NSLocalizedString("会话", value: "Conversation", comment: "脉冲向导字段")) {
                .string(self.card(cardID: cardID, runID: runID)?.savedSessionID?.uuidString ?? "")
            }
        ]
    }
}
