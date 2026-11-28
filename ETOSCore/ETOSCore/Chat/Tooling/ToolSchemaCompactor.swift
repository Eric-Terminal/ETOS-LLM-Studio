import Foundation

public enum ToolSchemaCompactor {
    static let openObject: JSONValue = .dictionary(["type": .string("object"), "additionalProperties": .bool(true)])

    public static func compact(_ schema: JSONValue, enabled: Bool = true, maxBytes: Int = 5000) -> JSONValue {
        guard enabled, case .dictionary = schema else { return schema }
        var result = schema
        let encoder = JSONEncoder()
        // 使用与工具参数紧凑 JSON 相同的转义规则，避免低估含大量斜线的文本。
        for pass in 1...5 {
            guard let data = try? encoder.encode(result), data.count > maxBytes else { break }
            result = rewrite(result, depth: 0, pass: pass)
        }
        return result
    }

    // 深度以子 Schema 计数。properties 的字典键、枚举值、默认值都属于用户数据。
    private static func rewrite(_ value: JSONValue, depth: Int, pass: Int) -> JSONValue {
        guard case .dictionary(var node) = value else { return value }
        if (pass == 1 && depth >= 2) || (pass == 2 && depth == 1) {
            for key in ["description", "examples", "example", "title"] { node[key] = nil }
        }
        if pass == 3 {
            if case .string(let ref) = node["$ref"], ref.hasPrefix("#/$defs/") || ref.hasPrefix("#/definitions/") {
                if depth > 0 { return openObject }
                node["$ref"] = nil
                node["type"] = .string("object")
            }
            if depth == 0 {
                node["$defs"] = nil
                node["definitions"] = nil
            }
        }
        if pass == 4, depth >= 3, node["type"] == .string("object") || node["properties"] != nil {
            return openObject
        }
        for key in ["properties", "$defs", "definitions", "patternProperties", "dependentSchemas"] {
            if case .dictionary(let children) = node[key] {
                node[key] = .dictionary(children.mapValues { rewrite($0, depth: depth + 1, pass: pass) })
            }
        }
        for key in ["items", "additionalProperties", "additionalItems", "contains", "propertyNames",
                    "not", "if", "then", "else", "unevaluatedItems", "unevaluatedProperties"] {
            if case .dictionary(let child) = node[key] {
                node[key] = rewrite(.dictionary(child), depth: depth + 1, pass: pass)
            }
        }
        for key in ["items", "prefixItems", "anyOf", "oneOf", "allOf"] {
            guard case .array(let branches) = node[key] else { continue }
            if pass == 5, depth >= 2, ["anyOf", "oneOf", "allOf"].contains(key) {
                // 只有所有分支同型才提示该类型，避免把任一分支的必填项强加给其余分支。
                let types = branches.compactMap { branch -> JSONValue? in
                    guard case .dictionary(let fields) = branch else { return nil }
                    return fields["type"]
                }
                if let first = types.first, types.count == branches.count,
                   types.allSatisfy({ $0 == first }), node["type"] == nil {
                    node["type"] = first
                }
                node[key] = nil
            } else {
                node[key] = .array(branches.map { rewrite($0, depth: depth + 1, pass: pass) })
            }
        }
        return .dictionary(node)
    }
}
