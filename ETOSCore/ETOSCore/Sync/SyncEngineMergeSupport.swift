// ============================================================================
// SyncEngineMergeSupport.swift
// ============================================================================
// ETOS LLM Studio
//
// 本文件承载同步深合并所需的通用类型、哈希与合并辅助逻辑。
// ============================================================================

import Foundation

extension SyncEngine {
    enum DeepMergeResult<Value> {
        case unchanged(Value)
        case merged(Value)
        case conflict
    }

    struct ProviderCompactionResult {
        var providers: [Provider]
        var updatedProviders: [Provider]
        var removedProviders: [Provider]

        var changed: Bool {
            !updatedProviders.isEmpty || !removedProviders.isEmpty
        }
    }

    static func makeNewSession(from session: ChatSession) -> ChatSession {
        ChatSession(
            id: UUID(),
            name: session.name,
            topicPrompt: session.topicPrompt,
            enhancedPrompt: session.enhancedPrompt,
            lorebookIDs: session.lorebookIDs,
            tagIDs: session.tagIDs,
            memoryContextIsolationEnabled: session.memoryContextIsolationEnabled,
            toolContextIsolationEnabled: session.toolContextIsolationEnabled,
            globalSystemPromptIsolationEnabled: session.globalSystemPromptIsolationEnabled,
            folderID: session.folderID,
            isTemporary: false
        )
    }

    static func makeForkedSession(
        from session: ChatSession,
        sourcePlatform: String?,
        existingNames: Set<String>
    ) -> ChatSession {
        ChatSession(
            id: UUID(),
            name: makeForkedSessionName(
                for: session,
                sourcePlatform: sourcePlatform,
                existingNames: existingNames
            ),
            topicPrompt: session.topicPrompt,
            enhancedPrompt: session.enhancedPrompt,
            lorebookIDs: session.lorebookIDs,
            tagIDs: session.tagIDs,
            memoryContextIsolationEnabled: session.memoryContextIsolationEnabled,
            toolContextIsolationEnabled: session.toolContextIsolationEnabled,
            globalSystemPromptIsolationEnabled: session.globalSystemPromptIsolationEnabled,
            folderID: session.folderID,
            isTemporary: false
        )
    }

    static func makeForkedSessionName(
        for session: ChatSession,
        sourcePlatform: String?,
        existingNames: Set<String>
    ) -> String {
        let baseName = session.baseNameWithoutSyncSuffix.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedBaseName = baseName.isEmpty ? session.name : baseName
        let platform = normalizedSessionForkPlatform(sourcePlatform)
            ?? inferredSessionForkPlatform(from: session.name)
        let firstName = String(
            format: NSLocalizedString("%@ [%@ 分支]", comment: "Cross-platform sync conflict session name"),
            resolvedBaseName,
            platform
        )
        guard existingNames.contains(firstName) else { return firstName }

        var index = 2
        while true {
            let candidate = "\(firstName) \(index)"
            if !existingNames.contains(candidate) {
                return candidate
            }
            index += 1
        }
    }

    static func normalizedSessionForkPlatform(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        let lowercased = trimmed.lowercased()
        if lowercased.contains("watchos") || lowercased.contains("watch") {
            return "watchOS"
        }
        if lowercased.contains("ios") || lowercased.contains("iphone") || lowercased.contains("ipad") {
            return "iOS"
        }
        return trimmed
    }

    static func inferredSessionForkPlatform(from name: String) -> String {
        let lowercased = name.lowercased()
        if lowercased.contains("watchos") || lowercased.contains("watch") {
            return "watchOS"
        }
        if lowercased.contains("ios") || lowercased.contains("iphone") || lowercased.contains("ipad") {
            return "iOS"
        }

        return currentPlatformName
    }

    static func cloneMessagesForFork(_ messages: [ChatMessage]) -> [ChatMessage] {
        var idMapping: [UUID: UUID] = [:]
        idMapping.reserveCapacity(messages.count)
        for message in messages {
            idMapping[message.id] = UUID()
        }

        return messages.map { message in
            var cloned = message
            cloned.id = idMapping[message.id] ?? UUID()
            if let responseGroupID = message.responseGroupID {
                cloned.responseGroupID = idMapping[responseGroupID] ?? responseGroupID
            }
            if let selectedResponseAttemptID = message.selectedResponseAttemptID {
                cloned.selectedResponseAttemptID = idMapping[selectedResponseAttemptID] ?? selectedResponseAttemptID
            }
            cloneForkAttachments(in: &cloned)
            return cloned
        }
    }

