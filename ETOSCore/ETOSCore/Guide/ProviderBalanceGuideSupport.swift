import Foundation

enum BalanceGuideField: String, CaseIterable {
    case enabled = "is_enabled", method = "http_method", url = "url_template"
    case auth = "inherits_provider_auth", credential = "custom_credential", headers, body = "request_body"
    case balance = "balance_field_path", deducted = "deducted_field_path", divisor = "unit_divisor"
    case currency = "currency_code", currencyPath = "currency_field_path", automatic = "auto_refresh_after_reply"

    var title: String {
        switch self {
        case .enabled: return NSLocalizedString("Enable balance query", comment: "")
        case .method: return NSLocalizedString("HTTP method", comment: "")
        case .url: return NSLocalizedString("Balance URL", comment: "")
        case .auth: return NSLocalizedString("Use Bearer authentication", comment: "")
        case .credential: return NSLocalizedString("Independent access token", comment: "")
        case .headers: return NSLocalizedString("Custom headers", comment: "")
        case .body: return NSLocalizedString("Request body", comment: "")
        case .balance: return NSLocalizedString("Balance field path", comment: "")
        case .deducted: return NSLocalizedString("Deduction field path", comment: "")
        case .divisor: return NSLocalizedString("Unit divisor", comment: "")
        case .currency: return NSLocalizedString("Currency", comment: "")
        case .currencyPath: return NSLocalizedString("Currency field path", comment: "")
        case .automatic: return NSLocalizedString("Refresh after a reply", comment: "")
        }
    }

    var schema: JSONValue {
        switch self {
        case .enabled, .auth, .automatic: return .dictionary(["type": .string("boolean")])
        case .divisor: return .dictionary(["type": .string("number"), "exclusiveMinimum": .int(0)])
        case .method: return .dictionary(["type": .string("string"), "enum": .array([.string("GET"), .string("POST")])])
        case .headers: return .dictionary(["type": .string("object"), "additionalProperties": .dictionary(["type": .string("string")])])
        default: return .dictionary(["type": .string("string")])
        }
    }

    func apply(_ value: JSONValue, to draft: inout ProviderBalanceDraft) throws {
        switch (self, value) {
        case (.enabled, .bool(let v)): draft.query.isEnabled = v
        case (.auth, .bool(let v)): draft.query.inheritsProviderAuthentication = v
        case (.automatic, .bool(let v)): draft.query.autoRefreshAfterReply = v
        case (.method, .string(let v)):
            guard let method = ProviderBalanceHTTPMethod(rawValue: v) else { throw GuideError.invalidToolArguments }
            draft.query.httpMethod = method
        case (.url, .string(let v)): draft.query.urlTemplate = v
        case (.credential, .string(let v)): draft.query.customCredential = v
        case (.body, .string(let v)): draft.query.requestBody = v
        case (.balance, .string(let v)): draft.query.balanceFieldPath = v
        case (.deducted, .string(let v)): draft.query.deductedFieldPath = v
        case (.divisor, .int(let v)) where v > 0: draft.divisor = String(v)
        case (.divisor, .double(let v)) where v.isFinite && v > 0: draft.divisor = String(v)
        case (.currency, .string(let v)): draft.query.currencyCode = v
        case (.currencyPath, .string(let v)): draft.query.currencyFieldPath = v
        case (.headers, .dictionary(let values)):
            var updated = try draft.parsedHeaders()
            var names = Set<String>()
            for (key, item) in values {
                guard case .string(let text) = item, !key.contains(":"),
                      key.rangeOfCharacter(from: .newlines) == nil, text.rangeOfCharacter(from: .newlines) == nil,
                      names.insert(key.lowercased()).inserted else { throw GuideError.invalidToolArguments }
                if let old = updated.keys.first(where: { $0.caseInsensitiveCompare(key) == .orderedSame }) { updated[old] = nil }
                updated[key] = text
            }
            draft.headerLines = ProviderBalanceDraft.lines(updated)
        default: throw GuideError.invalidToolArguments
        }
    }
}

extension ProviderBalanceEditor {
    func pageID(provider: Provider, visit: UUID) -> GuidePageID {
        GuidePageID(rawValue: "provider-balance-\(provider.id)-\(provider.apiFormat)-\(visit)")
    }

    private func safeAddress(_ address: String, provider: Provider, draft: ProviderBalanceDraft) -> Bool {
        if address.isEmpty { return true }
        let secrets = provider.apiKeys + [draft.query.customCredential] + Array(((try? draft.parsedHeaders()) ?? [:]).values)
        guard !secrets.contains(where: { !$0.isEmpty && address.contains($0) }),
              !address.contains("?"), !address.contains("#"), !address.contains("%"), !address.contains("{{apiKey}}") else { return false }
        let test = address.replacingOccurrences(of: "{{origin}}", with: "https://example.org")
            .replacingOccurrences(of: "{{baseURL}}", with: "https://example.org")
        let absolute = test.hasPrefix("/") && !test.hasPrefix("//") ? "https://example.org" + test : test
        guard GuideProviderAddressDisclosure.readable(absolute) != nil, let parts = URLComponents(string: absolute) else { return false }
        // 长的不透明路径段、查询参数及各类凭据占位符只允许覆盖，常规公开 REST 路径（含连字符或驼峰命名）保持可读。
        return parts.path.split(separator: "/").allSatisfy { part in
            part.count <= 24 && part.allSatisfy { character in
                character.isASCII && (character.isLetter || character.isNumber || character == "_" || character == "-")
            }
        }
    }

