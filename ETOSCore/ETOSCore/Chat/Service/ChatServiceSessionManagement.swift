// ============================================================================
// ChatServiceSessionManagement.swift
// ============================================================================
// ETOS LLM Studio
//
// 负责 ChatService 的会话创建、删除、分支、文件夹管理与当前会话切换。
// ============================================================================

import Foundation
import Combine
import os.log

public enum TemporaryChatMemoryMode: Equatable, Sendable {
    case enabled
    case isolated

    public var isMemoryEnabled: Bool {
        self == .enabled
    }

    var toggled: TemporaryChatMemoryMode {
        self == .enabled ? .isolated : .enabled
    }
}

public enum TemporaryChatTapOutcome: Equatable, Sendable {
    case enabled(TemporaryChatMemoryMode)
    case memoryModeChanged(TemporaryChatMemoryMode)
    case disabled
    case unavailable
}

struct TemporaryChatRuntimeState {
    var memoryMode: TemporaryChatMemoryMode
    let enabledAt: Date
    var didSwitchMemoryMode: Bool
}

public extension Notification.Name {
    static let temporaryChatStateDidChange = Notification.Name("com.ETOS.temporaryChat.stateDidChange")
}

public enum TemporaryChatToggleAvailability {
    public static let memoryModeSwitchInterval: TimeInterval = 2

    /// 已开启的临时对话始终允许关闭；新的临时对话只能在对话开始前开启。
    public static func isAvailable(
        isTemporaryChatEnabled: Bool,
        hasConversationStarted: Bool
    ) -> Bool {
        isTemporaryChatEnabled || !hasConversationStarted
    }
}

extension ChatService {
    // MARK: - 公开方法 (会话管理)

    public func isTemporaryChatEnabled(for sessionID: UUID?) -> Bool {
        guard let sessionID else { return false }
        ephemeralSessionLock.lock()
        defer { ephemeralSessionLock.unlock() }
        return ephemeralSessionStates[sessionID] != nil
    }

    public func temporaryChatMemoryMode(for sessionID: UUID?) -> TemporaryChatMemoryMode? {
        guard let sessionID else { return nil }
        ephemeralSessionLock.lock()
        defer { ephemeralSessionLock.unlock() }
        return ephemeralSessionStates[sessionID]?.memoryMode
    }

    public func isTemporaryChatMemoryIsolated(for sessionID: UUID?) -> Bool {
        temporaryChatMemoryMode(for: sessionID) == .isolated
    }

    public func temporaryChatMessageCount(for sessionID: UUID) -> Int? {
        guard isTemporaryChatEnabled(for: sessionID) else { return nil }
        return runtimeMessagesSnapshot(for: sessionID)?.count ?? 0
    }

    /// 切换到唯一的运行期临时会话；其消息在关闭临时模式前不会写入会话数据库。
    public func enableTemporaryChat(
        memoryMode: TemporaryChatMemoryMode = .enabled,
        now: Date = Date()
    ) {
        createNewSession()
        guard let sessionID = currentSessionSubject.value?.id else { return }
        ephemeralSessionLock.lock()
        ephemeralSessionStates[sessionID] = TemporaryChatRuntimeState(
            memoryMode: memoryMode,
            enabledAt: now,
            didSwitchMemoryMode: false
        )
        ephemeralSessionLock.unlock()
        notifyTemporaryChatStateDidChange(sessionID: sessionID)
    }

    /// 首次轻点立即开启；开启后两秒内再次轻点切换记忆模式，之后再点关闭。
    public func performTemporaryChatTap(
        preferredMemoryMode: TemporaryChatMemoryMode,
        canEnable: Bool,
        now: Date = Date()
    ) -> TemporaryChatTapOutcome {
        if let sessionID = currentSessionSubject.value?.id {
            ephemeralSessionLock.lock()
            let state = ephemeralSessionStates[sessionID]
            ephemeralSessionLock.unlock()

            if var state {
                let elapsed = now.timeIntervalSince(state.enabledAt)
                if !state.didSwitchMemoryMode,
                   elapsed >= 0,
                   elapsed <= TemporaryChatToggleAvailability.memoryModeSwitchInterval {
                    state.memoryMode = state.memoryMode.toggled
                    state.didSwitchMemoryMode = true
                    ephemeralSessionLock.lock()
                    ephemeralSessionStates[sessionID] = state
                    ephemeralSessionLock.unlock()
                    notifyTemporaryChatStateDidChange(sessionID: sessionID)
                    return .memoryModeChanged(state.memoryMode)
                }

                _ = saveCurrentTemporaryChat()
                return .disabled
            }
        }

        guard canEnable else { return .unavailable }
        enableTemporaryChat(memoryMode: preferredMemoryMode, now: now)
        return .enabled(preferredMemoryMode)
    }