    static func cloneForkAttachments(in message: inout ChatMessage) {
        if let originalFileName = message.audioFileName,
           let audioData = Persistence.loadAudio(fileName: originalFileName) {
            let ext = (originalFileName as NSString).pathExtension
            let newFileName = ext.isEmpty ? UUID().uuidString : "\(UUID().uuidString).\(ext)"
            if Persistence.saveAudio(audioData, fileName: newFileName) != nil {
                message.audioFileName = newFileName
            }
        }

        if let originalImageFileNames = message.imageFileNames, !originalImageFileNames.isEmpty {
            var newImageFileNames: [String] = []
            var copiedImageNamesByOriginal: [String: String] = [:]
            for originalImageFileName in originalImageFileNames {
                guard let imageData = Persistence.loadImage(fileName: originalImageFileName) else {
                    continue
                }
                let ext = (originalImageFileName as NSString).pathExtension
                let newImageFileName = ext.isEmpty ? UUID().uuidString : "\(UUID().uuidString).\(ext)"
                if Persistence.saveImage(imageData, fileName: newImageFileName) != nil {
                    newImageFileNames.append(newImageFileName)
                    copiedImageNamesByOriginal[originalImageFileName] = newImageFileName
                }
            }
            if !newImageFileNames.isEmpty {
                message.imageFileNames = newImageFileNames
                let excludedNames = (message.modelExcludedImageFileNames ?? [])
                    .compactMap { copiedImageNamesByOriginal[$0] }
                message.modelExcludedImageFileNames = excludedNames.isEmpty ? nil : excludedNames
            }
        }

        if let originalFileNames = message.fileFileNames, !originalFileNames.isEmpty {
            var newFileNames: [String] = []
            for originalFileName in originalFileNames {
                guard let fileData = Persistence.loadFile(fileName: originalFileName) else {
                    continue
                }
                let ext = (originalFileName as NSString).pathExtension
                let newFileName = ext.isEmpty ? UUID().uuidString : "\(UUID().uuidString).\(ext)"
                if Persistence.saveFile(fileData, fileName: newFileName) != nil {
                    newFileNames.append(newFileName)
                }
            }
            if !newFileNames.isEmpty {
                message.fileFileNames = newFileNames
            }
        }
    }

    static func computeSessionContentHash(session: ChatSession, messages: [ChatMessage]) -> String {
        var hasher = Hasher()
        hasher.combine(session.baseNameWithoutSyncSuffix)
        hasher.combine(session.topicPrompt ?? "")
        hasher.combine(session.enhancedPrompt ?? "")
        hasher.combine(session.folderID?.uuidString ?? "")
        hasher.combine(session.memoryContextIsolationEnabled)
        hasher.combine(session.toolContextIsolationEnabled)
        hasher.combine(session.globalSystemPromptIsolationEnabled)
        for worldbookID in session.lorebookIDs.sorted(by: { $0.uuidString < $1.uuidString }) {
            hasher.combine(worldbookID.uuidString)
        }
        for tagID in session.tagIDs.sorted(by: { $0.uuidString < $1.uuidString }) {
            hasher.combine(tagID.uuidString)
        }
        for message in messages {
            hasher.combine(messageSyncSignature(message))
        }
        return String(hasher.finalize())
    }

