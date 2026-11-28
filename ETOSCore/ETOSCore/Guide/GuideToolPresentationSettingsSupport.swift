import Foundation

public enum GuideToolPresentationSettingsSupport {
    @MainActor public static func settings(store: AppConfigStore) -> [GuidePageSetting] {
        [
            .string("presentation_mode", label: NSLocalizedString("Tool presentation", comment: "工具向导字段"),
                    allowedValues: ToolPresentationMode.allCases.map(\.rawValue), get: { store.toolPresentationMode.rawValue },
                    set: { if let mode = ToolPresentationMode(rawValue: $0) { store.toolPresentationMode = mode } }),
            .integer("auto_threshold", label: NSLocalizedString("Automatic threshold", comment: "工具向导字段"),
                     range: 1...64, get: { store.toolPresentationAutoThreshold }, set: { store.toolPresentationAutoThreshold = $0 }),
            .string("deferred_transport", label: NSLocalizedString("On-demand transport", comment: "工具向导字段"),
                    allowedValues: ToolDeferredDeliveryTransport.allCases.map(\.rawValue), get: { store.toolDeferredDeliveryTransport.rawValue },
                    set: { if let transport = ToolDeferredDeliveryTransport(rawValue: $0) { store.toolDeferredDeliveryTransport = transport } }),
            .bool("schema_compaction_enabled", label: NSLocalizedString("Compact large schemas", comment: "工具向导字段"),
                  get: { store.toolSchemaCompactionEnabled }, set: { store.toolSchemaCompactionEnabled = $0 }),
            .integer("schema_compaction_max_bytes", label: NSLocalizedString("Schema size threshold (bytes)", comment: "工具向导字段"),
                     range: 1024...65536, get: { store.toolSchemaCompactionMaxBytes }, set: { store.toolSchemaCompactionMaxBytes = $0 })
        ]
    }

    static var label: String {
        NSLocalizedString("Presentation policy", comment: "工具向导字段")
    }

    static var schema: JSONValue {
        .dictionary([
            "type": .string("string"),
            "enum": .array(ToolPresentationOverridePolicy.allCases.map { .string($0.rawValue) }),
            "description": .string(label)
        ])
    }

    static func policy(_ arguments: [String: JSONValue], current: ToolPresentationOverridePolicy) throws -> ToolPresentationOverridePolicy {
        guard let raw = try GuideToolArguments.optionalString("presentation_policy", in: arguments) else { return current }
        guard let policy = ToolPresentationOverridePolicy(rawValue: raw) else { throw GuideError.invalidToolArguments }
        return policy
    }

    static func field(_ policy: ToolPresentationOverridePolicy) -> GuideSnapshotField {
        GuideSnapshotField(label: label, value: .string(policy.rawValue))
    }

    static func mutation(from old: ToolPresentationOverridePolicy, to new: ToolPresentationOverridePolicy) -> GuideSettingMutation? {
        guard old != new else { return nil }
        return GuideSettingMutation(path: "presentation_policy", label: label, oldValue: .string(old.rawValue), newValue: .string(new.rawValue))
    }
}