    /// 将当前临时对话转为正式会话，并一次性写入完整消息快照。
    @discardableResult
    public func saveCurrentTemporaryChat() -> Bool {
        guard CloudOverwriteAccess.shared.admitMutation() else { return false }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        guard var currentSession = currentSessionSubject.value,
              isTemporaryChatEnabled(for: currentSession.id) else {
            return false
        }

        ephemeralSessionLock.lock()
        ephemeralSessionStates.removeValue(forKey: currentSession.id)
        ephemeralSessionLock.unlock()
        notifyTemporaryChatStateDidChange(sessionID: currentSession.id)

        let messages = messagesSnapshot(for: currentSession.id)
        guard !messages.isEmpty else {
            logger.info("已关闭空白临时对话，未创建会话记录。")
            return true
        }

        if currentSession.isTemporary {
            currentSession.isTemporary = false
            if currentSession.name == NSLocalizedString("新的对话", comment: "Default new chat session name"),
               let firstUserMessage = messages.first(where: {
                   $0.role == .user && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
               }) {
                currentSession.name = String(firstUserMessage.content.prefix(20))
            }
        }

        currentSessionSubject.send(currentSession)
        var updatedSessions = chatSessionsSubject.value
        if let index = updatedSessions.firstIndex(where: { $0.id == currentSession.id }) {
            updatedSessions[index] = currentSession
        }
        chatSessionsSubject.send(updatedSessions)
        persistMessages(messages, for: currentSession.id)
        Persistence.saveChatSessions(updatedSessions, removingUnlisted: false)
        persistLastActiveSessionIDIfNeeded(currentSession)
        logger.info("临时对话已落盘: \(currentSession.id.uuidString)")
        return true
    }

    public func createNewSession() {
        guard CloudOverwriteAccess.shared.admitMutation() else { return }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        let sourceSessionID = currentSessionSubject.value?.id
        var updatedSessions = chatSessionsSubject.value

        // 约束：最多只保留一个临时会话，重复点击“新建对话”时复用现有临时会话。
        let temporarySessions = updatedSessions.filter(\.isTemporary)
        if let reusableTemporary = temporarySessions.first {
            var didMutateList = false

            // 若历史遗留了多个临时会话，清理多余项并删除其会话文件。
            if temporarySessions.count > 1 {
                let removableIDs = Set(temporarySessions.dropFirst().map(\.id))
                for sessionID in removableIDs {
                    Persistence.deleteSessionArtifacts(sessionID: sessionID)
                }
                updatedSessions.removeAll { removableIDs.contains($0.id) }
                didMutateList = true
                logger.info("检测到多个临时会话，已清理多余会话: \(removableIDs.count) 个。")
            }

            // 将唯一临时会话放到顶部，保证列表行为一致。
            if let index = updatedSessions.firstIndex(where: { $0.id == reusableTemporary.id }), index > 0 {
                let temporary = updatedSessions.remove(at: index)
                updatedSessions.insert(temporary, at: 0)
                didMutateList = true
            }

            if didMutateList {
                chatSessionsSubject.send(updatedSessions)
                Persistence.saveChatSessions(updatedSessions, removingUnlisted: false)
            }

            // 始终切换到复用的临时会话，并刷新其消息列表（通常为空）。
            if let target = updatedSessions.first(where: { $0.id == reusableTemporary.id }) {
                inheritLocalAgentMode(from: sourceSessionID, to: target.id)
                if currentSessionSubject.value?.id == target.id {
                    let messages = messagesForSessionActivation(target.id)
                    storeRuntimeMessagesSnapshot(messages, for: target.id)
                    publishMessagesIfCurrentSession(messages, for: target.id)
                } else {
                    setCurrentSession(target)
                }
                logger.info("复用了已有临时会话。")
            }
            return
        }

        let newSession = ChatSession(
            id: UUID(),
            name: NSLocalizedString("新的对话", comment: "Default new chat session name"),
            isTemporary: true
        )
        updatedSessions.insert(newSession, at: 0)
        chatSessionsSubject.send(updatedSessions)
        inheritLocalAgentMode(from: sourceSessionID, to: newSession.id)
        currentSessionSubject.send(newSession)
        storeRuntimeMessagesSnapshot([], for: newSession.id)
        publishMessagesIfCurrentSession([], for: newSession.id)
        logger.info("创建了新的临时会话。")
    }

