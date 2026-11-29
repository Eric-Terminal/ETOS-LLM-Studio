import Darwin
import Foundation
import GRDB

extension Persistence {
    /// 所有迁移、解密与索引重建都在副本上完成，只有经业务模型验证的单文件库可以安装。
    static func prepareRecoveryDatabase(kind: LaunchDatabaseKind, source: URL?, directory: URL,
                                        configureRecoveredSettings: ((Database) throws -> Void)? = nil) throws -> DatabaseReplacement {
        try DatabaseEncryptionManager.shared.resolveBootstrapStateIfNeeded()
        let encrypted = databaseEncryptionHasStoredPassphrase()
        if encrypted && !DatabaseEncryptionManager.shared.hasAvailablePassphrase {
            throw DatabaseEncryptionManager.DatabaseEncryptionError.passphraseUnavailable
        }

        let target = databaseURL(for: kind)
        let prepared = directory.appendingPathComponent(target.lastPathComponent)
        if let source {
            let copy = directory.appendingPathComponent(UUID().uuidString + ".sqlite")
            guard try databaseFileIsPresent(at: source) else { throw DatabaseRecoveryError.invalidArchive }
            try copySQLiteFileAndSidecarsIfExists(at: source, to: copy)
            let inputEncrypted = try readableQuarantineEncryption(at: copy)
            _ = try quarantineStatistics(at: copy, kind: kind, encrypted: inputEncrypted)
            try copyDatabaseForLaunchBackup(sourceURL: copy, destinationURL: prepared, encrypted: inputEncrypted,
                                            destinationEncrypted: encrypted)
        }
        let configuration = encrypted ? makeEncryptedDatabaseConfiguration() : makePlainDatabaseConfiguration()
        try migrateRecoveryCopy(at: prepared, kind: kind, configuration: configuration, rebuildIndex: source != nil)

        let queue = try DatabaseQueue(path: prepared.path, configuration: configuration)
        defer { try? queue.close() }
        if kind == .config, source != nil {
            try queue.write { db in
                // 在副本上转换旧提供商，避免历史空键遮住另一版本的有效记录。
                if try Bool.fetchOne(db, sql: "SELECT NOT EXISTS (SELECT 1 FROM providers)") == true,
                   let providers = try? legacyQuarantineProviders(in: db), !providers.isEmpty {
                    try ConfigLoader.replaceProvidersInRelationalStore(db, providers: providers)
                    for key in ConfigLoader.legacyProvidersBlobKeys {
                        try db.execute(sql: "DELETE FROM json_blobs WHERE key = ?", arguments: [key])
                    }
                }
                try configureRecoveredSettings?(db)
            }
        }
        try queue.writeWithoutTransaction { db in
            guard try String.fetchOne(db, sql: "PRAGMA journal_mode=DELETE")?.lowercased() == "delete",
                  try String.fetchOne(db, sql: "PRAGMA quick_check(1)") == "ok" else {
                throw DatabaseRecoveryError.integrityCheckFailed
            }
        }
        return DatabaseReplacement(sourceURL: prepared, targetURL: target)
    }

    static func migrateRecoveryCopy(at url: URL, kind: LaunchDatabaseKind, configuration: Configuration, rebuildIndex: Bool) throws {
        switch kind {
        case .chat:
            let store = try PersistenceGRDBStore(chatsDirectory: url.deletingLastPathComponent(),
                                                 configuration: configuration, schedulesMaintenance: false)
            if rebuildIndex { try store.rebuildMessagesFTSIndexForRestore() }
            try store.dbPool.close()
        case .config, .memory:
            let store = try PersistenceAuxiliaryGRDBStore(databaseURL: url, loggerCategory: "DatabaseRecovery",
                                                          configuration: configuration, schedulesMaintenance: false)
            try store.dbPool.close()
        }
    }

