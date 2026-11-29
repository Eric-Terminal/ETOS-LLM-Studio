// ============================================================================
// PersistenceLaunchBackupLifecycle.swift
// ============================================================================
// ETOS LLM Studio
//
// 负责启动阶段数据库健康检查、自动恢复、隔离损坏库与 SQLite 启动备份。
// ============================================================================

import Foundation
import os.log
import GRDB

extension Persistence {
    public static func createLaunchBackupPointIfEnabled() {
        // 启动备份会直接打开原始 SQLite 文件，不能与恢复时的文件替换交错。
        guard databaseReplacementLock.try() else { return }
        defer { databaseReplacementLock.unlock() }
        cleanupInterruptedLaunchBackupInstalls()
        guard isLaunchBackupEnabled() else { return }
        guard launchBackupAndRecoveryLock.withLock({ launchFailures.isEmpty }) else { return }

        launchBackupAndRecoveryLock.lock()
        if hasCreatedLaunchBackupPoint {
            launchBackupAndRecoveryLock.unlock()
            return
        }
        hasCreatedLaunchBackupPoint = true
        launchBackupAndRecoveryLock.unlock()

        for kind in LaunchDatabaseKind.allCases {
            do {
                try createLaunchBackup(for: kind)
            } catch {
                logger.error("创建启动备份失败(\(kind.displayName)): \(error.localizedDescription)")
            }
        }
    }

    @discardableResult
    public static func scheduleLaunchBackupPointAfterStartupIfEnabled() -> Task<Void, Never>? {
        scheduleLaunchBackupPointAfterStartupIfEnabled(delay: deferredLaunchBackupDelay)
    }

    @discardableResult
    public static func scheduleLaunchBackupPointAfterStartupIfEnabled(delay: TimeInterval) -> Task<Void, Never>? {
        guard isLaunchBackupEnabled() else { return nil }
        guard launchBackupAndRecoveryLock.withLock({ launchFailures.isEmpty }) else { return nil }

        launchBackupAndRecoveryLock.lock()
        if hasScheduledLaunchBackupPoint || hasCreatedLaunchBackupPoint {
            launchBackupAndRecoveryLock.unlock()
            return nil
        }
        hasScheduledLaunchBackupPoint = true
        launchBackupAndRecoveryLock.unlock()

        return Task.detached(priority: .background) {
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard !Task.isCancelled else { return }
            createLaunchBackupPointIfEnabled()
        }
    }

    static func prepareDatabasesForLaunchIfNeeded() {
        databaseReplacementLock.lock()
        defer { databaseReplacementLock.unlock() }
        guard !launchBackupAndRecoveryLock.withLock({ hasPreparedLaunchDatabases }) else { return }
        cleanupInterruptedLaunchBackupInstalls()
        for kind in LaunchDatabaseKind.allCases where !isDatabaseBlocked(kind) {
            let interval = TelemetrySignpost.begin(.launchDatabaseHealthCheck)
            defer { TelemetrySignpost.end(interval) }
            let url = databaseURL(for: kind)
            do {
                try protectDatabaseFiles(at: launchBackupURL(for: kind))
                try protectDatabasePath(url.deletingLastPathComponent().appendingPathComponent("DatabaseQuarantine"))
            } catch {
                logger.warning("无法更新备份目录的数据保护属性（\(kind.rawValue)）：\(error.localizedDescription)")
            }
            do {
                try prepareActiveDatabase(at: url)
                if try databaseFileIsPresent(at: url) {
                    try checkDatabaseIntegrity(at: url, encrypted: databaseEncryptionHasStoredPassphrase())
                }
                // 物理检查成功还不足以开放服务，真实连接必须能完成既有迁移。
                switch kind {
                case .chat: _ = activeGRDBStore()
                case .config: _ = activeAuxiliaryStore(kind: .config)
                case .memory: _ = activeAuxiliaryStore(kind: .memory)
                }
            } catch {
                recordDatabaseFailure(error, kind: kind)
            }
        }
        launchBackupAndRecoveryLock.withLock { hasPreparedLaunchDatabases = true }
    }

