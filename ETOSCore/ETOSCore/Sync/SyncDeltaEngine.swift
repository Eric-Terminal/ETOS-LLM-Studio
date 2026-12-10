// ============================================================================
// SyncDeltaEngine.swift
// ============================================================================
// 差异同步引擎（V2）
// - 先构建本地清单（manifest）
// - 再与远端清单对比生成差异包（delta）
// - 最后应用差异包并处理删除墓碑
// ============================================================================

import Foundation
import Combine

public struct SyncLocalSnapshot: Sendable {
    public var package: SyncPackage
    public var manifest: SyncManifest

    public init(package: SyncPackage, manifest: SyncManifest) {
        self.package = package
        self.manifest = manifest
    }
}

public enum SyncDeltaEngine {
    public static let schemaVersion = 2
    @TaskLocal static var sessionsBeforeRemoteDeletion: [UUID: SyncedSession]?
    private static let tombstoneRetention: TimeInterval = 30 * 24 * 60 * 60
    static let dailyPulseBundleRecordID = "dailyPulse.bundle"

    public static func buildLocalSnapshot(
        options: SyncOptions,
        channel: String,
        chatService: ChatService = .shared,
        userDefaults: UserDefaults = .standard,
        sessionIDs: Set<UUID>? = nil,
        now: Date = Date()
    ) -> SyncLocalSnapshot {
        let package = SyncEngine.buildPackage(
            options: options,
            chatService: chatService,
            userDefaults: userDefaults,
            sessionIDs: sessionIDs
        )
        let manifest = buildManifest(
            from: package,
            channel: channel,
            userDefaults: userDefaults,
            generatedAt: now
        )
        return SyncLocalSnapshot(package: package, manifest: manifest)
    }

    public static func buildManifest(
        from package: SyncPackage,
        channel: String,
        userDefaults: UserDefaults = .standard,
        generatedAt: Date = Date()
    ) -> SyncManifest {
        let seedDescriptors = makeSeedDescriptors(from: package)
        var tracker = SyncVersionTrackerStore.load(channel: channel, userDefaults: userDefaults)
        var normalized: [SyncRecordDescriptor] = []

        for descriptor in seedDescriptors {
            let key = descriptor.storageKey
            if let existing = tracker.entries[key], existing.checksum == descriptor.checksum {
                normalized.append(
                    SyncRecordDescriptor(
                        type: descriptor.type,
                        recordID: descriptor.recordID,
                        checksum: descriptor.checksum,
                        updatedAt: existing.updatedAt
                    )
                )
            } else {
                let timestamp = descriptor.updatedAt == .distantPast ? generatedAt : descriptor.updatedAt
                tracker.entries[key] = SyncVersionTrackerEntry(
                    checksum: descriptor.checksum,
                    updatedAt: timestamp
                )
                normalized.append(
                    SyncRecordDescriptor(
                        type: descriptor.type,
                        recordID: descriptor.recordID,
                        checksum: descriptor.checksum,
                        updatedAt: timestamp
                    )
                )
            }
        }

        let activeKeys = Set(normalized.map(\.storageKey))
        let activeTypes = activeRecordTypes(from: package.options)
        tracker.entries = tracker.entries.filter { key, _ in
            guard let type = descriptorFromKey(key)?.type, activeTypes.contains(type) else { return true }
            return activeKeys.contains(key)
        }
        SyncVersionTrackerStore.save(tracker, channel: channel, userDefaults: userDefaults)

        return SyncManifest(
            schemaVersion: schemaVersion,
            generatedAt: generatedAt,
            options: package.options,
            records: normalized
        )
    }