    static func computeProviderContentHash(_ provider: Provider) -> String {
        var hasher = Hasher()
        let canonicalAPIFormat = canonicalProviderAPIFormat(provider.apiFormat)
        hasher.combine(provider.baseNameWithoutSyncSuffix.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        hasher.combine(normalizeProviderBaseURL(provider.baseURL, apiFormat: canonicalAPIFormat))
        hasher.combine(provider.normalizedChatEndpointPath)
        hasher.combine(canonicalAPIFormat)
        hasher.combine(provider.multiKeyEnabled)
        hasher.combine(provider.maximumKeyRetries)
        if let query = provider.balanceQuery { hasher.combine(query) }
        if !provider.responseFieldMappings.isEmpty { hasher.combine(provider.responseFieldMappings) }
        for (key, note) in provider.apiKeyNotes.sorted(by: { $0.key < $1.key }) {
            hasher.combine(key)
            hasher.combine(note)
        }
        for (key, value) in provider.headerOverrides.sorted(by: { $0.key < $1.key }) {
            hasher.combine(key)
            hasher.combine(value)
        }
        if let proxy = provider.proxyConfiguration {
            hasher.combine(proxy.isEnabled)
            hasher.combine(proxy.type.rawValue)
            hasher.combine(proxy.host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
            hasher.combine(proxy.port)
            hasher.combine(proxy.username.trimmingCharacters(in: .whitespacesAndNewlines))
            hasher.combine(proxy.password)
        } else {
            hasher.combine("proxy:nil")
        }
        for model in provider.models.sorted(by: { normalizedModelIdentity($0) < normalizedModelIdentity($1) }) {
            hasher.combine(model.modelName)
            hasher.combine(model.displayName)
            hasher.combine(Model.normalizedPickerGroupName(model.pickerGroupName) ?? "")
            hasher.combine(Model.normalizedAPIFormatOverride(model.apiFormatOverride) ?? "")
            hasher.combine(model.isActivated)
            hasher.combine(model.kind.rawValue)
            for modality in model.inputModalities.sorted(by: { $0.rawValue < $1.rawValue }) {
                hasher.combine("input:\(modality.rawValue)")
            }
            for modality in model.outputModalities.sorted(by: { $0.rawValue < $1.rawValue }) {
                hasher.combine("output:\(modality.rawValue)")
            }
            hasher.combine(model.requestBodyOverrideMode.rawValue)
            hasher.combine(model.rawRequestBodyJSON ?? "")
            for control in model.requestBodyControls.sorted(by: { $0.id < $1.id }) {
                hasher.combine(control.id)
                hasher.combine(control.title)
                hasher.combine(control.kind.rawValue)
                hasher.combine(control.isEnabled)
                hasher.combine(control.defaultIsActive)
                hasher.combine(control.defaultOptionID ?? "")
                for (key, value) in control.payload.sorted(by: { $0.key < $1.key }) {
                    hasher.combine("control-payload:\(key)")
                    hasher.combine(value.prettyPrintedCompact())
                }
                for option in control.options.sorted(by: { $0.id < $1.id }) {
                    hasher.combine(option.id)
                    hasher.combine(option.title)
                    for (key, value) in option.payload.sorted(by: { $0.key < $1.key }) {
                        hasher.combine("option-payload:\(key)")
                        hasher.combine(value.prettyPrintedCompact())
                    }
                }
            }
            for capability in model.capabilities.sorted(by: { $0.rawValue < $1.rawValue }) {
                hasher.combine(capability.rawValue)
            }
            for (key, value) in model.overrideParameters.sorted(by: { $0.key < $1.key }) {
                hasher.combine(key)
                hasher.combine(value.prettyPrintedCompact())
            }
            combineModelPricing(model.pricing, into: &hasher)
        }
        return String(hasher.finalize())
    }

    static func combineModelPricing(_ pricing: ModelPricing?, into hasher: inout Hasher) {
        guard let pricing = pricing?.normalized, !pricing.isEffectivelyEmpty else {
            hasher.combine("pricing:nil")
            return
        }
        hasher.combine(pricing.inputPerMillionTokens ?? -1)
        hasher.combine(pricing.outputPerMillionTokens ?? -1)
        hasher.combine(pricing.cacheWritePerMillionTokens ?? -1)
        hasher.combine(pricing.cacheWriteOneHourPerMillionTokens ?? -1)
        hasher.combine(pricing.cacheReadPerMillionTokens ?? -1)
        hasher.combine(pricing.billingMode.rawValue)
        hasher.combine(pricing.perRequestPrice ?? -1)
        hasher.combine(pricing.timeOverridesEnabled)
        for tier in pricing.tiers {
            hasher.combine(tier.id.uuidString)
            hasher.combine(tier.minimumTokens)
            hasher.combine(tier.inputPerMillionTokens ?? -1)
            hasher.combine(tier.outputPerMillionTokens ?? -1)
            hasher.combine(tier.cacheWritePerMillionTokens ?? -1)
            hasher.combine(tier.cacheWriteOneHourPerMillionTokens ?? -1)
            hasher.combine(tier.cacheReadPerMillionTokens ?? -1)
        }
        for timeOverride in pricing.timeOverrides {
            hasher.combine(timeOverride.id.uuidString)
            hasher.combine(timeOverride.startMinuteOfDay)
            hasher.combine(timeOverride.endMinuteOfDay)
            for weekday in timeOverride.weekdays.sorted(by: { $0.rawValue < $1.rawValue }) {
                hasher.combine(weekday.rawValue)
            }
            hasher.combine(timeOverride.inputPerMillionTokens ?? -1)
            hasher.combine(timeOverride.outputPerMillionTokens ?? -1)
            hasher.combine(timeOverride.cacheWritePerMillionTokens ?? -1)
            hasher.combine(timeOverride.cacheWriteOneHourPerMillionTokens ?? -1)
            hasher.combine(timeOverride.cacheReadPerMillionTokens ?? -1)
        }
    }

    static func computeMCPServerContentHash(_ server: MCPServerConfiguration) -> String {
        var hasher = Hasher()
        hasher.combine(server.baseNameWithoutSyncSuffix)
        hasher.combine(server.notes ?? "")
        hasher.combine(server.isSelectedForChat)
        for toolId in Set(server.disabledToolIds).sorted() {
            hasher.combine(toolId)
        }
        for (toolId, policy) in server.toolApprovalPolicies.sorted(by: { $0.key < $1.key }) {
            hasher.combine(toolId)
            hasher.combine(policy.rawValue)
        }
        switch server.transport {
        case .http(let endpoint, let apiKey, let headers):
            hasher.combine("http")
            hasher.combine(endpoint.absoluteString)
            hasher.combine(apiKey ?? "")
            for (key, value) in headers.sorted(by: { $0.key < $1.key }) {
                hasher.combine(key)
                hasher.combine(value)
            }
        case .httpSSE(let messageEndpoint, let sseEndpoint, let apiKey, let headers):
            hasher.combine("httpSSE")
            hasher.combine(messageEndpoint.absoluteString)
            hasher.combine(sseEndpoint.absoluteString)
            hasher.combine(apiKey ?? "")
            for (key, value) in headers.sorted(by: { $0.key < $1.key }) {
                hasher.combine(key)
                hasher.combine(value)
            }
        case .localStdio(let configuration):
            hasher.combine("localStdio")
            hasher.combine(configuration)
        case .builtInSearch:
            hasher.combine("builtInSearch")
            hasher.combine(MCPBuiltInSearchServer.endpoint)
        case .builtInAppTool(let category):
            hasher.combine("builtInAppTool")
            hasher.combine(category.rawValue)
            hasher.combine(MCPBuiltInAppToolServer.endpoint(for: category))
        case .builtInPersonalData:
            hasher.combine("builtInPersonalData")
            hasher.combine(MCPBuiltInPersonalDataServer.endpoint)
        case .oauth(let endpoint, let tokenEndpoint, let clientID, _, let scope, let grantType, let authorizationCode, let redirectURI, let codeVerifier):
            hasher.combine("oauth")
            hasher.combine(endpoint.absoluteString)
            hasher.combine(tokenEndpoint.absoluteString)
            hasher.combine(clientID)
            hasher.combine(scope ?? "")
            hasher.combine(grantType.rawValue)
            hasher.combine(authorizationCode ?? "")
            hasher.combine(redirectURI ?? "")
            hasher.combine(codeVerifier ?? "")
        }
        return String(hasher.finalize())
    }

    private static func messageSyncSignature(_ message: ChatMessage) -> Int {
        var hasher = Hasher()
        hasher.combine(message.role.rawValue)
        for version in message.getAllVersions() {
            hasher.combine(version)
        }
        hasher.combine(message.getCurrentVersionIndex())
        hasher.combine(message.reasoningContent ?? "")
        for toolCall in message.toolCalls ?? [] {
            hasher.combine(toolCall.id)
            hasher.combine(toolCall.toolName)
            hasher.combine(toolCall.arguments)
            hasher.combine(toolCall.result ?? "")
            hasher.combine(toolCall.resultDisposition?.rawValue ?? "")
            for (key, value) in (toolCall.providerSpecificFields ?? [:]).sorted(by: { $0.key < $1.key }) {
                hasher.combine(key)
                hasher.combine(value.prettyPrintedCompact())
            }
        }
        hasher.combine(message.toolCallsPlacement?.rawValue ?? "")
        if let audioFileName = normalizedAttachmentFileName(message.audioFileName) {
            let audioFingerprint = attachmentReferenceFingerprint(
                for: audioFileName,
                type: "audio",
                loader: { Persistence.loadAudio(fileName: $0) }
            )
            hasher.combine(audioFingerprint)
        }
        for imageFingerprint in attachmentReferenceFingerprints(
            for: message.imageFileNames,
            type: "image",
            loader: { Persistence.loadImage(fileName: $0) }
        ) {
            hasher.combine(imageFingerprint)
        }
        hasher.combine(message.requestedAt?.timeIntervalSince1970 ?? -1)
        hasher.combine(message.fullErrorContent ?? "")
        hasher.combine(message.tokenUsage?.promptTokens ?? -1)
        hasher.combine(message.tokenUsage?.completionTokens ?? -1)
        hasher.combine(message.tokenUsage?.totalTokens ?? -1)
        hasher.combine(message.tokenUsage?.thinkingTokens ?? -1)
        hasher.combine(message.tokenUsage?.cacheWriteTokens ?? -1)
        hasher.combine(message.tokenUsage?.cacheWriteFiveMinuteTokens ?? -1)
        hasher.combine(message.tokenUsage?.cacheWriteOneHourTokens ?? -1)
        hasher.combine(message.tokenUsage?.uncachedInputTokens ?? -1)
        hasher.combine(message.tokenUsage?.cacheReadTokens ?? -1)
        hasher.combine(message.modelReference?.providerName ?? "")
        hasher.combine(message.modelReference?.modelName ?? "")
        hasher.combine(message.modelReference?.modelDisplayName ?? "")
        hasher.combine(message.costEstimate?.totalCost ?? -1)
        hasher.combine(message.costEstimate?.tierBasisTokens ?? -1)
        hasher.combine(message.costEstimate?.tierMinimumTokens ?? -1)
        hasher.combine(message.costEstimate?.timeOverrideID?.uuidString ?? "")
        hasher.combine(message.costEstimate?.timeOverrideStartMinuteOfDay ?? -1)
        hasher.combine(message.costEstimate?.timeOverrideEndMinuteOfDay ?? -1)
        hasher.combine(message.costEstimate?.isEstimatedFromCurrentPricing ?? false)
        for component in message.costEstimate?.components ?? [] {
            hasher.combine(component.kind.rawValue)
            hasher.combine(component.tokens)
            hasher.combine(component.pricePerMillionTokens)
            hasher.combine(component.subtotal)
        }
        hasher.combine(message.responseMetrics?.schemaVersion ?? 0)
        hasher.combine(message.responseMetrics?.requestStartedAt?.timeIntervalSince1970 ?? -1)
        hasher.combine(message.responseMetrics?.responseCompletedAt?.timeIntervalSince1970 ?? -1)
        hasher.combine(message.responseMetrics?.totalResponseDuration ?? -1)
        hasher.combine(message.responseMetrics?.timeToFirstToken ?? -1)
        hasher.combine(message.responseMetrics?.reasoningStartedAt?.timeIntervalSince1970 ?? -1)
        hasher.combine(message.responseMetrics?.reasoningCompletedAt?.timeIntervalSince1970 ?? -1)
        hasher.combine(message.responseMetrics?.completionTokensForSpeed ?? -1)
        hasher.combine(message.responseMetrics?.tokenPerSecond ?? -1)
        hasher.combine(message.responseMetrics?.isTokenPerSecondEstimated ?? false)
        hasher.combine(message.responseMetrics?.reasoningSummary ?? "")
        return hasher.finalize()
    }

    static func attachmentReferenceFingerprint(
        for fileName: String,
        type: String,
        loader: (String) -> Data?
    ) -> String {
        if let data = loader(fileName) {
            return "\(type):\(data.sha256Hex)"
        }
        return "\(type):name:\(fileName)"
    }

    static func attachmentReferenceFingerprints(
        for fileNames: [String]?,
        type: String,
        loader: (String) -> Data?
    ) -> [String] {
        guard let fileNames else { return [] }
        return fileNames.compactMap { fileName in
            guard let normalizedFileName = normalizedAttachmentFileName(fileName) else {
                return nil
            }
            return attachmentReferenceFingerprint(
                for: normalizedFileName,
                type: type,
                loader: loader
            )
        }
    }

    static func mergeAttachmentReference(
        _ local: String?,
        _ incoming: String?,
        type: String,
        loader: (String) -> Data?
    ) -> (value: String?, changed: Bool)? {
        let normalizedLocal = normalizedAttachmentFileName(local)
        let normalizedIncoming = normalizedAttachmentFileName(incoming)

        switch (normalizedLocal, normalizedIncoming) {
        case (nil, nil):
            return (nil, false)
        case let (lhs?, nil):
            return (lhs, false)
        case let (nil, rhs?):
            return (rhs, true)
        case let (lhs?, rhs?):
            if lhs == rhs {
                return (lhs, false)
            }
            if attachmentReferenceFingerprint(for: lhs, type: type, loader: loader)
                == attachmentReferenceFingerprint(for: rhs, type: type, loader: loader) {
                return (lhs, false)
            }
            return nil
        }
    }

    static func mergeAttachmentReferences(
        _ local: [String]?,
        _ incoming: [String]?,
        type: String,
        loader: (String) -> Data?
    ) -> (value: [String]?, changed: Bool)? {
        switch (local, incoming) {
        case (nil, nil):
            return (nil, false)
        case let (lhs?, nil):
            return (lhs, false)
        case let (nil, rhs?):
            return (rhs, true)
        case let (lhs?, rhs?):
            var merged = lhs
            var mergedFingerprints = Set<String>(
                lhs.compactMap { fileName -> String? in
                    guard let normalizedFileName = normalizedAttachmentFileName(fileName) else {
                        return nil
                    }
                    return attachmentReferenceFingerprint(
                        for: normalizedFileName,
                        type: type,
                        loader: loader
                    )
                }
            )
            var changed = false

            for fileName in rhs {
                guard let normalizedFileName = normalizedAttachmentFileName(fileName) else {
                    continue
                }
                let fingerprint = attachmentReferenceFingerprint(
                    for: normalizedFileName,
                    type: type,
                    loader: loader
                )
                if mergedFingerprints.insert(fingerprint).inserted {
                    merged.append(fileName)
                    changed = true
                }
            }

            return (merged, changed)
        }
    }

    static func mergeUnsyncedFileReferences(
        _ local: [String]?,
        _ incoming: [String]?
    ) -> (value: [String]?, changed: Bool) {
        switch (local, incoming) {
        case (nil, nil):
            return (nil, false)
        case let (lhs?, nil):
            return (lhs, false)
        case (nil, _?):
            return (nil, false)
        case let (lhs?, rhs?):
            return (lhs, lhs.isEmpty && !rhs.isEmpty)
        }
    }

    static func normalizedAttachmentFileName(_ value: String?) -> String? {
        guard let value,
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return value
    }

    static func providerMergeIdentity(_ provider: Provider) -> String {
        let canonicalAPIFormat = canonicalProviderAPIFormat(provider.apiFormat)
        return [
            provider.baseNameWithoutSyncSuffix.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            normalizeProviderBaseURL(provider.baseURL, apiFormat: canonicalAPIFormat),
            canonicalAPIFormat
        ].joined(separator: "\u{1F}")
    }

    static func normalizeAPIFormatToken(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func canonicalProviderAPIFormat(_ value: String) -> String {
        let normalized = normalizeAPIFormatToken(value)
        if normalized == "gemini-interactions" { return normalized }
        if normalized == "openai-responses"
            || normalized == "openai-response"
            || normalized.contains("responses") {
            return "openai-responses"
        }
        if normalized.contains("anthropic") || normalized.contains("claude") {
            return "anthropic"
        }
        if normalized.contains("gemini") || normalized.contains("google") || normalized.contains("vertex") {
            return "gemini"
        }
        return "openai-compatible"
    }

    static func normalizeProviderBaseURL(_ value: String, apiFormat: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        var normalized = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !normalized.isEmpty else { return normalized }

        let lower = normalized.lowercased()
        let hasVersion = lower.contains("/v1") || lower.contains("/v1beta") || lower.contains("/v2")
        if !hasVersion {
            switch canonicalProviderAPIFormat(apiFormat) {
            case "anthropic":
                normalized += "/v1"
            case "gemini":
                normalized += "/v1beta"
            default:
                normalized += "/v1"
            }
        }

        return normalized.lowercased()
    }

    static func normalizedModelIdentity(_ model: Model) -> String {
        model.modelName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func normalizeOptionalJSONString(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    static func mergeProviderAPIKeys(_ local: [String], _ incoming: [String]) -> [String] {
        ProviderCredentialStore.normalizeAPIKeys(local + incoming)
    }

    static func mergeOrderedUUIDs(_ local: [UUID], _ incoming: [UUID]) -> [UUID] {
        var merged = local
        var seen = Set(local)
        for value in incoming where seen.insert(value).inserted {
            merged.append(value)
        }
        return merged
    }

    static func mergeOrderedStrings(_ local: [String]?, _ incoming: [String]?) -> [String]? {
        switch (local, incoming) {
        case (nil, nil):
            return nil
        case let (lhs?, nil):
            return lhs
        case let (nil, rhs?):
            return rhs
        case let (lhs?, rhs?):
            var merged = lhs
            var seen = Set(lhs)
            for value in rhs where seen.insert(value).inserted {
                merged.append(value)
            }
            return merged
        }
    }

    static func mergeToolCalls(
        _ local: [InternalToolCall]?,
        _ incoming: [InternalToolCall]?
    ) -> (value: [InternalToolCall]?, changed: Bool)? {
        switch (local, incoming) {
        case (nil, nil):
            return (nil, false)
        case let (lhs?, nil):
            return (lhs, false)
        case let (nil, rhs?):
            return (rhs, true)
        case let (lhs?, rhs?):
            // 调用参数、结果和终态会分次落库；同一调用的进度变化不代表会话分叉。
            // 只合并共同前缀中的同一调用，真正不同的调用或执行结果仍保留冲突。
            var merged = lhs
            for index in 0..<min(lhs.count, rhs.count) {
                let localCall = lhs[index]
                let incomingCall = rhs[index]
                guard localCall.id == incomingCall.id,
                      localCall.toolName == incomingCall.toolName,
                      stringsAreCompatible(localCall.arguments, incomingCall.arguments),
                      let result = mergeOptionalScalarField(localCall.result, incomingCall.result),
                      let disposition = mergeOptionalScalarField(
                          localCall.resultDisposition,
                          incomingCall.resultDisposition
                      ) else {
                    return nil
                }

                var providerFields = localCall.providerSpecificFields ?? [:]
                for (key, value) in incomingCall.providerSpecificFields ?? [:] {
                    if let existing = providerFields[key], existing != value {
                        return nil
                    }
                    providerFields[key] = value
                }
                merged[index] = InternalToolCall(
                    id: localCall.id,
                    toolName: localCall.toolName,
                    arguments: preferLongerString(localCall.arguments, incomingCall.arguments),
                    result: result.value,
                    resultDisposition: disposition.value,
                    providerSpecificFields: providerFields.isEmpty ? nil : providerFields
                )
            }
            if rhs.count > lhs.count {
                merged.append(contentsOf: rhs.dropFirst(lhs.count))
            }
            return (merged, merged != lhs)
        }
    }

    static func mergeOptionalScalarField<Value: Equatable>(
        _ local: Value?,
        _ incoming: Value?
    ) -> (value: Value?, changed: Bool)? {
        switch (local, incoming) {
        case (nil, nil):
            return (nil, false)
        case let (lhs?, nil):
            return (lhs, false)
        case let (nil, rhs?):
            return (rhs, true)
        case let (lhs?, rhs?):
            return lhs == rhs ? (lhs, false) : nil
        }
    }

    static func mergeOptionalStringField(
        _ local: String?,
        _ incoming: String?,
        allowPrefixExtension: Bool
    ) -> (value: String?, changed: Bool)? {
        let normalizedLocal = normalizeOptionalString(local)
        let normalizedIncoming = normalizeOptionalString(incoming)

        switch (normalizedLocal, normalizedIncoming) {
        case (nil, nil):
            return (nil, false)
        case let (lhs?, nil):
            return (lhs, false)
        case let (nil, rhs?):
            return (rhs, true)
        case let (lhs?, rhs?):
            if lhs == rhs {
                return (lhs, false)
            }
            if allowPrefixExtension, stringsAreCompatible(lhs, rhs) {
                let preferred = preferLongerString(lhs, rhs)
                return (preferred, preferred != lhs)
            }
            return nil
        }
    }

    static func normalizeOptionalString(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    static func stringsAreCompatible(_ lhs: String, _ rhs: String) -> Bool {
        lhs == rhs || lhs.hasPrefix(rhs) || rhs.hasPrefix(lhs)
    }

    static func preferLongerString(_ lhs: String, _ rhs: String) -> String {
        rhs.count > lhs.count ? rhs : lhs
    }

    static func mergeTokenUsage(
        _ local: MessageTokenUsage?,
        _ incoming: MessageTokenUsage?
    ) -> MessageTokenUsage? {
        switch (local, incoming) {
        case (nil, nil):
            return nil
        case let (lhs?, nil):
            return lhs
        case let (nil, rhs?):
            return rhs
        case let (lhs?, rhs?):
            return MessageTokenUsage(
                promptTokens: maxOptional(lhs.promptTokens, rhs.promptTokens),
                completionTokens: maxOptional(lhs.completionTokens, rhs.completionTokens),
                totalTokens: maxOptional(lhs.totalTokens, rhs.totalTokens),
                thinkingTokens: maxOptional(lhs.thinkingTokens, rhs.thinkingTokens),
                cacheWriteTokens: maxOptional(lhs.cacheWriteTokens, rhs.cacheWriteTokens),
                cacheWriteFiveMinuteTokens: maxOptional(lhs.cacheWriteFiveMinuteTokens, rhs.cacheWriteFiveMinuteTokens),
                cacheWriteOneHourTokens: maxOptional(lhs.cacheWriteOneHourTokens, rhs.cacheWriteOneHourTokens),
                cacheReadTokens: maxOptional(lhs.cacheReadTokens, rhs.cacheReadTokens),
                uncachedInputTokens: maxOptional(lhs.uncachedInputTokens, rhs.uncachedInputTokens)
            )
        }
    }

    static func mergeResponseMetrics(
        _ local: MessageResponseMetrics?,
        _ incoming: MessageResponseMetrics?
    ) -> MessageResponseMetrics? {
        switch (local, incoming) {
        case (nil, nil):
            return nil
        case let (lhs?, nil):
            return lhs
        case let (nil, rhs?):
            return rhs
        case let (lhs?, rhs?):
            let speedSamples = lhs.speedSamples ?? rhs.speedSamples
            let mergedReasoningSummary = mergeOptionalStringField(
                lhs.reasoningSummary,
                rhs.reasoningSummary,
                allowPrefixExtension: true
            )?.value
            return MessageResponseMetrics(
                schemaVersion: max(lhs.schemaVersion, rhs.schemaVersion),
                requestStartedAt: minOptional(lhs.requestStartedAt, rhs.requestStartedAt),
                responseCompletedAt: maxOptional(lhs.responseCompletedAt, rhs.responseCompletedAt),
                totalResponseDuration: maxOptional(lhs.totalResponseDuration, rhs.totalResponseDuration),
                timeToFirstToken: minOptional(lhs.timeToFirstToken, rhs.timeToFirstToken),
                reasoningStartedAt: minOptional(lhs.reasoningStartedAt, rhs.reasoningStartedAt),
                reasoningCompletedAt: maxOptional(lhs.reasoningCompletedAt, rhs.reasoningCompletedAt),
                completionTokensForSpeed: maxOptional(lhs.completionTokensForSpeed, rhs.completionTokensForSpeed),
                tokenPerSecond: maxOptional(lhs.tokenPerSecond, rhs.tokenPerSecond),
                isTokenPerSecondEstimated: lhs.isTokenPerSecondEstimated && rhs.isTokenPerSecondEstimated,
                reasoningSummary: mergedReasoningSummary,
                speedSamples: speedSamples
            )
        }
    }

    static func maxOptional<Value: Comparable>(_ lhs: Value?, _ rhs: Value?) -> Value? {
        switch (lhs, rhs) {
        case (nil, nil):
            return nil
        case let (value?, nil), let (nil, value?):
            return value
        case let (lhs?, rhs?):
            return max(lhs, rhs)
        }
    }

    static func minOptional<Value: Comparable>(_ lhs: Value?, _ rhs: Value?) -> Value? {
        switch (lhs, rhs) {
        case (nil, nil):
            return nil
        case let (value?, nil), let (nil, value?):
            return value
        case let (lhs?, rhs?):
            return min(lhs, rhs)
        }
    }
}
