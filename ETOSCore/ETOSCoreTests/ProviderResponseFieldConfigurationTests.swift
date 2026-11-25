import Foundation
import GRDB
import Testing
@testable import ETOSCore

@Suite("响应字段的保存、同步与向导草稿")
struct ProviderResponseFieldConfigurationTests {
    private func provider() -> Provider {
        Provider(name: "响应字段测试", baseURL: "https://example.com/v1", apiKeys: [], apiFormat: "openai-compatible")
    }

    @Test("旧配置与空映射往返不增加键，非空映射存储为有序字段数组")
    func coding() throws {
        var source = provider()
        let data = try JSONEncoder().encode(source)
        let empty = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(empty["responseFieldMappings"] == nil)
        #expect(try JSONDecoder().decode(Provider.self, from: data).responseFieldMappings.isEmpty)
        source.responseFieldMappings[.reasoningContent] = ["choices[0].delta.think", "think"]
        let updated = try JSONEncoder().encode(source)
        let json = try #require(JSONSerialization.jsonObject(with: updated) as? [String: Any])
        #expect(json["responseFieldMappings"] as? [String: [String]] == ["reasoningContent": ["choices.0.delta.think", "think"]])
        #expect(try JSONDecoder().decode(Provider.self, from: updated) == source)
    }

