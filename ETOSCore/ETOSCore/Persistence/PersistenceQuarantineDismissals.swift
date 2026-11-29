import Foundation
import GRDB

extension Persistence {
    static let dismissedQuarantineIDsKey = "persistence.dismissedQuarantineAutoRecoveryIDs"
    // 仅在 databaseReplacementLock 内访问，确保忽略、枚举与整组换库按同一顺序生效。
    nonisolated(unsafe) static var dismissedQuarantineIDs: Set<String> = []

    static func currentDismissedQuarantineIDs() throws -> Set<String> {
        guard let store = auxiliaryStoreLock.withLock({ cachedAuxiliaryStores[.config] }) else {
            throw DatabaseRecoveryError.unavailable
        }
        // 启动准备已经打开此写连接。冷启动后即使磁盘上全是已忽略副本，也无需创建读连接。
        let stored = try store.dbPool.writeWithoutTransaction { try storedDismissedQuarantineIDs(in: $0) }
        dismissedQuarantineIDs.formUnion(stored)
        return dismissedQuarantineIDs
    }

    public static func dismissQuarantinedDatabaseAutoRecovery(ids: [String]) {
        databaseReplacementLock.withLock {
            let validIDs = ids.filter { (try? quarantineEntry(id: $0)) != nil }
            dismissedQuarantineIDs.formUnion(validIDs)
            persistCurrentQuarantineDismissals(removing: [])
        }
    }

    private static func storedDismissedQuarantineIDs(in db: Database) throws -> Set<String> {
        guard let json = try String.fetchOne(db, sql: "SELECT value_text FROM app_config WHERE key = ?",
                                             arguments: [dismissedQuarantineIDsKey]) else { return [] }
        // 历史副本里的偏好值可能无效，不能让单个偏好阻断整个配置库的恢复。
        return (try? JSONDecoder().decode(Set<String>.self, from: Data(json.utf8))) ?? []
    }

    /// 配置库被恢复时，在待安装副本上合并两边的选择，写入失败也不会发布一半的恢复结果。
    static func mergeQuarantineDismissals(in db: Database, remembering: Set<String>, removing: Set<String>) throws -> Set<String> {
        let stored = try storedDismissedQuarantineIDs(in: db)
        let retained = stored.union(remembering).subtracting(removing).filter { id in
            do {
                _ = try quarantineEntry(id: id)
                return true
            } catch DatabaseRecoveryError.invalidArchive {
                return false
            } catch {
                // 目录暂时受文件保护时，不能据此判定隔离条目已经消失。
                return true
            }
        }
        guard retained != stored else { return retained }
        if retained.isEmpty {
            try db.execute(sql: "DELETE FROM app_config WHERE key = ?", arguments: [dismissedQuarantineIDsKey])
        } else {
            let json = String(decoding: try JSONEncoder().encode(retained.sorted()), as: UTF8.self)
            try db.execute(sql: """
                INSERT OR REPLACE INTO app_config (key, value_text, type_hint, updated_at) VALUES (?, ?, 'text', ?)
                """, arguments: [dismissedQuarantineIDsKey, json, Date().timeIntervalSince1970])
        }
        return retained
    }

    static func persistCurrentQuarantineDismissals(removing ids: Set<String>) {
        dismissedQuarantineIDs.subtract(ids)
        let remembered = dismissedQuarantineIDs
        if let saved = withConfigDatabaseWrite({ db in
            try mergeQuarantineDismissals(in: db, remembering: remembered, removing: ids)
        }) {
            dismissedQuarantineIDs = saved
        }
    }
}
