import Foundation
import Combine
import GRDB
import Testing
@testable import ETOSCore

extension PersistenceTests {
    @Test("只读健康检查等到短暂排他锁释放")
    func healthCheckWaitsForUnlock() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
        defer { try? Persistence.removeSQLiteDatabaseAndSidecarsIfPresent(at: url) }
        var config = Configuration()
        config.allowsUnsafeTransactions = true
        let writer = try DatabaseQueue(path: url.path, configuration: config)
        defer { try? writer.close() }
        try await writer.writeWithoutTransaction { db in
            try db.execute(sql: "CREATE TABLE marker(id INTEGER); BEGIN EXCLUSIVE")
        }
        defer { try? writer.writeWithoutTransaction { db in if db.isInsideTransaction { try db.execute(sql: "ROLLBACK") } } }
        let (stream, started) = AsyncStream<Void>.makeStream()
        let reader = Task.detached {
            started.yield(())
            started.finish()
            return Persistence.isDatabaseHealthy(at: url, encrypted: false)
        }
        for await _ in stream { break }
        try await Task.sleep(for: .milliseconds(150))
        try await writer.writeWithoutTransaction { try $0.execute(sql: "COMMIT") }
        let healthy = await reader.value
        #expect(healthy)
    }

    @Test("SQLite 扩展错误码、文件权限、取消与主密码不可用均不可判为损坏")
    func transientFailuresAreNeverCorruption() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sqliteCodes = [3, 4, 5, 6, 7, 8, 9, 10, 13, 14, 23, 5 | 0x100, 10 | 0x300]
        for code in sqliteCodes {
            let error = DatabaseError(resultCode: ResultCode(rawValue: Int32(code)))
            #expect(Persistence.classifyDatabaseFailure(error, at: url) == .unavailable)
            #expect(Persistence.classifyDatabaseFailure(Persistence.SchemaMigrationFailure(cause: error), at: url) == .unavailable)
        }
        let errors: [Error] = [CancellationError(), CocoaError(.fileReadNoPermission), POSIXError(.ENOSPC),
                               POSIXError(.EACCES), POSIXError(.ENOMEM), DatabaseEncryptionManager.DatabaseEncryptionError.passphraseUnavailable]
        for error in errors { #expect(Persistence.classifyDatabaseFailure(error, at: url) == .unavailable) }
    }

    @Test("锁超时期间保留聊天、模型与旧文件，解除锁后可重试启动", .timeLimit(.minutes(2)))
    func unavailableStartupPreservesStoresAndLegacyFiles() throws {
        cleanup(sessions: [])
        let session = ChatSession(id: UUID(), name: "等待解锁的会话", isTemporary: false)
        let provider = Provider(name: "等待解锁的配置", baseURL: "https://example.com", apiKeys: [], apiFormat: "openai-compatible",
                                models: [Model(modelName: "保留模型")])
        defer { cleanup(sessions: [session]) }
        Persistence.saveChatSessions([session])
        ConfigLoader.saveProvider(provider)
        try Persistence.closeActiveStoresForSnapshotRestore()
        Persistence.resetGRDBStoreForTests()
        let archives = Set(Persistence.listQuarantinedDatabases().map(\.id))
        let previousTags = try? Data(contentsOf: Persistence.sessionTagsFileURL())
        var config = Configuration()
        config.allowsUnsafeTransactions = true
        let writer = try DatabaseQueue(path: chatStoreSQLiteURL.path, configuration: config)
        defer { try? writer.close() }
        try writer.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA journal_mode=DELETE; BEGIN EXCLUSIVE")
        }
        defer { try? writer.writeWithoutTransaction { db in if db.isInsideTransaction { try db.execute(sql: "ROLLBACK") } } }
        let permissions = try FileManager.default.attributesOfItem(atPath: configStoreSQLiteURL.path)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: configStoreSQLiteURL.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: permissions[.posixPermissions] ?? 0o600],
                                                   ofItemAtPath: configStoreSQLiteURL.path)
        }

        Persistence.bootstrapGRDBStoreOnLaunch()
        let issue = try #require(Persistence.currentLaunchUnavailableIssue())
        #expect(issue.databaseNames.contains(Persistence.QuarantinedDatabaseKind.chat.localizedDisplayName))
        #expect(issue.databaseNames.contains(Persistence.QuarantinedDatabaseKind.config.localizedDisplayName))
        #expect(Persistence.currentLaunchRecoveryRequest() == nil)
        Persistence.saveChatSessions([])
        Persistence.saveMessages([], for: session.id)
        Persistence.saveSessionFolders([])
        Persistence.saveSessionTags([])
        #expect(ConfigLoader.loadProviders().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: currentIndexFileURL.path))
        #expect(!FileManager.default.fileExists(atPath: foldersFileURL.path))
        #expect((try? Data(contentsOf: Persistence.sessionTagsFileURL())) == previousTags)
        #expect(!FileManager.default.fileExists(atPath: currentSessionsDirectory.appendingPathComponent(session.id.uuidString + ".json").path))
        #expect(Set(Persistence.listQuarantinedDatabases().map(\.id)) == archives)

        try writer.writeWithoutTransaction { try $0.execute(sql: "COMMIT") }
        try FileManager.default.setAttributes([.posixPermissions: permissions[.posixPermissions] ?? 0o600], ofItemAtPath: configStoreSQLiteURL.path)
        #expect(Persistence.retryPendingLaunchDatabaseCheck())
        #expect(Persistence.currentLaunchUnavailableIssue() == nil)
        #expect(Persistence.loadChatSessions().contains { $0.id == session.id })
        #expect(ConfigLoader.loadProviders().first { $0.id == provider.id }?.models.first?.modelName == "保留模型")
    }

    @Test("物理健康的库迁移受阻时保留原数据，修复结构后可重试")
    func blockedMigrationKeepsOriginalDatabase() throws {
        cleanup(sessions: [])
        let session = ChatSession(id: UUID(), name: "原有记录", isTemporary: false)
        defer { cleanup(sessions: [session]) }
        Persistence.saveChatSessions([session])
        try Persistence.closeActiveStoresForSnapshotRestore()
        Persistence.resetGRDBStoreForTests()
        let original = Set(Persistence.listQuarantinedDatabases().map(\.id))
        try Persistence.withRawDatabase(at: chatStoreSQLiteURL, readOnly: false) {
            try $0.execute(sql: "ALTER TABLE sessions RENAME COLUMN name TO preserved_name")
        }
        #expect(Persistence.isDatabaseHealthy(at: chatStoreSQLiteURL))
        Persistence.bootstrapGRDBStoreOnLaunch()
        #expect(Persistence.currentLaunchRecoveryRequest()?.requiresQuarantineRebuild == true)
        #expect(Persistence.currentLaunchUnavailableIssue() != nil)
        Persistence.saveChatSessions([])
        #expect(!FileManager.default.fileExists(atPath: currentIndexFileURL.path))
        #expect(Set(Persistence.listQuarantinedDatabases().map(\.id)) == original)
        try Persistence.withRawDatabase(at: chatStoreSQLiteURL, readOnly: false) { db in
            #expect(try String.fetchOne(db, sql: "SELECT preserved_name FROM sessions") == session.name)
            try db.execute(sql: "ALTER TABLE sessions RENAME COLUMN preserved_name TO name")
        }
        #expect(Persistence.retryPendingLaunchDatabaseCheck())
        #expect(Persistence.currentLaunchRecoveryRequest() == nil)
        #expect(Persistence.loadChatSessions().contains { $0.id == session.id })
    }

    @Test("无启动备份时保留坏库直至用户确认，并可正常使用新库")
    func rebuildRequiresConfirmationWithoutBackup() throws {
        cleanup(sessions: [])
        defer { cleanup(sessions: []) }
        let original = Set(Persistence.listQuarantinedDatabases().map(\.id))
        let damaged = Data("手动确认之前必须保留的损坏文件".utf8)
        try damaged.write(to: chatStoreSQLiteURL)
        Persistence.writeAppConfig(key: Persistence.launchBackupEnabledKey, integer: 0)
        Persistence.bootstrapGRDBStoreOnLaunch()
        let request = try #require(Persistence.currentLaunchRecoveryRequest())
        #expect(!request.canRestoreFromStartupBackup)
        #expect(request.requiresQuarantineRebuild)
        #expect(try Data(contentsOf: chatStoreSQLiteURL) == damaged)
        #expect(Set(Persistence.listQuarantinedDatabases().map(\.id)) == original)
        #expect(throws: Error.self) { try Persistence.restorePendingLaunchBackupRequest() }
        _ = try Persistence.quarantineAndRebuildPendingLaunchDatabases()
        let archived = try #require(Persistence.listQuarantinedDatabases().first { !original.contains($0.id) })
        defer { try? Persistence.deleteQuarantinedDatabase(id: archived.id) }
        #expect(try Data(contentsOf: Persistence.quarantineEntry(id: archived.id).url) == damaged)
        #expect(Persistence.currentLaunchRecoveryRequest() == nil)
        #expect(Persistence.isDatabaseHealthy(at: chatStoreSQLiteURL))
        let session = ChatSession(id: UUID(), name: "重建后的会话", isTemporary: false)
        Persistence.saveChatSessions([session])
        #expect(Persistence.loadChatSessions().map(\.id) == [session.id])
    }

    @Test("缺少主文件时保留孤立 WAL 并阻止创建空库")
    func orphanedWALBlocksInitialization() throws {
        cleanup(sessions: [])
        defer { cleanup(sessions: []) }
        let evidence = Data("孤立事务日志".utf8)
        try evidence.write(to: chatStoreSQLiteWALURL)
        Persistence.saveChatSessions([])
        Persistence.bootstrapGRDBStoreOnLaunch()
        #expect(Persistence.currentLaunchUnavailableIssue() != nil)
        #expect(Persistence.currentLaunchRecoveryRequest() == nil)
        #expect(try Data(contentsOf: chatStoreSQLiteWALURL) == evidence)
        #expect(!FileManager.default.fileExists(atPath: chatStoreSQLiteURL.path))
        #expect(!FileManager.default.fileExists(atPath: currentIndexFileURL.path))
    }

    @Test("不同分库的备份覆盖不同时，只恢复有备份的一项")
    func mixedRecoveryKeepsRequestForRemainingDatabase() throws {
        cleanup(sessions: [])
        let original = Set(Persistence.listQuarantinedDatabases().map(\.id))
        let previous = enableLaunchBackupForTest()
        defer {
            for item in Persistence.listQuarantinedDatabases() where !original.contains(item.id) {
                try? Persistence.deleteQuarantinedDatabase(id: item.id)
            }
            restoreLaunchBackupAfterTest(previous)
            cleanup(sessions: [])
        }
        Persistence.bootstrapGRDBStoreOnLaunch()
        Persistence.createLaunchBackupPointIfEnabled()
        try Persistence.closeActiveStoresForSnapshotRestore()
        try Persistence.removeSQLiteDatabaseAndSidecarsIfPresent(at: memoryStoreBackupSQLiteURL)
        try Data("损坏的聊天库".utf8).write(to: chatStoreSQLiteURL, options: .atomic)
        let memoryEvidence = Data("无备份的记忆库".utf8)
        try memoryEvidence.write(to: memoryStoreSQLiteURL, options: .atomic)
        Persistence.resetGRDBStoreForTests()
        Persistence.bootstrapGRDBStoreOnLaunch()
        let mixed = try #require(Persistence.currentLaunchRecoveryRequest())
        #expect(mixed.canRestoreFromStartupBackup && mixed.requiresQuarantineRebuild)
        _ = try Persistence.restorePendingLaunchBackupRequest()
        let remaining = try #require(Persistence.currentLaunchRecoveryRequest())
        #expect(remaining.databaseNames == [Persistence.QuarantinedDatabaseKind.memory.localizedDisplayName])
        #expect(!remaining.canRestoreFromStartupBackup && remaining.requiresQuarantineRebuild)
        #expect(try Data(contentsOf: memoryStoreSQLiteURL) == memoryEvidence)
        #expect(Persistence.isDatabaseHealthy(at: chatStoreSQLiteURL))
    }

    @Test("隔离预览包含聊天与配置的 WAL，恢复后可找回双方数据")
    func quarantinePreviewAndRestorePreserveBothWALHistories() throws {
        cleanup(sessions: [])
        let first = ChatSession(id: UUID(), name: "隔离区中的会话", isTemporary: false)
        let second = ChatSession(id: UUID(), name: "当前数据库中的会话", isTemporary: false)
        defer { cleanup(sessions: [first, second]) }
        let chat = try #require(Persistence.activeGRDBStore())
        let config = try #require(Persistence.activeAuxiliaryStore(kind: .config))
        for pool in [chat.dbPool, config.dbPool] {
            try pool.barrierWriteWithoutTransaction { db in
                try db.execute(sql: "PRAGMA wal_autocheckpoint=0")
                _ = try db.checkpoint(.truncate)
            }
        }
        Persistence.saveChatSessions([first])
        Persistence.saveMessages([ChatMessage(role: .user, content: "来自事务日志")], for: first.id)
        // 给预览留下临时会话和内嵌会话；它们不应进入会话计数。
        try chat.dbPool.write { db in
            try db.execute(sql: """
                INSERT INTO sessions(id, name, lorebook_ids_json, is_temporary, sort_index, updated_at)
                VALUES (?, '临时', X'5B5D', 1, 1, 0)
                """, arguments: [UUID().uuidString])
            try db.execute(sql: """
                INSERT INTO sessions(id, name, lorebook_ids_json, container_session_id, sort_index, updated_at)
                VALUES (?, '内嵌', X'5B5D', ?, 2, 0)
                """, arguments: [UUID().uuidString, first.id.uuidString])
        }
        let provider = Provider(name: "事务日志里的提供商", baseURL: "https://example.com", apiKeys: [], apiFormat: "openai-compatible",
                                models: [Model(modelName: "甲"), Model(modelName: "乙")])
        try #require(ConfigLoader.saveProvidersToSQLite([provider]))
        let name = "store-2026-11-29T02-10-00Z-" + UUID().uuidString + ".sqlite"
        let originalBytes = Persistence.totalQuarantinedDatabaseBytes()
        var evidence: [URL: Data] = [:]
        var ids: [String] = []
        defer { for id in ids { try? Persistence.deleteQuarantinedDatabase(id: id) } }
        for (kind, pool) in [(Persistence.QuarantinedDatabaseKind.chat, chat.dbPool), (.config, config.dbPool)] {
            let directory = try Persistence.quarantineDirectory(for: kind)
            let copy = directory.appendingPathComponent(kind.rawValue + "-" + name)
            try pool.barrierWriteWithoutTransaction { _ in
                try Persistence.copySQLiteFileAndSidecarsIfExists(at: Persistence.databaseURL(for: kind), to: copy)
            }
            ids.append(kind.rawValue + "/" + copy.lastPathComponent)
            try Persistence.withQuarantineWorkingDirectory { directory in
                let withoutWAL = directory.appendingPathComponent("main.sqlite")
                try FileManager.default.copyItem(at: copy, to: withoutWAL)
                let table = kind == .chat ? "sessions" : "providers"
                let count = try Persistence.withRawDatabase(at: withoutWAL, readOnly: true) {
                    try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM \(table)")
                }
                #expect(count == 0)
            }
            for suffix in ["", "-wal", "-shm"] {
                let member = URL(fileURLWithPath: copy.path + suffix)
                evidence[member] = try Data(contentsOf: member)
            }
        }
        let items = Persistence.listQuarantinedDatabases()
        let chatItem = try #require(items.first { $0.id == ids[0] })
        let configItem = try #require(items.first { $0.id == ids[1] })
        #expect(chatItem.health == .readable(sessionCount: 1, messageCount: 1, providerCount: 0, modelCount: 0, memoryCount: 0))
        #expect(configItem.health == .readable(sessionCount: 0, messageCount: 0, providerCount: 1, modelCount: 2, memoryCount: 0))
        #expect(chatItem.hasWriteAheadLog && configItem.hasWriteAheadLog)
        #expect(chatItem.quarantinedAt == ISO8601DateFormatter().date(from: "2026-11-29T02:10:00Z"))
        #expect(chatItem.totalBytes + configItem.totalBytes == Int64(evidence.values.reduce(0) { $0 + $1.count }))
        #expect(Persistence.totalQuarantinedDatabaseBytes() == originalBytes + chatItem.totalBytes + configItem.totalBytes)
        for (url, bytes) in evidence { #expect(try Data(contentsOf: url) == bytes) }

        Persistence.saveChatSessions([second])
        Persistence.saveMessages([ChatMessage(role: .assistant, content: "恢复前的新消息")], for: second.id)
        let result = try Persistence.restoreQuarantinedDatabase(id: chatItem.id)
        let archiveName = try #require(result.archivedPreviousActiveDatabaseFileName)
        let archiveID = "chat/" + archiveName
        ids.append(archiveID)
        #expect(result.kind == .chat)
        #expect(!Persistence.listQuarantinedDatabases().contains { $0.id == chatItem.id })
        #expect(Persistence.loadChatSessions().map(\.id) == [first.id])
        #expect(Persistence.loadMessages(for: first.id).map(\.content) == ["来自事务日志"])
        #expect(sqliteCount(chatStoreSQLiteURL, sql: "SELECT COUNT(*) FROM messages_fts") == 1)
        let reverse = try Persistence.restoreQuarantinedDatabase(id: archiveID)
        if let name = reverse.archivedPreviousActiveDatabaseFileName { ids.append("chat/" + name) }
        #expect(Persistence.loadChatSessions().map(\.id) == [second.id])
        #expect(Persistence.loadMessages(for: second.id).map(\.content) == ["恢复前的新消息"])
    }

    @Test("隔离库删除和恢复拒绝越界路径及链接侧文件")
    func quarantineRejectsTraversalAndLinkedSidecars() throws {
        let directory = try Persistence.quarantineDirectory(for: .chat)
        try Persistence.ensureDirectoryExists(directory)
        let name = UUID().uuidString + ".sqlite"
        let main = directory.appendingPathComponent(name)
        let wal = URL(fileURLWithPath: main.path + "-wal")
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let contents = Data("保留链接目标".utf8)
        try contents.write(to: outside)
        defer { removeIfExists(outside) }
        try contents.write(to: main)
        defer { removeIfExists(main) }
        try FileManager.default.createSymbolicLink(at: wal, withDestinationURL: outside)
        defer { removeIfExists(wal) }
        for id in ["chat/../" + name, "/chat/" + name, "chat//" + name, "chat/" + name] {
            #expect(throws: Error.self) { try Persistence.deleteQuarantinedDatabase(id: id) }
            #expect(throws: Error.self) { try Persistence.restoreQuarantinedDatabase(id: id) }
        }
        #expect(try Data(contentsOf: outside) == contents)
        #expect(try Data(contentsOf: main) == contents)
    }

    @Test("配置库锁定时保留通知和排序，重试就绪前恢复提供商与选中模型", .timeLimit(.minutes(2)),
          arguments: [true, false])
    @MainActor
    func unavailableConfigKeepsNoticeAndBlocksReady(hasSavedSelection: Bool) async throws {
        cleanup(sessions: [])
        defer { cleanup(sessions: []) }
        let saved = Model(modelName: "已保存模型", isActivated: true)
        let first = Model(modelName: "排序首项", isActivated: true)
        let provider = Provider(name: "模型提供商", baseURL: "https://example.com", apiKeys: [],
                                apiFormat: "openai-compatible", models: [saved, first])
        let other = Provider(name: "另一提供商", baseURL: "https://example.org", apiKeys: [], apiFormat: "openai-compatible")
        let providerOrder = [other.id.uuidString, provider.id.uuidString]
        let savedID = RunnableModel(provider: provider, model: saved).id
        let firstID = RunnableModel(provider: provider, model: first).id
        let modelOrder = [firstID, savedID]
        try #require(ConfigLoader.saveProvidersToSQLite([provider, other]))
        try #require(AppConfigStore.persistStringArray(providerOrder, for: .providerOrderIDs, quickSync: false))
        try #require(AppConfigStore.persistStringArray(modelOrder, for: .modelOrderRunnableModels, quickSync: false))
        try #require(Persistence.writeAppConfig(key: AppConfigKey.selectedRunnableModelID.rawValue,
                                               text: hasSavedSelection ? savedID : ""))
        try Persistence.closeActiveStoresForSnapshotRestore()
        Persistence.resetGRDBStoreForTests()
        var configuration = Configuration()
        configuration.allowsUnsafeTransactions = true
        let writer = try DatabaseQueue(path: configStoreSQLiteURL.path, configuration: configuration)
        defer { try? writer.close() }
        try await writer.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA journal_mode=DELETE; BEGIN EXCLUSIVE")
        }
        let machine = AppLaunchStateMachine()
        machine.startIfNeeded()
        for await phase in machine.$phase.values {
            if case .persistenceUnavailable(let issue) = phase {
                #expect(issue.databaseNames.contains(Persistence.QuarantinedDatabaseKind.config.localizedDisplayName))
                break
            }
            switch phase {
            case .ready, .waitingForDatabaseUnlock, .waitingForDatabaseRecovery:
                Issue.record("配置库的排他锁未进入暂不可用状态")
                return
            default: continue
            }
        }
        Persistence.setLaunchRecoveryNotice("恢复通知")
        #expect(Persistence.consumeLaunchRecoveryNotice() == "恢复通知")
        #expect(Persistence.consumeLaunchRecoveryNotice() == nil)
        let service = ChatService.shared
        let previousProviders = service.providersSubject.value
        let previousModel = service.selectedModelSubject.value
        defer {
            service.providers = previousProviders
            service.selectedModelSubject.send(previousModel)
            service.providersSubject.send(previousProviders)
        }
        // 测试进程会复用单例，通过界面的配置加载入口取得本次锁定状态。
        service.reloadAppConfigBackedModelState()
        #expect(ConfigLoader.readProviders() == nil)
        #expect(service.providersSubject.value.isEmpty)
        #expect(service.selectedModelSubject.value == nil)
        try await writer.writeWithoutTransaction { try $0.execute(sql: "COMMIT") }
        try writer.close()
        machine.retryPersistenceStartup()
        for await phase in machine.$phase.values {
            if phase == .ready { break }
            switch phase {
            case .waitingForDatabaseUnlock, .waitingForDatabaseRecovery, .persistenceUnavailable:
                Issue.record("解除排他锁后，启动重试仍然受阻")
                return
            default: continue
            }
        }
        #expect(Persistence.currentLaunchUnavailableIssue() == nil)
        #expect(service.providersSubject.value.map(\.id) == [other.id, provider.id])
        #expect(service.activatedConversationModels.map(\.id) == modelOrder)
        #expect(service.selectedModelSubject.value?.id == (hasSavedSelection ? savedID : firstID))
        #expect(AppConfigStore.stringArrayValue(for: .providerOrderIDs) == providerOrder)
        #expect(AppConfigStore.stringArrayValue(for: .modelOrderRunnableModels) == modelOrder)
    }

    @Test("每次恢复在主线程发送一次全局刷新，配置通知观察到已重载的快照", arguments: [false, true])
    @MainActor
    func recoveryPublishesOneGlobalRefresh(includesConfig: Bool) async throws {
        cleanup(sessions: [])
        defer { cleanup(sessions: []) }
        let config = AppConfigStore.shared
        await config.waitForPersistentStoreLoaded()
        let previousMinutes = config.restoreLastSessionWithinMinutes
        let storedMinutes = previousMinutes == 37 ? 38 : 37
        let key = AppConfigKey.restoreLastSessionWithinMinutes.rawValue
        try #require(Persistence.writeAppConfig(key: key, integer: storedMinutes))
        let expectedMinutes = includesConfig ? storedMinutes : previousMinutes

        let center = NotificationCenter()
        let (events, recorder) = AsyncStream<Notification.Name>.makeStream()
        let names: [Notification.Name] = [.providerConfigurationDidChange, .snapshotRestoreDidFinish]
        let observers = names.map { name in
            center.addObserver(forName: name, object: nil, queue: nil) { notice in
                #expect(Thread.isMainThread)
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        #expect(AppConfigStore.shared.restoreLastSessionWithinMinutes == expectedMinutes)
                    }
                }
                recorder.yield(notice.name)
            }
        }
        defer { for observer in observers { center.removeObserver(observer) } }

        let kinds: [Persistence.QuarantinedDatabaseKind] = includesConfig ? [.chat, .config, .memory] : [.chat, .memory]
        await Persistence.notifyDatabaseRecovery(kinds, notificationCenter: center).value
        recorder.finish()
        var observed: [Notification.Name] = []
        for await name in events { observed.append(name) }
        #expect(observed == (includesConfig ? names : [.snapshotRestoreDidFinish]))

        try #require(Persistence.writeAppConfig(key: key, integer: previousMinutes))
        await config.reloadFromPersistentStoreAndWait()
    }

    @Test("隔离库恢复的 SQLCipher 格式转换保留版本及业务记录")
    func recoveryExportConvertsEncryptionInBothDirections() throws {
        try Persistence.withQuarantineWorkingDirectory { directory in
            let plain = directory.appendingPathComponent("source.sqlite")
            let encrypted = directory.appendingPathComponent("encrypted.sqlite")
            let exported = directory.appendingPathComponent("plain.sqlite")
            let passphrase = Data(UUID().uuidString.utf8)
            let source = try DatabaseQueue(path: plain.path)
            try source.write { db in
                try db.execute(sql: "CREATE TABLE marker(value TEXT); INSERT INTO marker VALUES ('原始记录'); PRAGMA user_version=12")
            }
            try source.close()
            try Persistence.copyDatabaseForLaunchBackup(sourceURL: plain, destinationURL: encrypted, encrypted: false,
                                                        passphrase: passphrase, destinationEncrypted: true)
            #expect(!Persistence.isDatabaseHealthy(at: encrypted, encrypted: false))
            #expect(Persistence.isDatabaseHealthy(at: encrypted, encrypted: true, passphrase: passphrase))
            try Persistence.copyDatabaseForLaunchBackup(sourceURL: encrypted, destinationURL: exported, encrypted: true,
                                                        passphrase: passphrase, destinationEncrypted: false)
            let restored = try DatabaseQueue(path: exported.path, configuration: Persistence.makePlainDatabaseConfiguration(readonly: true))
            defer { try? restored.close() }
            try restored.read { db in
                #expect(try String.fetchOne(db, sql: "SELECT value FROM marker") == "原始记录")
                #expect(try Int.fetchOne(db, sql: "PRAGMA user_version") == 12)
            }
        }
    }
}