    private static func archiveDatabase(at url: URL, kind: LaunchDatabaseKind) throws -> URL {
        let directory = try quarantineDirectory(for: kind)
        try ensureDirectoryExists(directory)
        try protectDatabasePath(directory)
        let date = iso8601Timestamp().replacingOccurrences(of: ":", with: "-")
        let name = "\(kind.rawValue)-store-\(date)-\(UUID().uuidString).sqlite"
        let archived = directory.appendingPathComponent(name)
        do {
            try copySQLiteFileAndSidecarsIfExists(at: url, to: archived)
            _ = try quarantineEntry(id: kind.rawValue + "/" + name)
            try protectDatabaseFiles(at: archived)
            return archived
        } catch {
            try? removeSQLiteDatabaseAndSidecarsIfPresent(at: archived)
            throw error
        }
    }

    private static func activeDatabaseContainsData(at url: URL) throws -> Bool {
        let configuration = databaseEncryptionHasStoredPassphrase() ? makeEncryptedDatabaseConfiguration(readonly: true)
            : makePlainDatabaseConfiguration(readonly: true)
        let queue = try DatabaseQueue(path: url.path, configuration: configuration)
        defer { try? queue.close() }
        return try queue.read { db in
            // 配置项、文件夹、画像等也属于用户数据；跳过派生索引和迁移标记即可判断纯空库。
            let tables = try String.fetchAll(db, sql: """
                SELECT name FROM pragma_table_list WHERE schema = 'main' AND type = 'table'
                AND name NOT GLOB 'sqlite_*' AND name NOT IN
                ('grdb_migrations', '_etos_launch_backup_revision', 'sync_database_metadata', 'messages_fts_rows')
                """)
            for table in tables {
                if try Int.fetchOne(db, sql: "SELECT 1 FROM \(table.quotedDatabaseIdentifier) LIMIT 1") != nil { return true }
            }
            return false
        }
    }

