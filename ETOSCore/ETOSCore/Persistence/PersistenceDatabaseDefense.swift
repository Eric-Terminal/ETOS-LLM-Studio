import Foundation
import GRDB
import os.log

extension Persistence {
    enum DatabaseRecoveryError: LocalizedError {
        case integrityCheckFailed, orphanedSidecar, invalidArchive, invalidSelection, noBackup, unsupportedSchema, unavailable
        case sqlite(Int32), fileOperation(String)

        var errorDescription: String? {
            switch self {
            case .integrityCheckFailed: NSLocalizedString("数据库未通过完整性检查。", comment: "")
            case .orphanedSidecar: NSLocalizedString("数据库主文件缺失，已保留事务日志。", comment: "")
            case .invalidArchive: NSLocalizedString("隔离数据库文件无效或已被移动。", comment: "")
            case .invalidSelection:
                NSLocalizedString("请选择要恢复的隔离副本，每个数据库最多选择一个。",
                                  value: "Select a copy to restore. Choose at most one copy per database.", comment: "")
            case .noBackup: NSLocalizedString("没有可用的启动备份。", comment: "")
            case .unsupportedSchema: NSLocalizedString("数据库结构与所选分库不匹配。", comment: "")
            case .unavailable: NSLocalizedString("数据库暂时不可用，请重试打开。", comment: "")
            case .sqlite(let code):
                String(format: NSLocalizedString("数据库操作未完成（SQLite %d）。", comment: ""), code)
            case .fileOperation(let reason):
                String(format: NSLocalizedString("数据库操作未完成：%@", comment: ""), reason)
            }
        }
    }

    /// GRDB 的原始错误可能带有 SQL。公开恢复入口只暴露本地化原因及可供排查的结果码。
    static func withLocalizedRecoveryErrors<T>(_ operation: () throws -> T) throws -> T {
        do { return try operation() }
        catch let error as DatabaseRecoveryError { throw error }
        catch let error as DatabaseEncryptionManager.DatabaseEncryptionError { throw error }
        catch is LocalDebugFileAccessError { throw DatabaseRecoveryError.invalidArchive }
        catch {
            let cause = (error as? SchemaMigrationFailure)?.cause ?? error
            if let sqlite = cause as? DatabaseError { throw DatabaseRecoveryError.sqlite(sqlite.extendedResultCode.rawValue) }
            throw DatabaseRecoveryError.fileOperation(cause.localizedDescription)
        }
    }

    struct SchemaMigrationFailure: LocalizedError {
        let cause: Error
        var errorDescription: String? { cause.localizedDescription }
    }

    struct LaunchDatabaseFailure: Sendable {
        enum Category: Equatable, Sendable { case unavailable, corruption, migration }
        let category: Category
        let reason: String
        let hasBackup: Bool
    }