    public static func buildDelta(
        localSnapshot: SyncLocalSnapshot,
        remoteManifest: SyncManifest,
        channel: String,
        sourceDeviceID: String? = nil,
        userDefaults: UserDefaults = .standard,
        now: Date = Date()
    ) -> SyncDeltaPackage {
        let enabledRecordTypes = activeRecordTypes(from: localSnapshot.package.options)
        let localMap = Dictionary(
            uniqueKeysWithValues: localSnapshot.manifest.records
                .filter { enabledRecordTypes.contains($0.type) }
                .map { ($0.storageKey, $0) }
        )
        let remoteMap = Dictionary(
            uniqueKeysWithValues: remoteManifest.records
                .filter { enabledRecordTypes.contains($0.type) }
                .map { ($0.storageKey, $0) }
        )

        var upsertKeys = Set<String>()
        for (key, local) in localMap {
            guard let remote = remoteMap[key] else {
                upsertKeys.insert(key)
                continue
            }
            guard local.checksum != remote.checksum else { continue }
            if local.updatedAt > remote.updatedAt {
                upsertKeys.insert(key)
                continue
            }
            if local.updatedAt == remote.updatedAt,
               local.checksum.localizedStandardCompare(remote.checksum) == .orderedDescending {
                upsertKeys.insert(key)
            }
        }

        var checkpoint = SyncCheckpointStore.load(channel: channel, userDefaults: userDefaults)
        let previousKeys = Set(
            checkpoint.previousLocalRecords.values
                .filter { enabledRecordTypes.contains($0.type) }
                .map(\.storageKey)
        )
        let currentKeys = Set(localMap.keys)
        let removedKeys = previousKeys.subtracting(currentKeys)

        for key in removedKeys {
            checkpoint.tombstones[key] = now
        }

        let staleThreshold = now.addingTimeInterval(-tombstoneRetention)
        checkpoint.tombstones = checkpoint.tombstones.filter {
            $0.value.timeIntervalSinceReferenceDate >= staleThreshold.timeIntervalSinceReferenceDate
        }

        var deletions: [SyncDeleteRecord] = []
        for (key, deletedAt) in checkpoint.tombstones {
            guard let descriptor = descriptorFromKey(key),
                  enabledRecordTypes.contains(descriptor.type) else { continue }
            if let remoteDescriptor = remoteMap[key] {
                if remoteDescriptor.updatedAt.timeIntervalSinceReferenceDate <= deletedAt.timeIntervalSinceReferenceDate {
                    deletions.append(
                        SyncDeleteRecord(
                            type: descriptor.type,
                            recordID: descriptor.recordID,
                            deletedAt: deletedAt
                        )
                    )
                }
            }
        }

        for key in Array(checkpoint.tombstones.keys) {
            guard let descriptor = descriptorFromKey(key),
                  enabledRecordTypes.contains(descriptor.type) else { continue }
            guard remoteMap[key] == nil else { continue }
            checkpoint.tombstones.removeValue(forKey: key)
        }

        var nextPreviousRecords = checkpoint.previousLocalRecords
        let keysToReset = nextPreviousRecords.compactMap { key, descriptor in
            enabledRecordTypes.contains(descriptor.type) ? key : nil
        }
        for key in keysToReset {
            nextPreviousRecords.removeValue(forKey: key)
        }
        for (key, descriptor) in localMap {
            nextPreviousRecords[key] = descriptor
        }
        checkpoint.previousLocalRecords = nextPreviousRecords
        SyncCheckpointStore.save(checkpoint, channel: channel, userDefaults: userDefaults)

        let scoped = makeScopedPackage(
            from: localSnapshot.package,
            includeRecordKeys: upsertKeys
        )

        return SyncDeltaPackage(
            schemaVersion: schemaVersion,
            generatedAt: now,
            sourceDeviceID: sourceDeviceID,
            options: scoped.options,
            package: scoped,
            deletions: deletions
        )
    }

