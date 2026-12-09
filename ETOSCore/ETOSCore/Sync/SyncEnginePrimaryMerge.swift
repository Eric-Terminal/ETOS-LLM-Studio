// ============================================================================
// SyncEnginePrimaryMerge.swift
// ============================================================================
// ETOS LLM Studio
//
// 本文件承载同步导入时的 Provider、会话与背景文件顶层合并入口。
// ============================================================================

import Foundation
import Combine

extension SyncEngine {
    // MARK: - Providers

    static func mergeProviders(
        _ incoming: [Provider],
        chatService: ChatService
    ) async -> (imported: Int, skipped: Int) {
        guard !incoming.isEmpty else { return (0, 0) }

        let original = ConfigLoader.loadProviders()
        if CloudOverwriteAccess.owner != nil {
            guard ConfigLoader.commitSyncedProviders(original + incoming, replacing: original) else { return (0, incoming.count) }
            await chatService.refreshSyncedProviders()
            return (incoming.count, 0)
        }
        var local = original
        var imported = 0
        var skipped = 0
        var didMutateProviderStore = false

        let localCompaction = compactProvidersByIdentity(local)
        if localCompaction.changed {
            local = localCompaction.providers
            didMutateProviderStore = true
        }

        let incomingProviders = compactProvidersByIdentity(incoming).providers
        var indexByHash = Dictionary(local.indices.map { (computeProviderContentHash(local[$0]), $0) }, uniquingKeysWith: min)
        var indexByID = Dictionary(local.indices.map { (local[$0].id, $0) }, uniquingKeysWith: min)
        var indexByIdentity = Dictionary(local.indices.map { (providerMergeIdentity(local[$0]), $0) }, uniquingKeysWith: min)

        var modelIDs = Set(local.flatMap { $0.models.map(\.id) })

        func replaceProvider(at index: Int, with updated: Provider) {
            modelIDs.formUnion(updated.models.map(\.id))
            indexByHash.removeValue(forKey: computeProviderContentHash(local[index]))
            indexByIdentity.removeValue(forKey: providerMergeIdentity(local[index]))
            local[index] = updated
            indexByHash[computeProviderContentHash(updated)] = index
            indexByIdentity[providerMergeIdentity(updated)] = index
        }

        for provider in incomingProviders {
            let incomingHash = computeProviderContentHash(provider)

            if let exactIndex = indexByHash[incomingHash] {
                let mergedAPIKeys = mergeProviderAPIKeys(local[exactIndex].apiKeys, provider.apiKeys)
                if mergedAPIKeys == local[exactIndex].apiKeys {
                    skipped += 1
                } else {
                    local[exactIndex].apiKeys = mergedAPIKeys
                    imported += 1
                    didMutateProviderStore = true
                }
                continue
            }

            if let candidateIndex = indexByID[provider.id] ?? indexByIdentity[providerMergeIdentity(provider)] {
                switch mergeProviderDeep(local[candidateIndex], with: provider) {
                case .unchanged(let mergedProvider):
                    replaceProvider(at: candidateIndex, with: mergedProvider)
                    skipped += 1
                    continue
                case .merged(let mergedProvider):
                    replaceProvider(at: candidateIndex, with: mergedProvider)
                    imported += 1
                    didMutateProviderStore = true
                    continue
                case .conflict:
                    guard providerMergeIdentity(local[candidateIndex]) == providerMergeIdentity(provider) else {
                        break
                    }
                    let conservativeResult = mergeProviderConservatively(
                        local[candidateIndex],
                        with: provider,
                        preferIncomingModelCapabilityShape: true
                    )
                    if conservativeResult.changed {
                        replaceProvider(at: candidateIndex, with: conservativeResult.provider)
                        imported += 1
                        didMutateProviderStore = true
                    } else {
                        skipped += 1
                    }
                    continue
                }
            }

            let copied = reassignProviderIdentifiersIfNeeded(provider, duplicateID: indexByID[provider.id] != nil, modelIDs: &modelIDs)
            indexByID[copied.id] = local.count
            indexByIdentity[providerMergeIdentity(copied)] = local.count
            indexByHash[computeProviderContentHash(copied)] = local.count
            local.append(copied)
            imported += 1
            didMutateProviderStore = true
        }

        if didMutateProviderStore {
            guard ConfigLoader.commitSyncedProviders(local, replacing: original) else { return (0, incoming.count) }
            for provider in localCompaction.removedProviders { _ = ProviderCredentialStore.shared.deleteAPIKeys(for: provider.id) }
            await chatService.refreshSyncedProviders()
        }

        return (imported, skipped)
    }

