import Foundation
import Combine

public extension DailyPulseManager {
    /// 详情页只观察本卡片和任务标记，列表重绘时无需遍历历次脉冲和全部任务。
    func cardDetailUpdates(cardID: UUID, runID: UUID) -> AnyPublisher<(DailyPulseCard?, Bool), Never> {
        $runs.combineLatest($tasks)
            .receive(on: DispatchQueue(label: "com.ETOS.dailyPulse.cardDetail", qos: .userInitiated))
            .map { @Sendable runs, tasks -> (DailyPulseCard?, Bool) in
                guard let run = runs.first(where: { $0.id == runID }) else { return (nil, false) }
                return (run.cards.first { $0.id == cardID },
                        tasks.contains { $0.sourceDayKey == run.dayKey && $0.sourceCardID == cardID })
            }
            .removeDuplicates { @Sendable previous, next in previous.0 == next.0 && previous.1 == next.1 }
            .buffer(size: 1, prefetch: .byRequest, whenFull: .dropOldest)
            .eraseToAnyPublisher()
    }

    /// 快捷入口复用归档；从选择面板明确新建时才创建独立的裁剪归档。
    func saveCardAsSessionInBackground(cardID: UUID, runID: UUID) async -> ChatSession? {
        await waitForPersistedStateLoad()
        return await archiveCard(cardID: cardID, runID: runID, selectedContent: nil)
    }

    /// 只在目标仍可用且已完成切换时交付草稿。调用方在此时读取输入框，保留其最新编辑。
    func continueCard(_ card: DailyPulseCard, runID: UUID, target: DailyPulseContinuationTarget,
                      text: DailyPulseContinuationText,
                      isAllowed: @MainActor () -> Bool = { true },
                      willSwitch: @MainActor () -> Void = {},
                      appendDraft: @MainActor (String) -> Void) async -> ChatSession? {
        await waitForPersistedStateLoad()
        guard !Task.isCancelled, isAllowed(), let latest = self.card(cardID: card.id, runID: runID),
              latest.title == card.title, latest.summary == card.summary, latest.whyRecommended == card.whyRecommended,
              latest.detailsMarkdown == card.detailsMarkdown, latest.suggestedPrompt == card.suggestedPrompt else { return nil }
        let session: ChatSession?
        let prompt: String
        switch target {
        case .new:
            session = await archiveCard(cardID: card.id, runID: runID, selectedContent: text.archive)
            prompt = text.newSessionDraft
        case .existing(let id):
            session = chatService.eligibleContinuationSession(id)
            prompt = text.existingSessionDraft
        }
        guard let session, await chatService.populateDailyPulseDraft(prompt, sessionID: session.id,
            isAllowed: { isAllowed() && self.card(cardID: card.id, runID: runID) != nil },
            willSwitch: willSwitch, appendDraft: appendDraft) else { return nil }
        // 使用卡片是正面信号；保留用户已明确给过的反馈及独立归档的绑定。
        if case .existing = target, self.card(cardID: card.id, runID: runID)?.feedback == DailyPulseCardFeedback.none {
            applyFeedback(.liked, cardID: card.id, runID: runID)
        }
        return session
    }
}

extension ChatService {
    func eligibleContinuationSession(_ id: UUID) -> ChatSession? {
        chatSessionsSubject.value.first { $0.id == id && DailyPulseSessionCandidate.isEligible($0) }
    }

    @MainActor
    public func populateDailyPulseDraft(_ prompt: String, sessionID: UUID, isAllowed: @MainActor () -> Bool,
                                        willSwitch: @MainActor () -> Void = {},
                                        appendDraft: @MainActor (String) -> Void) async -> Bool {
        guard !Task.isCancelled, isAllowed(), let session = eligibleContinuationSession(sessionID) else { return false }
        if currentSessionSubject.value?.id != sessionID {
            willSwitch()
            await selectSession(session) { isAllowed() && self.eligibleContinuationSession(sessionID) != nil }
        }
        guard !Task.isCancelled, isAllowed(), currentSessionSubject.value?.id == sessionID,
              eligibleContinuationSession(sessionID) != nil else { return false }
        appendDraft(prompt)
        return true
    }
}

extension DailyPulseManager {
    private func archiveCard(cardID: UUID, runID: UUID, selectedContent: String?) async -> ChatSession? {
        guard !Task.isCancelled, let run = runs.first(where: { $0.id == runID }),
              let card = card(cardID: cardID, runID: runID) else { return nil }
        let service = chatService
        if selectedContent == nil, let id = card.savedSessionID, let existing = service.eligibleContinuationSession(id) { return existing }
        guard archivingCardIDs.insert(cardID).inserted else { return nil }
        defer { archivingCardIDs.remove(cardID) }
        let session = await Task.detached(priority: .userInitiated) {
            service.createSavedSession(name: card.title,
                initialMessages: [ChatMessage(role: .assistant, content: selectedContent ?? Self.archivedChatContent(for: card))],
                activate: false)
        }.value
        guard service.eligibleContinuationSession(session.id) != nil else { return nil }
        // 取消导航不回滚已创建的归档。
        linkArchiveIfNeeded(session, card: card, run: run)
        await Self.flushPendingPersistence()
        return session
    }

    func linkArchiveIfNeeded(_ session: ChatSession, card: DailyPulseCard, run: DailyPulseRun) {
        guard let latest = self.card(cardID: card.id, runID: run.id) else { return }
        if let id = latest.savedSessionID, chatService.eligibleContinuationSession(id) != nil { return }
        runs = Self.markingCardSaved(sessionID: session.id, cardID: card.id, runID: run.id, in: runs)
        persistRuns()
        if latest.savedSessionID == nil {
            appendFeedbackEvent(.init(dayKey: run.dayKey, topicHint: Self.topicText(for: card),
                cardTitle: card.title, action: .saved))
        }
    }
}
