import Foundation
import GRDB
import Testing
@testable import ETOSCore

struct ToolPresentationPersistenceTests {
    @Test("v27 服务器升级后继承默认策略，关系化读写保留显式覆盖")
    func migrateAndPersist() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config-store.sqlite")
        let store = try PersistenceAuxiliaryGRDBStore(databaseURL: url, loggerCategory: "PresentationTests", schedulesMaintenance: false)
        var server = MCPServerConfiguration(displayName: "Fixture", transport: .builtInSearch)
        try store.write { db in
            try MCPServerStore.upsertServerRow(db, server: server, status: .idle, metadata: nil, updatedAt: 1)
            try db.execute(sql: "ALTER TABLE mcp_servers DROP COLUMN tool_presentation_policies_json")
            try db.execute(sql: "ALTER TABLE mcp_servers DROP COLUMN tool_presentation_policy")
            try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v28_add_mcp_tool_presentation'")
        }
        try store.migrateSchemaIfNeeded()
        let initial = try store.read { try MCPServerStore.loadServersFromRelationalStore($0) }
        #expect(initial.first(where: { $0.id == server.id }) == server)
        server.toolPresentationPolicy = .deferred
        server.toolPresentationPolicies = ["manual": .eager, "inherited": .inherit]
        try store.write { try MCPServerStore.upsertServerRow($0, server: server, status: .idle, metadata: nil, updatedAt: 2) }
        let saved = try #require(try store.read { try MCPServerStore.loadServersFromRelationalStore($0).first(where: { $0.id == server.id }) })
        #expect(saved.toolPresentationPolicy == .deferred)
        #expect(saved.toolPresentationPolicies == ["manual": .eager])
        #expect(saved.resolvedPresentationPolicy(for: "inherited") == .deferred)
        #expect(saved.resolvedPresentationPolicy(for: "manual") == .eager)
        #expect(try JSONDecoder().decode(MCPServerConfiguration.self, from: JSONEncoder().encode(server)) == saved)

        let shortcut = ShortcutToolDefinition(name: "Fixture", metadata: ["custom": .int(7)])
        let preview = ShortcutPreparedImport(tools: [shortcut], skippedCount: 0, invalidCount: 0, conflictNames: [])
        var original = try #require(try store.write { try ShortcutToolStore.insertPrepared(preview, in: $0).0.first })
        for policy in [ToolPresentationOverridePolicy.deferred, .eager, .inherit] {
            let updated = try store.write { db in
                try ShortcutToolStore.saveSettingsDraft(original: original, isEnabled: true, runMode: .direct,
                                                        userDescription: "", presentationPolicy: policy, in: db)
            }
            original = try #require(updated?.first)
            #expect(original.presentationPolicy == policy)
            #expect(original.metadata["custom"] == .int(7))
            #expect((original.metadata["etosPresentationPolicy"] == nil) == (policy == .inherit))
        }
    }

    @Test("全局设置同步使用合法枚举和范围内的整数")
    func defaultsAndLimits() {
        let keys: [AppConfigKey] = [.toolPresentationMode, .toolDeferredDeliveryTransport, .toolPresentationAutoThreshold,
                                    .toolSchemaCompactionMaxBytes, .toolSchemaCompactionEnabled]
        #expect(keys.allSatisfy { $0.participatesInSync })
        #expect(keys.allSatisfy { !WatchSyncLocalConfiguration.isDeviceLocalKey($0.rawValue) && SyncEngine.isCandidateAppStorageKey($0.rawValue) })
        #expect(keys.map(\.defaultValue) == [.text("automatic"), .text("gateway"), .integer(8), .integer(5000), .bool(true)])
        #expect(AppConfigStore.normalizedIntegerValue(-1, for: .toolPresentationAutoThreshold) == 1)
        #expect(AppConfigStore.normalizedIntegerValue(100, for: .toolPresentationAutoThreshold) == 64)
        #expect(AppConfigStore.normalizedIntegerValue(0, for: .toolSchemaCompactionMaxBytes) == 1024)
        #expect(AppConfigStore.normalizedIntegerValue(Int.max, for: .toolSchemaCompactionMaxBytes) == 65536)
        #expect(AppConfigStore.normalizedTextValue("unknown", for: .toolPresentationMode) == "automatic")
        #expect(AppConfigStore.normalizedTextValue("unknown", for: .toolDeferredDeliveryTransport) == "gateway")
    }
}
