import Foundation
import Testing
@testable import ETOSCore

@Suite("工具参数压缩")
struct ToolSchemaCompactorTests {
    @Test("逐轮按 UTF-8 大小停止，不删除同名用户字段")
    func progressiveCompaction() throws {
        let description = String(repeating: "说明", count: 300)
        let leaf: JSONValue = .dictionary(["type": .string("string"), "description": .string(description)])
        let schema: JSONValue = .dictionary(["type": .string("object"), "required": .array([.string("title")]),
            "properties": .dictionary(["title": .dictionary(["description": .string("保留"), "type": .string("object"),
                "properties": .dictionary(["description": leaf])])])])
        #expect(ToolSchemaCompactor.compact(schema, enabled: false, maxBytes: 100) == schema)
        let size = try JSONEncoder().encode(schema).count
        #expect(ToolSchemaCompactor.compact(schema, maxBytes: size) == schema)
        let compact = ToolSchemaCompactor.compact(schema, maxBytes: 512).prettyPrintedCompact()
        #expect(!compact.contains(description))
        #expect(compact.contains("保留"))
        #expect(compact.contains(#""description":{"type":"string"}"#))
    }

    @Test("本地引用、复杂对象与深层组合可压缩，顶层名称及必填数组完整")
    func referencesAndCombinations() {
        let choices = Array(repeating: JSONValue.dictionary(["type": .string("string"), "enum": .array([.string("alpha")])]), count: 300)
        let schema: JSONValue = .dictionary([
            "type": .string("object"), "required": .array([.string("b"), .string("a")]),
            "$defs": .dictionary(["data": .dictionary(["type": .string("object")])]),
            "properties": .dictionary(["a": .dictionary(["$ref": .string("#/$defs/data")]),
                "b": .dictionary(["type": .string("array"), "items": .dictionary(["anyOf": .array(choices)])]),
                "c": .dictionary(["type": .string("array"), "items": .dictionary(["type": .string("array"),
                    "items": .dictionary(["type": .string("object"), "properties": .dictionary(["heavy": .dictionary(["oneOf": .array(choices)])])])])])])
        ])
        let compact = ToolSchemaCompactor.compact(schema, maxBytes: 1024)
        guard case .dictionary(let root) = compact, case .dictionary(let properties) = root["properties"] else {
            Issue.record("根参数必须保持对象结构")
            return
        }
        #expect(compact.prettyPrintedCompact().utf8.count <= 1024)
        #expect(root["type"] == .string("object"))
        #expect(root["required"] == .array([.string("b"), .string("a")]))
        #expect(Set(properties.keys) == ["a", "b", "c"])
        #expect(root["$defs"] == nil)
        #expect(properties["a"] == ToolSchemaCompactor.openObject)
        #expect(!compact.prettyPrintedCompact().contains("anyOf"))
    }
}