    // MARK: - Sessions

    @concurrent static func mergeSessions(
        _ incoming: [SyncedSession],
        chatService: ChatService,
        sourcePlatform: String? = nil,
        loadMessages: @Sendable (UUID) -> [ChatMessage] = { Persistence.loadMessages(for: $0) }
    ) async -> (imported: Int, skipped: Int) {
        guard !incoming.isEmpty else { return (0, 0) }

        await Persistence.flushPendingMessageWritesForSyncSnapshotAsync()
        var messagesBySessionID: [UUID: [ChatMessage]] = [:]
        let initial = CloudOverwriteAccess.owner == nil ? chatService.chatSessionsSubject.value.filter { !$0.isTemporary } : []
        var index = SyncSessionMergeIndex(local: initial, incoming: incoming) {
            messagesForSession($0, cache: &messagesBySessionID, load: loadMessages)
        }
        var additions: [ChatSession] = []
        var originals: [UUID: ChatSession] = [:]
        var updates: [UUID: ChatSession] = [:]
        var imported = 0
        var skipped = 0

        for payload in incoming {
            var session = payload.session
            session.isTemporary = false
            // 同步包可能来自仍保存“正文 + 多附件”复合消息的旧端。
            // 先归一化为当前原子消息结构，避免首次导入落库拆分后，重复同步被误判成新分支。
            let incomingMessages = payload.messages.flatMap(ChatMessageAtomicContentSupport.atomized)

            // 权威覆盖按云端 ID 原样恢复，同名同文的独立会话也必须保留。
            if CloudOverwriteAccess.owner != nil {
                if persistSyncedSession(session, messages: incomingMessages, replacing: nil, expectedMessages: []) {
                    additions.append(session)
                    imported += 1
                } else { skipped += 1 }
                continue
            }
            let incomingHash = computeSessionContentHash(session: session, messages: incomingMessages)
            if index.contains(incomingHash) {
                skipped += 1
                continue
            }

            var messages = incomingMessages
            if let localSession = index.candidate(for: session) {
                let localMessages = messagesForSession(
                    localSession.id,
                    cache: &messagesBySessionID, load: loadMessages
                )

                if chatService.hasActiveRequestContext(for: localSession.id) || shouldForkParallelSession(
                    localMessages: localMessages,
                    incomingMessages: incomingMessages
                ) {
                    session = makeForkedSession(
                        from: session,
                        sourcePlatform: sourcePlatform,
                        existingNames: index.names
                    )
                    messages = cloneMessagesForFork(incomingMessages)
                } else {
                    switch mergeSessionDeep(
                        localSession: localSession,
                        localMessages: localMessages,
                        incomingSession: session,
                        incomingMessages: incomingMessages
                    ) {
                    case .unchanged:
                        skipped += 1
                        continue
                    case .merged((let merged, let mergedMessages)):
                        if persistSyncedSession(merged, messages: mergedMessages, replacing: localSession, expectedMessages: localMessages) {
                            await chatService.publishSyncedMessages(mergedMessages, replacing: localMessages, for: merged.id)
                            if originals[merged.id] == nil { originals[merged.id] = localSession }
                            updates[merged.id] = merged
                            messagesBySessionID[merged.id] = mergedMessages
                            index.record(merged, hash: computeSessionContentHash(session: merged, messages: mergedMessages))
                            imported += 1
                            continue
                        }
                        // 本地时间线在后台计算期间发生变化，两端历史均须保留。
                        session = makeForkedSession(from: session, sourcePlatform: sourcePlatform, existingNames: index.names)
                        messages = cloneMessagesForFork(incomingMessages)
                    case .conflict:
                        session = makeNewSession(from: session)
                        messages = cloneMessagesForFork(incomingMessages)
                    }
                }
            }

            guard persistSyncedSession(session, messages: messages, replacing: nil, expectedMessages: []) else {
                skipped += 1
                continue
            }
            additions.append(session)
            messagesBySessionID[session.id] = messages
            let storedHash = session.name == payload.session.name ? incomingHash : computeSessionContentHash(session: session, messages: messages)
            index.record(session, hash: storedHash)
            imported += 1
        }

        if imported > 0 {
            await MainActor.run { [additions, updates, originals] in
                var sessions = chatService.chatSessionsSubject.value
                for i in sessions.indices {
                    if let updated = updates[sessions[i].id], sessions[i] == originals[sessions[i].id] { sessions[i] = updated }
                }
                let liveIDs = Set(sessions.map(\.id))
                sessions.insert(contentsOf: additions.reversed().filter { !liveIDs.contains($0.id) }.map { updates[$0.id] ?? $0 }, at: 0)
                chatService.chatSessionsSubject.send(sessions)
                if let current = chatService.currentSessionSubject.value {
                    if let updated = updates[current.id], current == originals[current.id] { chatService.currentSessionSubject.send(updated) }
                } else { chatService.currentSessionSubject.send(sessions.first) }
            }
            WatchDatabaseSyncService.markDatabaseChanged(.chat)
            Persistence.postCloudSyncLocalDataDidChange()
        }

        return (imported, skipped)
    }