    private static func isLaunchBackupEnabled() -> Bool {
        if let value = readAppConfigInteger(key: launchBackupEnabledKey) {
            return value != 0
        }
        return AppConfigStore.boolValue(
            for: .syncBackupCreateOnLaunch,
            legacyUserDefaultsKey: launchBackupEnabledKey
        )
    }

    static func setLaunchRecoveryNotice(_ message: String) {
        launchNoticeLock.withLock {
            pendingLaunchRecoveryNotice = message
            if !isDatabaseBlocked(.config) {
                _ = writeAppConfig(key: launchRecoveryNoticeKey, text: message, typeHint: "text")
            }
        }
    }

    public static func currentLaunchRecoveryRequest() -> LaunchRecoveryRequest? {
        let failures = launchBackupAndRecoveryLock.withLock { recoveryPromptDismissed ? [:] : launchFailures }
        let kinds = LaunchDatabaseKind.allCases.filter { kind in
            guard let failure = failures[kind] else { return false }
            return failure.category != .unavailable
        }
        guard !kinds.isEmpty else { return nil }
        let available = kinds.filter { failures[$0]?.hasBackup == true }
        return LaunchRecoveryRequest(
            id: kinds.map(\.rawValue).joined(separator: "."),
            message: String(format: NSLocalizedString("%@无法完成启动检查。请重试打开，或选择恢复方式。", comment: ""), localizedDatabaseList(kinds)),
            databaseNames: kinds.map(\.localizedDisplayName),
            canRestoreFromStartupBackup: !available.isEmpty,
            requiresQuarantineRebuild: available.count != kinds.count,
            failureSummary: kinds.compactMap { kind in
                failures[kind].map { String(format: NSLocalizedString("%@：%@", comment: ""), kind.localizedDisplayName, $0.reason) }
            }.joined(separator: "\n")
        )
    }

    public static func hasPendingLaunchRecoveryRequest() -> Bool {
        launchBackupAndRecoveryLock.withLock { launchFailures.values.contains { $0.category != .unavailable } }
    }

    public static func dismissPendingLaunchRecoveryRequest() {
        // 关闭旧版界面的提示只影响展示，仍需阻止该分库的读写和启动备份。
        launchBackupAndRecoveryLock.withLock { recoveryPromptDismissed = true }
    }

    @discardableResult
    public static func retryPendingLaunchDatabaseCheck() -> Bool {
        databaseReplacementLock.lock()
        defer { databaseReplacementLock.unlock() }
        grdbStoreLock.withLock { lastGRDBStoreInitializationFailedAt = nil }
        auxiliaryStoreLock.withLock { lastAuxiliaryStoreInitializationFailedAt.removeAll() }
        resetLaunchBackupStateForSnapshotRestore()
        bootstrapGRDBStoreOnLaunch()
        return !DatabaseEncryptionManager.shared.requiresManualUnlock &&
            launchBackupAndRecoveryLock.withLock { launchFailures.isEmpty }
    }

    public static func restorePendingLaunchBackupRequest() throws -> String {
        try withLocalizedRecoveryErrors { try resolvePendingLaunchDatabases(useBackup: true) }
    }

    public static func quarantineAndRebuildPendingLaunchDatabases() throws -> String {
        try withLocalizedRecoveryErrors { try resolvePendingLaunchDatabases(useBackup: false) }
    }

    static func databaseURL(for kind: LaunchDatabaseKind) -> URL {
        switch kind {
        case .chat:
            return getChatsDirectory().appendingPathComponent("chat-store.sqlite", isDirectory: false)
        case .config:
            return auxiliaryStoreDatabaseURL(for: .config)
        case .memory:
            return auxiliaryStoreDatabaseURL(for: .memory)
        }
    }

    static func localizedDatabaseList(_ kinds: [LaunchDatabaseKind]) -> String {
        kinds.map(\.localizedDisplayName).joined(separator: NSLocalizedString("、", comment: "Database list separator"))
    }

    static func launchBackupURL(for kind: LaunchDatabaseKind) -> URL {
        let databaseURL = databaseURL(for: kind)
        let backupDirectory = databaseURL.deletingLastPathComponent()
            .appendingPathComponent(launchBackupDirectoryName, isDirectory: true)
        return backupDirectory.appendingPathComponent(databaseURL.lastPathComponent, isDirectory: false)
    }

