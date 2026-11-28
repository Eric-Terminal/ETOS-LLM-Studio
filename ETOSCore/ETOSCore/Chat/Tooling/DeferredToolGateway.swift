import Foundation

enum DeferredToolGateway {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func object(_ text: String) -> [String: JSONValue]? {
        try? JSONDecoder().decode([String: JSONValue].self, from: Data(text.utf8))
    }

    static func inspectionTitle(_ text: String) -> String {
        let fields = object(text)
        let summary: String?
        if case .string(let query) = fields?["query"], !query.isEmpty { summary = query }
        else if case .array(let names) = fields?["names"] {
            summary = names.compactMap { value -> String? in
                guard case .string(let name) = value else { return nil }
                return name
            }.joined(separator: ", ")
        } else { summary = nil }
        guard let summary, !summary.isEmpty else { return NSLocalizedString("Inspect tools", comment: "工具卡标题") }
        return String(format: NSLocalizedString("Inspect tools: %@", comment: "工具卡查询摘要"), String(summary.prefix(120)))
    }

    static func target(of call: InternalToolCall) -> InternalToolCall? {
        guard call.toolName == "call_tool", let fields = object(call.arguments),
              case .string(let name) = fields["tool_name"] else { return nil }
        let arguments: String
        if case .string(let text) = fields["arguments"] { arguments = text }
        else { arguments = (fields["arguments"] ?? .null).prettyPrintedCompact() }
        return InternalToolCall(id: call.id, toolName: name, arguments: arguments, result: call.result,
                                resultDisposition: call.resultDisposition, providerSpecificFields: call.providerSpecificFields)
    }

    static func validatedArguments(_ text: String, for tool: InternalToolDefinition) throws -> String {
        func failure(_ reason: String) -> Failure {
            Failure(String(format: NSLocalizedString("%@. Correct the arguments and retry %@. Full parameters: %@", comment: "网关参数错误"),
                           reason, tool.name, tool.parameters.prettyPrintedCompact()))
        }
        guard let values = object(text) else {
            throw failure(NSLocalizedString("Expected a JSON object", comment: "网关参数错误"))
        }
        if let problem = requiredFieldProblem(in: .dictionary(values), schema: tool.parameters, root: tool.parameters, path: "", required: false) {
            throw failure(problem)
        }
        return JSONValue.dictionary(values).prettyPrintedCompact()
    }

    /// 只拒绝确定的必填字段错误。复杂联合分支和外部引用由真实工具验证。
    private static func requiredFieldProblem(in value: JSONValue, schema: JSONValue, root: JSONValue,
                                             path: String, required: Bool, visited: Set<String> = []) -> String? {
        guard case .dictionary(let node) = schema else { return nil }
        if required, let type = node["type"], !accepts(type: type, value: value) {
            return String(format: NSLocalizedString("Field '%@' requires type %@", comment: "网关参数错误"), path, type.prettyPrintedCompact())
        }
        if case .string(let ref) = node["$ref"], ref.hasPrefix("#/"), !visited.contains(ref) {
            var target: JSONValue? = root
            for component in String(ref.dropFirst(2)).components(separatedBy: "/") {
                guard case .dictionary(let fields) = target else { target = nil; break }
                let key = component.replacingOccurrences(of: "~1", with: "/").replacingOccurrences(of: "~0", with: "~")
                target = fields[key]
            }
            if let target, let problem = requiredFieldProblem(in: value, schema: target, root: root, path: path,
                                                               required: required, visited: visited.union([ref])) { return problem }
        }
        if case .array(let branches) = node["allOf"] {
            for branch in branches {
                if let problem = requiredFieldProblem(in: value, schema: branch, root: root, path: path, required: required, visited: visited) {
                    return problem
                }
            }
        }
        if case .dictionary(let object) = value {
            var requiredKeys = Set<String>()
            if case .array(let fields) = node["required"] {
                for field in fields {
                    guard case .string(let key) = field else { continue }
                    if object[key] == nil {
                        let fieldPath = path.isEmpty ? key : path + "." + key
                        return String(format: NSLocalizedString("Missing required field '%@'", comment: "网关参数错误"), fieldPath)
                    }
                    requiredKeys.insert(key)
                }
            }
            if case .dictionary(let properties) = node["properties"] {
                for key in object.keys.sorted() {
                    guard let child = object[key], let property = properties[key] else { continue }
                    let fieldPath = path.isEmpty ? key : path + "." + key
                    if let problem = requiredFieldProblem(in: child, schema: property, root: root, path: fieldPath, required: requiredKeys.contains(key)) {
                        return problem
                    }
                }
            }
        } else if case .array(let items) = value, let itemSchema = node["items"] {
            for (index, item) in items.enumerated() {
                if let problem = requiredFieldProblem(in: item, schema: itemSchema, root: root, path: "\(path)[\(index)]", required: false) {
                    return problem
                }
            }
        }
        return nil
    }

