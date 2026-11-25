import Foundation

extension ProviderResponseFieldEditorModel {
    func pageID(_ apiFormat: String) -> GuidePageID {
        GuidePageID(rawValue: "provider-response-fields-\(providerID)-\(apiFormat)")
    }

    func detailPageID(_ kind: ProviderResponseFieldKind, apiFormat: String) -> GuidePageID {
        GuidePageID(rawValue: "provider-response-field-\(providerID)-\(apiFormat)-\(kind.rawValue)")
    }

    func snapshot(_ apiFormat: String) -> GuidePageSnapshot {
        var builtIn: [String: JSONValue] = [:]
        var fields: [String: GuideSnapshotField] = [:]
        for kind in ProviderResponseFieldKind.allCases {
            fields[kind.rawValue] = GuideSnapshotField(
                label: kind.title,
                value: .array((entries[kind] ?? []).map { .string($0.path) })
            )
            builtIn[kind.rawValue] = .array(
                ProviderResponseFieldMappings.builtInPaths(for: kind, apiFormat: apiFormat).map(JSONValue.string)
            )
        }
        fields["built_in_fields"] = GuideSnapshotField(
            label: NSLocalizedString("responseFields.defaults", value: "Built-in fields", comment: ""),
            value: .dictionary(builtIn),
            access: .readOnly
        )
        fields["api_format"] = GuideSnapshotField(
            label: NSLocalizedString("API 格式", value: "API Format", comment: ""),
            value: .string(apiFormat),
            access: .readOnly
        )
        fields["editing_mode"] = GuideSnapshotField(
            label: NSLocalizedString("编辑方式", value: "Editing Mode", comment: ""),
            value: .string("draft_until_save"),
            access: .readOnly
        )
        return GuidePageSnapshot(fields: fields)
    }

    func proposal(
        _ call: InternalToolCall,
        snapshot: GuidePageSnapshot,
        apiFormat: String
    ) throws -> GuideActionProposal {
        guard call.toolName == GuideToolCatalog.updateProviderResponseFieldMappings.name else {
            throw GuideError.unsupportedTool(call.toolName)
        }
        let arguments = try GuideToolArguments.decode(call.arguments)
        let paths = try validated(arguments)
        let changes = ProviderResponseFieldKind.allCases.compactMap { kind -> GuideSettingMutation? in
            guard let paths = paths[kind] else { return nil }
            let new = JSONValue.array(paths.map(JSONValue.string))
            guard let old = snapshot.fields[kind.rawValue]?.value, old != new else { return nil }
            return GuideSettingMutation(path: kind.rawValue, label: kind.title, oldValue: old, newValue: new)
        }
        guard !changes.isEmpty else { throw GuideError.invalidToolArguments }
        return GuideActionProposal(
            pageID: pageID(apiFormat),
            toolCallID: call.id,
            toolName: call.toolName,
            summary: NSLocalizedString(
                "responseFields.proposal",
                value: "Update response field paths in the draft",
                comment: ""
            ),
            mutations: changes,
            arguments: Dictionary(uniqueKeysWithValues: changes.map { ($0.path, $0.newValue) })
        )
    }

    func execute(_ proposal: GuideActionProposal, apiFormat: String) throws -> GuideActionExecution {
        guard proposal.pageID == pageID(apiFormat) else { throw GuideError.pageChanged }
        guard proposal.toolName == GuideToolCatalog.updateProviderResponseFieldMappings.name else {
            throw GuideError.unsupportedTool(proposal.toolName)
        }
        // 只允许本页自己生成的撤销恢复尚未填完的输入行；外部提案始终严格校验。
        let restoring = pendingUndo == proposal
        let paths = try validated(proposal.arguments, restoringDraft: restoring)
        let current = snapshot(apiFormat)
        guard proposal.mutations.allSatisfy({ current.fields[$0.path]?.value == $0.oldValue }) else {
            throw GuideError.pageChanged
        }
        let reversed = proposal.mutations.compactMap { change -> GuideSettingMutation? in
            guard let old = change.oldValue else { return nil }
            return .init(path: change.path, label: change.label, oldValue: change.newValue, newValue: old)
        }
        for (kind, values) in paths { replace(kind, with: values.map(Entry.init)) }
        let undo = GuideActionProposal(
            pageID: proposal.pageID,
            toolCallID: UUID().uuidString,
            toolName: proposal.toolName,
            summary: NSLocalizedString(
                "responseFields.proposal",
                value: "Update response field paths in the draft",
                comment: ""
            ),
            mutations: reversed,
            arguments: Dictionary(uniqueKeysWithValues: reversed.map { ($0.path, $0.newValue) })
        )
        pendingUndo = undo
        return GuideActionExecution(
            message: NSLocalizedString("responseFields.updated", value: "Response field draft updated.", comment: ""),
            undoProposal: undo
        )
    }

