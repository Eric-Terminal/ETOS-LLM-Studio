// ============================================================================
// ChatServiceSessionFolderManagement.swift
// ============================================================================
// ETOS LLM Studio
//
// ChatService 的会话文件夹管理与当前会话刷新逻辑。
// ============================================================================

import Foundation
import Combine
import os.log

extension ChatService {
    // MARK: - 会话文件夹管理

    public func createSessionFolder(name: String, parentID: UUID? = nil) -> SessionFolder? {
        guard CloudOverwriteAccess.shared.admitMutation() else { return nil }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return nil }

        var folders = sessionFoldersSubject.value
        if let parentID, !folders.contains(where: { $0.id == parentID }) {
            return nil
        }

        let folder = SessionFolder(name: trimmedName, parentID: parentID, updatedAt: Date())
        folders.append(folder)
        sessionFoldersSubject.send(folders)
        Persistence.saveSessionFolders(folders)
        logger.info("已创建会话文件夹: \(trimmedName)")
        return folder
    }

    public func renameSessionFolder(folderID: UUID, newName: String) {
        guard CloudOverwriteAccess.shared.admitMutation() else { return }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        let trimmedName = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return }

        var folders = sessionFoldersSubject.value
        guard let index = folders.firstIndex(where: { $0.id == folderID }) else { return }
        guard folders[index].name != trimmedName else { return }
        folders[index].name = trimmedName
        folders[index].updatedAt = Date()
        sessionFoldersSubject.send(folders)
        Persistence.saveSessionFolders(folders)
        logger.info("已重命名会话文件夹: \(trimmedName)")
    }

    public func deleteSessionFolder(folderID: UUID) {
        guard CloudOverwriteAccess.shared.admitMutation() else { return }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        let folders = sessionFoldersSubject.value
        guard folders.contains(where: { $0.id == folderID }) else { return }

        let removedIDs = collectSessionFolderDescendantIDs(rootID: folderID, folders: folders)
        let retainedFolders = folders.filter { !removedIDs.contains($0.id) }
        sessionFoldersSubject.send(retainedFolders)
        Persistence.saveSessionFolders(retainedFolders)

        var sessions = chatSessionsSubject.value
        var didUpdateSessions = false
        for index in sessions.indices {
            guard let assignedFolderID = sessions[index].folderID else { continue }
            guard removedIDs.contains(assignedFolderID) else { continue }
            sessions[index].folderID = nil
            didUpdateSessions = true
        }

        if didUpdateSessions {
            chatSessionsSubject.send(sessions)
            if let current = currentSessionSubject.value,
               let updatedCurrent = sessions.first(where: { $0.id == current.id }),
               updatedCurrent != current {
                currentSessionSubject.send(updatedCurrent)
            }
            Persistence.saveChatSessions(sessions, removingUnlisted: false)
        }

        logger.info("已删除会话文件夹及子目录，共 \(removedIDs.count) 个。")
    }

    public func moveSessionFolder(folderID: UUID, toParentID parentID: UUID?) {
        guard CloudOverwriteAccess.shared.admitMutation() else { return }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        var folders = sessionFoldersSubject.value
        guard let folderIndex = folders.firstIndex(where: { $0.id == folderID }) else { return }
        guard folders[folderIndex].parentID != parentID else { return }

        if let parentID {
            guard folders.contains(where: { $0.id == parentID }) else { return }
            let descendantIDs = collectSessionFolderDescendantIDs(rootID: folderID, folders: folders)
            guard !descendantIDs.contains(parentID) else { return }
        }

        folders[folderIndex].parentID = parentID
        folders[folderIndex].updatedAt = Date()
        sessionFoldersSubject.send(folders)
        Persistence.saveSessionFolders(folders)
        logger.info("已移动会话文件夹。")
    }

    public func moveSessionFolder(_ folder: SessionFolder, toParentID parentID: UUID?) {
        moveSessionFolder(folderID: folder.id, toParentID: parentID)
    }

    public func moveSession(sessionID: UUID, toFolderID folderID: UUID?) {
        guard CloudOverwriteAccess.shared.admitMutation() else { return }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        var sessions = chatSessionsSubject.value
        guard let sessionIndex = sessions.firstIndex(where: { $0.id == sessionID }) else { return }

        if let folderID,
           !sessionFoldersSubject.value.contains(where: { $0.id == folderID }) {
            return
        }
        guard sessions[sessionIndex].folderID != folderID else { return }
        sessions[sessionIndex].folderID = folderID
        chatSessionsSubject.send(sessions)

        if let current = currentSessionSubject.value, current.id == sessionID {
            currentSessionSubject.send(sessions[sessionIndex])
        }

        Persistence.saveChatSessions(sessions, removingUnlisted: false)
        logger.info("已移动会话到文件夹。")
    }

    public func moveSession(_ session: ChatSession, toFolderID folderID: UUID?) {
        moveSession(sessionID: session.id, toFolderID: folderID)
    }

    public func reloadCurrentSessionMessagesFromPersistence() {
        guard let currentSession = currentSessionSubject.value else { return }
        Persistence.flushPendingMessageWritesForSyncSnapshot()
        let reloadedMessages = Persistence.loadMessages(for: currentSession.id)
        storeRuntimeMessagesSnapshot(reloadedMessages, for: currentSession.id)
        publishMessagesIfCurrentSession(reloadedMessages, for: currentSession.id)
        logger.info("已从持久化层刷新当前会话消息: \(currentSession.id.uuidString)")
    }

    public func reloadSessionStateFromPersistenceAfterMigration() {
        let persistedSessions = Persistence.loadChatSessions()
        let persistedFolders = Persistence.loadSessionFolders()
        let persistedTags = Persistence.loadSessionTags()
        let existingTemporary = chatSessionsSubject.value.first(where: \.isTemporary)
            ?? ChatSession(
                id: UUID(),
                name: NSLocalizedString("新的对话", comment: "Default new chat session name"),
                isTemporary: true
            )

        var mergedSessions = persistedSessions
        mergedSessions.insert(existingTemporary, at: 0)

        let previousCurrentSessionID = currentSessionSubject.value?.id
        let resolvedCurrentSession = mergedSessions.first(where: { $0.id == previousCurrentSessionID })
            ?? persistedSessions.first
            ?? existingTemporary
        if previousCurrentSessionID != resolvedCurrentSession.id {
            clearLocalLLMKVCache(for: previousCurrentSessionID)
        }

        chatSessionsSubject.send(mergedSessions)
        sessionFoldersSubject.send(persistedFolders)
        sessionTagsSubject.send(persistedTags)
        currentSessionSubject.send(resolvedCurrentSession)

        let resolvedMessages = resolvedCurrentSession.isTemporary
            ? []
            : Persistence.loadMessages(for: resolvedCurrentSession.id)
        storeRuntimeMessagesSnapshot(resolvedMessages, for: resolvedCurrentSession.id)
        publishMessagesIfCurrentSession(resolvedMessages, for: resolvedCurrentSession.id)

        logger.info("JSON→SQLite 迁移后已刷新会话状态: sessions=\(persistedSessions.count), folders=\(persistedFolders.count), tags=\(persistedTags.count)")
    }

    public func setCurrentSession(_ session: ChatSession?) {
        sessionSelectionLock.withLock {
            sessionSelectionToken = UUID()
            applyCurrentSession(session)
        }
    }

    func applyCurrentSession(_ session: ChatSession?, preparedMessages: [ChatMessage]? = nil) {
        let currentSession = currentSessionSubject.value
        if currentSession == session { return }

        if let session, session.id == currentSession?.id {
            currentSessionSubject.send(session)

            var sessions = chatSessionsSubject.value
            if let index = sessions.firstIndex(where: { $0.id == session.id }) {
                sessions[index] = session
                chatSessionsSubject.send(sessions)
                Persistence.saveChatSessions(sessions, removingUnlisted: false)
            }

            logger.info("已更新当前会话元数据: \(session.name)")
            return
        }

        clearLocalLLMKVCache(for: currentSession?.id)
        currentSessionSubject.send(session)
        let messages = preparedMessages ?? session.map { messagesForSessionActivation($0.id) } ?? []
        if let session {
            storeRuntimeMessagesSnapshot(messages, for: session.id)
        }
        publishMessagesIfCurrentSession(messages, for: session?.id)
        logger.info("已切换到会话: \(session?.name ?? "无")")
    }

    func clearLocalLLMKVCache(for sessionID: UUID?) {
        guard let sessionID else { return }
        Task.detached(priority: .utility) {
            LocalLLMEngine.shared.clearKVCache(for: sessionID.uuidString)
        }
    }

    @MainActor
    func promoteSessionToTopIfNeeded(sessionID: UUID) async {
        guard let index = chatSessionsSubject.value.firstIndex(where: { $0.id == sessionID }), index > 0 else { return }
        let database = await Persistence.resolveSessionOrderingDatabase()
        // 解析存储期间可能切会话、编辑或删除；只重排当前列表，不回放 await 前的快照。
        var sessions = chatSessionsSubject.value
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }), index > 0 else { return }
        let session = sessions.remove(at: index)
        sessions.insert(session, at: 0)
        guard let database else {
            // 发送已完成 GRDB 追加；解析间锁库或替换时仍更新内存，不改写另一份 JSON 存储。
            chatSessionsSubject.send(sessions)
            logger.error("会话排序未保存：聊天数据库不可用。")
            return
        }
        await withCheckedContinuation { continuation in
            Persistence.enqueueChatSessionPromotion(sessionID, database: database) {
                continuation.resume()
            }
            // 登记写入后才发布，后续管理操作看到的列表与 writer 中的先后次序一致。
            chatSessionsSubject.send(sessions)
        }
        logger.info("已将会话移动到列表顶部。")
    }

    private func collectSessionFolderDescendantIDs(rootID: UUID, folders: [SessionFolder]) -> Set<UUID> {
        let childrenByParent = Dictionary(grouping: folders, by: \.parentID)
        var collected: Set<UUID> = [rootID]
        var queue: [UUID] = [rootID]

        while let current = queue.first {
            queue.removeFirst()
            let children = childrenByParent[current] ?? []
            for child in children where collected.insert(child.id).inserted {
                queue.append(child.id)
            }
        }

        return collected
    }
}