    private static func accepts(type: JSONValue, value: JSONValue) -> Bool {
        if case .array(let choices) = type { return choices.contains { accepts(type: $0, value: value) } }
        guard case .string(let name) = type else { return true }
        switch (name, value) {
        case ("object", .dictionary), ("array", .array), ("string", .string), ("null", .null),
             ("boolean", .bool), ("number", .double), ("number", .int), ("integer", .int): return true
        case ("integer", .double(let number)): return number.isFinite && number.rounded() == number
        default: return !["object", "array", "string", "null", "boolean", "number", "integer"].contains(name)
        }
    }

    static func inspect(_ text: String, entries: [DeferredToolEntry], settings: ToolPresentationSettings,
                        resolve: (String) -> String) throws -> String {
        struct Request: Decodable {
            let names: [String]?
            let query: String?
            let limit: Int?
        }
        guard let request = try? JSONDecoder().decode(Request.self, from: Data(text.utf8)) else {
            throw Failure(NSLocalizedString("Use names (string array), query (string), or limit (integer) to inspect tools.", comment: "工具查询格式"))
        }
        let limit = min(20, max(1, request.limit ?? 8))
        let names = Set((request.names ?? []).map(resolve))
        var selected = entries.filter { names.contains($0.tool.name) }
        let tokens = Set(words(request.query ?? ""))
        if !tokens.isEmpty {
            let ranked = rankedEntries(entries, tokens: tokens)
            selected += ranked.filter { !names.contains($0.tool.name) }
        } else if names.isEmpty {
            selected = entries
        }
        return JSONValue.array(selected.prefix(limit).map { entry in
            .dictionary(["name": .string(entry.tool.name), "description": .string(entry.tool.description),
                         "source": .string(entry.source), "parameters": ToolSchemaCompactor.compact(entry.tool.parameters,
                            enabled: settings.compactionEnabled, maxBytes: settings.maxBytes)])
        }).prettyPrintedCompact()
    }

    private static func words(_ text: String) -> [String] {
        var words: [String] = []
        var token = ""
        for character in text.lowercased() {
            if !character.isASCII && character.isLetter {
                if !token.isEmpty {
                    words.append(token)
                    token = ""
                }
                words.append(String(character))
            } else if character.isLetter || character.isNumber {
                token.append(character)
            } else if !token.isEmpty {
                words.append(token)
                token = ""
            }
        }
        if !token.isEmpty { words.append(token) }
        return words
    }

    private static func schemaText(_ value: JSONValue, into parts: inout [String]) {
        switch value {
        case .dictionary(let node):
            if case .string(let description) = node["description"] { parts.append(description) }
            if case .dictionary(let properties) = node["properties"] { parts.append(contentsOf: properties.keys) }
            for child in node.values { schemaText(child, into: &parts) }
        case .array(let values):
            for child in values { schemaText(child, into: &parts) }
        default: break
        }
    }

    private static func rankedEntries(_ entries: [DeferredToolEntry], tokens: Set<String>) -> [DeferredToolEntry] {
        guard !entries.isEmpty else { return [] }
        var frequencies: [String: Int] = [:]
        let documents = entries.map { entry in
            var parts = [entry.tool.name, entry.tool.name, entry.tool.name, entry.source, entry.tool.description]
            schemaText(entry.tool.parameters, into: &parts)
            let terms = words(parts.joined(separator: " "))
            var counts: [String: Int] = [:]
            for term in terms where tokens.contains(term) { counts[term, default: 0] += 1 }
            for term in counts.keys { frequencies[term, default: 0] += 1 }
            return (entry, counts, terms.count)
        }
        let count = Double(documents.count)
        let mean = max(1, Double(documents.reduce(0) { $0 + $1.2 }) / count)
        let sortedTokens = tokens.sorted()
        return documents.compactMap { entry, counts, length -> (DeferredToolEntry, Double)? in
            guard !counts.isEmpty else { return nil }
            let lengthPenalty = 1.2 * (0.25 + 0.75 * Double(length) / mean)
            let score = sortedTokens.reduce(0.0) { sum, term in
                let hits = Double(counts[term] ?? 0)
                let frequency = Double(frequencies[term] ?? 0)
                return sum + log(1 + (count - frequency + 0.5) / (frequency + 0.5)) * hits * 2.2 / (hits + lengthPenalty)
            }
            return (entry, score)
        }.sorted { lhs, rhs in
            lhs.1 == rhs.1 ? lhs.0.tool.name < rhs.0.tool.name : lhs.1 > rhs.1
        }.map { $0.0 }
    }
}
