import Foundation

/// 导入和导出共用同一套字段规则，避免把已映射的字段或旧版来源快照再次写入世界书。
enum WorldbookInterchangeMetadata {
    case book
    case entry

    private static let settingAliases: Set<String> = [
        "scan_depth", "max_recursion_depth", "recursive_scanning", "recursiveScanning",
        "maxEntries", "max_entries", "max_injected_entries", "maxChars", "max_chars", "max_injected_characters"
    ]
    private static let entryAliases: Set<String> = [
        "text", "value", "keywords", "secondary_keys", "memo", "name", "displayName", "enabled",
        "constantActive", "insertPosition", "priority", "insertion_order", "injectDepth", "scan_depth",
        "case_sensitive", "wholeWords", "match_whole_words", "keyRegex", "regex"
    ]
    private static let extensionFields: Set<String> = [
        "position", "probability", "outlet", "outlet_name", "selectiveLogic", "selective_logic", "role",
        "depth", "scan_depth", "scanDepth", "case_sensitive", "match_whole_words", "useProbability",
        "group", "group_override", "group_weight", "use_group_scoring", "sticky", "cooldown", "delay",
        "exclude_recursion", "prevent_recursion"
    ]

    func imported(from fields: [String: Any]) -> [String: JSONValue] {
        extract(
            from: fields, unpackMetadata: true,
            dictionary: { $0 as? [String: Any] }, json: WorldbookImportService.jsonValue(from:)
        )
    }

    func compacted(_ metadata: [String: JSONValue]) -> [String: JSONValue] {
        extract(from: metadata, unpackMetadata: isSourceSnapshot(metadata), dictionary: {
            if case .dictionary(let fields) = $0 { return fields }
            return nil
        }, json: { $0 })
    }

    private func isSourceSnapshot<Value>(_ fields: [String: Value]) -> Bool {
        switch self {
        case .book: return fields["entries"] != nil
        case .entry: return fields["content"] != nil || fields["text"] != nil || fields["value"] != nil
        }
    }

    /// 旧文件每次重导都会多包一层来源快照。只展开这些快照，以保留第三方字段的内部结构。
    private func extract<Value>(
        from fields: [String: Value],
        unpackMetadata: Bool,
        dictionary: (Value) -> [String: Value]?,
        json: (Value) -> JSONValue?
    ) -> [String: JSONValue] {
        var result: [String: JSONValue] = [:]
        if unpackMetadata, let nested = fields["metadata"].flatMap(dictionary) {
            result = extract(from: nested, unpackMetadata: isSourceSnapshot(nested), dictionary: dictionary, json: json)
        } else {
            result["metadata"] = fields["metadata"].flatMap(json)
        }

        for (key, value) in fields where key != "metadata" {
            if (self == .book && key == "settings") || (self == .entry && key == "extensions"),
               let children = dictionary(value) {
                var extras: [String: JSONValue] = [:]
                if case .dictionary(let inherited) = result[key] { extras = inherited }
                for (child, item) in children {
                    let mapped = self == .book ? Self.isSetting(child) : Self.extensionFields.contains(child)
                    if !mapped { extras[child] = json(item) }
                }
                if !extras.isEmpty { result[key] = .dictionary(extras) }
            } else if self == .entry && key == "delayUntilRecursion" {
                // 来源格式可以指定实际递归层级，原生开关只能表达是否延迟。
                if let delay = json(value), (delay.worldbookIntegerValue ?? 0) > 1 {
                    result[key] = delay
                }
            } else if !isMapped(key) {
                result[key] = json(value)
            }
        }

        guard self == .entry else { return result }
        let explicit = fields[WorldbookMetadataKey.etosSecondaryKeysEnabled].flatMap(json)
        let selective = fields[WorldbookMetadataKey.selective].flatMap(json)
        if let enabled = explicit?.worldbookBoolValue ?? selective?.worldbookBoolValue {
            result[WorldbookMetadataKey.etosSecondaryKeysEnabled] = .bool(enabled)
        } else if result[WorldbookMetadataKey.etosSecondaryKeysEnabled] == nil,
                  fields[WorldbookMetadataKey.sillyTavernSecondaryKeys] != nil ||
                  fields[WorldbookMetadataKey.characterBookSecondaryKeys] != nil {
            // 旧版 ST 条目以字段存在性表达默认关闭；移除关键词副本前保留该语义。
            result[WorldbookMetadataKey.etosSecondaryKeysEnabled] = .bool(false)
        }
        return result
    }

    private static func isSetting(_ key: String) -> Bool {
        WorldbookSettings.CodingKeys(rawValue: key) != nil || settingAliases.contains(key)
    }

    private func isMapped(_ key: String) -> Bool {
        switch self {
        case .book:
            return Worldbook.CodingKeys(rawValue: key) != nil || Self.isSetting(key) ||
                key == "title" || key == "desc" || key == "position"
        case .entry:
            return WorldbookEntry.CodingKeys(rawValue: key) != nil || Self.entryAliases.contains(key) ||
                key == WorldbookMetadataKey.etosSecondaryKeysEnabled || key == WorldbookMetadataKey.promptTemplateActivated
        }
    }
}
