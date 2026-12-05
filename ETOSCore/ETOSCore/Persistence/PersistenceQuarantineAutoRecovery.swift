import Foundation
import GRDB

public typealias QuarantinedDatabaseAutoRecoverySuggestion = Persistence.QuarantinedDatabaseAutoRecoverySuggestion

extension Persistence {
    public struct QuarantinedDatabaseAutoRecoverySuggestion: Identifiable, Equatable, Sendable {
        public let id: String
        public let items: [QuarantinedDatabaseItem]
        public let message: String
    }

    /// 在启动就绪后从后台调用。日常启动没有隔离文件时，只枚举目录。
    public static func suggestedQuarantinedDatabaseRecovery() -> QuarantinedDatabaseAutoRecoverySuggestion? {
        databaseReplacementLock.withLock { () -> QuarantinedDatabaseAutoRecoverySuggestion? in
            guard canSuggestQuarantineRecovery else { return nil }
            let entries = quarantineEntries(excluding: dismissedQuarantineIDs)
            guard !entries.isEmpty, let ignored = try? currentDismissedQuarantineIDs() else { return nil }
            let candidates = Dictionary(grouping: entries.filter { !ignored.contains($0.id) }, by: \.kind)
            guard !candidates.isEmpty else { return nil }
            var items: [QuarantinedDatabaseItem] = []
            for kind in QuarantinedDatabaseKind.allCases {
                guard let group = candidates[kind], activeDatabaseIsEmptyForSuggestion(kind) else { continue }
                let datedEntries = group.map { (entry: $0, date: quarantineDate(for: $0)) }
                let newestFirst = datedEntries.sorted { lhs, rhs in
                    if lhs.date == rhs.date {
                        return lhs.entry.id < rhs.entry.id
                    }
                    return lhs.date > rhs.date
                }
                for (entry, _) in newestFirst {
                    guard let item = try? validatedAutoRecoveryItem(entry) else { continue }
                    items.append(item)
                    break
                }
            }
            // 大副本迁移期间，首页仍可保存新消息或添加提供商，发布弹窗前再核对一次。
            items.removeAll { !activeDatabaseIsEmptyForSuggestion($0.kind) }
            guard !items.isEmpty, canSuggestQuarantineRecovery else { return nil }
            let introduction = NSLocalizedString(
                "隔离区中发现了可恢复的历史数据库副本。是否立即恢复以下数据？",
                value: "Earlier database copies were found in quarantine. Restore the following data now?", comment: "")
            let rowFormat = NSLocalizedString("• %1$@：%2$@", value: "• %1$@: %2$@", comment: "")
            let rows = items.map { String(format: rowFormat, $0.kind.localizedDisplayName, $0.localizedSummary) }
            // 每个合法 ID 固定为两段路径，组合后仍可唯一标识这组副本。
            return QuarantinedDatabaseAutoRecoverySuggestion(id: items.map(\.id).joined(separator: "/"), items: items,
                                                             message: ([introduction] + rows).joined(separator: "\n"))
        }
    }

    private static var canSuggestQuarantineRecovery: Bool {
        launchBackupAndRecoveryLock.withLock { hasPreparedLaunchDatabases && launchFailures.isEmpty }
            && !DatabaseEncryptionManager.shared.requiresManualUnlock
    }

    private static func activeDatabaseIsEmptyForSuggestion(_ kind: QuarantinedDatabaseKind) -> Bool {
        switch kind {
        case .chat:
            guard let store = activeGRDBStore() else { return false }
            store.flushPendingMessageWrites()
            return (try? store.dbPool.read { db in
                try Bool.fetchOne(db, sql: """
                    SELECT NOT EXISTS (SELECT 1 FROM sessions WHERE is_temporary = 0 AND container_session_id IS NULL)
                       AND NOT EXISTS (SELECT 1 FROM messages)
                    """)
            }) == true
        case .config:
            return withConfigDatabaseRead { db in
                // 启动时写入的默认设置不能代表用户已配置提供商。
                guard try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM providers)") == false else { return false }
                return try legacyQuarantineProviders(in: db).isEmpty
            } == true
        case .memory:
            return withMemoryDatabaseRead { db in
                try Bool.fetchOne(db, sql: "SELECT NOT EXISTS (SELECT 1 FROM memory_items)") == true
            } == true
        }
    }

    static func legacyQuarantineProviders(in db: Database) throws -> [Provider] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var decodingError: DecodingError?
        for key in ConfigLoader.legacyProvidersBlobKeys {
            guard let data = try Data.fetchOne(db, sql: "SELECT json_data FROM json_blobs WHERE key = ?", arguments: [key]) else {
                continue
            }
            do {
                let providers = try decoder.decode([Provider].self, from: data)
                if !providers.isEmpty { return providers }
            } catch let error as DecodingError {
                decodingError = error
            }
        }
        // 任一有效旧键即可恢复；都未提供记录且有键读不懂时，也不能断言活动库为空。
        if let decodingError { throw decodingError }
        return []
    }

    private static func validatedAutoRecoveryItem(_ entry: QuarantineEntry) throws -> QuarantinedDatabaseItem? {
        try withQuarantineWorkingDirectory { directory in
            // 使用实际恢复的准备流程，确保迁移和索引重建均能通过，只统计最终可安装的副本。
            let prepared = try prepareRecoveryDatabase(kind: entry.kind, source: entry.url, directory: directory)
            let health = try quarantineStatistics(at: prepared.sourceURL, kind: entry.kind, encrypted: databaseEncryptionHasStoredPassphrase())
            guard case let .readable(sessions, messages, providers, _, memories) = health else { return nil }
            switch entry.kind {
            case .chat where sessions > 0 || messages > 0, .config where providers > 0, .memory where memories > 0:
                return entry.item(health: health)
            default: return nil
            }
        }
    }
}