    /// 创建一个带初始消息的正式会话，并切换到该会话。
    @discardableResult
    public func createSavedSession(
        name: String,
        initialMessages: [ChatMessage] = [],
        systemPrompt: String? = nil,
        topicPrompt: String? = nil,
        enhancedPrompt: String? = nil,
        preferredModelIdentifier: String? = nil,
        lorebookIDs: [UUID] = [],
        memoryContextIsolationEnabled: Bool = false,
        toolContextIsolationEnabled: Bool = false,
        globalSystemPromptIsolationEnabled: Bool = false,
        folderID: UUID? = nil,
        activate: Bool = true
    ) -> ChatSession {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let sessionName = trimmedName.isEmpty
            ? NSLocalizedString("新的对话", comment: "Default new chat session name")
            : trimmedName
        let newSession = ChatSession(
            id: UUID(),
            name: sessionName,
            systemPrompt: systemPrompt,
            topicPrompt: topicPrompt,
            enhancedPrompt: enhancedPrompt,
            preferredModelIdentifier: preferredModelIdentifier,
            lorebookIDs: lorebookIDs,
            memoryContextIsolationEnabled: memoryContextIsolationEnabled,
            toolContextIsolationEnabled: toolContextIsolationEnabled,
            globalSystemPromptIsolationEnabled: globalSystemPromptIsolationEnabled,
            folderID: folderID,
            isTemporary: false
        )

        var updatedSessions = chatSessionsSubject.value
        updatedSessions.insert(newSession, at: 0)
        guard CloudOverwriteAccess.shared.admitMutation() else { return newSession }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        chatSessionsSubject.send(updatedSessions)
        storeRuntimeMessagesSnapshot(initialMessages, for: newSession.id)
        if activate {
            currentSessionSubject.send(newSession)
            publishMessagesIfCurrentSession(initialMessages, for: newSession.id)
        }
        persistMessages(initialMessages, for: newSession.id)
        Persistence.saveChatSessions(updatedSessions, removingUnlisted: false)
        logger.info("创建了正式会话并写入初始消息: \(newSession.name)")
        return newSession
    }

    /// 界面入口等待后台完成；连续删除串行执行，避免多份旧会话列表互相覆盖。
    /// ViewModel 沿用主队列上的 Subject 订阅更新界面。
    public func deleteSessionsAsync(_ sessionsToDelete: [ChatSession]) async {
        guard !sessionsToDelete.isEmpty else { return }
        await withCheckedContinuation { continuation in
            // 同步服务通过固定串行队列桥接；工作项执行完后释放服务引用。
            let deletion = DispatchWorkItem {
                self.deleteSessions(sessionsToDelete)
                continuation.resume()
            }
            sessionDeletionQueue.async(execute: deletion)
        }
    }

