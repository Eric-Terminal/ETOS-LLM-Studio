// ============================================================================
// PersistenceDatabaseLifecycle.swift
// ============================================================================
// ETOS LLM Studio
//
// 负责 Persistence 的 GRDB 入口、辅助存储、启动恢复与 SQLite 备份生命周期。
// ============================================================================

import Foundation
import os.log
import GRDB

extension Persistence {
    private static func shouldUseGRDBStore() -> Bool {
        if let override = grdbEnabledOverrideForTests {
            return override
        }
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return true
        }
        return true
    }

    static func activeGRDBStore() -> PersistenceGRDBStore? {
        guard shouldUseGRDBStore() else { return nil }
        guard !DatabaseEncryptionManager.shared.requiresManualUnlock else { return nil }
        // 读取也要受锁保护；恢复或测试重置会释放缓存，先取引用再加锁仍有 retain 竞态。
        grdbStoreLock.lock()
        defer { grdbStoreLock.unlock() }

        guard !isDatabaseBlocked(.chat) else { return nil }
        if let store = cachedGRDBStore {
            return store
        }
        guard !isGRDBStoreReplacementInProgress else { return nil }

        if let failedAt = lastGRDBStoreInitializationFailedAt,
           Date().timeIntervalSince(failedAt) < grdbStoreRetryInterval {
            return nil
        }

        do {
            let url = databaseURL(for: .chat)
            try prepareActiveDatabase(at: url)
            let store = try PersistenceGRDBStore(chatsDirectory: getChatsDirectory())
            try protectDatabaseFiles(at: url)
            migrateLegacySessionDirectoryToCurrentLayoutIfNeeded()
            cachedGRDBStore = store
            lastGRDBStoreInitializationFailedAt = nil
            logger.info("GRDB 持久化已启用。")
            return store
        } catch {
            recordDatabaseFailure(error, kind: .chat)
            lastGRDBStoreInitializationFailedAt = Date()
            return nil
        }
    }

    private static func auxiliaryStoreKind(forKey key: String) -> AuxiliaryStoreKind {
        if auxiliaryMemoryBlobKeys.contains(key) {
            return .memory
        }
        if auxiliaryConfigBlobKeys.contains(key) {
            return .config
        }
        return .config
    }

    private static func activeAuxiliaryStore(forKey key: String) -> PersistenceAuxiliaryGRDBStore? {
        activeAuxiliaryStore(kind: auxiliaryStoreKind(forKey: key))
    }

    static func activeAuxiliaryStore(kind: AuxiliaryStoreKind) -> PersistenceAuxiliaryGRDBStore? {
        guard shouldUseGRDBStore() else { return nil }
        guard !DatabaseEncryptionManager.shared.requiresManualUnlock else { return nil }
        let launchKind: LaunchDatabaseKind = kind == .config ? .config : .memory
        // 字典查询与引用保留必须和初始化、清空共用同一把锁。
        return auxiliaryStoreLock.withLock {
            guard !isDatabaseBlocked(launchKind) else { return nil }
            if let store = cachedAuxiliaryStores[kind] {
                return store
            }
            guard !isAuxiliaryStoreReplacementInProgress else { return nil }

            if let failedAt = lastAuxiliaryStoreInitializationFailedAt[kind],
               Date().timeIntervalSince(failedAt) < auxiliaryStoreRetryInterval {
                return nil
            }

            do {
                let databaseURL = auxiliaryStoreDatabaseURL(for: kind)
                try prepareActiveDatabase(at: databaseURL)
                try migrateLegacyAuxiliaryStoreFileIfNeeded(kind: kind, targetURL: databaseURL)
                let store = try PersistenceAuxiliaryGRDBStore(
                    databaseURL: databaseURL,
                    loggerCategory: kind.loggerCategory
                )
                try protectDatabaseFiles(at: databaseURL)
                cachedAuxiliaryStores[kind] = store
                lastAuxiliaryStoreInitializationFailedAt[kind] = nil
                return store
            } catch {
                recordDatabaseFailure(error, kind: launchKind)
                lastAuxiliaryStoreInitializationFailedAt[kind] = Date()
                return nil
            }
        }
    }

    static func auxiliaryStoreDatabaseURL(for kind: AuxiliaryStoreKind) -> URL {
        switch kind {
        case .config:
            let configDirectory = documentsDirectory.appendingPathComponent("Config", isDirectory: true)
            if !FileManager.default.fileExists(atPath: configDirectory.path) {
                try? FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
            }
            return configDirectory.appendingPathComponent(kind.rawValue, isDirectory: false)
        case .memory:
            let memoryDirectory = MemoryStoragePaths.rootDirectory()
            return memoryDirectory.appendingPathComponent(kind.rawValue, isDirectory: false)
        }
    }

    private static func legacyAuxiliaryStoreDatabaseURL(for kind: AuxiliaryStoreKind) -> URL {
        getChatsDirectory().appendingPathComponent(kind.rawValue, isDirectory: false)
    }

    private static func migrateLegacyAuxiliaryStoreFileIfNeeded(kind: AuxiliaryStoreKind, targetURL: URL) throws {
        let legacyURL = legacyAuxiliaryStoreDatabaseURL(for: kind)
        guard legacyURL.standardizedFileURL.path != targetURL.standardizedFileURL.path else { return }

        guard try !databaseFileIsPresent(at: targetURL), try databaseFileIsPresent(at: legacyURL) else { return }
        // 原样迁移旧库，损坏或加密状态留给新位置的统一检查；复制失败时保留完整源文件组。
        do {
            try copySQLiteFileAndSidecarsIfExists(at: legacyURL, to: targetURL)
        } catch {
            try removeSQLiteDatabaseAndSidecarsIfPresent(at: targetURL)
            throw error
        }
        try removeSQLiteDatabaseAndSidecarsIfPresent(at: legacyURL)

        logger.info("辅助存储文件路径已迁移(\(kind.rawValue)): \(legacyURL.path) -> \(targetURL.path)")
    }

    @discardableResult
    private static func migrateLegacyAuxiliaryBlobIfNeeded(
        forKey key: String,
        targetStore: PersistenceAuxiliaryGRDBStore?
    ) -> Bool {
        guard let targetStore else { return false }
        guard !targetStore.auxiliaryBlobExists(forKey: key) else { return true }
        guard let legacyStore = activeGRDBStore(),
              let legacyData = legacyStore.loadAuxiliaryBlobRawData(forKey: key) else {
            return false
        }
        guard targetStore.saveAuxiliaryBlobRawData(legacyData, forKey: key) else {
            return false
        }
        _ = legacyStore.removeAuxiliaryBlob(forKey: key)
        logger.info("辅助存储键已迁移到分库: \(key)")
        return true
    }

    public static func bootstrapGRDBStoreOnLaunch() {
        guard !DatabaseEncryptionManager.shared.requiresManualUnlock else {
            logger.info("数据库加密处于手动解锁模式，启动期等待用户输入主密码。")
            return
        }
        prepareDatabasesForLaunchIfNeeded()
    }

    public static func legacyJSONMigrationStatus() -> LegacyJSONMigrationStatus {
        guard let store = activeGRDBStore() else {
            return LegacyJSONMigrationStatus(
                hasLegacyArtifacts: false,
                importCompleted: false,
                cleanupCompleted: false,
                requiresImportDecision: false,
                requiresCleanupDecision: false,
                estimatedLegacyBytes: 0,
                estimatedSessionCount: 0
            )
        }
        return store.legacyJSONMigrationStatus()
    }

    public static func migrateLegacyJSONIncrementally(
        shouldCleanupLegacyJSONAfterImport: Bool,
        throttleInterval: TimeInterval = 0.02,
        progressHandler: (@Sendable (LegacyJSONMigrationProgress) -> Void)? = nil
    ) async throws -> LegacyJSONMigrationResult {
        try await Task.detached(priority: .userInitiated) {
            guard let store = activeGRDBStore() else {
                throw LegacyJSONMigrationError.grdbUnavailable
            }
            do {
                return try store.migrateLegacyJSONIncrementally(
                    shouldCleanupLegacyJSONAfterImport: shouldCleanupLegacyJSONAfterImport,
                    throttleInterval: throttleInterval,
                    progressHandler: progressHandler
                )
            } catch {
                throw LegacyJSONMigrationError.importFailed(error.localizedDescription)
            }
        }.value
    }

    @discardableResult
    public static func cleanupLegacyJSONArtifactsAfterImport() async throws -> Bool {
        try await Task.detached(priority: .userInitiated) {
            guard let store = activeGRDBStore() else {
                throw LegacyJSONMigrationError.grdbUnavailable
            }
            do {
                return try store.cleanupLegacyJSONArtifactsAfterImport()
            } catch {
                throw LegacyJSONMigrationError.cleanupFailed(error.localizedDescription)
            }
        }.value
    }

    static func resetGRDBStoreForTests() {
        grdbStoreLock.lock()
        let previousChatStore = cachedGRDBStore
        cachedGRDBStore = nil
        lastGRDBStoreInitializationFailedAt = nil
        grdbStoreLock.unlock()

        auxiliaryStoreLock.lock()
        let previousAuxStores = Array(cachedAuxiliaryStores.values)
        cachedAuxiliaryStores.removeAll()
        lastAuxiliaryStoreInitializationFailedAt.removeAll()
        auxiliaryStoreLock.unlock()

        previousChatStore?.flushPendingMessageWrites()
        _ = try? previousChatStore?.dbPool.writeWithoutTransaction { try $0.checkpoint(.truncate) }
        try? previousChatStore?.dbPool.close()
        for store in previousAuxStores {
            _ = try? store.dbPool.writeWithoutTransaction { try $0.checkpoint(.truncate) }
            try? store.dbPool.close()
        }

        launchBackupAndRecoveryLock.lock()
        hasPreparedLaunchDatabases = false
        launchFailures.removeAll()
        recoveryPromptDismissed = false
        hasCreatedLaunchBackupPoint = false
        hasScheduledLaunchBackupPoint = false
        launchBackupAndRecoveryLock.unlock()
        launchNoticeLock.withLock { pendingLaunchRecoveryNotice = nil }
        databaseReplacementLock.withLock { dismissedQuarantineIDs.removeAll() }
    }

    public static func consumeLaunchRecoveryNotice() -> String? {
        launchNoticeLock.withLock {
            let pending = pendingLaunchRecoveryNotice
            pendingLaunchRecoveryNotice = nil
            // 引导完成前不抢先打开配置库；内存通知可以独立交付给界面。
            guard launchBackupAndRecoveryLock.withLock({ hasPreparedLaunchDatabases && launchFailures[.config] == nil }) else {
                return pending
            }
            let stored = withConfigDatabaseWrite { db -> String? in
                let message = try String.fetchOne(db, sql: "SELECT value_text FROM app_config WHERE key = ?",
                                                  arguments: [launchRecoveryNoticeKey])
                if message != nil {
                    try db.execute(sql: "DELETE FROM app_config WHERE key = ?", arguments: [launchRecoveryNoticeKey])
                }
                return message
            }
            return pending ?? (stored ?? nil)
        }
    }

    public static func auxiliaryBlobExists(forKey key: String) -> Bool {
        let targetStore = activeAuxiliaryStore(forKey: key)
        guard targetStore != nil || allowsLegacyFileFallback else { return false }
        if targetStore?.auxiliaryBlobExists(forKey: key) == true {
            return true
        }

        if migrateLegacyAuxiliaryBlobIfNeeded(forKey: key, targetStore: targetStore) {
            return targetStore?.auxiliaryBlobExists(forKey: key) == true
        }

        guard let legacyStore = activeGRDBStore() else { return false }
        return legacyStore.auxiliaryBlobExists(forKey: key)
    }

    public static func loadAuxiliaryBlob<T: Decodable>(_ type: T.Type, forKey key: String) -> T? {
        let targetStore = activeAuxiliaryStore(forKey: key)
        guard targetStore != nil || allowsLegacyFileFallback else { return nil }
        if let value = targetStore?.loadAuxiliaryBlob(type, forKey: key) {
            return value
        }

        _ = migrateLegacyAuxiliaryBlobIfNeeded(forKey: key, targetStore: targetStore)
        if let value = targetStore?.loadAuxiliaryBlob(type, forKey: key) {
            return value
        }

        guard let legacyStore = activeGRDBStore() else { return nil }
        return legacyStore.loadAuxiliaryBlob(type, forKey: key)
    }

    @discardableResult
    public static func saveAuxiliaryBlob<T: Encodable>(_ value: T, forKey key: String) -> Bool {
        if let targetStore = activeAuxiliaryStore(forKey: key),
           targetStore.saveAuxiliaryBlob(value, forKey: key) {
            if let legacyStore = activeGRDBStore() {
                _ = legacyStore.removeAuxiliaryBlob(forKey: key)
            }
            return true
        }

        guard allowsLegacyFileFallback, let legacyStore = activeGRDBStore() else { return false }
        return legacyStore.saveAuxiliaryBlob(value, forKey: key)
    }

    @discardableResult
    public static func removeAuxiliaryBlob(forKey key: String) -> Bool {
        var didHandle = false
        var didSucceed = true

        if let targetStore = activeAuxiliaryStore(forKey: key) {
            didHandle = true
            didSucceed = targetStore.removeAuxiliaryBlob(forKey: key) && didSucceed
        } else if !allowsLegacyFileFallback { return false }
        if let legacyStore = activeGRDBStore() {
            didHandle = true
            didSucceed = legacyStore.removeAuxiliaryBlob(forKey: key) && didSucceed
        }

        return didHandle ? didSucceed : false
    }

    static func withConfigDatabaseRead<T>(_ block: (Database) throws -> T) -> T? {
        guard let store = activeAuxiliaryStore(kind: .config) else { return nil }
        do {
            return try store.read(block)
        } catch {
            logger.error("读取配置数据库失败: \(error.localizedDescription)")
            return nil
        }
    }

    static func withConfigDatabaseWrite<T>(_ block: (Database) throws -> T) -> T? {
        guard let store = activeAuxiliaryStore(kind: .config) else { return nil }
        do {
            return try store.write(block)
        } catch {
            logger.error("写入配置数据库失败: \(error.localizedDescription)")
            return nil
        }
    }

    static func observeConfigDatabase<Reducer: ValueReducer>(
        _ observation: ValueObservation<Reducer>,
        onError: @escaping @Sendable (Error) -> Void,
        onChange: @escaping @Sendable (Reducer.Value) -> Void
    ) -> AnyDatabaseCancellable? where Reducer.Value: Sendable {
        guard let store = activeAuxiliaryStore(kind: .config) else { return nil }
        return store.startObservation(observation, onError: onError, onChange: onChange)
    }

    static func withMemoryDatabaseRead<T>(_ block: (Database) throws -> T) -> T? {
        guard let store = activeAuxiliaryStore(kind: .memory) else { return nil }
        do {
            return try store.read(block)
        } catch {
            logger.error("读取记忆数据库失败: \(error.localizedDescription)")
            return nil
        }
    }

    static func withMemoryDatabaseWrite<T>(_ block: (Database) throws -> T) -> T? {
        guard let store = activeAuxiliaryStore(kind: .memory) else { return nil }
        do {
            return try store.write(block)
        } catch {
            logger.error("写入记忆数据库失败: \(error.localizedDescription)")
            return nil
        }
    }
}
