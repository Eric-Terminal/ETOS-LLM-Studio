import Foundation
import GRDB
import Testing
@testable import ETOSCore

@Suite("提供商自定义余额查询")
struct ProviderBalanceQueryTests {
    private func provider() -> Provider {
        Provider(name: "示例", baseURL: "https://example.org:8443/v1/", apiKeys: ["first-key", "second-key"],
                 apiFormat: "openai-compatible")
    }

    private func configuration() -> ProviderBalanceQueryConfiguration {
        var query = ProviderBalanceQueryConfiguration()
        query.isEnabled = true
        query.urlTemplate = "{{origin}}/balance"
        query.balanceFieldPath = "data.items[0].credit"
        query.currencyCode = "USD"
        return query
    }

    @Test("旧 JSON、省略空草稿、部分字段默认值与完整配置往返")
    func coding() throws {
        var source = provider()
        source.balanceQuery = .init()
        let data = try JSONEncoder().encode(source)
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["balanceQuery"] == nil)
        #expect(try JSONDecoder().decode(Provider.self, from: data).balanceQuery == nil)
        object["balanceQuery"] = ["urlTemplate": "/balance"]
        let partial = try JSONDecoder().decode(Provider.self, from: JSONSerialization.data(withJSONObject: object))
        let query = try #require(partial.balanceQuery)
        #expect(query.inheritsProviderAuthentication && query.autoRefreshAfterReply)
        #expect(!query.isEnabled && query.unitDivisor == 1 && query.httpMethod == .get)
        source.balanceQuery = configuration()
        #expect(try JSONDecoder().decode(Provider.self, from: JSONEncoder().encode(source)) == source)
    }

    @Test("根路径、端口、基础地址和 URL 凭据编码；独立认证优先且头不区分大小写")
    func buildRequest() throws {
        var query = configuration()
        let source = provider()
        query.urlTemplate = "/balance?key={{apiKey}}"
        query.customCredential = "read&only"
        query.headers = ["X-Origin": "{{origin}}", "X-Base": "{{baseURL}}", "X-Key": "{{apiKey}}"]
        var request = try query.request(baseURL: source.baseURL, apiKey: "unused")
        #expect(request.url?.absoluteString == "https://example.org:8443/balance?key=read%26only")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer read&only")
        #expect(request.value(forHTTPHeaderField: "X-Origin") == "https://example.org:8443")
        #expect(request.value(forHTTPHeaderField: "X-Base") == "https://example.org:8443/v1")
        #expect(request.value(forHTTPHeaderField: "X-Key") == "read&only")
        query.httpMethod = .post
        query.urlTemplate = "{{baseURL}}/balance"
        query.customCredential = ""
        query.headers["authorization"] = "Token {{apiKey}}"
        query.requestBody = "{{origin}}|{{baseURL}}|{{apiKey}}"
        request = try query.request(baseURL: source.baseURL, apiKey: "second-key")
        #expect(request.url?.path == "/v1/balance")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Token second-key")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.httpBody == Data("https://example.org:8443|https://example.org:8443/v1|second-key".utf8))
        query.headers["content-type"] = "text/plain"
        #expect(try query.request(baseURL: source.baseURL, apiKey: "key").value(forHTTPHeaderField: "Content-Type") == "text/plain")
        query.httpMethod = .get
        #expect(try query.request(baseURL: source.baseURL, apiKey: "key").httpBody == nil)
        #expect(throws: ProviderBalanceError.self) { try query.request(baseURL: source.baseURL, apiKey: nil) }
        query.headers = [:]
        query.inheritsProviderAuthentication = false
        #expect(try query.request(baseURL: source.baseURL, apiKey: nil).value(forHTTPHeaderField: "Authorization") == nil)
        for url in ["file:///tmp/x", "//another.example/path", "https://user:pass@example.org", "{{unknown}}", ""] {
            query.urlTemplate = url
            #expect(throws: ProviderBalanceError.self) { try query.request(baseURL: source.baseURL, apiKey: nil) }
        }
        var effective = try configuration().request(baseURL: source.baseURL, apiKey: "second-key")
        #expect(source.selectedAPIKey(in: effective) == "second-key")
        effective.setValue(nil, forHTTPHeaderField: "Authorization")
        effective.setValue("second-key", forHTTPHeaderField: "x-goog-api-key")
        #expect(source.selectedAPIKey(in: effective) == "second-key")
        var overridden = source
        overridden.headerOverrides = ["Authorization": "Custom static-token"]
        let attempt = overridden.rotatingAPIKey(in: effective, apiFormat: source.apiFormat, after: "first-key")
        #expect(attempt.request.value(forHTTPHeaderField: "Authorization") == "Custom static-token")
        #expect(attempt.apiKey == "second-key")
    }

    @Test("数组下标、数字字符串、扣减、除数、动态币种及真实零余额")
    func extraction() throws {
        var query = configuration()
        query.deductedFieldPath = "data.spent"
        query.unitDivisor = 2
        query.currencyFieldPath = "data.items[0].currency"
        let json: [String: Any] = ["data": ["items": [["credit": "88.88", "currency": " CNY "]], "spent": 8.88]]
        let value = try query.extract(from: json)
        #expect(abs(value.amount - 40) < 0.00001 && value.currency == "CNY")
        query.currencyFieldPath = "absent"
        #expect(try query.extract(from: json).currency == "USD")
        query.deductedFieldPath = query.balanceFieldPath
        #expect(try query.extract(from: json).amount == 0)
        query.deductedFieldPath = "not.found"
        #expect(throws: ProviderBalanceError.self) { try query.extract(from: json) }
        for divisor in [0, -1, .infinity, .nan] as [Double] {
            query.unitDivisor = divisor
            #expect(throws: ProviderBalanceError.self) { try query.validateExtraction() }
        }
    }

    @Test("HTTP、无效 JSON、布尔值和非有限数失败时有原因；测试预览保留并截断")
    func failurePreview() {
        var query = configuration()
        query.balanceFieldPath = "value"
        for payload in [#"{"value":true}"#, #"{"value":"NaN"}"#, #"{"value":"Infinity"}"#,
                        #"{"value":null}"#, #"{"another":4}"#, "<html>unavailable</html>"] {
            let result = ProviderBalanceService.interpret(Data(payload.utf8), status: 200, query: query)
            #expect(result.amount == nil && result.errorMessage?.isEmpty == false)
            #expect(result.statusCode == 200 && !result.preview.isEmpty)
        }
        let failed = ProviderBalanceService.interpret(Data("denied-secret".utf8), status: 403, query: query, secrets: ["secret"])
        #expect(failed.amount == nil && failed.errorMessage?.contains("403") == true)
        #expect(failed.preview.contains("denied") && !failed.preview.contains("secret"))
        let large = #"{"value":0,"note":""# + String(repeating: "x", count: 10000) + #""}"#
        let zero = ProviderBalanceService.interpret(Data(large.utf8), status: 200, query: query)
        #expect(zero.amount == 0 && zero.errorMessage == nil && zero.preview.count <= 4097)
    }

    @Test("v27 升级保留旧行；重开缓存、失败保留上次成功、账户更换和级联删除")
    func snapshots() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config-store.sqlite")
        let store = try PersistenceAuxiliaryGRDBStore(databaseURL: url, loggerCategory: "余额测试", schedulesMaintenance: false)
        var source = provider()
        let id = source.id.uuidString
        try store.write { db in
            try ConfigLoader.replaceProvidersInRelationalStore(db, providers: [source])
            try db.execute(sql: "DROP TABLE provider_balance_snapshots")
            try db.execute(sql: "ALTER TABLE providers DROP COLUMN balance_query_json")
            try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v27_add_provider_balance_query'")
        }
        try store.migrateSchemaIfNeeded()
        #expect(try store.read { try ConfigLoader.loadProvidersFromRelationalStore($0) } == [source])
        source.balanceQuery = configuration()
        let success = ProviderBalanceResult(statusCode: 200, amount: 12.5, currency: "USD")
        let failure = ProviderBalanceResult(statusCode: 503, errorMessage: "HTTP 503")
        let date = Date(timeIntervalSince1970: 123)
        try store.write { db in
            try ConfigLoader.replaceProvidersInRelationalStore(db, providers: [source])
            try ProviderBalanceStore.update(success, for: source, at: date, in: db)
            try ProviderBalanceStore.update(failure, for: source, at: date.addingTimeInterval(10), in: db)
            #expect(try !ProviderBalanceStore.shouldRefresh(source, automatic: true, at: date.addingTimeInterval(69), in: db))
            #expect(try ProviderBalanceStore.shouldRefresh(source, automatic: true, at: date.addingTimeInterval(70), in: db))
            #expect(try ProviderBalanceStore.shouldRefresh(source, automatic: false, at: date.addingTimeInterval(11), in: db))
            source.name += " 2"
            try ConfigLoader.replaceProvidersInRelationalStore(db, providers: [source])
        }
        try store.dbPool.close()
        let reopened = try PersistenceAuxiliaryGRDBStore(databaseURL: url, loggerCategory: "余额测试", schedulesMaintenance: false)
        #expect(try reopened.read { try ConfigLoader.loadProvidersFromRelationalStore($0) } == [source])
        let snapshot = try #require(try reopened.read { try ProviderBalanceSnapshot.fetchOne($0, key: id) })
        #expect(snapshot.amount == 12.5 && snapshot.currency == "USD" && snapshot.errorMessage == "HTTP 503")
        #expect(snapshot.lastSucceededAt == 123 && snapshot.fetchedAt == 133)
        let previousAccount = source
        source.apiKeys = ["changed-key"]
        try reopened.write { db in
            try ConfigLoader.replaceProvidersInRelationalStore(db, providers: [source])
            try ProviderBalanceStore.update(success, for: previousAccount, at: date, in: db)
            #expect(try ProviderBalanceSnapshot.fetchCount(db) == 0)
            try ProviderBalanceStore.update(failure, for: source, at: date, in: db)
            let onlyFailure = try #require(try ProviderBalanceSnapshot.fetchOne(db, key: id))
            #expect(onlyFailure.amount == nil && onlyFailure.lastSucceededAt == nil)
            try ConfigLoader.replaceProvidersInRelationalStore(db, providers: [])
            #expect(try ProviderBalanceSnapshot.fetchCount(db) == 0)
        }
    }

    @Test("整库传输剥离发送端余额，恢复时只保留同一账户的本机结果")
    func deviceLocalCache() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        func makeStore(_ name: String) throws -> PersistenceAuxiliaryGRDBStore {
            let dir = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return try PersistenceAuxiliaryGRDBStore(databaseURL: dir.appendingPathComponent("config-store.sqlite"),
                                                    loggerCategory: "余额传输测试", schedulesMaintenance: false)
        }
        let sender = try makeStore("sender")
        let receiver = try makeStore("receiver")
        var account = provider()
        account.balanceQuery = configuration()
        for (store, amount) in [(sender, 10.0), (receiver, 20.0)] {
            try store.write { db in
                try ConfigLoader.replaceProvidersInRelationalStore(db, providers: [account])
                try ProviderBalanceStore.update(.init(amount: amount), for: account, at: Date(), in: db)
            }
        }
        try sender.write { try ProviderBalanceStore.stripSnapshots(in: $0) }
        #expect(try sender.read { try ProviderBalanceSnapshot.fetchCount($0) } == 0)
        try ProviderBalanceStore.preserveDeviceSnapshots(in: sender.databaseURL, local: receiver.dbPool)
        #expect(try sender.read { try ProviderBalanceSnapshot.fetchOne($0, key: account.id.uuidString)?.amount } == 20)
        account.balanceQuery?.customCredential = "different-account"
        try sender.write { try ConfigLoader.replaceProvidersInRelationalStore($0, providers: [account]) }
        try ProviderBalanceStore.preserveDeviceSnapshots(in: sender.databaseURL, local: receiver.dbPool)
        #expect(try sender.read { try ProviderBalanceSnapshot.fetchCount($0) } == 0)
    }

    @Test("深合并与官方预设更新保持查询地址和独立凭据配套")
    func merges() {
        let original = provider()
        var incoming = original
        incoming.balanceQuery = configuration()
        #expect(!original.isEquivalent(to: incoming))
        #expect(SyncEngine.computeProviderContentHash(original) != SyncEngine.computeProviderContentHash(incoming))
        #expect(!ConfigLoader.providersShareSamePersistentConfiguration(original, incoming))
        guard case .merged(let merged) = SyncEngine.mergeProviderDeep(original, with: incoming) else {
            Issue.record("未配置的一端应接纳余额配置")
            return
        }
        #expect(merged.balanceQuery == incoming.balanceQuery)
        var local = merged
        local.balanceQuery?.customCredential = "private-access"
        guard case .conflict = SyncEngine.mergeProviderDeep(local, with: incoming) else {
            Issue.record("不同的非空余额配置应产生冲突")
            return
        }
        #expect(SyncEngine.mergeProviderConservatively(local, with: incoming).provider.balanceQuery == local.balanceQuery)
        let policy = OfficialProviderMergePolicy(providerFields: .updateIfUnmodified, apiKeys: .preserveLocalIfNonempty,
            headerOverrides: .updateIfUnmodified, proxyConfiguration: .preserveLocal,
            models: .init(fields: .updateIfUnmodified, isActivated: .preserveLocal, onMissing: .insert,
                          onRemoved: .deleteIfUnmodified, userModels: .preserve), ifUserDeleted: .restoreOnManualSync)
        let official = OfficialProviderThreeWayMerger.merge(local: local, previousOfficial: original, incoming: incoming,
            policy: policy, trigger: .manualSync, actionID: "provider.balance")
        #expect(official.provider?.balanceQuery == local.balanceQuery)
    }

    @Test("向导隐藏秘密、原生确认后仅改草稿、完整撤销、换页及同类秘密变更作废")
    @MainActor
    func guide() async throws {
        var source = provider()
        source.baseURL += "?access_token=base-secret"
        var query = configuration()
        query.urlTemplate = "https://example.org/balance?token=url-secret"
        query.headers = ["X-Private": "header-secret"]
        query.customCredential = "credential-secret"
        query.requestBody = "body-secret"
        source.balanceQuery = query
        let editor = ProviderBalanceEditor(provider: source)
        let visit = UUID()
        let original = editor.draft
        func propose() async throws -> GuideActionProposal {
            let call = InternalToolCall(id: "p", toolName: "propose_provider_balance_query",
                arguments: #"{"url_template":"{{origin}}/quota","headers":{"New-Api-User":"42"},"custom_credential":"replacement-secret"}"#)
            return try await editor.proposal(call, snapshot: editor.snapshot(source), provider: source, visit: visit)
        }
        let snapshot = editor.snapshot(source)
        let visible = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)
        for hidden in ["base-secret", "url-secret", "header-secret", "credential-secret", "body-secret", "first-key", "second-key"] {
            #expect(!visible.contains(hidden))
        }
        #expect(snapshot.fields["custom_header_keys"]?.value == .array([.string("X-Private")]))
        #expect(snapshot.fields["has_custom_credential"]?.value == .bool(true))
        #expect(snapshot.fields["editing_mode"]?.value == .string("draft_until_save"))
        #expect(snapshot.fields["url_template"]?.access == .writeOnly)
        let proposal = try await propose()
        #expect(editor.draft == original && proposal.arguments.isEmpty)
        #expect(throws: GuideError.self) { try editor.execute(proposal, provider: source, visit: UUID()) }
        let execution = try editor.execute(proposal, provider: source, visit: visit)
        #expect(try editor.draft.configuration().headers["X-Private"] == "header-secret")
        #expect(try editor.draft.configuration().headers["New-Api-User"] == "42")
        #expect(source.balanceQuery == query && editor.hasUnsavedChanges)
        let undo = try #require(execution.undoProposal)
        #expect(!String(decoding: try JSONEncoder().encode(undo), as: UTF8.self).contains("credential-secret"))
        _ = try editor.execute(undo, provider: source, visit: visit)
        #expect(editor.draft == original && !editor.hasUnsavedChanges)
        let stale = try await propose()
        editor.draft.query.customCredential = "another-secret"
        #expect(throws: GuideError.self) { try editor.execute(stale, provider: source, visit: visit) }
    }
}