    /// 同步入口供已在后台执行的管理操作使用；界面必须使用 deleteSessionsAsync。
    public func deleteSessions(_ sessionsToDelete: [ChatSession]) {
        guard CloudOverwriteAccess.shared.admitMutation() else { return }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        var currentSessions = chatSessionsSubject.value
        let currentModeBeforeDeletion = currentSessionSubject.value.map {
            Persistence.localAgentMode(sessionID: $0.id)
        }
        let currentApprovalModeBeforeDeletion = currentSessionSubject.value.map {
            Persistence.sessionToolApprovalMode(sessionID: $0.id)
        }
        let existingPermanentSessionIDs = Set(currentSessions.filter { !$0.isTemporary }.map(\.id))
        let containedSessionIDs = Set(sessionsToDelete.flatMap { session in
            Persistence.loadEmbeddedSubagentSessionIDs(containerSessionID: session.id)
        })
        let deletingSessionIDs = Set(sessionsToDelete.map(\.id)).union(containedSessionIDs)
        let isClearingAllConversationRecords = !existingPermanentSessionIDs.isEmpty
            && existingPermanentSessionIDs.isSubset(of: deletingSessionIDs)
        var deletedSessionMessages: [ChatMessage] = []
        for session in sessionsToDelete {
            for containedSessionID in Persistence.loadEmbeddedSubagentSessionIDs(containerSessionID: session.id) {
                cancelRequestForSessionDeletion(containedSessionID)
                prepareConversationRuntimeForSessionDeletion(containedSessionID)
                clearRuntimeMessagesSnapshot(for: containedSessionID)
                sessionMessageUpdates.send((containedSessionID, []))
                clearLocalLLMKVCache(for: containedSessionID)
                deletedSessionMessages.append(contentsOf: Persistence.loadMessages(for: containedSessionID))
            }
            cancelRequestForSessionDeletion(session.id)
            prepareConversationRuntimeForSessionDeletion(session.id)
            ephemeralSessionLock.lock()
            let removedTemporaryState = ephemeralSessionStates.removeValue(forKey: session.id)
            ephemeralSessionLock.unlock()
            if removedTemporaryState != nil {
                notifyTemporaryChatStateDidChange(sessionID: session.id)
            }
            clearRuntimeMessagesSnapshot(for: session.id)
            let messages = Persistence.loadMessages(for: session.id)
            deletedSessionMessages.append(contentsOf: messages)

            Persistence.deleteSessionArtifacts(sessionID: session.id)
            sessionMessageUpdates.send((session.id, []))
            periodicTimeLandmarkLastInjectedAtBySessionID.removeValue(forKey: session.id)
            logger.info("删除了会话的数据文件: \(session.name)")
        }
        scheduleStoredAttachmentCleanup(
            for: deletedSessionMessages,
            excludingSessionIDs: deletingSessionIDs
        )
        // 磁盘操作期间可能新建、重命名或重排会话，不能重新发布删除开始时的快照。
        currentSessions = chatSessionsSubject.value
        currentSessions.removeAll { session in deletingSessionIDs.contains(session.id) }
        var newCurrentSession = currentSessionSubject.value
        if let current = newCurrentSession, sessionsToDelete.contains(where: { $0.id == current.id }) {
            if let firstSession = currentSessions.first {
                newCurrentSession = firstSession
            } else {
                let newSession = ChatSession(
                    id: UUID(),
                    name: NSLocalizedString("新的对话", comment: "Default new chat session name"),
                    isTemporary: true
                )
                currentSessions.append(newSession)
                newCurrentSession = newSession
                if let currentModeBeforeDeletion {
                    _ = Persistence.saveLocalAgentMode(
                        currentModeBeforeDeletion,
                        sessionID: newSession.id
                    )
                }
                if let currentApprovalModeBeforeDeletion {
                    _ = Persistence.saveSessionToolApprovalMode(
                        currentApprovalModeBeforeDeletion,
                        sessionID: newSession.id
                    )
                }
            }
        }
        chatSessionsSubject.send(currentSessions)
        if newCurrentSession?.id != currentSessionSubject.value?.id {
            setCurrentSession(newCurrentSession)
        }
        Persistence.saveChatSessions(currentSessions)
        logger.info("删除后已保存会话列表。")
        if isClearingAllConversationRecords {
            scheduleAchievementUnlockIfNeeded(.memoryPurge)
        }
    }

    private func notifyTemporaryChatStateDidChange(sessionID: UUID) {
        NotificationCenter.default.post(
            name: .temporaryChatStateDidChange,
            object: self,
            userInfo: ["sessionID": sessionID]
        )
    }

    @discardableResult
    public func branchSession(from sourceSession: ChatSession, copyMessages: Bool) -> ChatSession {
        guard CloudOverwriteAccess.shared.admitMutation() else { return sourceSession }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        let newSession = ChatSession(
            id: UUID(),
            name: String(
                format: NSLocalizedString("分支: %@", comment: "Branched chat session name"),
                sourceSession.name
            ),
            systemPrompt: sourceSession.systemPrompt,
            topicPrompt: sourceSession.topicPrompt,
            enhancedPrompt: sourceSession.enhancedPrompt,
            preferredModelIdentifier: sourceSession.preferredModelIdentifier,
            lorebookIDs: sourceSession.lorebookIDs,
            tagIDs: sourceSession.tagIDs,
            memoryContextIsolationEnabled: sourceSession.memoryContextIsolationEnabled,
            toolContextIsolationEnabled: sourceSession.toolContextIsolationEnabled,
            globalSystemPromptIsolationEnabled: sourceSession.globalSystemPromptIsolationEnabled,
            folderID: sourceSession.folderID,
            isTemporary: false
        )
        logger.info("创建了分支会话: \(newSession.name)")
        if copyMessages {
            var sourceMessages = messagesSnapshot(for: sourceSession.id)
            if !sourceMessages.isEmpty {
                for i in sourceMessages.indices {
                    if let originalFileName = sourceMessages[i].audioFileName,
                       let audioData = Persistence.loadAudio(fileName: originalFileName) {
                        let ext = (originalFileName as NSString).pathExtension
                        let newFileName = "\(UUID().uuidString).\(ext)"
                        if Persistence.saveAudio(audioData, fileName: newFileName) != nil {
                            sourceMessages[i].audioFileName = newFileName
                            logger.info("  - 复制了音频文件: \(originalFileName) -> \(newFileName)")
                        }
                    }
                    if let originalFileNames = sourceMessages[i].fileFileNames, !originalFileNames.isEmpty {
                        sourceMessages[i].fileFileNames = originalFileNames
                        logger.info("  - 复用了 \(originalFileNames.count) 个文件附件引用。")
                    }
                }
                persistMessages(sourceMessages, for: newSession.id)
                logger.info("  - 复制了 \(sourceMessages.count) 条消息到新会话。")
            }
        }
        var updatedSessions = chatSessionsSubject.value
        updatedSessions.insert(newSession, at: 0)
        chatSessionsSubject.send(updatedSessions)
        inheritLocalAgentMode(from: sourceSession.id, to: newSession.id)
        setCurrentSession(newSession)
        Persistence.saveChatSessions(updatedSessions, removingUnlisted: false)
        logger.info("保存了会话列表。")
        return newSession
    }