    /// fileExists 在父目录不可访问时也返回 false。只有明确的 ENOENT 才允许走建库分支。
    static func attributesIfPresent(at url: URL) throws -> [FileAttributeKey: Any]? {
        do {
            return try FileManager.default.attributesOfItem(atPath: url.path)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
    }

    static func databaseFileIsPresent(at url: URL) throws -> Bool {
        if try attributesIfPresent(at: url) != nil { return true }
        for suffix in ["-wal", "-shm", "-journal"] {
            if try attributesIfPresent(at: URL(fileURLWithPath: url.path + suffix)) != nil {
                throw DatabaseRecoveryError.orphanedSidecar
            }
        }
        return false
    }

    static func protectDatabasePath(_ url: URL) throws {
        #if os(iOS) || os(watchOS)
        guard let attributes = try attributesIfPresent(at: url) else { return }
        guard attributes[.type] as? FileAttributeType != .typeSymbolicLink else {
            throw DatabaseRecoveryError.invalidArchive
        }
        let protection = FileProtectionType.completeUntilFirstUserAuthentication
        if attributes[.protectionKey] as? FileProtectionType != protection {
            try FileManager.default.setAttributes([.protectionKey: protection], ofItemAtPath: url.path)
        }
        #endif
    }

    static func protectDatabaseFiles(at url: URL) throws {
        try protectDatabasePath(url.deletingLastPathComponent())
        for suffix in ["", "-wal", "-shm"] {
            try protectDatabasePath(URL(fileURLWithPath: url.path + suffix))
        }
    }

    static func prepareActiveDatabase(at url: URL) throws {
        try DatabaseEncryptionManager.shared.resolveBootstrapStateIfNeeded()
        if databaseEncryptionHasStoredPassphrase() && !DatabaseEncryptionManager.shared.hasAvailablePassphrase {
            throw DatabaseEncryptionManager.DatabaseEncryptionError.passphraseUnavailable
        }
        try protectDatabaseFiles(at: url)
        _ = try databaseFileIsPresent(at: url)
    }

    static func isDatabaseBlocked(_ kind: LaunchDatabaseKind) -> Bool {
        launchBackupAndRecoveryLock.withLock { launchFailures[kind] != nil }
    }

    static var allowsLegacyFileFallback: Bool {
        // 正常安装始终以 SQLite 为权威。换库窗口内连主文件都可能暂时不存在。
        grdbEnabledOverrideForTests == false
    }

    static func classifyDatabaseFailure(_ error: Error, at url: URL) -> LaunchDatabaseFailure.Category {
        let migration = error as? SchemaMigrationFailure
        let cause = migration?.cause ?? error
        let code = (cause as? DatabaseError)?.resultCode
        let manager = DatabaseEncryptionManager.shared
        func indicatesCorruption(_ code: ResultCode?) -> Bool {
            code == .SQLITE_CORRUPT || (code == .SQLITE_NOTADB && manager.canConfirmPlaintextDatabase)
        }
        if indicatesCorruption(code) {
            do {
                try checkDatabaseIntegrity(at: url, encrypted: manager.isDatabaseEncryptionEnabled)
            } catch let verification as DatabaseError where indicatesCorruption(verification.resultCode) {
                return .corruption
            } catch { return .unavailable }
        }
        // 只有已打开连接上的结构、SQL 或约束错误允许用户显式选择重建。
        if migration != nil,
           code == .SQLITE_ERROR || code == .SQLITE_SCHEMA || code == .SQLITE_CONSTRAINT ||
           code == .SQLITE_MISMATCH || (cause as NSError).domain == "PersistenceGRDBStore.SchemaRepair" {
            return .migration
        }
        return .unavailable
    }

    static func recordDatabaseFailure(_ error: Error, kind: LaunchDatabaseKind) {
        let category = classifyDatabaseFailure(error, at: databaseURL(for: kind))
        let hasBackup = category != .unavailable && hasUsableLaunchBackup(for: kind)
        let reason: String
        switch category {
        case .corruption: reason = NSLocalizedString("只读复核确认文件损坏。", comment: "")
        case .migration: reason = NSLocalizedString("数据库结构迁移未完成，原文件已保留。", comment: "")
        case .unavailable:
            let cause = (error as? SchemaMigrationFailure)?.cause ?? error
            if let sqlite = cause as? DatabaseError {
                reason = String(format: NSLocalizedString("暂时无法访问数据库（SQLite %d）。", comment: ""), sqlite.extendedResultCode.rawValue)
            } else if let encryption = cause as? DatabaseEncryptionManager.DatabaseEncryptionError {
                reason = encryption.localizedDescription
            } else if let recovery = cause as? DatabaseRecoveryError {
                reason = recovery.localizedDescription
            } else {
                reason = NSLocalizedString("暂时无法访问数据库，请解锁设备后重试。", comment: "")
            }
        }
        launchBackupAndRecoveryLock.withLock {
            launchFailures[kind] = LaunchDatabaseFailure(category: category, reason: reason, hasBackup: hasBackup)
            recoveryPromptDismissed = false
        }
        logger.error("数据库打开失败（\(kind.rawValue)）：\(error.localizedDescription)")
    }

    public static func currentLaunchUnavailableIssue() -> LaunchUnavailableIssue? {
        let (failures, dismissed) = launchBackupAndRecoveryLock.withLock { (launchFailures, recoveryPromptDismissed) }
        let kinds = LaunchDatabaseKind.allCases.filter { kind in
            guard let failure = failures[kind] else { return false }
            return dismissed || failure.category != .corruption
        }
        guard !kinds.isEmpty else { return nil }
        return LaunchUnavailableIssue(
            id: kinds.map(\.rawValue).joined(separator: "."),
            databaseNames: kinds.map(\.localizedDisplayName),
            message: String(format: NSLocalizedString("%@暂时不可用。原数据库已保留，可以重试打开。", comment: ""), localizedDatabaseList(kinds)),
            failureReason: failures[kinds[0]]?.reason
        )
    }
}
