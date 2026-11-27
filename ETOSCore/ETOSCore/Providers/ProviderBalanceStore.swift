import Foundation
import GRDB

struct ProviderBalanceSnapshot: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "provider_balance_snapshots"
    var providerID: String
    var amount: Double?
    var currency: String?
    var fetchedAt: Double
    var lastSucceededAt: Double?
    var errorMessage: String?

    enum CodingKeys: String, CodingKey {
        case providerID = "provider_id", amount, currency, fetchedAt = "fetched_at"
        case lastSucceededAt = "last_succeeded_at", errorMessage = "error_message"
    }
}

enum ProviderBalanceStore {
    /// 只用决定账户和查询语义的字段判断缓存归属，编辑名称、模型或顺序可保留结果。
    static func matches(_ provider: Provider, in db: Database) throws -> Bool {
        guard let row = try ConfigLoader.RelationalProviderRecord.fetchOne(db, key: provider.id.uuidString),
              row.baseURL == provider.baseURL, row.apiFormat != LocalModelProviderBridge.apiFormat,
              ConfigLoader.decodeJSON(row.balanceQueryJSON, as: ProviderBalanceQueryConfiguration.self) == provider.balanceQuery else {
            return false
        }
        return try String.fetchAll(db, sql: "SELECT api_key FROM provider_api_keys WHERE provider_id = ? ORDER BY key_index",
                                   arguments: [provider.id.uuidString]) == ProviderCredentialStore.normalizeAPIKeys(provider.apiKeys)
    }

    static func shouldRefresh(_ provider: Provider, automatic: Bool, at now: Date, in db: Database) throws -> Bool {
        guard try matches(provider, in: db) else { return false }
        guard automatic, let last = try ProviderBalanceSnapshot.fetchOne(db, key: provider.id.uuidString) else { return true }
        let elapsed = now.timeIntervalSince1970 - last.fetchedAt
        return elapsed < 0 || elapsed >= 60
    }

    static func update(_ result: ProviderBalanceResult, for provider: Provider, at date: Date, in db: Database) throws {
        guard try matches(provider, in: db) else { return }
        var snapshot = try ProviderBalanceSnapshot.fetchOne(db, key: provider.id.uuidString)
            ?? ProviderBalanceSnapshot(providerID: provider.id.uuidString, fetchedAt: date.timeIntervalSince1970)
        snapshot.fetchedAt = date.timeIntervalSince1970
        snapshot.errorMessage = result.errorMessage
        if let amount = result.amount {
            snapshot.amount = amount
            snapshot.currency = result.currency
            snapshot.lastSucceededAt = snapshot.fetchedAt
        }
        try snapshot.save(db)
    }

    static func invalidateChangedAccounts(_ providers: [Provider], in db: Database) throws {
        let saved = Set(try String.fetchAll(db, sql: "SELECT provider_id FROM provider_balance_snapshots"))
        for provider in providers where saved.contains(provider.id.uuidString) {
            if try !matches(provider, in: db) { _ = try ProviderBalanceSnapshot.deleteOne(db, key: provider.id.uuidString) }
        }
    }

    static func stripSnapshots(in db: Database) throws {
        guard try db.tableExists(ProviderBalanceSnapshot.databaseTableName) else { return }
        try db.execute(sql: "PRAGMA secure_delete = ON")
        try db.execute(sql: "DELETE FROM provider_balance_snapshots")
    }

    /// 整库传输先剥离发送端快照，再仅对配置相符的账户恢复接收端快照。
    static func preserveDeviceSnapshots(in incoming: URL, local: DatabasePool?) throws {
        let queue = try DatabaseQueue(path: incoming.path)
        try queue.write { db in
            guard try db.tableExists(ProviderBalanceSnapshot.databaseTableName) else { return }
            try stripSnapshots(in: db)
            guard let local else { return }
            let providers = try ConfigLoader.loadProvidersFromRelationalStore(db)
            let byID = Dictionary(uniqueKeysWithValues: providers.map { ($0.id.uuidString, $0) })
            let retained = try local.read { localDB -> [ProviderBalanceSnapshot] in
                try ProviderBalanceSnapshot.fetchAll(localDB).filter { snapshot in
                    guard let provider = byID[snapshot.providerID] else { return false }
                    return try matches(provider, in: localDB)
                }
            }
            for snapshot in retained { try snapshot.insert(db) }
        }
    }
}