    static func hasUsableLaunchBackup(for kind: LaunchDatabaseKind) -> Bool {
        let backupURL = launchBackupURL(for: kind)
        guard FileManager.default.fileExists(atPath: backupURL.path) else { return false }
        do {
            try withQuarantineWorkingDirectory { directory in
                // 备份可能早于当前加密设置。确认可迁移即可，昂贵的格式转换与索引重建留到用户确认后。
                let copy = directory.appendingPathComponent(backupURL.lastPathComponent)
                try copySQLiteFileAndSidecarsIfExists(at: backupURL, to: copy)
                let encrypted = try readableQuarantineEncryption(at: copy)
                _ = try quarantineStatistics(at: copy, kind: kind, encrypted: encrypted)
                let configuration = encrypted ? makeEncryptedDatabaseConfiguration() : makePlainDatabaseConfiguration()
                try migrateRecoveryCopy(at: copy, kind: kind, configuration: configuration, rebuildIndex: false)
            }
            return true
        } catch { return false }
    }

    private static func launchBackupTemporaryURL(for backupURL: URL) -> URL {
        backupURL.appendingPathExtension("creating")
    }

    private static func launchBackupPreviousURL(for backupURL: URL) -> URL {
        backupURL.appendingPathExtension("previous")
    }

    private static func legacyLaunchBackupTemporaryURL(for backupURL: URL) -> URL {
        backupURL.appendingPathExtension("tmp")
    }

    private static func cleanupInterruptedLaunchBackupInstalls() {
        for kind in LaunchDatabaseKind.allCases {
            cleanupInterruptedLaunchBackupInstall(for: kind)
        }
    }

    private static func cleanupInterruptedLaunchBackupInstall(for kind: LaunchDatabaseKind) {
        let backupURL = launchBackupURL(for: kind)
        let temporaryURL = launchBackupTemporaryURL(for: backupURL)
        let legacyTemporaryURL = legacyLaunchBackupTemporaryURL(for: backupURL)
        let previousURL = launchBackupPreviousURL(for: backupURL)
        let fileManager = FileManager.default

        if !fileManager.fileExists(atPath: backupURL.path),
           fileManager.fileExists(atPath: previousURL.path) {
            do {
                try moveSQLiteDatabaseAndSidecarsIfPresent(from: previousURL, to: backupURL)
            } catch {
                logger.error("恢复中断的启动备份轮换失败(\(kind.displayName)): \(error.localizedDescription)")
            }
        }

        for staleURL in [temporaryURL, legacyTemporaryURL] {
            try? removeSQLiteDatabaseAndSidecarsIfPresent(at: staleURL)
        }
        if fileManager.fileExists(atPath: backupURL.path) {
            try? removeSQLiteDatabaseAndSidecarsIfPresent(at: previousURL)
        }
    }

    private static func moveSQLiteDatabaseAndSidecarsIfPresent(from sourceURL: URL, to destinationURL: URL) throws {
        let fileManager = FileManager.default
        try ensureDirectoryExists(destinationURL.deletingLastPathComponent())
        for suffix in ["", "-wal", "-shm"] {
            let source = URL(fileURLWithPath: sourceURL.path + suffix)
            let destination = URL(fileURLWithPath: destinationURL.path + suffix)
            guard fileManager.fileExists(atPath: source.path) else { continue }
            try removeItemIfExists(at: destination)
            try fileManager.moveItem(at: source, to: destination)
        }
    }

    private static func createLaunchBackup(for kind: LaunchDatabaseKind) throws {
        let sourceURL = databaseURL(for: kind)
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: sourceURL.path) else { return }
        guard isSQLiteDatabaseHealthy(at: sourceURL) else {
            logger.error("跳过启动备份：源数据库未通过只读检查(\(kind.displayName))。")
            return
        }