    @discardableResult
    @concurrent public static func apply(
        delta: SyncDeltaPackage,
        channel: String,
        remoteManifest: SyncManifest? = nil,
        chatService suppliedService: ChatService? = nil,
        memoryManager: MemoryManager? = nil,
        userDefaults: UserDefaults = .standard
    ) async -> SyncMergeSummary {
        guard CloudOverwriteAccess.shared.admitMutation() else { return .empty }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        let chatService = suppliedService ?? .shared
        var summary = SyncMergeSummary.empty

        var deletionCheckpoint = SyncCheckpointStore.load(channel: channel, userDefaults: userDefaults)
        var tombstoneDatesByKey = deletionCheckpoint.tombstones
        for deletion in delta.deletions {
            let key = SyncRecordDescriptor.key(type: deletion.type, recordID: deletion.recordID)
            if let existingDate = tombstoneDatesByKey[key],
               existingDate.timeIntervalSinceReferenceDate >= deletion.deletedAt.timeIntervalSinceReferenceDate {
                continue
            }
            tombstoneDatesByKey[key] = deletion.deletedAt
        }
        if tombstoneDatesByKey != deletionCheckpoint.tombstones {
            deletionCheckpoint.tombstones = tombstoneDatesByKey
            SyncCheckpointStore.save(deletionCheckpoint, channel: channel, userDefaults: userDefaults)
        }
        let remoteRecordDatesByKey = Dictionary(
            uniqueKeysWithValues: (remoteManifest?.records ?? []).map { ($0.storageKey, $0.updatedAt) }
        )
        let filteredDelta = filter(
            delta: delta,
            using: tombstoneDatesByKey,
            remoteRecordDatesByKey: remoteRecordDatesByKey
        )

        let deletionIDs = Set(filteredDelta.deletions.lazy.filter { $0.type == .session }.compactMap { UUID(uuidString: $0.recordID) })
        var expectedSessions = sessionsBeforeRemoteDeletion
        if !deletionIDs.isEmpty, CloudOverwriteAccess.owner == nil, expectedSessions == nil {
            await Persistence.flushPendingMessageWritesForSyncSnapshotAsync()
            expectedSessions = Dictionary(chatService.chatSessionsSubject.value.lazy.filter { deletionIDs.contains($0.id) }.map {
                ($0.id, SyncedSession(session: $0, messages: Persistence.loadMessages(for: $0.id)))
            }, uniquingKeysWith: { first, _ in first })
        }

        if !filteredDelta.package.options.isEmpty {
            summary = await SyncEngine.apply(
                package: filteredDelta.package,
                chatService: chatService,
                memoryManager: memoryManager,
                userDefaults: userDefaults
            )
        }

        guard !filteredDelta.deletions.isEmpty else { return summary }
        let resolvedMemoryManager = memoryManager ?? .shared

        var deletedSessionIDs = Set<UUID>()
        var deletedTagIDs = Set<UUID>()
        var providerIDs = Set<UUID>()
        var shortcutIDs = Set<UUID>()
        var worldbookIDs = Set<UUID>()
        var feedbackNumbers = Set<Int>()
        let deletionTypes = Set(filteredDelta.deletions.map(\.type))
        var serversByID = deletionTypes.contains(.mcpServer)
            ? Dictionary(MCPServerStore.loadServers().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }) : [:]
        var audioNames = deletionTypes.contains(.audioFile) ? Set(Persistence.getAllAudioFileNames()) : []
        var imageNames = deletionTypes.contains(.imageFile) ? Set(Persistence.getAllImageFileNames()) : []
        var backgroundDeleted = false
        var deletedBackgroundNames: [String] = []
        var dailyPulseDeleted = false
        var usageStatsDeleted = false
        var fontDeleted = false
        var memoryIDsToDelete = Set<UUID>()
        var shouldDeleteConversationProfile = false