    private func field(_ field: BalanceGuideField, draft: ProviderBalanceDraft, provider: Provider) -> GuideSnapshotField {
        let query = draft.query
        let value: JSONValue
        switch field {
        case .enabled: value = .bool(query.isEnabled)
        case .auth: value = .bool(query.inheritsProviderAuthentication)
        case .automatic: value = .bool(query.autoRefreshAfterReply)
        case .method: value = .string(query.httpMethod.rawValue)
        case .balance: value = .string(query.balanceFieldPath)
        case .deducted: value = .string(query.deductedFieldPath)
        case .divisor: value = Double(draft.divisor).flatMap { $0.isFinite ? .double($0) : nil } ?? .null
        case .currency: value = .string(query.currencyCode)
        case .currencyPath: value = .string(query.currencyFieldPath)
        case .url where safeAddress(query.urlTemplate, provider: provider, draft: draft): value = .string(query.urlTemplate)
        case .url, .credential, .body, .headers:
            return GuideSnapshotField(label: field.title, value: .null, access: .writeOnly)
        }
        return GuideSnapshotField(label: field.title, value: value)
    }

    func snapshot(_ provider: Provider) -> GuidePageSnapshot {
        var fields = Dictionary(uniqueKeysWithValues: BalanceGuideField.allCases.map { ($0.rawValue, field($0, draft: draft, provider: provider)) })
        let headerKeys = (try? draft.parsedHeaders().keys.sorted()) ?? []
        fields["custom_header_keys"] = .init(label: BalanceGuideField.headers.title, value: .array(headerKeys.map(JSONValue.string)), access: .readOnly)
        fields["has_custom_credential"] = .init(label: BalanceGuideField.credential.title, value: .bool(!draft.query.customCredential.isEmpty), access: .readOnly)
        fields["has_api_key"] = .init(label: NSLocalizedString("API Key", comment: ""), value: .bool(!provider.apiKeys.isEmpty), access: .readOnly)
        fields["provider_name"] = .init(label: NSLocalizedString("提供商名称", comment: ""), value: .string(provider.name), access: .readOnly)
        fields["base_url"] = safeAddress(provider.baseURL, provider: provider, draft: draft)
            ? GuideProviderAddressDisclosure.field(provider.baseURL, access: .readOnly)
            : .init(label: NSLocalizedString("API 地址", comment: ""), value: .string(GuideSnapshotField.hiddenValue), access: .readOnly)
        fields["editing_mode"] = .init(label: NSLocalizedString("编辑方式", comment: ""), value: .string("draft_until_save"), access: .readOnly)
        fields["revision"] = .init(label: NSLocalizedString("Draft revision", comment: ""), value: .string(revision.uuidString), access: .readOnly)
        return GuidePageSnapshot(fields: fields)
    }

    func proposal(_ call: InternalToolCall, snapshot original: GuidePageSnapshot, provider: Provider, visit: UUID) async throws -> GuideActionProposal {
        guard call.toolName == GuideToolCatalog.proposeProviderBalanceQuery.name else { throw GuideError.unsupportedTool(call.toolName) }
        let raw = call.arguments
        let arguments = try await Task.detached { try GuideToolArguments.decode(raw) }.value
        guard original == snapshot(provider), provider.id == providerID else { throw GuideError.pageChanged }
        var target = draft
        var mutations: [GuideSettingMutation] = []
        for (key, value) in arguments.sorted(by: { $0.key < $1.key }) {
            guard let item = BalanceGuideField(rawValue: key) else { throw GuideError.invalidToolArguments }
            let previous = target
            try item.apply(value, to: &target)
            if previous != target {
                let old = original.fields[key]
                let new = field(item, draft: target, provider: provider)
                mutations.append(.init(path: key, label: item.title, oldValue: old?.value, newValue: new.value,
                                       isSensitive: new.access == .writeOnly))
            }
        }
        guard !mutations.isEmpty else { throw GuideError.invalidToolArguments }
        let query = try target.configuration()
        if query.isEnabled {
            try query.validateExtraction()
            _ = try query.request(baseURL: provider.baseURL, apiKey: "validation")
        }
        let proposal = GuideActionProposal(pageID: pageID(provider: provider, visit: visit), toolCallID: call.id,
                                           toolName: call.toolName, summary: NSLocalizedString("Update balance query draft", comment: ""),
                                           mutations: mutations, arguments: [:])
        pending[proposal.id] = (proposal, target, original)
        return proposal
    }

    func execute(_ proposal: GuideActionProposal, provider: Provider, visit: UUID) throws -> GuideActionExecution {
        guard proposal.pageID == pageID(provider: provider, visit: visit), let change = pending[proposal.id],
              change.proposal == proposal, change.snapshot == snapshot(provider) else { throw GuideError.pageChanged }
        let previous = draft
        draft = change.target
        let restored = proposal.mutations.map {
            GuideSettingMutation(path: $0.path, label: $0.label, oldValue: $0.newValue, newValue: $0.oldValue ?? .null, isSensitive: $0.isSensitive)
        }
        // 撤销票据只引用本页内存中的旧草稿，提案参数和展示摘要均不携带秘密。
        let undo = GuideActionProposal(pageID: proposal.pageID, toolCallID: UUID().uuidString, toolName: proposal.toolName,
                                       summary: NSLocalizedString("Restore balance query draft", comment: ""), mutations: restored, arguments: [:])
        pending[undo.id] = (undo, previous, snapshot(provider))
        return .init(message: NSLocalizedString("Save the provider to apply this draft.", comment: ""), undoProposal: undo)
    }
}