        let backupURL = launchBackupURL(for: kind)
        cleanupInterruptedLaunchBackupInstall(for: kind)
        let sourceRevision = try LaunchBackupRevisionTracking.prepare(at: sourceURL)
        if LaunchBackupRevisionTracking.matches(sourceRevision, backupURL: backupURL) {
            logger.info("启动备份内容未变化，复用已校验副本(\(kind.displayName))。")
            return
        }
        let tempBackupURL = launchBackupTemporaryURL(for: backupURL)
        try ensureDirectoryExists(backupURL.deletingLastPathComponent())
        try protectDatabasePath(backupURL.deletingLastPathComponent())
        try removeSQLiteDatabaseAndSidecarsIfPresent(at: tempBackupURL)
        defer {
            try? removeSQLiteDatabaseAndSidecarsIfPresent(at: tempBackupURL)
        }

        switch kind {
        case .chat:
            try createChatLaunchBackupWithoutFTS(sourceURL: sourceURL, destinationURL: tempBackupURL)
        case .config, .memory:
            try copySQLiteDatabase(sourceURL: sourceURL, destinationURL: tempBackupURL)
        }

        guard isSQLiteDatabaseHealthy(at: tempBackupURL) else {
            throw NSError(domain: "Persistence.LaunchBackup", code: 1, userInfo: [
                NSLocalizedDescriptionKey: NSLocalizedString("备份文件完整性检查失败", comment: "Launch backup integrity error")
            ])
        }

        try installVerifiedLaunchBackup(
            temporaryURL: tempBackupURL,
            backupURL: backupURL
        )
        removeSQLiteSidecars(at: backupURL)
        try protectDatabaseFiles(at: backupURL)
        cleanupInterruptedLaunchBackupInstall(for: kind)
        logger.info("启动备份已更新(\(kind.displayName)): \(backupURL.path)")
    }

    private static func installVerifiedLaunchBackup(
        temporaryURL: URL,
        backupURL: URL
    ) throws {
        let fileManager = FileManager.default
        let previousURL = launchBackupPreviousURL(for: backupURL)
        try removeSQLiteDatabaseAndSidecarsIfPresent(at: previousURL)

        if fileManager.fileExists(atPath: backupURL.path) {
            removeSQLiteSidecars(at: backupURL)
            try moveSQLiteDatabaseAndSidecarsIfPresent(from: backupURL, to: previousURL)
            do {
                try moveSQLiteDatabaseAndSidecarsIfPresent(from: temporaryURL, to: backupURL)
                try removeSQLiteDatabaseAndSidecarsIfPresent(at: previousURL)
            } catch {
                if !fileManager.fileExists(atPath: backupURL.path),
                   fileManager.fileExists(atPath: previousURL.path) {
                    try? moveSQLiteDatabaseAndSidecarsIfPresent(from: previousURL, to: backupURL)
                }
                throw error
            }
        } else {
            try moveSQLiteDatabaseAndSidecarsIfPresent(from: temporaryURL, to: backupURL)
        }
    }

    private static func createChatLaunchBackupWithoutFTS(sourceURL: URL, destinationURL: URL) throws {
        try copySQLiteDatabase(sourceURL: sourceURL, destinationURL: destinationURL)
        let configuration = databaseEncryptionHasStoredPassphrase()
            ? makeEncryptedDatabaseConfiguration()
            : makePlainDatabaseConfiguration()
        let queue = try DatabaseQueue(path: destinationURL.path, configuration: configuration)
        defer { try? queue.close() }

        try queue.writeWithoutTransaction { db in
            try db.execute(sql: "DROP TRIGGER IF EXISTS messages_ai")
            try db.execute(sql: "DROP TRIGGER IF EXISTS messages_ad")
            try db.execute(sql: "DROP TRIGGER IF EXISTS messages_au")
            try db.execute(sql: "DROP TABLE IF EXISTS messages_fts")
            try db.execute(sql: "DROP TABLE IF EXISTS messages_fts_rows")
            // 恢复备份允许保留空闲页；每次启动压缩会在一致性复制后再次重写整库。
            // FTS 在恢复后重建，导出快照的压缩策略由 SnapshotBuilder 独立负责。
        }
    }

    private static func copySQLiteDatabase(sourceURL: URL, destinationURL: URL) throws {
        try copyDatabaseForLaunchBackup(sourceURL: sourceURL, destinationURL: destinationURL)
    }

    private static func isSQLiteDatabaseHealthy(at url: URL) -> Bool {
        Persistence.isDatabaseHealthy(at: url)
    }

}
