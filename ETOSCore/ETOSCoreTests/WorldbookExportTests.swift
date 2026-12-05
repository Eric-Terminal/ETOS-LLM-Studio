import Foundation
import Testing
@testable import ETOSCore

@Suite("世界书导出去重")
struct WorldbookExportTests {
    @Test("导入后只保存未映射字段，多次导出重导仍保留触发设置与第三方扩展")
    func importedMetadataRoundTrips() throws {
        let source = Data("""
        {
          "name": "旅行手记",
          "settings": {"scanDepth": 3, "maxEntries": 64, "minActivations": 2},
          "entries": [{
            "name": "车站", "text": "列车在午夜抵达。", "keywords": ["站台"],
            "keysecondary": ["深夜"], "constantActive": 1, "enabled": 0, "caseSensitive": 1,
            "delayUntilRecursion": 3, "__etos_prompt_template_activated": true,
            "extensions": {
              "depth": 4, "vectorized": true, "vendor": {"content": "扩展自己的正文", "level": 1}
            }
          }]
        }
        """.utf8)
        let importer = WorldbookImportService()
        var book = try importer.importWorldbook(from: source, fileName: "source.json")
        let expectedBookMetadata: [String: JSONValue] = [
            "settings": .dictionary(["minActivations": .int(2)]), "etosExplicitMaxInjectedEntries": .bool(true)
        ]
        let expectedEntryMetadata: [String: JSONValue] = [
            WorldbookMetadataKey.etosSecondaryKeysEnabled: .bool(false),
            "delayUntilRecursion": .int(3),
            "extensions": .dictionary([
                "vectorized": .bool(true), "vendor": .dictionary(["content": .string("扩展自己的正文"), "level": .int(1)])
            ])
        ]
        for _ in 0..<3 {
            #expect(book.metadata == expectedBookMetadata)
            #expect(book.settings.scanDepth == 3)
            #expect(book.settings.maxInjectedEntries == 64)
            #expect(book.minimumActivations == 2)
            #expect(book.entries.count == 1)
            let entry = try #require(book.entries.first)
            #expect(entry.metadata == expectedEntryMetadata)
            #expect(entry.keys == ["站台"])
            #expect(entry.comment == "车站")
            #expect(entry.constant && !entry.isEnabled && entry.caseSensitive)
            #expect(entry.secondaryKeys == ["深夜"])
            #expect(!entry.secondaryKeysEnabled)
            #expect(entry.depth == 4 && entry.recursionDelayLevel == 3 && entry.vectorized)

            let data = try WorldbookExportService().exportWorldbook(book)
            #expect(String(decoding: data, as: UTF8.self).components(separatedBy: "列车在午夜抵达。").count == 2)
            book = try importer.importWorldbook(from: data, fileName: "book.lorebook.json")
        }
    }

    @Test("旧库直接导出只写当前条目，保留正文里的重复段落与同内容条目")
    func exportingLegacySnapshotsUsesCurrentEntries() throws {
        let content = "列车抵达。\n列车抵达。"
        let entry = WorldbookEntry(
            comment: "现标题", content: content, keys: ["现关键词"], constant: true, position: .emTop,
            role: .system, sticky: 1, cooldown: 1, delay: 1,
            metadata: [
                "content": .string(content), "id": .string(UUID().uuidString),
                WorldbookMetadataKey.etosSecondaryKeysEnabled: .bool(false),
                "metadata": .dictionary([
                    "name": .string("旧标题"), "keywords": .array([.string("旧关键词")]),
                    "position": .string("AFTER_SYSTEM_PROMPT"), "role": .string("USER"),
                    "sticky": .int(0), "cooldown": .int(0), "delay": .int(0),
                    "content": .string("旧正文"), "externalScript": .string("保留"), "selective": .bool(true)
                ])
            ]
        )
        let other = WorldbookEntry(content: content, keys: ["另一个关键词"])
        let rawEntries: JSONValue = .array([.dictionary(["content": .string("已删除的条目")])])
        let book = Worldbook(name: "旧书", entries: [entry, other], metadata: [
            "entries": rawEntries, "metadata": .dictionary(["entries": rawEntries, "author": .string("作者")])
        ])

        let data = try WorldbookExportService().exportWorldbook(book)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let exported = try decoder.decode(WorldbookExportEnvelope.self, from: data).data
        #expect(exported.metadata == ["author": .string("作者")])
        var expected = entry
        expected.metadata = ["externalScript": .string("保留"), WorldbookMetadataKey.etosSecondaryKeysEnabled: .bool(false)]
        #expect(exported.entries == [expected, other])
        #expect(book.entries[0].metadata["content"] == .string(content))
    }
}