    /// 从指定消息处创建分支会话
    /// - Parameters:
    ///   - sourceSession: 源会话
    ///   - upToMessage: 包含此消息及之前的所有消息
    ///   - copyPrompts: 是否复制会话系统提示词、话题提示词和增强提示词
    /// - Returns: 新创建的分支会话
    @discardableResult
    public func branchSessionFromMessage(from sourceSession: ChatSession, upToMessage: ChatMessage, copyPrompts: Bool) -> ChatSession {
        guard CloudOverwriteAccess.shared.admitMutation() else { return sourceSession }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        let newSession = ChatSession(
            id: UUID(),
            name: String(
                format: NSLocalizedString("分支: %@", comment: "Branched chat session name"),
                sourceSession.name
            ),
            systemPrompt: copyPrompts ? sourceSession.systemPrompt : nil,
            topicPrompt: copyPrompts ? sourceSession.topicPrompt : nil,
            enhancedPrompt: copyPrompts ? sourceSession.enhancedPrompt : nil,
            preferredModelIdentifier: sourceSession.preferredModelIdentifier,
            lorebookIDs: sourceSession.lorebookIDs,
            tagIDs: sourceSession.tagIDs,
            memoryContextIsolationEnabled: sourceSession.memoryContextIsolationEnabled,
            toolContextIsolationEnabled: sourceSession.toolContextIsolationEnabled,
            globalSystemPromptIsolationEnabled: sourceSession.globalSystemPromptIsolationEnabled,
            folderID: sourceSession.folderID,
            isTemporary: false
        )
        logger.info("从消息处创建分支会话: \(newSession.name)\(copyPrompts ? "（包含提示词）": "（不含提示词）")")

        let sourceMessages = ChatResponseAttemptSupport.visibleMessages(from: messagesSnapshot(for: sourceSession.id))
        if let messageIndex = sourceMessages.firstIndex(where: { $0.id == upToMessage.id }) {
            var messagesToCopy = Array(sourceMessages[0...messageIndex])

            for i in messagesToCopy.indices {
                if let originalFileName = messagesToCopy[i].audioFileName,
                   let audioData = Persistence.loadAudio(fileName: originalFileName) {
                    let ext = (originalFileName as NSString).pathExtension
                    let newFileName = "\(UUID().uuidString).\(ext)"
                    if Persistence.saveAudio(audioData, fileName: newFileName) != nil {
                        messagesToCopy[i].audioFileName = newFileName
                        logger.info("  - 复制了音频文件: \(originalFileName) -> \(newFileName)")
                    }
                }

                if let originalImageFileNames = messagesToCopy[i].imageFileNames, !originalImageFileNames.isEmpty {
                    var newImageFileNames: [String] = []
                    var copiedImageNamesByOriginal: [String: String] = [:]
                    for originalImageFileName in originalImageFileNames {
                        if let imageData = Persistence.loadImage(fileName: originalImageFileName) {
                            let ext = (originalImageFileName as NSString).pathExtension
                            let newImageFileName = "\(UUID().uuidString).\(ext)"
                            if Persistence.saveImage(imageData, fileName: newImageFileName) != nil {
                                newImageFileNames.append(newImageFileName)
                                copiedImageNamesByOriginal[originalImageFileName] = newImageFileName
                                logger.info("  - 复制了图片文件: \(originalImageFileName) -> \(newImageFileName)")
                            }
                        }
                    }
                    if !newImageFileNames.isEmpty {
                        messagesToCopy[i].imageFileNames = newImageFileNames
                        let excludedNames = (messagesToCopy[i].modelExcludedImageFileNames ?? [])
                            .compactMap { copiedImageNamesByOriginal[$0] }
                        messagesToCopy[i].modelExcludedImageFileNames = excludedNames.isEmpty ? nil : excludedNames
                    }
                }

                if let originalFileNames = messagesToCopy[i].fileFileNames, !originalFileNames.isEmpty {
                    messagesToCopy[i].fileFileNames = originalFileNames
                    logger.info("  - 复用了 \(originalFileNames.count) 个文件附件引用。")
                }
            }

            persistMessages(messagesToCopy, for: newSession.id)
            logger.info("  - 复制了 \(messagesToCopy.count) 条消息到新会话（截止到指定消息）。")
        } else {
            logger.warning("  - 未找到指定的消息，创建空分支会话。")
        }

        var updatedSessions = chatSessionsSubject.value
        updatedSessions.insert(newSession, at: 0)
        chatSessionsSubject.send(updatedSessions)
        inheritLocalAgentMode(from: sourceSession.id, to: newSession.id)
        setCurrentSession(newSession)
        Persistence.saveChatSessions(updatedSessions, removingUnlisted: false)
        logger.info("保存了会话列表。")
        return newSession
    }