    // MARK: - 会话事务

    private static func persistSyncedSession(_ session: ChatSession, messages: [ChatMessage],
                                             replacing original: ChatSession?, expectedMessages: [ChatMessage]) -> Bool {
        if let store = Persistence.activeGRDBStore() {
            return (try? store.commitSyncedSession(session, messages: messages, replacing: original, expectedMessages: expectedMessages)) == true
        }
        guard Persistence.allowsLegacyFileFallback else { return false }
        var latest = Persistence.loadChatSessions()
        latest.removeAll { $0.id == session.id }
        latest.insert(session, at: 0)
        Persistence.saveChatSessions(latest)
        Persistence.saveMessages(messages, for: session.id)
        return true
    }

    static func isSyncFileName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && (name as NSString).lastPathComponent == name
    }

    static func mergeBackgrounds(
        _ incoming: [SyncedBackground]
    ) -> (imported: Int, skipped: Int, cropRecords: [String: BackgroundImageCropRecord]) {
        guard !incoming.isEmpty else { return (0, 0, [:]) }

        ConfigLoader.setupBackgroundsDirectory()
        let directory = ConfigLoader.getBackgroundsDirectory()
        let fileManager = FileManager.default
        var checksumMap: [String: URL] = [:]

        let authoritative = CloudOverwriteAccess.owner != nil
        if !authoritative, let localFiles = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            for url in localFiles {
                if let data = try? Data(contentsOf: url) {
                    checksumMap[data.sha256Hex] = url
                }
            }
        }

        var imported = 0
        var skipped = 0
        var cropRecords: [String: BackgroundImageCropRecord] = [:]

        for background in incoming {
            guard isSyncFileName(background.filename) else {
                skipped += 1
                continue
            }
            if !authoritative, let existingURL = checksumMap[background.checksum] {
                if let cropRecord = background.cropRecord {
                    cropRecords[existingURL.lastPathComponent] = cropRecord
                }
                skipped += 1
                continue
            }

            var targetName = background.filename
            var targetURL = directory.appendingPathComponent(targetName)

            while !authoritative && fileManager.fileExists(atPath: targetURL.path) {
                let name = targetName.replacingOccurrences(of: ".\(targetURL.pathExtension)", with: "")
                targetName = "\(name)-sync-\(background.checksum.prefix(6)).\(targetURL.pathExtension)"
                targetURL = directory.appendingPathComponent(targetName)
            }

            do {
                try background.data.write(to: targetURL, options: [.atomic])
                checksumMap[background.checksum] = targetURL
                if let cropRecord = background.cropRecord {
                    cropRecords[targetName] = cropRecord
                }
                imported += 1
            } catch {
                skipped += 1
            }
        }

        return (imported, skipped, cropRecords)
    }
}