        for deletion in filteredDelta.deletions {
            switch deletion.type {
            case .provider:
                if let id = UUID(uuidString: deletion.recordID) { providerIDs.insert(id) }
            case .sessionTag:
                guard let id = UUID(uuidString: deletion.recordID) else { continue }
                deletedTagIDs.insert(id)
            case .session:
                guard let id = UUID(uuidString: deletion.recordID) else { continue }
                deletedSessionIDs.insert(id)
            case .background:
                guard SyncEngine.isSyncFileName(deletion.recordID) else { continue }
                ConfigLoader.setupBackgroundsDirectory()
                let url = ConfigLoader.getBackgroundsDirectory().appendingPathComponent(deletion.recordID)
                if FileManager.default.fileExists(atPath: url.path) {
                    try? FileManager.default.removeItem(at: url)
                    summary.importedBackgrounds += 1
                    backgroundDeleted = true
                    deletedBackgroundNames.append(deletion.recordID)
                }
            case .memory:
                if deletion.recordID == SyncEngine.conversationUserProfileRecordID {
                    shouldDeleteConversationProfile = true
                    continue
                }
                guard let id = UUID(uuidString: deletion.recordID) else { continue }
                memoryIDsToDelete.insert(id)
            case .mcpServer:
                guard let id = UUID(uuidString: deletion.recordID) else { continue }
                if let server = serversByID.removeValue(forKey: id) {
                    MCPServerStore.delete(server)
                    summary.importedMCPServers += 1
                }
            case .audioFile:
                if audioNames.remove(deletion.recordID) != nil {
                    Persistence.deleteAudio(fileName: deletion.recordID)
                    summary.importedAudioFiles += 1
                }
            case .imageFile:
                if imageNames.remove(deletion.recordID) != nil {
                    Persistence.deleteImage(fileName: deletion.recordID)
                    summary.importedImageFiles += 1
                }
            case .skill:
                if SkillStore.deleteSkill(name: deletion.recordID) {
                    summary.importedSkills += 1
                }
            case .shortcutTool:
                if let id = UUID(uuidString: deletion.recordID) { shortcutIDs.insert(id) }
            case .worldbook:
                if let id = UUID(uuidString: deletion.recordID) { worldbookIDs.insert(id) }
            case .feedbackTicket:
                if let number = Int(deletion.recordID) { feedbackNumbers.insert(number) }
            case .dailyPulseRun:
                let delete = await DailyPulsePersistenceQueue.shared.enqueue {
                    [recordID = deletion.recordID, isBundle = deletion.recordID == dailyPulseBundleRecordID] in
                    if isBundle {
                        let hadRuns = !Persistence.loadDailyPulseRuns().isEmpty
                        let hadHistory = !Persistence.loadDailyPulseFeedbackHistory().isEmpty
                        let hadCuration = Persistence.loadDailyPulsePendingCuration() != nil
                        let hadSignals = !Persistence.loadDailyPulseExternalSignals().isEmpty
                        let hadTasks = !Persistence.loadDailyPulseTasks().isEmpty
                        guard hadRuns || hadHistory || hadCuration || hadSignals || hadTasks else { return false }
                        Persistence.saveDailyPulseRuns([])
                        Persistence.saveDailyPulseFeedbackHistory([])
                        Persistence.saveDailyPulsePendingCuration(nil)
                        Persistence.saveDailyPulseExternalSignals([])
                        Persistence.saveDailyPulseTasks([])
                        return true
                    }
                    var runs = Persistence.loadDailyPulseRuns()
                    let before = runs.count
                    runs.removeAll { $0.dayKey == recordID }
                    guard runs.count != before else { return false }
                    Persistence.saveDailyPulseRuns(runs)
                    return true
                }
                if await delete.value {
                    summary.importedDailyPulseRuns += 1
                    dailyPulseDeleted = true
                }
            case .usageStatsDay:
                let removed = Persistence.deleteUsageStatsDayBundles(dayKeys: [deletion.recordID])
                if removed > 0 {
                    summary.importedUsageEvents += removed
                    usageStatsDeleted = true
                }
            case .fontFile:
                guard let id = UUID(uuidString: deletion.recordID) else { continue }
                if FontLibrary.loadAssets().contains(where: { $0.id == id }) {
                    try? FontLibrary.deleteFontAsset(id: id)
                    summary.importedFontFiles += 1
                    fontDeleted = true
                }
            case .fontRouteConfiguration:
                if FontLibrary.saveRouteConfigurationData(nil) {
                    summary.importedFontRouteConfigurations += 1
                    fontDeleted = true
                }
            case .appStorage:
                // AppStorage 删除为高风险操作，当前策略仅忽略删除指令。
                continue
            }
        }