    /// 新会话只在创建时复制一次来源模式；后续切换始终读取各自的会话记录。
    private func inheritLocalAgentMode(from sourceSessionID: UUID?, to targetSessionID: UUID) {
        guard let sourceSessionID, sourceSessionID != targetSessionID else { return }
        _ = Persistence.saveLocalAgentMode(
            Persistence.localAgentMode(sessionID: sourceSessionID),
            sessionID: targetSessionID
        )
        _ = Persistence.saveSessionToolApprovalMode(
            Persistence.sessionToolApprovalMode(sessionID: sourceSessionID),
            sessionID: targetSessionID
        )
    }

    public func deleteLastMessage(for session: ChatSession) {
        guard CloudOverwriteAccess.shared.admitMutation() else { return }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        var messages = Persistence.loadMessages(for: session.id)
        if !messages.isEmpty {
            let lastMessage = messages.removeLast()
            invalidateAttachmentCache(for: lastMessage)
            persistMessages(messages, for: session.id)
            scheduleStoredAttachmentCleanup(
                for: [lastMessage],
                excludingSessionIDs: [session.id],
                retainedMessages: messages
            )
            logger.info("删除了会话的最后一条消息: \(session.name)")
            publishMessagesIfCurrentSession(messages, for: session.id)
        }
    }

    public func deleteMessage(_ message: ChatMessage, targetSessionID: UUID? = nil) {
        guard CloudOverwriteAccess.shared.admitMutation() else { return }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        guard let sessionID = targetSessionID ?? currentSessionSubject.value?.id else { return }
        var messages = messagesSnapshot(for: sessionID)
        guard let messageIndex = messages.firstIndex(where: { $0.id == message.id }) else { return }
        let targetMessage = messages[messageIndex]
        let deletedMessages = [targetMessage]
        for deletedMessage in deletedMessages {
            invalidateAttachmentCache(for: deletedMessage)
        }
        reanchorResponseGroupsAfterDeletingUsers(
            in: &messages,
            deletingMessageIDs: [targetMessage.id]
        )
        messages.remove(at: messageIndex)
        repairSelectedResponseAttempts(in: &messages, affectedBy: deletedMessages)

        persistAndPublishMessages(messages, for: sessionID)
        scheduleStoredAttachmentCleanup(
            for: deletedMessages,
            retainedMessages: messages
        )
        logger.info("已删除消息: \(targetMessage.id.uuidString)")
    }

    /// 删除明确选中的消息，并清理已经合并进所选气泡的隐藏工具结果记录。
    public func deleteMessages(withIDs messageIDs: Set<UUID>) {
        _ = deleteTurnStepMessages(withIDs: messageIDs, targetSessionID: nil)
    }

    /// 删除指定会话中的单个或一组轮次消息，同步清理配对的隐藏工具结果记录。
    @discardableResult
    public func deleteTurnStepMessages(withIDs messageIDs: Set<UUID>, targetSessionID: UUID? = nil) -> Bool {
        guard CloudOverwriteAccess.shared.admitMutation() else { return false }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        guard !messageIDs.isEmpty,
              let sessionID = targetSessionID ?? currentSessionSubject.value?.id else { return false }
        var messages = messagesSnapshot(for: sessionID)
        let resolvedMessageIDs = BatchSelectionSupport.deletionIDs(
            selectedIDs: messageIDs,
            in: messages
        )
        let deletedMessages = messages.filter { resolvedMessageIDs.contains($0.id) }
        guard !deletedMessages.isEmpty else { return false }

        for deletedMessage in deletedMessages {
            invalidateAttachmentCache(for: deletedMessage)
        }
        reanchorResponseGroupsAfterDeletingUsers(
            in: &messages,
            deletingMessageIDs: resolvedMessageIDs
        )
        messages.removeAll { resolvedMessageIDs.contains($0.id) }
        repairSelectedResponseAttempts(in: &messages, affectedBy: deletedMessages)

        persistAndPublishMessages(messages, for: sessionID)
        scheduleStoredAttachmentCleanup(
            for: deletedMessages,
            excludingSessionIDs: [sessionID],
            retainedMessages: messages
        )
        logger.info("已删除选定轮次消息: \(deletedMessages.count) 条。")
        return true
    }

