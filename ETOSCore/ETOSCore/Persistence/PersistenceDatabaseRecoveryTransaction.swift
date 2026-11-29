import Darwin
import Foundation
import GRDB

extension Persistence {
    /// 所有迁移、解密与索引重建都在副本上完成，只有经业务模型验证的单文件库可以安装。
    private static func prepareRecoveryDatabase(kind: LaunchDatabaseKind, source: URL?, directory: URL) throws -> DatabaseReplacement {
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

    private static func installRecoveryDatabases(_ prepared: [(LaunchDatabaseKind, DatabaseReplacement)],
                                                alwaysArchive: Bool, directory: URL) throws -> [LaunchDatabaseKind: String] {
        var archives: [LaunchDatabaseKind: String] = [:]
        var originals: [LaunchDatabaseKind: URL] = [:]
        var attempted: [LaunchDatabaseKind] = []
        let manager = FileManager.default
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
        }
        try withClosedStoresForDatabaseReplacement {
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
            do {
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
        bootstrapGRDBStoreOnLaunch()
        if DatabaseEncryptionManager.shared.requiresManualUnlock || attempted.contains(where: isDatabaseBlocked) {
            try withClosedStoresForDatabaseReplacement {
                try rollback()
                resetLaunchBackupStateForSnapshotRestore()
            }
            bootstrapGRDBStoreOnLaunch()
            throw DatabaseRecoveryError.unavailable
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
        func restore() throws -> QuarantinedDatabaseRestoreResult {
            try databaseReplacementLock.withLock {
                let entry = try quarantineEntry(id: id)
                return try withQuarantineWorkingDirectory { directory in
                    let replacement = try prepareRecoveryDatabase(kind: entry.kind, source: entry.url, directory: directory)
                    let archives = try installRecoveryDatabases([(entry.kind, replacement)], alwaysArchive: false, directory: directory)
                    let format: String
                    do {
                        try discardQuarantineFiles(entry)
                        format = NSLocalizedString("已从隔离副本恢复%@。", comment: "")
                    } catch {
                        format = NSLocalizedString("%@已恢复，隔离副本未能完全清理。", comment: "")
                    }
                    let message = String(format: format, entry.kind.localizedDisplayName)
                    notifyDatabaseRecovery([entry.kind])
                    return QuarantinedDatabaseRestoreResult(kind: entry.kind, restoredMessage: message,
                                                            archivedPreviousActiveDatabaseFileName: archives[entry.kind])
                }
            }
        }
        return try withLocalizedRecoveryErrors {
            if id.hasPrefix("memory/") { return try MemoryManager.withCurrentInstancePausedForSnapshotRestore(restore) }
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
                    let prepared = try kinds.map { kind in
                        (kind, try prepareRecoveryDatabase(kind: kind, source: useBackup ? launchBackupURL(for: kind) : nil,
                                                           directory: directory))
                    }
                    _ = try installRecoveryDatabases(prepared, alwaysArchive: true, directory: directory)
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