    func detailSnapshot(for kind: ProviderResponseFieldKind, apiFormat: String) -> GuidePageSnapshot {
        let currentPaths = (entries[kind] ?? []).map { JSONValue.string($0.path) }
        let builtInPaths = ProviderResponseFieldMappings.builtInPaths(for: kind, apiFormat: apiFormat).map(JSONValue.string)
        return GuidePageSnapshot(fields: [
            kind.rawValue: GuideSnapshotField(label: kind.title, value: .array(currentPaths)),
            "field": GuideSnapshotField(
                label: NSLocalizedString("responseFields.field", value: "Response field", comment: ""),
                value: .string(kind.rawValue),
                access: .readOnly
            ),
            "built_in_fields": GuideSnapshotField(
                label: NSLocalizedString("responseFields.defaults", value: "Built-in fields", comment: ""),
                value: .array(builtInPaths),
                access: .readOnly
            ),
            "api_format": GuideSnapshotField(
                label: NSLocalizedString("API 格式", value: "API Format", comment: ""),
                value: .string(apiFormat),
                access: .readOnly
            ),
            "editing_mode": GuideSnapshotField(
                label: NSLocalizedString("编辑方式", value: "Editing Mode", comment: ""),
                value: .string("draft_until_save"),
                access: .readOnly
            )
        ])
    }

    func detailProposal(
        _ call: InternalToolCall,
        for kind: ProviderResponseFieldKind,
        snapshot: GuidePageSnapshot,
        apiFormat: String
    ) throws -> GuideActionProposal {
        guard call.toolName == GuideToolCatalog.updateProviderResponseFieldMappings.name else {
            throw GuideError.unsupportedTool(call.toolName)
        }
        let arguments = try GuideToolArguments.decode(call.arguments)
        let paths = try validated(arguments)
        // 单字段详情页只允许修改当前聚焦槽位，防止越权改动其他不在屏幕上的槽位。
        guard Set(paths.keys) == [kind], let targetPaths = paths[kind] else {
            throw GuideError.invalidToolArguments
        }
        let newValue = JSONValue.array(targetPaths.map(JSONValue.string))
        guard let oldValue = snapshot.fields[kind.rawValue]?.value, oldValue != newValue else {
            throw GuideError.invalidToolArguments
        }
        let mutation = GuideSettingMutation(path: kind.rawValue, label: kind.title, oldValue: oldValue, newValue: newValue)
        return GuideActionProposal(
            pageID: detailPageID(kind, apiFormat: apiFormat),
            toolCallID: call.id,
            toolName: call.toolName,
            summary: NSLocalizedString(
                "responseFields.proposal",
                value: "Update response field paths in the draft",
                comment: ""
            ),
            mutations: [mutation],
            arguments: [kind.rawValue: newValue]
        )
    }

    func detailExecute(
        _ proposal: GuideActionProposal,
        for kind: ProviderResponseFieldKind,
        apiFormat: String
    ) throws -> GuideActionExecution {
        guard proposal.pageID == detailPageID(kind, apiFormat: apiFormat) else {
            throw GuideError.pageChanged
        }
        guard proposal.toolName == GuideToolCatalog.updateProviderResponseFieldMappings.name else {
            throw GuideError.unsupportedTool(proposal.toolName)
        }
        let restoring = pendingUndo == proposal
        let paths = try validated(proposal.arguments, restoringDraft: restoring)
        guard Set(paths.keys) == [kind], let values = paths[kind] else {
            throw GuideError.invalidToolArguments
        }
        let current = detailSnapshot(for: kind, apiFormat: apiFormat)
        guard proposal.mutations.allSatisfy({ current.fields[$0.path]?.value == $0.oldValue }) else {
            throw GuideError.pageChanged
        }
        let reversed = proposal.mutations.compactMap { change -> GuideSettingMutation? in
            guard let old = change.oldValue else { return nil }
            return GuideSettingMutation(path: change.path, label: change.label, oldValue: change.newValue, newValue: old)
        }
        replace(kind, with: values.map(Entry.init))
        let undo = GuideActionProposal(
            pageID: proposal.pageID,
            toolCallID: UUID().uuidString,
            toolName: proposal.toolName,
            summary: NSLocalizedString(
                "responseFields.proposal",
                value: "Update response field paths in the draft",
                comment: ""
            ),
            mutations: reversed,
            arguments: Dictionary(uniqueKeysWithValues: reversed.map { ($0.path, $0.newValue) })
        )
        pendingUndo = undo
        return GuideActionExecution(
            message: NSLocalizedString("responseFields.updated", value: "Response field draft updated.", comment: ""),
            undoProposal: undo
        )
    }

    private func validated(
        _ arguments: [String: JSONValue],
        restoringDraft: Bool = false
    ) throws -> [ProviderResponseFieldKind: [String]] {
        guard !arguments.isEmpty else { throw GuideError.invalidToolArguments }
        var result: [ProviderResponseFieldKind: [String]] = [:]
        for (key, value) in arguments {
            guard let kind = ProviderResponseFieldKind(rawValue: key), case let .array(items) = value else {
                throw GuideError.invalidToolArguments
            }
            var seen = Set<String>()
            result[kind] = try items.compactMap { item -> String? in
                guard case .string(let raw) = item else { throw GuideError.invalidToolArguments }
                if restoringDraft { return raw }
                guard let path = try? ProviderResponseFieldMappings.normalizePath(raw) else {
                    throw GuideError.invalidToolArguments
                }
                return seen.insert(path).inserted ? path : nil
            }
        }
        return result
    }
}