    static func installRecoveryDatabases(alwaysArchive: Bool, directory: URL, finalize: () throws -> Void = {},
                                         prepare: () throws -> [(LaunchDatabaseKind, DatabaseReplacement)]) throws -> [LaunchDatabaseKind: String] {
        var archives: [LaunchDatabaseKind: String] = [:]
        var originals: [LaunchDatabaseKind: URL] = [:]
        var attempted: [LaunchDatabaseKind] = []
        let manager = FileManager.default
        func replaceAndReopen(_ operation: () throws -> Void) throws {
            // 即使准备副本就失败，离开关闭窗口后也要重新打开原活动库。
            defer {
                launchBackupAndRecoveryLock.withLock { hasPreparedLaunchDatabases = false }
                bootstrapGRDBStoreOnLaunch()
            }
            try withClosedStoresForDatabaseReplacement(operation)
        }
        func rollback() throws {
            var firstError: Error?
            for kind in attempted.reversed() {
                let target = databaseURL(for: kind)
                do {
                    try removeSQLiteDatabaseAndSidecarsIfPresent(at: target)
                    if let original = originals[kind] { try copySQLiteFileAndSidecarsIfExists(at: original, to: target) }
                } catch {
                    firstError = firstError ?? error
                }
            }
            if let firstError { throw firstError }
            // 回滚全部成功后，才可以删除刚为这次替换建立的归档。
            for kind in archives.keys {
                if let archive = originals[kind] { try removeSQLiteDatabaseAndSidecarsIfPresent(at: archive) }
            }
        }
        try replaceAndReopen {
            let prepared = try prepare()
            do {
                for (kind, replacement) in prepared {
                    let url = replacement.targetURL
                    guard try databaseFileIsPresent(at: url) else { continue }
                    // 读锁超时或文件保护错误均不能作为活动库为空或可安全替换的依据。
                    let shouldArchive: Bool
                    do {
                        let containsData = try activeDatabaseContainsData(at: url)
                        shouldArchive = alwaysArchive || containsData
                    } catch {
                        guard classifyDatabaseFailure(error, at: url) == .corruption else { throw error }
                        shouldArchive = true
                    }
                    if shouldArchive {
                        let archive = try archiveDatabase(at: url, kind: kind)
                        originals[kind] = archive
                        archives[kind] = archive.lastPathComponent
                    } else {
                        let saved = directory.appendingPathComponent("original-" + url.lastPathComponent)
                        try copySQLiteFileAndSidecarsIfExists(at: url, to: saved)
                        originals[kind] = saved
                    }
                }
                for (kind, replacement) in prepared {
                    let target = replacement.targetURL
                    let staged = target.deletingLastPathComponent().appendingPathComponent("." + UUID().uuidString)
                    defer { try? manager.removeItem(at: staged) }
                    try manager.copyItem(at: replacement.sourceURL, to: staged)
                    try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staged.path)
                    try protectDatabasePath(staged)
                    attempted.append(kind)
                    for suffix in ["-wal", "-shm"] {
                        try removeItemIfExists(at: URL(fileURLWithPath: target.path + suffix))
                    }
                    // 同卷 rename 保持主文件名原子可见；旧 WAL 不能附着到新主库上。
                    guard rename(staged.path, target.path) == 0 else {
                        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                    }
                    try checkDatabaseIntegrity(at: target, encrypted: databaseEncryptionHasStoredPassphrase())
                }
            } catch {
                try rollback()
                throw error
            }
            resetLaunchBackupStateForSnapshotRestore()
        }
        // 在回滚副本有效期内用真实业务连接重新引导；临时目录可写并不能证明活动目录可写。
        do {
            guard !DatabaseEncryptionManager.shared.requiresManualUnlock, !attempted.contains(where: isDatabaseBlocked) else {
                throw DatabaseRecoveryError.unavailable
            }
            try finalize()
        } catch {
            try replaceAndReopen {
                try rollback()
                resetLaunchBackupStateForSnapshotRestore()
            }
            throw error
        }
        return archives
    }

    @discardableResult
    static func notifyDatabaseRecovery(
        _ kinds: [LaunchDatabaseKind],
        notificationCenter: NotificationCenter = .default
    ) -> Task<Void, Never> {
        for kind in kinds {
            switch kind {
            case .chat: WatchDatabaseSyncService.markDatabaseChanged(.chat)
            case .config: WatchDatabaseSyncService.markDatabaseChanged(.config)
            case .memory: WatchDatabaseSyncService.markDatabaseChanged(.memory)
            }
        }
        postCloudSyncLocalDataDidChange(notificationCenter: notificationCenter)
        return Task { @MainActor in
            if kinds.contains(.config) {
                await AppConfigStore.shared.reloadFromPersistentStoreAndWait()
                notificationCenter.post(name: .providerConfigurationDidChange, object: nil)
            }
            notificationCenter.post(name: .snapshotRestoreDidFinish, object: nil)
        }
    }

    public static func restoreQuarantinedDatabase(id: String) throws -> QuarantinedDatabaseRestoreResult {
        let result = try restoreQuarantineSelection([id])
        let kind = result.kinds[0]
        return QuarantinedDatabaseRestoreResult(kind: kind, restoredMessage: result.message,
                                                archivedPreviousActiveDatabaseFileName: result.archives[kind])
    }

    public static func restoreQuarantinedDatabases(ids: [String]) throws -> String {
        let result = try restoreQuarantineSelection(ids)
        guard !result.archives.isEmpty else { return result.message }
        return String(format: NSLocalizedString("%@\n原活动数据库已自动归档保留在隔离区。", comment: ""), result.message)
    }

    private static func restoreQuarantineSelection(_ ids: [String]) throws
        -> (kinds: [LaunchDatabaseKind], archives: [LaunchDatabaseKind: String], message: String) {
        let kinds = try ids.map { try parseQuarantineID($0).kind }
        guard !kinds.isEmpty, Set(kinds).count == kinds.count else { throw DatabaseRecoveryError.invalidSelection }
        func restore() throws -> ([LaunchDatabaseKind], [LaunchDatabaseKind: String], String) {
            try databaseReplacementLock.withLock {
                let entries = try ids.map { try quarantineEntry(id: $0) }
                return try withQuarantineWorkingDirectory { directory in
                    let restoredIDs = Set(ids)
                    var remembered = dismissedQuarantineIDs
                    if kinds.contains(.config), activeAuxiliaryStore(kind: .config) != nil {
                        remembered = try currentDismissedQuarantineIDs()
                    }
                    var restoredDismissals: Set<String>?
                    var trash: [URL] = []
                    let archives = try installRecoveryDatabases(alwaysArchive: false, directory: directory, finalize: {
                        trash = try stageQuarantineFilesForRemoval(entries)
                    }) {
                        try entries.map { entry in
                            let replacement = try prepareRecoveryDatabase(kind: entry.kind, source: entry.url, directory: directory) { db in
                                restoredDismissals = try mergeQuarantineDismissals(in: db, remembering: remembered, removing: restoredIDs)
                            }
                            return (entry.kind, replacement)
                        }
                    }
                    if let restoredDismissals {
                        dismissedQuarantineIDs = restoredDismissals
                    } else {
                        persistCurrentQuarantineDismissals(removing: restoredIDs)
                    }
                    var format = NSLocalizedString("已从隔离副本恢复%@。", comment: "")
                    for url in trash {
                        do { try FileManager.default.removeItem(at: url) }
                        catch { format = NSLocalizedString("%@已恢复，隔离副本未能完全清理。", comment: "") }
                    }
                    notifyDatabaseRecovery(kinds)
                    return (kinds, archives, String(format: format, localizedDatabaseList(kinds)))
                }
            }
        }
        return try withLocalizedRecoveryErrors {
            if kinds.contains(.memory) {
                return try MemoryManager.withCurrentInstancePausedForSnapshotRestore(restore)
            }
            return try restore()
        }
    }

    static func resolvePendingLaunchDatabases(useBackup: Bool) throws -> String {
        let approved = launchBackupAndRecoveryLock.withLock {
            LaunchDatabaseKind.allCases.filter { kind in
                guard let failure = launchFailures[kind] else { return false }
                return failure.category != .unavailable && (!useBackup || failure.hasBackup)
            }
        }
        guard !approved.isEmpty else {
            if useBackup && hasPendingLaunchRecoveryRequest() { throw DatabaseRecoveryError.noBackup }
            return NSLocalizedString("没有待恢复的启动备份。", comment: "")
        }
        func resolve() throws -> String {
            try databaseReplacementLock.withLock {
                // 确认弹窗可能停留很久，已恢复或变为暂时不可用的库均不能被旧确认覆盖。
                retryPendingLaunchDatabaseCheck()
                let kinds = launchBackupAndRecoveryLock.withLock {
                    approved.filter { kind in
                        guard let failure = launchFailures[kind] else { return false }
                        return failure.category != .unavailable && (!useBackup || failure.hasBackup)
                    }
                }
                guard !kinds.isEmpty else {
                    if currentLaunchUnavailableIssue() != nil { throw DatabaseRecoveryError.unavailable }
                    if hasPendingLaunchRecoveryRequest() { throw DatabaseRecoveryError.noBackup }
                    return NSLocalizedString("数据库已可正常打开。", comment: "")
                }
                try withQuarantineWorkingDirectory { directory in
                    _ = try installRecoveryDatabases(alwaysArchive: true, directory: directory) {
                        try kinds.map { kind in
                            (kind, try prepareRecoveryDatabase(kind: kind, source: useBackup ? launchBackupURL(for: kind) : nil,
                                                               directory: directory))
                        }
                    }
                }
                let format = useBackup ? NSLocalizedString("已按你的确认从启动备份恢复%@。", comment: "")
                    : NSLocalizedString("已归档原数据库并重新创建%@。", comment: "")
                let message = String(format: format, localizedDatabaseList(kinds))
                setLaunchRecoveryNotice(message)
                notifyDatabaseRecovery(kinds)
                return message
            }
        }
        if approved.contains(.memory) { return try MemoryManager.withCurrentInstancePausedForSnapshotRestore(resolve) }
        return try resolve()
    }
}