    @Test("v26 迁移保留旧记录，关系表支持写入、回读与清空为 NULL")
    func relationalStore() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try PersistenceAuxiliaryGRDBStore(databaseURL: directory.appendingPathComponent("config-store.sqlite"),
                                                      loggerCategory: "响应字段测试")
        let original = provider()
        try store.write { db in
            try ConfigLoader.replaceProvidersInRelationalStore(db, providers: [original])
            try db.execute(sql: "ALTER TABLE providers DROP COLUMN response_field_mappings_json")
            try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v26_add_provider_response_field_mappings'")
        }
        try store.migrateSchemaIfNeeded()
        #expect(try store.read { try ConfigLoader.loadProvidersFromRelationalStore($0) } == [original])
        var updated = original
        updated.responseFieldMappings[.cacheReadTokens] = ["usage.hit", "cache_read_input_tokens"]
        #expect(!ConfigLoader.providersShareSamePersistentConfiguration(original, updated))
        try store.write { try ConfigLoader.replaceProvidersInRelationalStore($0, providers: [updated]) }
        #expect(try store.read { try ConfigLoader.loadProvidersFromRelationalStore($0) } == [updated])
        try store.write { try ConfigLoader.replaceProvidersInRelationalStore($0, providers: [original]) }
        let isNull = try store.read { try Int.fetchOne($0, sql: "SELECT response_field_mappings_json IS NULL FROM providers") }
        #expect(isNull == 1)
    }

    @Test("保守同步保留路径优先级；深合并接受互补槽位并报告同槽冲突")
    func sync() {
        var local = provider()
        local.responseFieldMappings[.content] = ["first", "second"]
        var incoming = local
        incoming.responseFieldMappings[.content] = ["second", "new"]
        incoming.responseFieldMappings[.finishReason] = ["end"]
        let conservative = SyncEngine.mergeProviderConservatively(local, with: incoming)
        #expect(conservative.changed)
        #expect(conservative.provider.responseFieldMappings[.content] == ["first", "second", "new"])
        #expect(conservative.provider.responseFieldMappings[.finishReason] == ["end"])
        #expect(!local.isEquivalent(to: incoming))
        #expect(SyncEngine.computeProviderContentHash(local) != SyncEngine.computeProviderContentHash(incoming))
        guard case .conflict = SyncEngine.mergeProviderDeep(local, with: incoming) else {
            Issue.record("不同的非空路径优先级应产生冲突")
            return
        }
        incoming.responseFieldMappings[.content] = []
        guard case .merged(let merged) = SyncEngine.mergeProviderDeep(local, with: incoming) else {
            Issue.record("应接纳互补槽位")
            return
        }
        #expect(merged.responseFieldMappings[.content] == local.responseFieldMappings[.content])
        #expect(merged.responseFieldMappings[.finishReason] == ["end"])
        guard case .unchanged = SyncEngine.mergeProviderDeep(merged, with: merged) else {
            Issue.record("规范化相等的提供商应保持不变")
            return
        }
    }

    @Test("向导校验路径，确认只改指定草稿槽位，撤销恢复优先级")
    @MainActor
    func guide() throws {
        var source = provider()
        source.responseFieldMappings[.content] = ["old"]
        source.responseFieldMappings[.cacheReadTokens] = ["hit"]
        let editor = ProviderResponseFieldEditorModel(provider: source)
        let format = source.apiFormat
        let snapshot = editor.snapshot(format)
        #expect(snapshot.fields["editing_mode"]?.value == .string("draft_until_save"))
        #expect(snapshot.fields["built_in_fields"]?.access == .readOnly)
        for kind in ProviderResponseFieldKind.allCases { #expect(snapshot.fields[kind.rawValue]?.access == .readWrite) }
        func build(_ json: String) throws -> GuideActionProposal {
            let call = InternalToolCall(id: "proposal", toolName: GuideToolCatalog.updateProviderResponseFieldMappings.name, arguments: json)
            return try editor.proposal(call, snapshot: snapshot, apiFormat: format)
        }
        for invalid in [#"{"unknown":[]}"#, #"{"content":["broken..key"]}"#, #"{"finishReason":[false]}"#, #"{"content":"x"}"#] {
            #expect(throws: GuideError.self) { try build(invalid) }
        }
        let proposal = try build(#"{"content":[],"reasoningContent":["steps[0].think","steps.0.think","thought"]}"#)
        #expect(!editor.hasUnsavedChanges)
        #expect(throws: GuideError.self) { try editor.execute(proposal, apiFormat: "gemini") }
        let execution = try editor.execute(proposal, apiFormat: format)
        #expect(editor.hasUnsavedChanges)
        #expect(editor.mappings[.content].isEmpty)
        #expect(editor.mappings[.reasoningContent] == ["steps.0.think", "thought"])
        #expect(editor.mappings[.cacheReadTokens] == ["hit"])
        #expect(source.responseFieldMappings[.content] == ["old"])
        var saved = source
        editor.apply(to: &saved)
        #expect(saved.responseFieldMappings == editor.mappings)
        let undo = try #require(execution.undoProposal)
        _ = try editor.execute(undo, apiFormat: format)
        #expect(!editor.hasUnsavedChanges)
        #expect(editor.mappings == source.responseFieldMappings)
    }

    @Test("错误提取保留 HTTP 原始响应与重试资格；SSE event 行只影响对应数据帧")
    func errorsAndRetry() {
        var source = provider()
        source.responseFieldMappings[.errorMessage] = ["detail.text", "msg"]
        let raw = Data(#"{"error":{"detail":{"text":" busy "}},"msg":"fallback"}"#.utf8)
        #expect(source.responseFieldMappings.errorMessage(in: raw, apiFormat: source.apiFormat) == "busy")
        let error = ChatService.NetworkError.badStatusCode(code: 503, responseBody: raw)
        #expect(ProviderAPIKeyRetryPolicy.isRetryable(error))
        if case let .badStatusCode(code, body) = error {
            #expect(code == 503)
            #expect(body == raw)
        }
        var parser = ProviderResponseStreamParser(adapter: OpenAIAdapter(), provider: source)
        #expect(parser.parse("event: error") == nil)
        #expect(parser.parse(#"data: {"choices":[{"delta":{}}],"msg":"failed"}"#)?.streamTermination == .failed(reason: "failed"))
        #expect(parser.parse(#"data: {"choices":[{"delta":{"content":"ok"}}],"msg":"ok"}"#)?.content == "ok")
        #expect(parser.parse(#"{"msg":"bare error"}"#)?.streamTermination == .failed(reason: "bare error"))
        #expect(parser.parse("{") == nil)
        #expect(parser.parse(#"  "error":{"detail":{"text":"multiline"}},"#) == nil)
        #expect(parser.parse(#"  "code":503"#) == nil)
        #expect(parser.parse("}")?.streamTermination == .failed(reason: "multiline"))
        #expect(parser.failureBody?.contains("503") == true)
        #expect(parser.parse(#"data: {"choices":[],"msg":"ok"}"#)?.streamTermination == nil)
    }

    @Test("跨帧缓存明细按期限合计，明确报告的总数优先")
    func splitCacheUsage() {
        var source = provider()
        source.responseFieldMappings[.cacheWriteFiveMinuteTokens] = ["short"]
        source.responseFieldMappings[.cacheWriteOneHourTokens] = ["long"]
        source.responseFieldMappings[.cacheWriteTokens] = ["write"]
        var parser = ProviderResponseStreamParser(adapter: OpenAIAdapter(), provider: source)
        #expect(parser.parse(#"data: {"short":2}"#)?.tokenUsage?.cacheWriteTokens == 2)
        #expect(parser.parse(#"data: {"long":3}"#)?.tokenUsage?.cacheWriteTokens == 5)
        #expect(parser.parse(#"data: {"write":12}"#)?.tokenUsage?.cacheWriteTokens == 12)
        #expect(parser.parse(#"data: {"short":4}"#)?.tokenUsage?.cacheWriteTokens == 12)
    }

    @Test("草稿删除、排序和实时校验不触碰已保存配置")
    @MainActor
    func editing() throws {
        var source = provider()
        source.responseFieldMappings[.content] = ["a", "b"]
        let editor = ProviderResponseFieldEditorModel(provider: source)
        let first = try #require(editor.entries[.content]?.first)
        editor.move(.content, id: first.id, offset: 1)
        #expect(editor.mappings[.content] == ["b", "a"])
        editor.edit(.content, id: first.id, path: "invalid.")
        #expect(!editor.isValid)
        editor.apply(to: &source)
        #expect(source.responseFieldMappings[.content] == ["a", "b"])
        editor.replace(.content, with: [])
        #expect(editor.isValid)
        #expect(editor.hasUnsavedChanges)
        #expect(editor.configuredCount == 0)
        editor.apply(to: &source)
        #expect(source.responseFieldMappings.isEmpty)
    }

    @Test("单字段二级向导限定当前槽位，支持撤销与总览状态预计算")
    @MainActor
    func detailGuideAndStatuses() throws {
        var source = provider()
        source.responseFieldMappings[.reasoningContent] = ["think"]
        let editor = ProviderResponseFieldEditorModel(provider: source)
        let format = source.apiFormat
        #expect(editor.slotStatuses[.reasoningContent] == .custom(preview: "think", count: 1))
        #expect(editor.slotStatuses[.cacheWriteTokens] == .unmappedByDefault)

        let detailSnapshot = editor.detailSnapshot(for: .reasoningContent, apiFormat: format)
        #expect(detailSnapshot.fields["field"]?.value == .string("reasoningContent"))
        #expect(detailSnapshot.fields["editing_mode"]?.value == .string("draft_until_save"))
        #expect(detailSnapshot.fields["built_in_fields"]?.access == .readOnly)

        func buildDetail(_ json: String) throws -> GuideActionProposal {
            let call = InternalToolCall(
                id: "detail-proposal",
                toolName: GuideToolCatalog.updateProviderResponseFieldMappings.name,
                arguments: json
            )
            return try editor.detailProposal(call, for: .reasoningContent, snapshot: detailSnapshot, apiFormat: format)
        }

        // 单字段页面不允许越权提案修改其他槽位。
        #expect(throws: GuideError.self) { try buildDetail(#"{"content":["answer"]}"#) }
        #expect(throws: GuideError.self) { try buildDetail(#"{"reasoningContent":["think"],"content":["answer"]}"#) }

        let proposal = try buildDetail(#"{"reasoningContent":["extra.reasoning","think"]}"#)
        #expect(throws: GuideError.self) {
            try editor.detailExecute(proposal, for: .content, apiFormat: format)
        }
        #expect(throws: GuideError.self) {
            try editor.detailExecute(proposal, for: .reasoningContent, apiFormat: "anthropic")
        }

        let execution = try editor.detailExecute(proposal, for: .reasoningContent, apiFormat: format)
        #expect(editor.slotStatuses[.reasoningContent] == .custom(preview: "extra.reasoning → think", count: 2))
        let undo = try #require(execution.undoProposal)
        _ = try editor.detailExecute(undo, for: .reasoningContent, apiFormat: format)
        #expect(editor.mappings[.reasoningContent] == ["think"])

        let addedID = editor.addEntry(for: .errorMessage)
        #expect(!editor.isValid)
        #expect(editor.invalidSlotCount == 1)
        editor.edit(.errorMessage, id: addedID, path: "error.detail")
        #expect(editor.isValid)
        editor.clearAll()
        #expect(editor.configuredCount == 0)
        #expect(!editor.hasAnyEntries)
    }
}