    public func deleteAllVersions(of message: ChatMessage, targetSessionID: UUID? = nil) {
        guard CloudOverwriteAccess.shared.admitMutation() else { return }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        guard let sessionID = targetSessionID ?? currentSessionSubject.value?.id else { return }
        var messages = messagesSnapshot(for: sessionID)
        guard let messageIndex = messages.firstIndex(where: { $0.id == message.id }) else { return }
        let targetMessage = messages[messageIndex]

        // 确认期间其他版本可能已删除；最后一轮也要连同工具结果一起移除。
        if let groupID = targetMessage.responseGroupID
            ?? (messages.contains(where: { $0.responseGroupID == targetMessage.id }) ? targetMessage.id : nil) {
            let deletedMessages = messages.filter { $0.responseGroupID == groupID }
            guard !deletedMessages.isEmpty else { return }
            for deletedMessage in deletedMessages {
                invalidateAttachmentCache(for: deletedMessage)
            }
            messages.removeAll { $0.responseGroupID == groupID }
            if let anchorIndex = messages.firstIndex(where: { $0.id == groupID && $0.role == .user }) {
                messages[anchorIndex].selectedResponseAttemptID = nil
            }

            persistAndPublishMessages(messages, for: sessionID)
            scheduleStoredAttachmentCleanup(
                for: deletedMessages,
                excludingSessionIDs: [sessionID],
                retainedMessages: messages
            )
            logger.info("已删除回复组的所有版本: \(groupID.uuidString)")
            return
        }

        deleteMessage(targetMessage, targetSessionID: sessionID)
    }

    public func updateMessageContent(_ message: ChatMessage, with newContent: String) {
        guard CloudOverwriteAccess.shared.admitMutation() else { return }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        guard let currentSession = currentSessionSubject.value else { return }
        var messages = messagesForSessionSubject.value
        guard let index = messages.firstIndex(where: { $0.id == message.id }) else { return }
        messages[index].content = newContent
        publishMessagesIfCurrentSession(messages, for: currentSession.id)
        persistMessages(messages, for: currentSession.id)
        logger.info("已更新消息内容: \(message.id.uuidString)")
    }

    /// 更新单条消息（包括内容和思考过程）
    public func updateMessage(_ updatedMessage: ChatMessage) {
        guard CloudOverwriteAccess.shared.admitMutation() else { return }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        guard let currentSession = currentSessionSubject.value else { return }
        var messages = messagesForSessionSubject.value
        guard let index = messages.firstIndex(where: { $0.id == updatedMessage.id }) else { return }
        messages.replaceSubrange(
            index...index,
            with: ChatMessageAtomicContentSupport.atomized(updatedMessage)
        )
        publishMessagesIfCurrentSession(messages, for: currentSession.id)
        persistMessages(messages, for: currentSession.id)
        logger.info("已更新消息: \(updatedMessage.id.uuidString)")
    }

    /// 更新整个消息列表（用于版本管理等批量操作）
    public func updateMessages(_ messages: [ChatMessage], for sessionID: UUID) {
        guard CloudOverwriteAccess.shared.admitMutation() else { return }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        persistAndPublishMessages(messages, for: sessionID)
        logger.info("已更新会话消息列表: \(sessionID.uuidString)")
    }

    /// 桌面历史操作显式指定来源；回复尝试切换整条工具链，旧格式仍切换正文版本。
    @discardableResult
    public func selectMessageVersion(at index: Int, of original: ChatMessage, sessionID: UUID) -> Bool {
        guard CloudOverwriteAccess.shared.admitMutation() else { return false }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        guard !hasActiveRequestContext(for: sessionID), conversationSession(withID: sessionID) != nil else { return false }
        let source = messagesSnapshot(for: sessionID)
        guard let position = source.firstIndex(where: { $0.id == original.id }), source[position] == original else { return false }
        let updated: [ChatMessage]
        if let info = ChatResponseAttemptSupport.versionInfo(for: original, in: source) {
            let attempts = ChatResponseAttemptSupport.orderedAttemptIDs(for: info.responseGroupID, in: source)
            guard attempts.indices.contains(index) else { return false }
            updated = ChatResponseAttemptSupport.selectAttempt(attemptID: attempts[index], groupID: info.responseGroupID, in: source)
        } else {
            guard original.getAllVersions().indices.contains(index) else { return false }
            var messages = source
            messages[position].switchToVersion(index)
            updated = messages
        }
        updateMessages(updated, for: sessionID)
        return true
    }

