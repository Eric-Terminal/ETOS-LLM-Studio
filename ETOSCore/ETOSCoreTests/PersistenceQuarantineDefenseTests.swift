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

    @Test("没有待提示的隔离条目时，检测不重新打开业务连接")
    func autoRecoverySkipsDatabaseAccessWithoutCandidates() throws {
        try withAutoRecoveryTestStores {
            Persistence.bootstrapGRDBStoreOnLaunch()
            try Persistence.closeActiveStoresForSnapshotRestore()
            #expect(Persistence.suggestedQuarantinedDatabaseRecovery() == nil)
            #expect(Persistence.grdbStoreLock.withLock { Persistence.cachedGRDBStore == nil })
            #expect(Persistence.auxiliaryStoreLock.withLock { Persistence.cachedAuxiliaryStores.isEmpty })
        }
    }

    @Test("空聊天库与只有默认设置的配置库合并提示，整组恢复包含事务日志并保留其他忽略项")
    func autoRecoveryCombinesWALCopiesAndRetainsDismissals() throws {
        try withAutoRecoveryTestStores {
            let session = ChatSession(id: UUID(), name: "旧对话", isTemporary: false)
            let provider = Provider(name: "旧提供商", baseURL: "https://example.com", apiKeys: [],
                                    apiFormat: "openai-compatible", models: [Model(modelName: "旧模型")])
            let chat = try #require(Persistence.activeGRDBStore())
            let config = try #require(Persistence.activeAuxiliaryStore(kind: .config))
            for pool in [chat.dbPool, config.dbPool] {
                try pool.barrierWriteWithoutTransaction { db in
                    try db.execute(sql: "PRAGMA wal_autocheckpoint=0")
                    _ = try db.checkpoint(.truncate)
                }
            }
            Persistence.saveChatSessions([session])
            Persistence.saveMessages([ChatMessage(role: .user, content: "事务日志中的消息")], for: session.id)
            try #require(ConfigLoader.saveProvidersToSQLite([provider]))
            let chatCopy = try archiveForAutoRecovery(.chat)
            let configCopy = try archiveForAutoRecovery(.config)
            let copies = [chatCopy, configCopy]
            let ids = copies.map(\.id)
            var evidence: [URL: Data] = [:]
            for entry in copies {
                for suffix in ["", "-wal", "-shm"] {
                    let member = URL(fileURLWithPath: entry.url.path + suffix)
                    evidence[member] = try Data(contentsOf: member)
                }
                try Persistence.withQuarantineWorkingDirectory { directory in
                    let main = directory.appendingPathComponent("without-wal.sqlite")
                    try FileManager.default.copyItem(at: entry.url, to: main)
                    let table = entry.kind == .chat ? "sessions" : "providers"
                    let count = try Persistence.withRawDatabase(at: main, readOnly: true) {
                        try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM \(table)")
                    }
                    #expect(count == 0)
                }
            }

            // 新库实际有设置行和临时会话，但没有要恢复的业务记录。
            try chat.dbPool.write { db in
                try db.execute(sql: "DELETE FROM messages; DELETE FROM sessions")
                let parent = UUID().uuidString
                try db.execute(sql: """
                    INSERT INTO sessions(id, name, lorebook_ids_json, is_temporary, sort_index, updated_at)
                    VALUES (?, '临时', X'5B5D', 1, 0, 0)
                    """, arguments: [parent])
                try db.execute(sql: """
                    INSERT INTO sessions(id, name, lorebook_ids_json, container_session_id, sort_index, updated_at)
                    VALUES (?, '内嵌', X'5B5D', ?, 1, 0)
                    """, arguments: [UUID().uuidString, parent])
            }
            try #require(ConfigLoader.saveProvidersToSQLite([]))
            try #require(Persistence.writeAppConfig(key: AppConfigKey.restoreLastSessionWithinMinutes.rawValue,
                                                    integer: LaunchSessionPolicy.defaultRestoreWindowMinutes))
            let other = try archiveForAutoRecovery(.config, time: "2026-01-01T00-00-00Z")
            Persistence.dismissQuarantinedDatabaseAutoRecovery(ids: [other.id])
            #expect(Persistence.suggestedQuarantinedDatabaseRecovery() == nil)
            Persistence.bootstrapGRDBStoreOnLaunch()
            let suggestion = try #require(Persistence.suggestedQuarantinedDatabaseRecovery())
            #expect(suggestion.items.map(\.id) == ids)
            #expect(suggestion.items.map(\.health) == [
                .readable(sessionCount: 1, messageCount: 1, providerCount: 0, modelCount: 0, memoryCount: 0),
                .readable(sessionCount: 0, messageCount: 0, providerCount: 1, modelCount: 1, memoryCount: 0)
            ])
            for item in suggestion.items {
                #expect(item.hasWriteAheadLog)
                #expect(suggestion.message.contains(item.kind.localizedDisplayName))
                #expect(suggestion.message.contains(item.localizedSummary))
            }
            #expect(Persistence.suggestedQuarantinedDatabaseRecovery()?.id == suggestion.id)
            for (url, bytes) in evidence { #expect(try Data(contentsOf: url) == bytes) }

            // 即使稍后从存储管理手动恢复曾忽略的组合，也只移除本次恢复的 ID。
            Persistence.dismissQuarantinedDatabaseAutoRecovery(ids: ids)
            let message = try Persistence.restoreQuarantinedDatabases(ids: ids)
            for item in suggestion.items { #expect(message.contains(item.kind.localizedDisplayName)) }
            #expect(Persistence.loadChatSessions().map(\.id) == [session.id])
            #expect(Persistence.loadMessages(for: session.id).map(\.content) == ["事务日志中的消息"])
            #expect(ConfigLoader.loadProviders().map(\.id) == [provider.id])
            for url in evidence.keys { #expect(!FileManager.default.fileExists(atPath: url.path)) }
            let stored = try #require(Persistence.readAppConfigText(key: Persistence.dismissedQuarantineIDsKey))
            let ignored = try JSONDecoder().decode(Set<String>.self, from: Data(stored.utf8))
            #expect(ignored.contains(other.id))
            #expect(ignored.isDisjoint(with: ids))
            #expect(Persistence.suggestedQuarantinedDatabaseRecovery() == nil)
        }
    }

    @Test("跳过空、损坏和迁移失败副本，忽略选择可跨启动且只针对原时间戳")
    func autoRecoverySelectsNewestMigratableUndismissedCopy() throws {
        try withAutoRecoveryTestStores {
            Persistence.bootstrapGRDBStoreOnLaunch()
            let empty = try archiveForAutoRecovery(.chat, time: "2026-04-01T00-00-00Z")
            let broken = try archiveForAutoRecovery(.chat, time: "2026-03-01T00-00-00Z")
            try Persistence.removeSQLiteDatabaseAndSidecarsIfPresent(at: broken.url)
            try Data("损坏".utf8).write(to: broken.url)
            let incompatible = try archiveForAutoRecovery(.chat, time: "2026-02-01T00-00-00Z")
            try Persistence.withRawDatabase(at: incompatible.url, readOnly: false) { db in
                try db.execute(sql: "ALTER TABLE sessions RENAME COLUMN name TO preserved_name")
                try db.execute(sql: """
                    INSERT INTO sessions(id, preserved_name, lorebook_ids_json, is_temporary, sort_index, updated_at)
                    VALUES (?, '旧记录', X'5B5D', 0, 0, 0)
                    """, arguments: [UUID().uuidString])
            }
            #expect(Persistence.suggestedQuarantinedDatabaseRecovery() == nil)
            let session = ChatSession(id: UUID(), name: "有效会话", isTemporary: false)
            Persistence.saveChatSessions([session])
            let valid = try archiveForAutoRecovery(.chat, time: "2026-01-01T00-00-00Z")
            let newer = try archiveForAutoRecovery(.chat, time: "2026-01-02T00-00-00Z")
            #expect(Persistence.suggestedQuarantinedDatabaseRecovery() == nil)
            let chat = try #require(Persistence.activeGRDBStore())
            try chat.dbPool.write { try $0.execute(sql: "DELETE FROM sessions") }
            #expect(Persistence.suggestedQuarantinedDatabaseRecovery()?.items.map(\.id) == [newer.id])
            try Persistence.deleteQuarantinedDatabase(id: newer.id)
            #expect(Persistence.suggestedQuarantinedDatabaseRecovery()?.items.map(\.id) == [valid.id])
            Persistence.dismissQuarantinedDatabaseAutoRecovery(ids: [valid.id, empty.id])
            try Persistence.deleteQuarantinedDatabase(id: empty.id)
            Persistence.resetGRDBStoreForTests()
            Persistence.bootstrapGRDBStoreOnLaunch()
            #expect(Persistence.suggestedQuarantinedDatabaseRecovery() == nil)
            let stored = try #require(Persistence.readAppConfigText(key: Persistence.dismissedQuarantineIDsKey))
            let ignored = try JSONDecoder().decode(Set<String>.self, from: Data(stored.utf8))
            #expect(!ignored.contains(empty.id))
            #expect(ignored.contains(valid.id))
            let newName = "chat-store-2026-05-01T00-00-00Z-\(UUID().uuidString).sqlite"
            let newURL = valid.url.deletingLastPathComponent().appendingPathComponent(newName)
            try Persistence.copySQLiteFileAndSidecarsIfExists(at: valid.url, to: newURL)
            #expect(Persistence.suggestedQuarantinedDatabaseRecovery()?.items.map(\.id) == ["chat/" + newName])
        }
    }

    @Test("提供商关系记录和旧版 JSON 都阻止覆盖，旧副本中的提供商与模型可以恢复")
    func autoRecoveryRecognizesRelationalAndLegacyProviders() throws {
        try withAutoRecoveryTestStores {
            Persistence.bootstrapGRDBStoreOnLaunch()
            let provider = Provider(name: "旧配置", baseURL: "https://example.com", apiKeys: [],
                                    apiFormat: "openai-compatible", models: [Model(modelName: "模型")])
            let config = try #require(Persistence.activeAuxiliaryStore(kind: .config))
            try #require(config.saveAuxiliaryBlob([Provider](), forKey: "providers"))
            try #require(config.saveAuxiliaryBlob([provider], forKey: "providers_v1"))
            let copy = try archiveForAutoRecovery(.config)
            #expect(Persistence.suggestedQuarantinedDatabaseRecovery() == nil)
            try #require(ConfigLoader.saveProvidersToSQLite([provider]))
            #expect(Persistence.suggestedQuarantinedDatabaseRecovery() == nil)
            try #require(ConfigLoader.saveProvidersToSQLite([]))
            let item = try #require(Persistence.suggestedQuarantinedDatabaseRecovery()?.items.first)
            #expect(item.id == copy.id)
            #expect(item.health == .readable(sessionCount: 0, messageCount: 0, providerCount: 1, modelCount: 1, memoryCount: 0))
            _ = try Persistence.restoreQuarantinedDatabases(ids: [item.id])
            #expect(ConfigLoader.loadProviders().first?.models.first?.id == provider.models.first?.id)
        }
    }

    @Test("只有临时会话时，活动库和隔离库都按实际消息判断")
    func autoRecoveryRecognizesMessagesWithoutPermanentSessions() throws {
        try withAutoRecoveryTestStores {
            Persistence.bootstrapGRDBStoreOnLaunch()
            let session = ChatSession(id: UUID(), name: "带消息的临时会话", isTemporary: false)
            Persistence.saveChatSessions([session])
            Persistence.saveMessages([ChatMessage(role: .user, content: "仍需保留的消息")], for: session.id)
            let chat = try #require(Persistence.activeGRDBStore())
            try chat.dbPool.write { try $0.execute(sql: "UPDATE sessions SET is_temporary = 1") }
            let copy = try archiveForAutoRecovery(.chat)
            #expect(Persistence.suggestedQuarantinedDatabaseRecovery() == nil)
            try chat.dbPool.write { try $0.execute(sql: "DELETE FROM messages") }
            let item = try #require(Persistence.suggestedQuarantinedDatabaseRecovery()?.items.first)
            #expect(item.id == copy.id)
            #expect(item.health == .readable(sessionCount: 0, messageCount: 1, providerCount: 0, modelCount: 0, memoryCount: 0))
        }
    }

    @Test("记忆库按记忆条数判断，其他分库启动受阻时隐藏整组建议")
    func autoRecoveryRequiresEmptyMemoryAndReadyStartup() throws {
        try withAutoRecoveryTestStores {
            Persistence.bootstrapGRDBStoreOnLaunch()
            let memory = try #require(Persistence.activeAuxiliaryStore(kind: .memory))
            try memory.write { db in
                try db.execute(sql: """
                    INSERT INTO memory_items(id, content, embedding_data, created_at, is_archived)
                    VALUES (?, '历史记忆', X'00000000', 0, 0)
                    """, arguments: [UUID().uuidString])
            }
            let copy = try archiveForAutoRecovery(.memory)
            #expect(Persistence.suggestedQuarantinedDatabaseRecovery() == nil)
            try memory.write { try $0.execute(sql: "DELETE FROM memory_items") }
            let item = try #require(Persistence.suggestedQuarantinedDatabaseRecovery()?.items.first)
            #expect(item.id == copy.id)
            #expect(item.health == .readable(sessionCount: 0, messageCount: 0, providerCount: 0, modelCount: 0, memoryCount: 1))
            Persistence.recordDatabaseFailure(POSIXError(.EACCES), kind: .chat)
            #expect(Persistence.suggestedQuarantinedDatabaseRecovery() == nil)
            #expect(Persistence.retryPendingLaunchDatabaseCheck())
            #expect(Persistence.suggestedQuarantinedDatabaseRecovery()?.items == [item])
        }
    }

    @Test("批量恢复拒绝空选择、重复分库及无效副本，第二库准备失败后保留整组")
    func autoRecoveryRejectsInvalidSelectionsAtomically() throws {
        try withAutoRecoveryTestStores {
            Persistence.bootstrapGRDBStoreOnLaunch()
            let session = ChatSession(id: UUID(), name: "隔离会话", isTemporary: false)
            Persistence.saveChatSessions([session])
            let first = try archiveForAutoRecovery(.chat)
            let second = try archiveForAutoRecovery(.chat)
            let damaged = try archiveForAutoRecovery(.config)
            try Persistence.removeSQLiteDatabaseAndSidecarsIfPresent(at: damaged.url)
            try Data("损坏配置".utf8).write(to: damaged.url)
            let current = ChatSession(id: UUID(), name: "活动会话", isTemporary: false)
            Persistence.saveChatSessions([current])
            for ids in [[], [first.id, second.id], [first.id, first.id], ["chat/../invalid.sqlite"], [first.id, damaged.id]] {
                #expect(throws: Persistence.DatabaseRecoveryError.self) { try Persistence.restoreQuarantinedDatabases(ids: ids) }
                #expect(Persistence.loadChatSessions().map(\.id) == [current.id])
                for entry in [first, second, damaged] { #expect(FileManager.default.fileExists(atPath: entry.url.path)) }
            }
        }
    }

    @Test("两库已安装后若第二组源文件无法清理，回滚活动库并归还第一组隔离文件")
    func autoRecoveryRollsBackInstalledGroupOnCleanupFailure() throws {
        try withAutoRecoveryTestStores {
            Persistence.bootstrapGRDBStoreOnLaunch()
            let old = ChatSession(id: UUID(), name: "隔离会话", isTemporary: false)
            let current = ChatSession(id: UUID(), name: "活动会话", isTemporary: false)
            let key = AppConfigKey.restoreLastSessionWithinMinutes.rawValue
            Persistence.saveChatSessions([old])
            try #require(Persistence.writeAppConfig(key: key, integer: 15))
            let chat = try archiveForAutoRecovery(.chat)
            let config = try archiveForAutoRecovery(.config)
            let initialIDs = Set(Persistence.quarantineEntries().map(\.id))
            Persistence.saveChatSessions([current])
            try #require(Persistence.writeAppConfig(key: key, integer: 30))

            try Persistence.databaseReplacementLock.withLock {
                try Persistence.withQuarantineWorkingDirectory { directory in
                    var reachedCleanup = false
                    #expect(throws: Error.self) {
                        try Persistence.installRecoveryDatabases(alwaysArchive: false, directory: directory, finalize: {
                            #expect(Persistence.loadChatSessions().map(\.id) == [old.id])
                            #expect(Persistence.readAppConfigInteger(key: key) == 15)
                            // 模拟准备完成后第二份源主文件被移走，第一组已进入暂存目录。
                            let missing = Persistence.QuarantineEntry(kind: .config, url: config.url.appendingPathExtension("missing"),
                                                                      modified: config.modified, bytes: config.bytes, hasWAL: false)
                            reachedCleanup = true
                            _ = try Persistence.stageQuarantineFilesForRemoval([chat, missing])
                        }) {
                            try [chat, config].map { entry in
                                (entry.kind, try Persistence.prepareRecoveryDatabase(kind: entry.kind, source: entry.url, directory: directory))
                            }
                        }
                    }
                    #expect(reachedCleanup)
                }
            }
            #expect(Persistence.loadChatSessions().map(\.id) == [current.id])
            #expect(Persistence.readAppConfigInteger(key: key) == 30)
            #expect(Set(Persistence.quarantineEntries().map(\.id)) == initialIDs)
            #expect(try Persistence.quarantineEntry(id: chat.id).bytes == chat.bytes)
        }
    }

    private func withAutoRecoveryTestStores(_ body: () throws -> Void) throws {
        cleanup(sessions: [])
        let existing = Set(Persistence.quarantineEntries().map(\.id))
        defer {
            for entry in Persistence.quarantineEntries() where !existing.contains(entry.id) {
                try? Persistence.deleteQuarantinedDatabase(id: entry.id)
            }
            cleanup(sessions: [])
        }
        if !existing.isEmpty { Persistence.dismissQuarantinedDatabaseAutoRecovery(ids: Array(existing)) }
        try body()
    }

    private func archiveForAutoRecovery(_ kind: QuarantinedDatabaseKind, time: String = "2026-06-01T00-00-00Z") throws
        -> Persistence.QuarantineEntry {
        let pool: DatabasePool
        switch kind {
        case .chat: pool = try #require(Persistence.activeGRDBStore()).dbPool
        case .config: pool = try #require(Persistence.activeAuxiliaryStore(kind: .config)).dbPool
        case .memory: pool = try #require(Persistence.activeAuxiliaryStore(kind: .memory)).dbPool
        }
        let name = "\(kind.rawValue)-store-\(time)-\(UUID().uuidString).sqlite"
        let copy = try Persistence.quarantineDirectory(for: kind).appendingPathComponent(name)
        try pool.barrierWriteWithoutTransaction { _ in
            try Persistence.copySQLiteFileAndSidecarsIfExists(at: Persistence.databaseURL(for: kind), to: copy)
        }
        return try Persistence.quarantineEntry(id: kind.rawValue + "/" + name)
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
            let (marker, userVersion) = try restored.read { db in
                (
                    try String.fetchOne(db, sql: "SELECT value FROM marker"),
                    try Int.fetchOne(db, sql: "PRAGMA user_version")
                )
            }
            #expect(marker == "原始记录")
            #expect(userVersion == 12)
        }
    }

    @Test("干净关闭后缺少 WAL 侧文件的三个 WAL 分库可正常通过启动检查、只读预览、备份与隔离恢复")
    func cleanlyClosedWALDatabasesPassLaunchCheckAndReadOnlyInspection() throws {
        try withAutoRecoveryTestStores {
            Persistence.bootstrapGRDBStoreOnLaunch()
            let session = ChatSession(id: UUID(), name: "干净关闭的会话", isTemporary: false)
            let provider = Provider(name: "干净关闭的提供商", baseURL: "https://example.com", apiKeys: [], apiFormat: "openai-compatible",
                                    models: [Model(modelName: "测试模型")])
            Persistence.saveChatSessions([session])
            Persistence.saveMessages([ChatMessage(role: .user, content: "仍在主库中的消息")], for: session.id)
            ConfigLoader.saveProvider(provider)
            let memory = try #require(Persistence.activeAuxiliaryStore(kind: .memory))
            try memory.write { db in
                try db.execute(sql: """
                    INSERT INTO memory_items(id, content, embedding_data, created_at, is_archived)
                    VALUES (?, '干净关闭的记忆', X'00000000', 0, 0)
                    """, arguments: [UUID().uuidString])
            }

            try Persistence.closeActiveStoresForSnapshotRestore()
            Persistence.resetGRDBStoreForTests()

            for kind in Persistence.LaunchDatabaseKind.allCases {
                let url = Persistence.databaseURL(for: kind)
                Persistence.removeSQLiteSidecars(at: url)
                let header = try Data(contentsOf: url).prefix(20)
                #expect(Array(header.suffix(2)) == [2, 2])
                try Persistence.checkDatabaseIntegrity(at: url, encrypted: false)
                let tableCount: Int = try Persistence.withRawDatabase(at: url, readOnly: true) { db in
                    try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sqlite_master") ?? 0
                }
                #expect(tableCount > 0)
            }

            try Persistence.withQuarantineWorkingDirectory { directory in
                let backup = directory.appendingPathComponent("chat-backup.sqlite")
                try Persistence.copyDatabaseForLaunchBackup(
                    sourceURL: Persistence.databaseURL(for: .chat),
                    destinationURL: backup,
                    encrypted: false,
                    destinationEncrypted: false
                )
                try Persistence.checkDatabaseIntegrity(at: backup, encrypted: false)
            }

            Persistence.bootstrapGRDBStoreOnLaunch()
            #expect(Persistence.currentLaunchUnavailableIssue() == nil)
            #expect(Persistence.currentLaunchRecoveryRequest() == nil)
            #expect(Persistence.loadChatSessions().map(\.id) == [session.id])
            #expect(ConfigLoader.readProviders()?.map(\.id) == [provider.id])

            let chatStore = try #require(Persistence.activeGRDBStore())
            try chatStore.dbPool.barrierWriteWithoutTransaction { db in
                _ = try db.checkpoint(.truncate)
            }
            let archived = try archiveForAutoRecovery(.chat)
            Persistence.removeSQLiteSidecars(at: archived.url)
            try chatStore.dbPool.write { db in
                try db.execute(sql: "DELETE FROM messages")
                try db.execute(sql: "DELETE FROM sessions")
            }
            let suggestion = try #require(Persistence.suggestedQuarantinedDatabaseRecovery())
            #expect(suggestion.items.map(\.id) == [archived.id])
            _ = try Persistence.restoreQuarantinedDatabases(ids: [archived.id])
            #expect(Persistence.loadChatSessions().map(\.id) == [session.id])
        }
    }

    @Test("干净关闭后缺少 WAL 侧文件的加密 WAL 库可通过完整性检查")
    func cleanlyClosedEncryptedWALDatabasePassesIntegrityCheck() throws {
        try Persistence.withQuarantineWorkingDirectory { directory in
            let encryptedURL = directory.appendingPathComponent("encrypted-wal.sqlite")
            let passphrase = Data(UUID().uuidString.utf8)
            let config = Persistence.makeEncryptedDatabaseConfiguration(passphrase: passphrase)
            let pool = try DatabasePool(path: encryptedURL.path, configuration: config)
            try pool.write { db in
                try db.execute(sql: "CREATE TABLE secret(v TEXT); INSERT INTO secret VALUES ('ok')")
            }
            try pool.close()
            Persistence.removeSQLiteSidecars(at: encryptedURL)

            try Persistence.checkDatabaseIntegrity(at: encryptedURL, encrypted: true, passphrase: passphrase)
            #expect(Persistence.isDatabaseHealthy(at: encryptedURL, encrypted: true, passphrase: passphrase))
        }
    }

    @Test("从加密 DatabasePool 导出明文快照新文件不会因只读 ATTACH 报 SQLite 14")
    func exportEncryptedPoolToPlainDatabaseCreatesNewPlainSnapshot() throws {
        try Persistence.withQuarantineWorkingDirectory { directory in
            let encryptedURL = directory.appendingPathComponent("encrypted-source.sqlite")
            let exportedURL = directory.appendingPathComponent("Payload").appendingPathComponent("chat-store.sqlite")
            try FileManager.default.createDirectory(
                at: exportedURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let passphrase = Data(UUID().uuidString.utf8)
            let config = Persistence.makeEncryptedDatabaseConfiguration(passphrase: passphrase)
            let pool = try DatabasePool(path: encryptedURL.path, configuration: config)
            defer { try? pool.close() }
            try pool.write { db in
                try db.execute(sql: "CREATE TABLE marker(value TEXT); INSERT INTO marker VALUES ('快照导出'); PRAGMA user_version=7")
            }

            try Persistence.exportEncryptedPoolToPlainDatabase(sourcePool: pool, destinationURL: exportedURL)
            #expect(Persistence.isDatabaseHealthy(at: exportedURL, encrypted: false))
            let exported: (String?, Int?) = try Persistence.withReadOnlyInspectionQueue(at: exportedURL, encrypted: false) { queue in
                try queue.read { db in
                    (
                        try String.fetchOne(db, sql: "SELECT value FROM marker"),
                        try Int.fetchOne(db, sql: "PRAGMA user_version")
                    )
                }
            }
            #expect(exported.0 == "快照导出")
            #expect(exported.1 == 7)
        }
    }
}