        summary.importedSessions += await applySessionDeletions(deletedSessionIDs, expected: expectedSessions, chatService: chatService)
        if expectedSessions != nil && !deletedSessionIDs.isEmpty {
            let retained = chatService.chatSessionsSubject.value.filter { deletedSessionIDs.contains($0.id) }
            if !retained.isEmpty {
                var latest = SyncCheckpointStore.load(channel: channel, userDefaults: userDefaults)
                for session in retained {
                    let key = SyncRecordDescriptor.key(type: .session, recordID: session.id.uuidString)
                    if latest.tombstones[key] == tombstoneDatesByKey[key] { latest.tombstones.removeValue(forKey: key) }
                }
                SyncCheckpointStore.save(latest, channel: channel, userDefaults: userDefaults)
            }
        }
        if !deletedTagIDs.isEmpty {
            let removed = Set(chatService.sessionTagsSubject.value.map(\.id)).intersection(deletedTagIDs)
            if let store = Persistence.activeGRDBStore() {
                do {
                    try store.deleteSyncedTags(removed)
                    await MainActor.run {
                        chatService.sessionTagsSubject.send(chatService.sessionTagsSubject.value.filter { !removed.contains($0.id) })
                        var live = chatService.chatSessionsSubject.value
                        for i in live.indices { live[i].tagIDs.removeAll(where: removed.contains) }
                        chatService.chatSessionsSubject.send(live)
                        if let id = chatService.currentSessionSubject.value?.id, let current = live.first(where: { $0.id == id }) {
                            chatService.currentSessionSubject.send(current)
                        }
                    }
                    summary.importedSessions += removed.count
                } catch { /* 保留本地状态，供下一次同步重新核对。 */ }
            } else if Persistence.allowsLegacyFileFallback {
                for id in removed { chatService.deleteSessionTag(tagID: id) }
                summary.importedSessions += removed.count
            }
        }
        if !memoryIDsToDelete.isEmpty {
            let currentMemories = await resolvedMemoryManager.getAllMemories()
            let targets = currentMemories.filter { memoryIDsToDelete.contains($0.id) }
            if !targets.isEmpty {
                await resolvedMemoryManager.deleteMemories(targets)
                summary.importedMemories += targets.count
            }
        }
        if shouldDeleteConversationProfile, ConversationMemoryManager.loadUserProfile() != nil {
            try? ConversationMemoryManager.clearUserProfile()
            summary.importedMemories += 1
        }

        if !providerIDs.isEmpty {
            let original = ConfigLoader.loadProviders()
            let survivors = original.filter { !providerIDs.contains($0.id) }
            if survivors.count < original.count, ConfigLoader.commitSyncedProviders(survivors, replacing: original) {
                for provider in original where providerIDs.contains(provider.id) {
                    _ = ProviderCredentialStore.shared.deleteAPIKeys(for: provider.id)
                }
                summary.importedProviders += original.count - survivors.count
                await chatService.refreshSyncedProviders()
            }
        }
        if !shortcutIDs.isEmpty {
            let original = ShortcutToolStore.loadTools()
            let survivors = original.filter { !shortcutIDs.contains($0.id) }
            if survivors.count < original.count {
                ShortcutToolStore.saveTools(survivors)
                summary.importedShortcutTools += original.count - survivors.count
            }
        }
        if !worldbookIDs.isEmpty {
            summary.importedWorldbooks += WorldbookStore.shared.deleteSyncedWorldbooks(worldbookIDs)
        }
        if !feedbackNumbers.isEmpty {
            summary.importedFeedbackTickets += FeedbackStore.deleteSyncedTickets(feedbackNumbers)
        }
        if !deletedBackgroundNames.isEmpty {
            let removedBackgroundNames = deletedBackgroundNames
            await MainActor.run {
                for name in removedBackgroundNames {
                    BackgroundImageCropConfigurationStore.markRemoved(for: name)
                }
            }
        }
        if backgroundDeleted {
            NotificationCenter.default.post(name: .syncBackgroundsUpdated, object: nil)
        }
        if dailyPulseDeleted {
            NotificationCenter.default.post(name: .syncDailyPulseUpdated, object: nil)
        }
        if usageStatsDeleted {
            NotificationCenter.default.post(name: .syncUsageStatsUpdated, object: nil)
        }
        if fontDeleted {
            NotificationCenter.default.post(name: .syncFontsUpdated, object: nil)
        }

        return summary
    }
}