    public func updateSession(_ session: ChatSession) {
        guard CloudOverwriteAccess.shared.admitMutation() else { return }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        var session = session
        if isTemporaryChatEnabled(for: session.id) {
            // 编辑标题、提示词等元数据不能隐式关闭临时模式；只有显式保存才允许落盘。
            session.isTemporary = true
        } else {
            guard !session.isTemporary else { return }
        }
        var currentSessions = chatSessionsSubject.value
        if let index = currentSessions.firstIndex(where: { $0.id == session.id }) {
            currentSessions[index] = session
            chatSessionsSubject.send(currentSessions)

            // 关键修复：如果被修改的是当前会话，则必须同步更新 currentSessionSubject
            if currentSessionSubject.value?.id == session.id {
                currentSessionSubject.send(session)
                logger.info("  - 同步更新了当前活动会话的状态。")
            }

            Persistence.saveChatSessions(currentSessions, removingUnlisted: false)
            logger.info("更新了会话详情: \(session.name)")
        }
    }

    public func forceSaveSessions() {
        guard CloudOverwriteAccess.shared.admitMutation() else { return }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        let sessions = chatSessionsSubject.value
        Persistence.saveChatSessions(sessions, removingUnlisted: false)
        logger.info("已强制保存所有会话。")
    }

    /// 一次发送的最后一条 user 消息是回复组锚点。删除它时，将版本组迁移到同次输入中剩余的最后一条消息。
    private func reanchorResponseGroupsAfterDeletingUsers(
        in messages: inout [ChatMessage],
        deletingMessageIDs: Set<UUID>
    ) {
        let visibleMessages = ChatResponseAttemptSupport.visibleMessages(from: messages)
        for turn in ChatConversationTurnSupport.turns(in: visibleMessages) {
            guard let userRange = turn.userRange else { continue }
            let oldAnchorID = visibleMessages[userRange.index(before: userRange.endIndex)].id
            guard deletingMessageIDs.contains(oldAnchorID),
                  let newAnchorID = visibleMessages[userRange]
                    .reversed()
                    .first(where: { !deletingMessageIDs.contains($0.id) })?
                    .id else {
                continue
            }

            let selectedAttemptID = ChatResponseAttemptSupport.selectedAttemptID(
                for: oldAnchorID,
                in: messages
            )
            for index in messages.indices {
                if messages[index].responseGroupID == oldAnchorID {
                    messages[index].responseGroupID = newAnchorID
                }
                if messages[index].id == newAnchorID {
                    messages[index].selectedResponseAttemptID = selectedAttemptID
                }
            }
        }
    }

    func scheduleStoredAttachmentCleanup(
        for messages: [ChatMessage],
        excludingSessionIDs: Set<UUID> = [],
        retainedMessages: [ChatMessage] = []
    ) {
        Task.detached(priority: .utility) {
            // 会话保存可能仍在消息写队列中，必须用提交后的引用决定能否删除共享附件。
            await Persistence.flushPendingMessageWritesForSyncSnapshotAsync()
            Persistence.deleteStoredAttachmentsIfUnreferenced(
                for: messages,
                excludingSessionIDs: excludingSessionIDs,
                retainedMessages: retainedMessages
            )
        }
    }

    private func repairSelectedResponseAttempts(in messages: inout [ChatMessage], affectedBy deletedMessages: [ChatMessage]) {
        let affectedGroupIDs = Set(deletedMessages.compactMap(\.responseGroupID))
        guard !affectedGroupIDs.isEmpty else { return }

        for groupID in affectedGroupIDs {
            guard let anchorIndex = messages.firstIndex(where: { $0.id == groupID && $0.role == .user }),
                  let selectedAttemptID = messages[anchorIndex].selectedResponseAttemptID else {
                continue
            }
            guard !responseAttemptHasDisplaySegment(groupID: groupID, attemptID: selectedAttemptID, in: messages) else {
                continue
            }

            let replacementAttemptID = ChatResponseAttemptSupport
                .orderedAttemptIDs(for: groupID, in: messages)
                .reversed()
                .first { responseAttemptHasDisplaySegment(groupID: groupID, attemptID: $0, in: messages) }
            messages[anchorIndex].selectedResponseAttemptID = replacementAttemptID
        }
    }

    private func responseAttemptHasDisplaySegment(groupID: UUID, attemptID: UUID, in messages: [ChatMessage]) -> Bool {
        messages.contains {
            $0.responseGroupID == groupID
                && $0.responseAttemptID == attemptID
                && ($0.role == .assistant || $0.role == .error)
        }
    }
}
