// ============================================================================
// PersistenceMigrationBackupTests.swift
// ============================================================================
// ETOS LLM Studio
//
// 本文件负责持久化旧数据迁移、启动备份与恢复相关测试。
// ============================================================================

import Testing
import Foundation
import GRDB
import ZIPFoundation
@testable import ETOSCore

extension PersistenceTests {
    @Test("启动备份跨启动复用未变副本，提交变化或副本损坏后重建")
    func testLaunchBackupReusesOnlyUnchangedHealthySnapshot() throws {
        cleanup(sessions: [])
        let previousBackupEnabled = enableLaunchBackupForTest()
        let previousOverride = Persistence.grdbEnabledOverrideForTests
        let session = ChatSession(id: UUID(), name: "备份版本测试", isTemporary: false)
        Persistence.grdbEnabledOverrideForTests = true
        Persistence.resetGRDBStoreForTests()
        defer {
            restoreLaunchBackupAfterTest(previousBackupEnabled)
            Persistence.grdbEnabledOverrideForTests = previousOverride
            Persistence.resetGRDBStoreForTests()
            cleanup(sessions: [session])
        }

        Persistence.saveChatSessions([session])
        Persistence.saveMessages([ChatMessage(role: .user, content: "原内容")], for: session.id)
        Persistence.bootstrapGRDBStoreOnLaunch()
        Persistence.createLaunchBackupPointIfEnabled()
        let backupDate = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: backupDate], ofItemAtPath: chatStoreBackupSQLiteURL.path)
        let originalBackup = try Data(contentsOf: chatStoreBackupSQLiteURL)
        let originalRevision = try Persistence.withRawDatabase(at: chatStoreSQLiteURL, readOnly: true) {
            try LaunchBackupRevisionTracking.read(in: $0)
        }
        let originalSchema = sqliteCount(chatStoreSQLiteURL, sql: "PRAGMA schema_version")
        #expect(sqliteCount(chatStoreSQLiteURL, sql: "SELECT schema_version FROM _etos_launch_backup_revision") == originalSchema)
        let originalSchemaSQL = try Persistence.withRawDatabase(at: chatStoreSQLiteURL, readOnly: true) {
            try String.fetchAll($0, sql: "SELECT sql FROM sqlite_master WHERE sql IS NOT NULL ORDER BY name")
        }

        Persistence.resetGRDBStoreForTests()
        Persistence.bootstrapGRDBStoreOnLaunch()
        let reopenedRevision = try Persistence.withRawDatabase(at: chatStoreSQLiteURL, readOnly: true) {
            try LaunchBackupRevisionTracking.read(in: $0)
        }
        #expect(reopenedRevision == originalRevision)
        let reopenedSchemaSQL = try Persistence.withRawDatabase(at: chatStoreSQLiteURL, readOnly: true) {
            try String.fetchAll($0, sql: "SELECT sql FROM sqlite_master WHERE sql IS NOT NULL ORDER BY name")
        }
        #expect(reopenedSchemaSQL == originalSchemaSQL)
        #expect(LaunchBackupRevisionTracking.matches(try #require(reopenedRevision), backupURL: chatStoreBackupSQLiteURL))
        let preparedRevision = try LaunchBackupRevisionTracking.prepare(at: chatStoreSQLiteURL)
        #expect(preparedRevision == reopenedRevision)
        Persistence.createLaunchBackupPointIfEnabled()
        #expect(try Data(contentsOf: chatStoreBackupSQLiteURL) == originalBackup)
        #expect(try FileManager.default.attributesOfItem(atPath: chatStoreBackupSQLiteURL.path)[.modificationDate] as? Date == backupDate)

        Persistence.saveMessages([ChatMessage(role: .user, content: "新内容")], for: session.id)
        Persistence.resetLaunchBackupStateForSnapshotRestore()
        Persistence.createLaunchBackupPointIfEnabled()
        #expect(sqliteCount(chatStoreBackupSQLiteURL, sql: "SELECT COUNT(*) FROM messages WHERE content = '新内容'") == 1)

        try Data("损坏的副本".utf8).write(to: chatStoreBackupSQLiteURL, options: .atomic)
        Persistence.resetLaunchBackupStateForSnapshotRestore()
        Persistence.createLaunchBackupPointIfEnabled()
        #expect(Persistence.isDatabaseHealthy(at: chatStoreBackupSQLiteURL))
        #expect(sqliteCount(chatStoreBackupSQLiteURL, sql: "SELECT COUNT(*) FROM messages WHERE content = '新内容'") == 1)

        try FileManager.default.removeItem(at: chatStoreBackupSQLiteURL)
        Persistence.resetLaunchBackupStateForSnapshotRestore()
        Persistence.createLaunchBackupPointIfEnabled()
        #expect(sqliteCount(chatStoreBackupSQLiteURL, sql: "SELECT COUNT(*) FROM messages WHERE content = '新内容'") == 1)
    }

    @Test("GRDB 启动迁移后自动清理旧 JSON 会话文件")
    func testBootstrapGRDBImportAndCleanupLegacyJSON() async throws {
        cleanup(sessions: [])

        let sessionID = UUID()
        let legacySession = ChatSession(id: sessionID, name: "Legacy JSON Session", isTemporary: false)
        let legacyMessages = [
            ChatMessage(role: .user, content: "legacy-user"),
            ChatMessage(role: .assistant, content: "legacy-assistant")
        ]

        let legacySessionsData = try JSONEncoder().encode([legacySession])
        try legacySessionsData.write(to: legacySessionsIndexURL, options: .atomic)

        let legacyMessagesData = try JSONEncoder().encode(legacyMessages)
        try legacyMessagesData.write(to: legacyMessageFileURL(sessionID), options: .atomic)

        let previousOverride = Persistence.grdbEnabledOverrideForTests
        Persistence.grdbEnabledOverrideForTests = true
        Persistence.resetGRDBStoreForTests()
        defer {
            Persistence.grdbEnabledOverrideForTests = previousOverride
            Persistence.resetGRDBStoreForTests()
            cleanup(sessions: [legacySession])
        }

        Persistence.bootstrapGRDBStoreOnLaunch()
        _ = try await Persistence.migrateLegacyJSONIncrementally(
            shouldCleanupLegacyJSONAfterImport: true,
            throttleInterval: 0
        )

        let loadedSessions = Persistence.loadChatSessions()
        #expect(loadedSessions.contains(where: { $0.id == sessionID }))

        let loadedMessages = Persistence.loadMessages(for: sessionID)
        #expect(loadedMessages.map(\.content) == ["legacy-user", "legacy-assistant"])

        #expect(FileManager.default.fileExists(atPath: chatStoreSQLiteURL.path))
        #expect(!FileManager.default.fileExists(atPath: legacySessionsIndexURL.path))
        #expect(!FileManager.default.fileExists(atPath: legacyMessageFileURL(sessionID).path))
    }

    @Test("启动备份移除 FTS、保留消息和空闲页，避免再次重写整库")
    func testLaunchBackupCreatesSlimChatStoreBackup() {
        cleanup(sessions: [])

        let previousBackupEnabled = enableLaunchBackupForTest()
        let previousOverride = Persistence.grdbEnabledOverrideForTests
        let session = ChatSession(id: UUID(), name: "Launch Backup Session", isTemporary: false)
        let messages = [
            ChatMessage(role: .user, content: "launch-backup-user"),
            ChatMessage(role: .assistant, content: "launch-backup-assistant")
        ]

        Persistence.grdbEnabledOverrideForTests = true
        Persistence.resetGRDBStoreForTests()
        defer {
            restoreLaunchBackupAfterTest(previousBackupEnabled)
            Persistence.grdbEnabledOverrideForTests = previousOverride
            Persistence.resetGRDBStoreForTests()
            cleanup(sessions: [session])
        }

        Persistence.saveChatSessions([session])
        Persistence.saveMessages(messages, for: session.id)
        Persistence.bootstrapGRDBStoreOnLaunch()
        Persistence.createLaunchBackupPointIfEnabled()

        #expect(FileManager.default.fileExists(atPath: chatStoreBackupSQLiteURL.path))
        #expect(!sqliteExists(chatStoreBackupSQLiteURL, sql: "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'messages_fts'"))
        #expect(!sqliteExists(chatStoreBackupSQLiteURL, sql: "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'messages_fts_rows'"))
        #expect(!sqliteExists(chatStoreBackupSQLiteURL, sql: "SELECT COUNT(*) FROM sqlite_master WHERE type = 'trigger' AND name = 'messages_ai'"))
        #expect(!sqliteExists(chatStoreBackupSQLiteURL, sql: "SELECT COUNT(*) FROM sqlite_master WHERE type = 'trigger' AND name = 'messages_ad'"))
        #expect(!sqliteExists(chatStoreBackupSQLiteURL, sql: "SELECT COUNT(*) FROM sqlite_master WHERE type = 'trigger' AND name = 'messages_au'"))
        #expect(sqliteCount(chatStoreBackupSQLiteURL, sql: "SELECT COUNT(*) FROM messages") == messages.count)
        #expect(sqliteCount(chatStoreBackupSQLiteURL, sql: "PRAGMA freelist_count") > 0)
        // 原库索引不受恢复副本裁剪影响。
        #expect(sqliteExists(chatStoreSQLiteURL, sql: "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'messages_fts'"))
        #expect(sqliteExists(chatStoreSQLiteURL, sql: "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'messages_fts_rows'"))
    }

    @Test("离线快照会打包三处分库并排除 FTS 与向量库")
    func testSnapshotBuilderCreatesOfflineArchive() throws {
        cleanup(sessions: [])

        let previousOverride = Persistence.grdbEnabledOverrideForTests
        let session = ChatSession(id: UUID(), name: "Snapshot Session", isTemporary: false)
        let messages = [
            ChatMessage(role: .user, content: "snapshot-user"),
            ChatMessage(role: .assistant, content: "snapshot-assistant")
        ]

        Persistence.grdbEnabledOverrideForTests = true
        Persistence.resetGRDBStoreForTests()
        defer {
            Persistence.grdbEnabledOverrideForTests = previousOverride
            Persistence.resetGRDBStoreForTests()
            cleanup(sessions: [session])
        }

        Persistence.saveChatSessions([session])
        Persistence.saveMessages(messages, for: session.id)
        #expect(Persistence.saveAuxiliaryBlob(["theme": "dark"], forKey: "providers_v1"))
        try ConversationMemoryManager.saveUserProfile(
            content: "偏好离线快照。",
            sourceSessionID: session.id
        )

        let result = try SnapshotBuilder.buildSnapshotResult()
        defer { removeIfExists(result.fileURL) }

        #expect(result.backupKind == .database)
        #expect(Set(result.includedDatabaseNames) == ["chat-store.sqlite", "config-store.sqlite", "memory-store.sqlite"])
        #expect(result.includedFilePaths.isEmpty)

        let extractedDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("snapshot-content-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: extractedDirectory, withIntermediateDirectories: true)
        defer { removeIfExists(extractedDirectory) }
        let archive = try Archive(url: result.fileURL, accessMode: .read)
        let chatEntry = try #require(archive["Databases/chat-store.sqlite"])
        let exportedChatURL = extractedDirectory.appendingPathComponent("chat-store.sqlite")
        _ = try archive.extract(chatEntry, to: exportedChatURL)
        #expect(Persistence.isDatabaseHealthy(at: exportedChatURL, encrypted: false))
        #expect(sqliteCount(exportedChatURL, sql: "SELECT COUNT(*) FROM messages") == messages.count)
        #expect(sqliteCount(exportedChatURL, sql: "PRAGMA freelist_count") == 0)
        #expect(!sqliteExists(exportedChatURL, sql: "SELECT COUNT(*) FROM sqlite_master WHERE name = 'messages_fts'"))
        #expect(!sqliteExists(exportedChatURL, sql: "SELECT COUNT(*) FROM sqlite_master WHERE name = 'messages_fts_rows'"))
        // 瘦身只能发生在快照副本上，原库搜索能力必须保留。
        #expect(sqliteExists(chatStoreSQLiteURL, sql: "SELECT COUNT(*) FROM sqlite_master WHERE name = 'messages_fts'"))
    }

    @Test("完整快照会打包用户文件并可恢复")
    func testFullSnapshotIncludesAndRestoresUserFiles() throws {
        cleanup(sessions: [])

        let previousOverride = Persistence.grdbEnabledOverrideForTests
        let session = ChatSession(id: UUID(), name: "Full Snapshot Session", isTemporary: false)
        let backgroundURL = documentsDirectory
            .appendingPathComponent("Backgrounds", isDirectory: true)
            .appendingPathComponent("full-snapshot-bg.png", isDirectory: false)
        let imageURL = documentsDirectory
            .appendingPathComponent("ImageFiles", isDirectory: true)
            .appendingPathComponent("full-snapshot-image.png", isDirectory: false)
        let fileURL = documentsDirectory
            .appendingPathComponent("FileAttachments", isDirectory: true)
            .appendingPathComponent("full-snapshot-note.txt", isDirectory: false)
        let vectorURL = memoryDirectory.appendingPathComponent("memory_vectors.sqlite", isDirectory: false)

        Persistence.grdbEnabledOverrideForTests = true
        Persistence.resetGRDBStoreForTests()
        defer {
            Persistence.grdbEnabledOverrideForTests = previousOverride
            Persistence.resetGRDBStoreForTests()
            cleanup(sessions: [session])
            removeIfExists(backgroundURL)
            removeIfExists(imageURL)
            removeIfExists(fileURL)
            removeIfExists(vectorURL)
        }

        Persistence.saveChatSessions([session])
        Persistence.saveMessages([ChatMessage(role: .user, content: "full-snapshot")], for: session.id)
        try FileManager.default.createDirectory(
            at: backgroundURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: imageURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: vectorURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("background-data".utf8).write(to: backgroundURL, options: .atomic)
        try Data("image-data".utf8).write(to: imageURL, options: .atomic)
        try Data("file-data".utf8).write(to: fileURL, options: .atomic)
        try Data("vector-data".utf8).write(to: vectorURL, options: .atomic)

        let result = try SnapshotBuilder.buildSnapshotResult(kind: .full)
        let snapshotURL = result.fileURL
        defer { removeIfExists(snapshotURL) }

        let filePaths = Set(result.includedFilePaths)
        #expect(result.backupKind == .full)
        #expect(filePaths.contains("Backgrounds/full-snapshot-bg.png"))
        #expect(filePaths.contains("ImageFiles/full-snapshot-image.png"))
        #expect(filePaths.contains("FileAttachments/full-snapshot-note.txt"))
        #expect(filePaths.contains("Memory/memory_vectors.sqlite"))

        try Data("changed".utf8).write(to: backgroundURL, options: .atomic)
        try FileManager.default.removeItem(at: imageURL)
        try FileManager.default.removeItem(at: fileURL)
        try FileManager.default.removeItem(at: vectorURL)

        try SnapshotRestoreService.restorePlainSnapshot(from: snapshotURL)

        #expect(try Data(contentsOf: backgroundURL) == Data("background-data".utf8))
        #expect(try Data(contentsOf: imageURL) == Data("image-data".utf8))
        #expect(try Data(contentsOf: fileURL) == Data("file-data".utf8))
        #expect(try Data(contentsOf: vectorURL) == Data("vector-data".utf8))
    }

    @Test("数据库物理加密可在三处分库间启用并关闭")
    @MainActor
    func testDatabaseEncryptionMigrationRoundTrip() throws {
        cleanup(sessions: [])

        let previousOverride = Persistence.grdbEnabledOverrideForTests
        let previousEncryptionEnabled = AppConfigStore.shared.databaseEncryptionEnabled
        let session = ChatSession(id: UUID(), name: "SQLCipher Migration", isTemporary: false)

        Persistence.grdbEnabledOverrideForTests = true
        Persistence.resetGRDBStoreForTests()
        defer {
            try? DatabaseEncryptionManager.shared.deletePassphraseWithoutVerification()
            AppConfigStore.shared.databaseEncryptionEnabled = previousEncryptionEnabled
            Persistence.grdbEnabledOverrideForTests = previousOverride
            Persistence.resetGRDBStoreForTests()
            cleanup(sessions: [session])
        }

        Persistence.saveChatSessions([session])
        Persistence.saveMessages([ChatMessage(role: .user, content: "encrypt me")], for: session.id)
        #expect(Persistence.saveAuxiliaryBlob(["provider": "local"], forKey: "providers_v1"))
        try ConversationMemoryManager.saveUserProfile(
            content: "SQLCipher profile",
            sourceSessionID: session.id
        )

        try Persistence.setDatabaseEncryptionEnabled(
            passphrase: "database-passphrase",
            confirmation: "database-passphrase"
        )

        #expect(Persistence.isDatabaseHealthy(at: chatStoreSQLiteURL, encrypted: true))
        #expect(Persistence.isDatabaseHealthy(at: configStoreSQLiteURL, encrypted: true))
        #expect(Persistence.isDatabaseHealthy(at: memoryStoreSQLiteURL, encrypted: true))
        #expect(!Persistence.isDatabaseHealthy(at: chatStoreSQLiteURL, encrypted: false))
        #expect(Persistence.loadMessages(for: session.id).first?.content == "encrypt me")
        let encryptedTables = try StorageBrowserSupport.listSQLiteTables(at: chatStoreSQLiteURL)
        #expect(encryptedTables.contains(where: { $0.name == "messages" }))
        let encryptedPage = try StorageBrowserSupport.querySQLitePage(
            at: chatStoreSQLiteURL,
            sql: "SELECT content FROM messages WHERE session_id = '\(session.id.uuidString)'",
            pageIndex: 0,
            pageSize: 10
        )
        #expect(encryptedPage.rows.first?.cells.first?.value == "encrypt me")

        let queryResult = try AppToolManager.querySQLite(
            in: .chat,
            sql: "SELECT content FROM messages WHERE session_id = ?",
            parameters: [.string(session.id.uuidString)],
            maxRows: 10
        )
        let queryRows = queryResult["rows"] as? [[String: Any]] ?? []
        #expect(queryRows.first?["content"] as? String == "encrypt me")

        let updateResult = try AppToolManager.mutateSQLite(
            in: .chat,
            sql: "UPDATE messages SET content = ?, content_versions_json = CAST(? AS BLOB) WHERE session_id = ? AND content = ?",
            parameters: [
                .string("tool-updated"),
                .string("[\"tool-updated\"]"),
                .string(session.id.uuidString),
                .string("encrypt me")
            ],
            allowWithoutWhere: false,
            returningMaxRows: 10
        )
        #expect((updateResult["affectedRows"] as? Int) == 1)
        #expect(Persistence.loadMessages(for: session.id).first?.content == "tool-updated")

        try Persistence.disableDatabaseEncryption(passphrase: "database-passphrase")

        #expect(Persistence.isDatabaseHealthy(at: chatStoreSQLiteURL, encrypted: false))
        #expect(Persistence.isDatabaseHealthy(at: configStoreSQLiteURL, encrypted: false))
        #expect(Persistence.isDatabaseHealthy(at: memoryStoreSQLiteURL, encrypted: false))
        #expect(Persistence.loadMessages(for: session.id).first?.content == "tool-updated")
    }

    @Test("明文离线快照可以恢复三处分库")
    func testSnapshotRestoreInstallsOfflineArchive() throws {
        cleanup(sessions: [])

        let previousOverride = Persistence.grdbEnabledOverrideForTests
        let snapshotSession = ChatSession(id: UUID(), name: "Snapshot Restore Source", isTemporary: false)
        let replacementSession = ChatSession(id: UUID(), name: "Snapshot Restore Target", isTemporary: false)
        let linuxVariable = LocalLinuxEnvironmentVariable(
            name: "RESTORE_TEST_\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))",
            value: "保留 Linux 设置"
        )

        Persistence.grdbEnabledOverrideForTests = true
        Persistence.resetGRDBStoreForTests()
        defer {
            _ = Persistence.deleteLocalLinuxEnvironmentVariable(id: linuxVariable.id)
            Persistence.grdbEnabledOverrideForTests = previousOverride
            Persistence.resetGRDBStoreForTests()
            cleanup(sessions: [snapshotSession, replacementSession])
        }

        Persistence.saveChatSessions([snapshotSession])
        Persistence.saveMessages([ChatMessage(role: .user, content: "snapshot-restore-source")], for: snapshotSession.id)
        #expect(Persistence.saveLocalLinuxEnvironmentVariable(linuxVariable))
        #expect(Persistence.saveAuxiliaryBlob(["value": "snapshot"], forKey: "providers_v1"))
        try ConversationMemoryManager.saveUserProfile(
            content: "恢复源用户画像",
            sourceSessionID: snapshotSession.id
        )

        let snapshotURL = try SnapshotBuilder.buildSnapshot()
        defer { removeIfExists(snapshotURL) }
        #expect(try SnapshotRestoreService.inspectSnapshot(at: snapshotURL).encryptionMode == nil)

        Persistence.saveChatSessions([replacementSession])
        Persistence.saveMessages([ChatMessage(role: .assistant, content: "snapshot-restore-target")], for: replacementSession.id)
        #expect(Persistence.saveAuxiliaryBlob(["value": "target"], forKey: "providers_v1"))
        try ConversationMemoryManager.saveUserProfile(
            content: "恢复前用户画像",
            sourceSessionID: replacementSession.id
        )

        try SnapshotRestoreService.restorePlainSnapshot(from: snapshotURL)

        let restoredSessions = Persistence.loadChatSessions()
        #expect(restoredSessions.contains(where: { $0.id == snapshotSession.id }))
        #expect(!restoredSessions.contains(where: { $0.id == replacementSession.id }))
        #expect(Persistence.loadMessages(for: snapshotSession.id).map(\.content) == ["snapshot-restore-source"])
        #expect(sqliteCount(chatStoreSQLiteURL, sql: "SELECT COUNT(*) FROM messages_fts") == 1)
        let restoredProviderBlob = Persistence.loadAuxiliaryBlob([String: String].self, forKey: "providers_v1")
        #expect(restoredProviderBlob?["value"] == "snapshot")
        let restoredProfile = ConversationMemoryManager.loadUserProfile()
        #expect(restoredProfile?.content == "恢复源用户画像")
        #expect(restoredProfile?.sourceSessionID == snapshotSession.id)
        #expect(Persistence.loadLocalLinuxEnvironmentVariables().contains { $0.id == linuxVariable.id && $0.value == linuxVariable.value })

        // 再经“导入数据”入口恢复同一归档，确认关系表配置也与直接恢复一致。
        #expect(Persistence.deleteLocalLinuxEnvironmentVariable(id: linuxVariable.id))
        do {
            _ = try ThirdPartyImportService.prepareImport(source: .etosBackup, fileURL: snapshotURL)
            Issue.record("快照导入必须进入完整恢复确认")
        } catch let request as SnapshotRestoreRequest {
            try SnapshotRestoreService.restorePlainSnapshot(from: request.fileURL)
        }
        #expect(Persistence.loadLocalLinuxEnvironmentVariables().contains { $0.id == linuxVariable.id && $0.value == linuxVariable.value })
    }

    @Test("数据库物理加密开启时恢复快照会保持三处分库加密")
    @MainActor
    func testSnapshotRestoreKeepsEncryptedDatabasesWhenDatabaseEncryptionIsEnabled() throws {
        cleanup(sessions: [])

        let previousOverride = Persistence.grdbEnabledOverrideForTests
        let previousEncryptionEnabled = AppConfigStore.shared.databaseEncryptionEnabled
        let snapshotSession = ChatSession(id: UUID(), name: "Encrypted Restore Source", isTemporary: false)
        let replacementSession = ChatSession(id: UUID(), name: "Encrypted Restore Target", isTemporary: false)

        Persistence.grdbEnabledOverrideForTests = true
        Persistence.resetGRDBStoreForTests()
        try? DatabaseEncryptionManager.shared.deletePassphraseWithoutVerification()
        AppConfigStore.shared.databaseEncryptionEnabled = false
        defer {
            if DatabaseEncryptionManager.shared.hasStoredPassphrase {
                try? Persistence.disableDatabaseEncryption(passphrase: "database-passphrase")
            }
            try? DatabaseEncryptionManager.shared.deletePassphraseWithoutVerification()
            AppConfigStore.shared.databaseEncryptionEnabled = previousEncryptionEnabled
            Persistence.grdbEnabledOverrideForTests = previousOverride
            Persistence.resetGRDBStoreForTests()
            cleanup(sessions: [snapshotSession, replacementSession])
        }

        Persistence.saveChatSessions([snapshotSession])
        Persistence.saveMessages([ChatMessage(role: .user, content: "encrypted-restore-source")], for: snapshotSession.id)
        #expect(Persistence.saveAuxiliaryBlob(["value": "snapshot"], forKey: "providers_v1"))
        try ConversationMemoryManager.saveUserProfile(
            content: "加密恢复源用户画像",
            sourceSessionID: snapshotSession.id
        )

        let snapshotURL = try SnapshotBuilder.buildSnapshot()
        defer { removeIfExists(snapshotURL) }

        Persistence.saveChatSessions([replacementSession])
        Persistence.saveMessages([ChatMessage(role: .assistant, content: "encrypted-restore-target")], for: replacementSession.id)
        #expect(Persistence.saveAuxiliaryBlob(["value": "target"], forKey: "providers_v1"))
        try ConversationMemoryManager.saveUserProfile(
            content: "加密恢复前用户画像",
            sourceSessionID: replacementSession.id
        )

        try Persistence.setDatabaseEncryptionEnabled(
            passphrase: "database-passphrase",
            confirmation: "database-passphrase"
        )

        try SnapshotRestoreService.restorePlainSnapshot(from: snapshotURL)

        #expect(DatabaseEncryptionManager.shared.hasStoredPassphrase)
        #expect(Persistence.readAppConfigInteger(key: AppConfigKey.databaseEncryptionEnabled.rawValue) == 1)
        #expect(Persistence.isDatabaseHealthy(at: chatStoreSQLiteURL, encrypted: true))
        #expect(Persistence.isDatabaseHealthy(at: configStoreSQLiteURL, encrypted: true))
        #expect(Persistence.isDatabaseHealthy(at: memoryStoreSQLiteURL, encrypted: true))
        #expect(!Persistence.isDatabaseHealthy(at: chatStoreSQLiteURL, encrypted: false))
        #expect(!Persistence.isDatabaseHealthy(at: configStoreSQLiteURL, encrypted: false))
        #expect(!Persistence.isDatabaseHealthy(at: memoryStoreSQLiteURL, encrypted: false))

        let restoredSessions = Persistence.loadChatSessions()
        #expect(restoredSessions.contains(where: { $0.id == snapshotSession.id }))
        #expect(!restoredSessions.contains(where: { $0.id == replacementSession.id }))
        #expect(Persistence.loadMessages(for: snapshotSession.id).map(\.content) == ["encrypted-restore-source"])
        let restoredProviderBlob = Persistence.loadAuxiliaryBlob([String: String].self, forKey: "providers_v1")
        #expect(restoredProviderBlob?["value"] == "snapshot")
        let restoredProfile = ConversationMemoryManager.loadUserProfile()
        #expect(restoredProfile?.content == "加密恢复源用户画像")
        #expect(restoredProfile?.sourceSessionID == snapshotSession.id)
    }

    @Test("简单密码快照加密会写入 ELS1 头并可解密")
    func testSnapshotEncryptorSimplePasswordRoundTrip() throws {
        let plainData = Data("snapshot-plain-payload".utf8)
        let encryptedData = try SnapshotEncryptor.encryptSimplePassword(data: plainData, password: "simple-pass")

        #expect(encryptedData.prefix(4) == Data([0x45, 0x4C, 0x53, 0x31]))
        #expect(encryptedData[4] == SnapshotEncryptor.Mode.simplePassword.rawValue)
        #expect(encryptedData.count == 5 + SnapshotEncryptor.nonceByteCount + plainData.count + SnapshotEncryptor.tagByteCount)
        #expect(try SnapshotEncryptor.encryptedMode(for: encryptedData) == .simplePassword)
        #expect(try SnapshotEncryptor.decrypt(data: encryptedData, password: "simple-pass") == plainData)
        #expect(throws: Error.self) {
            try SnapshotEncryptor.decrypt(data: encryptedData, password: "wrong-pass")
        }
    }

    @Test("加密离线快照可用简单密码恢复")
    func testEncryptedSnapshotRestoreWithSimplePassword() throws {
        cleanup(sessions: [])

        let previousOverride = Persistence.grdbEnabledOverrideForTests
        let snapshotSession = ChatSession(id: UUID(), name: "Encrypted Snapshot Source", isTemporary: false)
        let replacementSession = ChatSession(id: UUID(), name: "Encrypted Snapshot Target", isTemporary: false)

        Persistence.grdbEnabledOverrideForTests = true
        Persistence.resetGRDBStoreForTests()
        defer {
            Persistence.grdbEnabledOverrideForTests = previousOverride
            Persistence.resetGRDBStoreForTests()
            cleanup(sessions: [snapshotSession, replacementSession])
        }

        Persistence.saveChatSessions([snapshotSession])
        Persistence.saveMessages([ChatMessage(role: .user, content: "encrypted-snapshot-source")], for: snapshotSession.id)
        let snapshotURL = try SnapshotBuilder.buildSnapshot()
        defer { removeIfExists(snapshotURL) }

        let encryptedData = try SnapshotEncryptor.encryptSimplePassword(
            data: Data(contentsOf: snapshotURL),
            password: "snapshot-pass"
        )
        try encryptedData.write(to: snapshotURL, options: .atomic)
        #expect(try SnapshotRestoreService.inspectSnapshot(at: snapshotURL).encryptionMode == .simplePassword)

        Persistence.saveChatSessions([replacementSession])
        Persistence.saveMessages([ChatMessage(role: .assistant, content: "encrypted-snapshot-target")], for: replacementSession.id)

        #expect(throws: Error.self) {
            try SnapshotRestoreService.restoreSnapshot(from: snapshotURL, password: nil)
        }
        #expect(Persistence.loadChatSessions().contains(where: { $0.id == replacementSession.id }))

        #expect(throws: Error.self) {
            try SnapshotRestoreService.restoreSnapshot(from: snapshotURL, password: "bad-pass")
        }
        #expect(Persistence.loadChatSessions().contains(where: { $0.id == replacementSession.id }))

        try SnapshotRestoreService.restoreSnapshot(from: snapshotURL, password: "snapshot-pass")

        let restoredSessions = Persistence.loadChatSessions()
        #expect(restoredSessions.contains(where: { $0.id == snapshotSession.id }))
        #expect(!restoredSessions.contains(where: { $0.id == replacementSession.id }))
        #expect(Persistence.loadMessages(for: snapshotSession.id).map(\.content) == ["encrypted-snapshot-source"])
    }

    @Test("高强度密码快照加密使用 PBKDF2 模式并可恢复")
    func testSnapshotEncryptorStrongPasswordRoundTripAndRestore() throws {
        cleanup(sessions: [])

        let plainData = Data("snapshot-strong-payload".utf8)
        let encryptedData = try SnapshotEncryptor.encryptStrongPassword(data: plainData, password: "strong-pass")
        #expect(encryptedData.prefix(4) == Data([0x45, 0x4C, 0x53, 0x31]))
        #expect(encryptedData[4] == SnapshotEncryptor.Mode.pbkdf2Strong.rawValue)
        #expect(encryptedData.count == 5 + SnapshotEncryptor.nonceByteCount + plainData.count + SnapshotEncryptor.tagByteCount)
        #expect(try SnapshotEncryptor.encryptedMode(for: encryptedData) == .pbkdf2Strong)
        #expect(try SnapshotEncryptor.decrypt(data: encryptedData, password: "strong-pass") == plainData)
        #expect(throws: Error.self) {
            try SnapshotEncryptor.decrypt(data: encryptedData, password: "bad-pass")
        }

        let previousOverride = Persistence.grdbEnabledOverrideForTests
        let snapshotSession = ChatSession(id: UUID(), name: "Strong Snapshot Source", isTemporary: false)
        let replacementSession = ChatSession(id: UUID(), name: "Strong Snapshot Target", isTemporary: false)

        Persistence.grdbEnabledOverrideForTests = true
        Persistence.resetGRDBStoreForTests()
        defer {
            Persistence.grdbEnabledOverrideForTests = previousOverride
            Persistence.resetGRDBStoreForTests()
            cleanup(sessions: [snapshotSession, replacementSession])
        }

        Persistence.saveChatSessions([snapshotSession])
        Persistence.saveMessages([ChatMessage(role: .user, content: "strong-snapshot-source")], for: snapshotSession.id)
        let snapshotURL = try SnapshotBuilder.buildSnapshot()
        defer { removeIfExists(snapshotURL) }

        let encryptedSnapshotData = try SnapshotEncryptor.encryptStrongPassword(
            data: Data(contentsOf: snapshotURL),
            password: "strong-snapshot-pass"
        )
        try encryptedSnapshotData.write(to: snapshotURL, options: .atomic)
        #expect(try SnapshotRestoreService.inspectSnapshot(at: snapshotURL).encryptionMode == .pbkdf2Strong)

        Persistence.saveChatSessions([replacementSession])
        Persistence.saveMessages([ChatMessage(role: .assistant, content: "strong-snapshot-target")], for: replacementSession.id)

        try SnapshotRestoreService.restoreSnapshot(from: snapshotURL, password: "strong-snapshot-pass")

        let restoredSessions = Persistence.loadChatSessions()
        #expect(restoredSessions.contains(where: { $0.id == snapshotSession.id }))
        #expect(!restoredSessions.contains(where: { $0.id == replacementSession.id }))
        #expect(Persistence.loadMessages(for: snapshotSession.id).map(\.content) == ["strong-snapshot-source"])
    }

    @Test("启动检测到 chat-store 损坏时会先请求确认再按备份重建")
    func testLaunchBackupRequestsConfirmationBeforeRestoringCorruptedChatStore() throws {
        cleanup(sessions: [])

        let previousBackupEnabled = enableLaunchBackupForTest()
        let previousOverride = Persistence.grdbEnabledOverrideForTests
        let session = ChatSession(id: UUID(), name: "Corrupted Launch Session", isTemporary: false)
        let messages = [
            ChatMessage(role: .user, content: "recover-user"),
            ChatMessage(role: .assistant, content: "recover-assistant")
        ]

        Persistence.grdbEnabledOverrideForTests = true
        Persistence.resetGRDBStoreForTests()
        defer {
            restoreLaunchBackupAfterTest(previousBackupEnabled)
            Persistence.grdbEnabledOverrideForTests = previousOverride
            Persistence.resetGRDBStoreForTests()
            cleanup(sessions: [session])
        }

        Persistence.saveChatSessions([session])
        Persistence.saveMessages(messages, for: session.id)
        Persistence.bootstrapGRDBStoreOnLaunch()
        Persistence.createLaunchBackupPointIfEnabled()
        #expect(FileManager.default.fileExists(atPath: chatStoreBackupSQLiteURL.path))

        try Persistence.closeActiveStoresForSnapshotRestore()
        let existingArchives = Set(Persistence.listQuarantinedDatabases().map(\.id))
        let damaged = Data([0x00, 0x01, 0x02, 0x03, 0x04])
        removeIfExists(chatStoreSQLiteWALURL)
        removeIfExists(chatStoreSQLiteSHMURL)
        try damaged.write(to: chatStoreSQLiteURL, options: .atomic)

        Persistence.resetGRDBStoreForTests()
        Persistence.bootstrapGRDBStoreOnLaunch()

        let request = Persistence.currentLaunchRecoveryRequest()
        #expect(request?.canRestoreFromStartupBackup == true)
        #expect(request?.requiresQuarantineRebuild == false)
        #expect(request?.databaseNames.contains("聊天数据库") == true)
        #expect(request?.message.contains("启动") == true)

        let restoreMessage = try Persistence.restorePendingLaunchBackupRequest()
        let archived = try #require(Persistence.listQuarantinedDatabases().first { !existingArchives.contains($0.id) })
        defer { try? Persistence.deleteQuarantinedDatabase(id: archived.id) }
        #expect(try Data(contentsOf: Persistence.quarantineEntry(id: archived.id).url) == damaged)
        #expect(restoreMessage.contains("聊天数据库"))
        #expect(Persistence.currentLaunchRecoveryRequest() == nil)

        let restoredMessages = Persistence.loadMessages(for: session.id)
        #expect(restoredMessages.map(\.content) == messages.map(\.content))
        let recoveryNotice = Persistence.consumeLaunchRecoveryNotice()
        #expect(recoveryNotice?.contains("聊天数据库") == true)
        #expect(sqliteCount(chatStoreSQLiteURL, sql: "SELECT COUNT(*) FROM messages_fts") == messages.count)
        #expect(sqliteExists(chatStoreSQLiteURL, sql: "SELECT COUNT(*) FROM sqlite_master WHERE type = 'trigger' AND name = 'messages_ai'"))
        #expect(sqliteExists(chatStoreSQLiteURL, sql: "SELECT COUNT(*) FROM sqlite_master WHERE type = 'trigger' AND name = 'messages_ad'"))
        #expect(sqliteExists(chatStoreSQLiteURL, sql: "SELECT COUNT(*) FROM sqlite_master WHERE type = 'trigger' AND name = 'messages_au'"))
    }

    @Test("创建新还原点失败时会保留旧备份")
    func testLaunchBackupKeepsPreviousBackupWhenNewBackupFails() throws {
        cleanup(sessions: [])

        let previousBackupEnabled = enableLaunchBackupForTest()
        let previousOverride = Persistence.grdbEnabledOverrideForTests
        let oldSession = ChatSession(id: UUID(), name: "Old Backup Session", isTemporary: false)
        let oldMessages = [
            ChatMessage(role: .user, content: "stable-old-backup")
        ]
        let newSession = ChatSession(id: UUID(), name: "New Backup Session", isTemporary: false)
        let newMessages = [
            ChatMessage(role: .assistant, content: "should-not-replace-old-backup")
        ]
        var didRestrictBackupDirectory = false

        Persistence.grdbEnabledOverrideForTests = true
        Persistence.resetGRDBStoreForTests()
        defer {
            if didRestrictBackupDirectory {
                try? FileManager.default.setAttributes(
                    [.posixPermissions: 0o755],
                    ofItemAtPath: chatStoreBackupDirectory.path
                )
            }
            restoreLaunchBackupAfterTest(previousBackupEnabled)
            Persistence.grdbEnabledOverrideForTests = previousOverride
            Persistence.resetGRDBStoreForTests()
            cleanup(sessions: [oldSession, newSession])
        }

        Persistence.saveChatSessions([oldSession])
        Persistence.saveMessages(oldMessages, for: oldSession.id)
        Persistence.createLaunchBackupPointIfEnabled()
        #expect(sqliteCount(chatStoreBackupSQLiteURL, sql: "SELECT COUNT(*) FROM messages WHERE content = 'stable-old-backup'") == 1)

        Persistence.saveChatSessions([newSession])
        Persistence.saveMessages(newMessages, for: newSession.id)
        Persistence.resetGRDBStoreForTests()
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o555],
            ofItemAtPath: chatStoreBackupDirectory.path
        )
        didRestrictBackupDirectory = true

        Persistence.createLaunchBackupPointIfEnabled()

        #expect(FileManager.default.fileExists(atPath: chatStoreBackupSQLiteURL.path))
        #expect(sqliteCount(chatStoreBackupSQLiteURL, sql: "SELECT COUNT(*) FROM messages WHERE content = 'stable-old-backup'") == 1)
        #expect(sqliteCount(chatStoreBackupSQLiteURL, sql: "SELECT COUNT(*) FROM messages WHERE content = 'should-not-replace-old-backup'") == 0)
    }

    @Test("启动备份轮换成功后会清理临时文件和上一份备份")
    func testLaunchBackupRotationCleansTemporaryAndPreviousFiles() throws {
        cleanup(sessions: [])

        let previousBackupEnabled = enableLaunchBackupForTest()
        let previousOverride = Persistence.grdbEnabledOverrideForTests
        let oldSession = ChatSession(id: UUID(), name: "Old Rotation Backup", isTemporary: false)
        let newSession = ChatSession(id: UUID(), name: "New Rotation Backup", isTemporary: false)
        let creatingURL = chatStoreBackupSQLiteURL.appendingPathExtension("creating")
        let legacyTemporaryURL = chatStoreBackupSQLiteURL.appendingPathExtension("tmp")
        let previousURL = chatStoreBackupSQLiteURL.appendingPathExtension("previous")

        Persistence.grdbEnabledOverrideForTests = true
        Persistence.resetGRDBStoreForTests()
        defer {
            restoreLaunchBackupAfterTest(previousBackupEnabled)
            Persistence.grdbEnabledOverrideForTests = previousOverride
            Persistence.resetGRDBStoreForTests()
            removeIfExists(creatingURL)
            removeIfExists(legacyTemporaryURL)
            removeIfExists(previousURL)
            cleanup(sessions: [oldSession, newSession])
        }

        Persistence.saveChatSessions([oldSession])
        Persistence.saveMessages([ChatMessage(role: .user, content: "rotation-old-backup")], for: oldSession.id)
        Persistence.createLaunchBackupPointIfEnabled()
        #expect(sqliteCount(chatStoreBackupSQLiteURL, sql: "SELECT COUNT(*) FROM messages WHERE content = 'rotation-old-backup'") == 1)

        try Data([0x01, 0x02, 0x03]).write(to: creatingURL, options: .atomic)
        try Data([0x04, 0x05, 0x06]).write(to: legacyTemporaryURL, options: .atomic)
        try FileManager.default.copyItem(at: chatStoreBackupSQLiteURL, to: previousURL)

        Persistence.resetGRDBStoreForTests()
        Persistence.saveChatSessions([newSession])
        Persistence.saveMessages([ChatMessage(role: .assistant, content: "rotation-new-backup")], for: newSession.id)
        Persistence.createLaunchBackupPointIfEnabled()

        #expect(FileManager.default.fileExists(atPath: chatStoreBackupSQLiteURL.path))
        #expect(!FileManager.default.fileExists(atPath: creatingURL.path))
        #expect(!FileManager.default.fileExists(atPath: legacyTemporaryURL.path))
        #expect(!FileManager.default.fileExists(atPath: previousURL.path))
        #expect(sqliteCount(chatStoreBackupSQLiteURL, sql: "SELECT COUNT(*) FROM messages WHERE content = 'rotation-new-backup'") == 1)
        #expect(sqliteCount(chatStoreBackupSQLiteURL, sql: "SELECT COUNT(*) FROM messages WHERE content = 'rotation-old-backup'") == 0)
    }

    @Test("启动预热不会立即创建还原点")
    func testBootstrapGRDBDoesNotCreateLaunchBackupImmediately() {
        cleanup(sessions: [])

        let previousBackupEnabled = enableLaunchBackupForTest()
        let previousOverride = Persistence.grdbEnabledOverrideForTests
        let session = ChatSession(id: UUID(), name: "Deferred Backup Session", isTemporary: false)
        let messages = [
            ChatMessage(role: .user, content: "deferred-backup-user")
        ]

        Persistence.grdbEnabledOverrideForTests = true
        Persistence.resetGRDBStoreForTests()
        defer {
            restoreLaunchBackupAfterTest(previousBackupEnabled)
            Persistence.grdbEnabledOverrideForTests = previousOverride
            Persistence.resetGRDBStoreForTests()
            cleanup(sessions: [session])
        }

        Persistence.saveChatSessions([session])
        Persistence.saveMessages(messages, for: session.id)
        Persistence.bootstrapGRDBStoreOnLaunch()

        #expect(FileManager.default.fileExists(atPath: chatStoreSQLiteURL.path))
        #expect(!FileManager.default.fileExists(atPath: chatStoreBackupSQLiteURL.path))
    }

    @Test("启动后调度任务会延迟创建还原点")
    func testScheduleLaunchBackupAfterStartupCreatesBackup() async {
        cleanup(sessions: [])

        let previousBackupEnabled = enableLaunchBackupForTest()
        let previousOverride = Persistence.grdbEnabledOverrideForTests
        let session = ChatSession(id: UUID(), name: "Scheduled Backup Session", isTemporary: false)
        let messages = [
            ChatMessage(role: .assistant, content: "scheduled-backup-assistant")
        ]

        Persistence.grdbEnabledOverrideForTests = true
        Persistence.resetGRDBStoreForTests()
        defer {
            restoreLaunchBackupAfterTest(previousBackupEnabled)
            Persistence.grdbEnabledOverrideForTests = previousOverride
            Persistence.resetGRDBStoreForTests()
            cleanup(sessions: [session])
        }

        Persistence.saveChatSessions([session])
        Persistence.saveMessages(messages, for: session.id)
        Persistence.bootstrapGRDBStoreOnLaunch()
        let task = Persistence.scheduleLaunchBackupPointAfterStartupIfEnabled(delay: 0)
        await task?.value

        #expect(FileManager.default.fileExists(atPath: chatStoreBackupSQLiteURL.path))
        #expect(sqliteCount(chatStoreBackupSQLiteURL, sql: "SELECT COUNT(*) FROM messages") == messages.count)
    }
}
