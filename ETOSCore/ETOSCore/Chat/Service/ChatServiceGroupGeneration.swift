import Combine
import Foundation

extension ChatService {
    func roleplaySpeakers(sessionID: UUID, history: [ChatMessage], input: String?, forced: UUID? = nil) -> [UUID]? {
        guard let binding = roleplayStore.binding(sessionID: sessionID), binding.isGroupChat else { return nil }
        return RoleplayGroupScheduler.speakers(binding: binding, characters: roleplayStore.loadCharacters(),
            history: ChatResponseAttemptSupport.visibleMessages(from: history), userInput: input, forcedCharacterID: forced)
    }

    public func continueRoleplayGroup(sessionID: UUID, forcedCharacterID: UUID? = nil) async {
        guard CloudOverwriteAccess.shared.admitMutation() else { return }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        guard !Task.isCancelled, !hasActiveRequestContext(for: sessionID),
              let session = conversationSession(withID: sessionID),
              let ids = roleplaySpeakers(sessionID: sessionID, history: messagesSnapshot(for: sessionID), input: nil, forced: forcedCharacterID),
              let token = roleplayGroupTurns.begin(ids, session: sessionID) else { return }
        defer { roleplayGroupTurns.finish(sessionID, token: token) }
        let configuration = await MainActor.run {
            let c = AppConfigStore.shared
            return ConversationRunRequestConfiguration(temperature: c.aiTemperature, topP: c.aiTopP, systemPrompt: c.systemPrompt,
                maxChatHistory: c.maxChatHistory, enableStreaming: c.enableStreaming, enhancedPrompt: session.enhancedPrompt,
                enableMemory: c.enableMemory, enableMemoryWrite: c.enableMemoryWrite, enableMemoryActiveRetrieval: c.enableMemoryActiveRetrieval,
                includeSystemTime: c.includeSystemTimeInPrompt, systemTimeInjectionPosition: .init(rawValue: c.systemTimeInjectionPosition) ?? .front,
                enablePeriodicTimeLandmark: c.enablePeriodicTimeLandmark, periodicTimeLandmarkIntervalMinutes: c.periodicTimeLandmarkIntervalMinutes,
                enableResponseSpeedMetrics: c.enableResponseSpeedMetrics)
        }
        await generateRemainingGroupSpeakers(session: session, token: token, configuration: configuration)
    }

    func generateRemainingGroupSpeakers(session: ChatSession, token: UUID, configuration c: ConversationRunRequestConfiguration,
                                        after first: ChatMessage? = nil) async {
        var previous = first
        let model = (c.modelIdentifier ?? session.preferredModelIdentifier).flatMap { id in
            activatedConversationModels.first { $0.id == id }
        } ?? selectedModelSubject.value
        while !Task.isCancelled, let id = roleplayGroupTurns.next(token, session: session.id) {
            await Persistence.flushPendingMessageWritesForSyncSnapshotAsync()
            guard roleplayGroupTurns.owns(token, session: session.id) else { return }
            guard let card = roleplayStore.character(id: id) else { continue }
            var message = ChatMessage(role: .assistant, content: "", requestedAt: Date(),
                                      roleplayCharacterID: id, roleplayCharacterNameSnapshot: card.name)
            let historyBeforeSpeaker = messagesSnapshot(for: session.id)
            // 自动重试可能更换版本和占位 ID，以当前可见分支定位后续角色，避免把答案写进旧版本。
            let anchor = previous?.responseGroupID.flatMap { group in
                ChatResponseAttemptSupport.visibleMessages(from: historyBeforeSpeaker).last { $0.responseGroupID == group && $0.role != .user }
            }
            if let anchor { applyResponseAttemptMetadata(responseAttemptMetadata(from: anchor), to: &message) }
            do {
                try await upsertConversationMessage(message, to: session.id, afterMessageID: anchor?.id)
            } catch {
                addErrorMessage(error.localizedDescription, sessionID: session.id)
                emitSessionRequestStatus(.error, sessionID: session.id)
                return
            }
            guard !Task.isCancelled, roleplayGroupTurns.owns(token, session: session.id) else {
                await removeMessage(withID: message.id, in: session.id)
                return
            }
            let history = messagesSnapshot(for: session.id)
            guard let index = history.firstIndex(where: { $0.id == message.id }) else { return }
            await startRequestWithPresetMessages(messages: Array(history[...index]), loadingMessageID: message.id,
                currentSession: session, runnableModel: model, userMessage: nil, aiTemperature: c.temperature,
                aiTopP: c.topP, systemPrompt: c.systemPrompt, maxChatHistory: c.maxChatHistory,
                enableStreaming: c.enableStreaming, enhancedPrompt: c.enhancedPrompt, enableMemory: c.enableMemory,
                enableMemoryWrite: c.enableMemoryWrite, enableMemoryActiveRetrieval: c.enableMemoryActiveRetrieval,
                includeSystemTime: c.includeSystemTime, systemTimeInjectionPosition: c.systemTimeInjectionPosition,
                enablePeriodicTimeLandmark: c.enablePeriodicTimeLandmark, periodicTimeLandmarkIntervalMinutes: c.periodicTimeLandmarkIntervalMinutes,
                enableResponseSpeedMetrics: c.enableResponseSpeedMetrics, currentAudioAttachment: nil, currentImageAttachments: [], currentFileAttachments: [],
                groupRound: token)
            previous = message
        }
    }

    public func startRoleplayAutoMode(sessionID: UUID) async {
        guard await MainActor.run(body: { AppLockManager.shared.state != .locked }),
              currentSessionSubject.value?.id == sessionID, let binding = roleplayStore.binding(sessionID: sessionID),
              binding.isGroupChat, !binding.characterIDs.allSatisfy(binding.groupSettings.disabledCharacterIDs.contains) else { return }
        roleplayGroupTurns.setAuto(sessionID) { [weak self] in
            while !Task.isCancelled {
                guard let binding = self?.roleplayStore.binding(sessionID: sessionID), binding.isGroupChat,
                      !binding.characterIDs.allSatisfy(binding.groupSettings.disabledCharacterIDs.contains) else { break }
                let delay = binding.groupSettings.autoModeDelaySeconds
                do { try await Task.sleep(for: .seconds(min(999, max(1, delay)))) } catch { return }
                guard let self, self.currentSessionSubject.value?.id == sessionID,
                      await MainActor.run(body: { AppLockManager.shared.state != .locked }), !Task.isCancelled else { break }
                await self.continueRoleplayGroup(sessionID: sessionID)
            }
            self?.roleplayGroupTurns.finishAutoTask(sessionID)
        }
    }

    public func stopRoleplayAutoMode(sessionID: UUID) {
        guard roleplayGroupTurns.states.value[sessionID]?.autoModeEnabled == true else { return }
        roleplayGroupTurns.setAuto(sessionID, operation: nil)
        if roleplayGroupTurns.states.value[sessionID]?.isGenerating == true {
            let messageID = loadingMessageID(for: sessionID)
            roleplayGroupTurns.finish(sessionID)
            if let messageID {
                Task { [weak self] in await self?.cancelRequestIfGenerating(messageID: messageID, in: sessionID) }
            }
        }
    }
}
