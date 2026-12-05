// ============================================================================
// MCPManagerSupport.swift
// ============================================================================
// ETOS LLM Studio
//
// 本文件保存 MCP 管理器跨功能复用的状态辅助、名称构造、
// 日志聚合与工具调用支持方法。
// ============================================================================

import Foundation
import GRDB

extension MCPManager {
    func status(for id: UUID) -> MCPServerStatus {
        serverStatuses[id] ?? MCPServerStatus()
    }

    func isMetadataStale(_ cachedAt: Date?) -> Bool {
        guard let cachedAt else { return true }
        return Date().timeIntervalSince(cachedAt) > metadataCacheTTL
    }

    func displayName(for serverID: UUID?) -> String? {
        guard let serverID else { return nil }
        return servers.first(where: { $0.id == serverID })?.displayName
    }

    func displayName(for routed: RoutedTool) -> String {
        "[\(routed.server.displayName)] \(routed.tool.toolId)"
    }

    func updateStatus(for id: UUID, _ update: (inout MCPServerStatus) -> Void) {
        var statuses = serverStatuses
        var status = statuses[id] ?? MCPServerStatus()
        update(&status)
        statuses[id] = status
        serverStatuses = statuses
        rebuildAggregates()
        updateBusyFlag()
    }

    func rebuildAggregates() {
        var toolEntries: [(server: MCPServerConfiguration, tool: MCPToolDescription, fullName: String, legacyShortName: String, toolComponent: String)] = []
        var aggregatedTools: [MCPAvailableTool] = []
        var aggregatedResources: [MCPAvailableResource] = []
        var aggregatedResourceTemplates: [MCPAvailableResourceTemplate] = []
        var aggregatedPrompts: [MCPAvailablePrompt] = []
        var newToolRouting: [String: RoutedTool] = [:]
        var newPromptRouting: [String: RoutedPrompt] = [:]

        for server in servers {
            guard !isAutoConnectSuppressed(server.id) else { continue }
            guard let status = serverStatuses[server.id], status.isSelectedForChat else { continue }
            let hasMetadataCache = !status.tools.isEmpty || !status.resources.isEmpty || !status.resourceTemplates.isEmpty || !status.prompts.isEmpty || !status.roots.isEmpty
            switch status.connectionState {
            case .ready:
                break
            case .idle, .connecting, .reconnecting, .failed:
                guard hasMetadataCache, !isMetadataStale(status.metadataCachedAt) else { continue }
            @unknown default:
                continue
            }

            for tool in status.tools {
                guard isToolAvailableOnCurrentPlatform(tool.toolId, server: server) else { continue }
                guard server.isToolEnabled(tool.toolId) else { continue }
                guard server.approvalPolicy(for: tool.toolId) != .alwaysDeny else { continue }
                let fullName = internalToolName(for: server, tool: tool)
                toolEntries.append((
                    server: server,
                    tool: tool,
                    fullName: fullName,
                    legacyShortName: shortToolName(for: server, tool: tool),
                    toolComponent: Self.toolAliasComponent(tool.toolId)
                ))
            }

            for resource in status.resources {
                let name = internalResourceName(for: server, resource: resource)
                aggregatedResources.append(MCPAvailableResource(server: server, resource: resource, internalName: name))
            }

            for resourceTemplate in status.resourceTemplates {
                let name = internalResourceTemplateName(for: server, resourceTemplate: resourceTemplate)
                aggregatedResourceTemplates.append(
                    MCPAvailableResourceTemplate(
                        server: server,
                        resourceTemplate: resourceTemplate,
                        internalName: name
                    )
                )
            }

            for prompt in status.prompts {
                let name = internalPromptName(for: server, prompt: prompt)
                aggregatedPrompts.append(MCPAvailablePrompt(server: server, prompt: prompt, internalName: name))
                newPromptRouting[name] = RoutedPrompt(internalName: name, server: server, prompt: prompt)
            }
        }

        let toolComponentCounts = Dictionary(grouping: toolEntries, by: { $0.toolComponent })
            .mapValues(\.count)
        var usedReadableToolNames = Set<String>()
        for entry in toolEntries {
            // 模型只暴露可读别名，完整 UUID 名和旧短名保留为内部兼容路由。
            let readableName = Self.readableToolName(
                for: entry.server,
                tool: entry.tool,
                duplicateToolComponent: (toolComponentCounts[entry.toolComponent] ?? 0) > 1,
                usedToolNames: &usedReadableToolNames
            )
            let routed = RoutedTool(internalName: readableName, server: entry.server, tool: entry.tool)
            aggregatedTools.append(MCPAvailableTool(server: entry.server, tool: entry.tool, internalName: readableName))
            newToolRouting[readableName] = routed

            for routeName in [entry.fullName, entry.legacyShortName] where routeName != readableName && newToolRouting[routeName] == nil {
                newToolRouting[routeName] = RoutedTool(internalName: routeName, server: entry.server, tool: entry.tool)
            }
        }

        tools = aggregatedTools
        resources = aggregatedResources
        resourceTemplates = aggregatedResourceTemplates
        prompts = aggregatedPrompts
        routedTools = newToolRouting
        routedPrompts = newPromptRouting
    }

    func setDebugBusy(_ active: Bool) {
        if active {
            debugBusyCount += 1
        } else {
            debugBusyCount = max(0, debugBusyCount - 1)
        }
        updateBusyFlag()
    }

    func isToolAvailableOnCurrentPlatform(
        _ toolID: String,
        server: MCPServerConfiguration
    ) -> Bool {
        switch server.transport {
        case .builtInPersonalData:
            return MCPBuiltInPersonalDataServer.isToolAvailableOnCurrentPlatform(toolID)
        case .builtInAppTool(let category):
            guard category == .deviceOperations || category == .mediaEnvironment || category == .visionLanguage else { return true }
            return MCPNativeCapabilityAvailability.isToolAvailableOnCurrentPlatform(toolID)
        default:
            return true
        }
    }

    func updateBusyFlag() {
        let serverBusy = serverStatuses.values.contains(where: { $0.isBusy })
        let toolCallBusy = !activeToolCalls.isEmpty
        isBusy = serverBusy || debugBusyCount > 0 || toolCallBusy
    }

    func appendGovernanceLog(
        level: MCPLogLevel,
        category: MCPGovernanceLogCategory,
        serverID: UUID? = nil,
        message: String,
        payload: JSONValue? = nil
    ) {
        let entry = MCPGovernanceLogEntry(
            level: level,
            category: category,
            serverID: serverID,
            serverDisplayName: displayName(for: serverID),
            message: message,
            payload: payload
        )
        governanceLogEntries.append(entry)
        if governanceLogEntries.count > governanceLogLimit {
            governanceLogEntries.removeFirst(governanceLogEntries.count - governanceLogLimit)
        }
    }

    func persistSelection(for serverID: UUID, isSelected: Bool) {
        guard let index = servers.firstIndex(where: { $0.id == serverID }) else { return }
        guard servers[index].isSelectedForChat != isSelected else { return }
        var updatedServer = servers[index]
        updatedServer.isSelectedForChat = isSelected
        var updatedServers = servers
        updatedServers[index] = updatedServer
        servers = updatedServers
        MCPServerStore.save(updatedServer)
        let stateText = isSelected
            ? NSLocalizedString("加入", comment: "MCP selected state")
            : NSLocalizedString("移除", comment: "MCP deselected state")
        appendGovernanceLog(level: .info, category: .routing, serverID: serverID, message: String(format: NSLocalizedString("聊天路由已%@服务器。", comment: "MCP governance chat route selection changed"), stateText))
    }

    func internalToolName(for server: MCPServerConfiguration, tool: MCPToolDescription) -> String {
        "\(Self.toolNamePrefix)\(server.id.uuidString)/\(tool.toolId)"
    }

    func shortToolName(for server: MCPServerConfiguration, tool: MCPToolDescription) -> String {
        let shortID = server.id.uuidString.prefix(8)
        return "\(Self.toolAliasPrefix)\(shortID)_\(tool.toolId)"
    }

    nonisolated static func readableToolName(
        for server: MCPServerConfiguration,
        tool: MCPToolDescription,
        duplicateToolComponent: Bool,
        usedToolNames: inout Set<String>
    ) -> String {
        let toolComponent = toolAliasComponent(tool.toolId)
        let baseName: String
        if duplicateToolComponent {
            baseName = "\(toolAliasPrefix)\(serverAliasComponent(for: server))_\(toolComponent)"
        } else {
            baseName = "\(toolAliasPrefix)\(toolComponent)"
        }
        return uniquedToolName(baseName, usedToolNames: &usedToolNames)
    }

    nonisolated static func toolAliasComponent(_ rawValue: String) -> String {
        let scalars = rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().unicodeScalars
        var component = ""
        var previousWasSeparator = false
        for scalar in scalars {
            let isNumber = scalar.value >= 48 && scalar.value <= 57
            let isLowercaseLetter = scalar.value >= 97 && scalar.value <= 122
            let isUnderscore = scalar.value == 95
            if isNumber || isLowercaseLetter || isUnderscore {
                component.unicodeScalars.append(scalar)
                previousWasSeparator = isUnderscore
            } else if !previousWasSeparator {
                component.append("_")
                previousWasSeparator = true
            }
        }
        let trimmed = component.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        return trimmed.isEmpty ? "tool" : trimmed
    }

    private nonisolated static func serverAliasComponent(for server: MCPServerConfiguration) -> String {
        let component = toolAliasComponent(server.displayName)
        if component == "tool" {
            return "server_\(server.id.uuidString.prefix(8).lowercased())"
        }
        return component
    }

    private nonisolated static func uniquedToolName(_ baseName: String, usedToolNames: inout Set<String>) -> String {
        guard usedToolNames.contains(baseName) else {
            usedToolNames.insert(baseName)
            return baseName
        }

        var suffix = 2
        while true {
            let candidate = "\(baseName)_\(suffix)"
            if !usedToolNames.contains(candidate) {
                usedToolNames.insert(candidate)
                return candidate
            }
            suffix += 1
        }
    }

    func internalResourceName(for server: MCPServerConfiguration, resource: MCPResourceDescription) -> String {
        "\(Self.resourceNamePrefix)\(server.id.uuidString)/\(resource.resourceId)"
    }

    nonisolated static var resourceTemplateNamePrefix: String { "mcprestpl://" }

    func internalResourceTemplateName(for server: MCPServerConfiguration, resourceTemplate: MCPResourceTemplate) -> String {
        "\(Self.resourceTemplateNamePrefix)\(server.id.uuidString)/\(resourceTemplate.uriTemplate)"
    }

    nonisolated static var promptNamePrefix: String { "mcpprompt://" }

    func internalPromptName(for server: MCPServerConfiguration, prompt: MCPPromptDescription) -> String {
        "\(Self.promptNamePrefix)\(server.id.uuidString)/\(prompt.name)"
    }

    func decodeJSONDictionary(from text: String) throws -> [String: JSONValue] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [:] }
        let data = Data(trimmed.utf8)
        return try JSONDecoder().decode([String: JSONValue].self, from: data)
    }

    func defaultManagedToolCallOptions(timeout: TimeInterval, reason: String) -> MCPManagedToolCallOptions {
        MCPManagedToolCallOptions(
            timeout: timeout,
            maxTotalTimeout: timeout,
            resetTimeoutOnProgress: true,
            cancellationReason: reason,
            includeTimeoutInMeta: true
        )
    }

    func executeManagedToolCall(
        callID: UUID,
        serverID: UUID,
        toolId: String,
        inputs: [String: JSONValue],
        options: MCPManagedToolCallOptions,
        clientOverride: MCPClient? = nil
    ) async throws -> JSONValue {
        let macUsage = beginMacStdioUse(serverID: serverID)
        defer { endMacStdioUse(serverID: serverID, usage: macUsage) }
        let client = if let clientOverride {
            clientOverride
        } else {
            try await ensureClientReady(serverID: serverID, refreshMetadataIfCacheMissing: false)
        }
        let startedAt = Date()
        let resolvedProgressToken = options.progressToken ?? .string(UUID().uuidString)
        let tokenKey = resolvedProgressToken.canonicalValue
        let serverDisplayName = displayName(for: serverID) ?? serverID.uuidString

        activeToolCalls[callID] = MCPActiveToolCall(
            id: callID,
            serverID: serverID,
            serverDisplayName: serverDisplayName,
            toolId: toolId,
            startedAt: startedAt,
            progressToken: resolvedProgressToken,
            timeout: options.timeout,
            maxTotalTimeout: options.maxTotalTimeout ?? options.timeout.map { $0 * 2 },
            resetTimeoutOnProgress: options.resetTimeoutOnProgress,
            state: .running
        )
        trackedToolCallTokenKeys[callID] = tokenKey
        progressTimestampsByToken[tokenKey] = startedAt
        if let onProgress = options.onProgress {
            trackedToolCallObservers[callID] = onProgress
        }

        let clientOptions = MCPToolCallOptions(
            timeout: nil,
            progressToken: resolvedProgressToken,
            cancellationReason: options.cancellationReason,
            includeTimeoutInMeta: options.includeTimeoutInMeta
        )
        let task = Task<JSONValue, Error> {
            try await client.executeTool(
                toolId: toolId,
                inputs: inputs,
                options: clientOptions
            )
        }
        trackedToolCallTasks[callID] = task
        appendGovernanceLog(
            level: .info,
            category: .toolCall,
            serverID: serverID,
            message: String(format: NSLocalizedString("工具调用已注册：%@，token=%@", comment: "MCP governance tool call registered"), toolId, tokenKey)
        )

        do {
            let result = try await awaitManagedToolCallResult(
                task: task,
                callID: callID,
                serverID: serverID,
                toolId: toolId,
                startedAt: startedAt,
                tokenKey: tokenKey,
                options: options
            )
            completeTrackedToolCall(callID: callID, state: .succeeded)
            return result
        } catch is CancellationError {
            completeTrackedToolCall(callID: callID, state: .cancelled(reason: options.cancellationReason))
            throw CancellationError()
        } catch {
            completeTrackedToolCall(callID: callID, state: .failed(reason: error.localizedDescription))
            throw error
        }
    }

    private func awaitManagedToolCallResult(
        task: Task<JSONValue, Error>,
        callID: UUID,
        serverID: UUID,
        toolId: String,
        startedAt: Date,
        tokenKey: String,
        options: MCPManagedToolCallOptions
    ) async throws -> JSONValue {
        let idleTimeout = options.timeout
        let maxTotalTimeout = options.maxTotalTimeout ?? idleTimeout.map { $0 * 2 }
        guard idleTimeout != nil || maxTotalTimeout != nil else {
            return try await task.value
        }

        let watchdogNanos = UInt64(toolCallWatchdogInterval * 1_000_000_000)
        return try await withThrowingTaskGroup(of: JSONValue.self) { group in
            group.addTask {
                try await task.value
            }
            group.addTask { [weak self] in
                while !Task.isCancelled {
                    try await Task.sleep(nanoseconds: watchdogNanos)
                    if Task.isCancelled {
                        throw CancellationError()
                    }
                    let now = Date()
                    if let maxTotalTimeout,
                       now.timeIntervalSince(startedAt) > maxTotalTimeout {
                        await self?.markToolCallCancelling(
                            callID: callID,
                            serverID: serverID,
                            message: String(format: NSLocalizedString("工具调用触发最大超时：%@", comment: "MCP governance tool call max timeout"), toolId)
                        )
                        task.cancel()
                        throw MCPClientError.requestTimedOut(method: "tools/call", timeout: maxTotalTimeout)
                    }
                    if let idleTimeout {
                        let anchor: Date
                        if options.resetTimeoutOnProgress {
                            let latestProgressAt = await self?.latestProgressTimestamp(for: tokenKey)
                            anchor = latestProgressAt ?? startedAt
                        } else {
                            anchor = startedAt
                        }
                        if now.timeIntervalSince(anchor) > idleTimeout {
                            await self?.markToolCallCancelling(
                                callID: callID,
                                serverID: serverID,
                                message: String(format: NSLocalizedString("工具调用触发空闲超时：%@", comment: "MCP governance tool call idle timeout"), toolId)
                            )
                            task.cancel()
                            throw MCPClientError.requestTimedOut(method: "tools/call", timeout: idleTimeout)
                        }
                    }
                }
                throw CancellationError()
            }

            do {
                guard let firstResult = try await group.next() else {
                    throw MCPClientError.invalidResponse
                }
                group.cancelAll()
                return firstResult
            } catch {
                group.cancelAll()
                throw error
            }
        }
    }

    func clientCapabilitiesForCurrentHandlers() -> MCPClientCapabilities {
        var capabilities = MCPClientCapabilities()
        if samplingHandler != nil {
            capabilities.sampling = MCPClientSamplingCapabilities()
        }
        if elicitationHandler != nil {
            capabilities.elicitation = MCPClientElicitationCapabilities(
                form: MCPClientElicitationFormCapability(),
                url: MCPClientElicitationURLCapability()
            )
        }
        return capabilities
    }

    func transportLabel(for server: MCPServerConfiguration) -> String {
        switch server.transport {
        case .http:
            return "streamable_http"
        case .httpSSE:
            return "sse"
        case .localStdio:
            return "local_stdio"
        case .builtInSearch:
            return "built_in_search"
        case .builtInAppTool:
            return "built_in_app_tool"
        case .builtInPersonalData:
            return "built_in_personal_data"
        case .oauth:
            return "oauth"
        }
    }

    func decodeCancelled(from value: JSONValue) throws -> MCPCancelledParams {
        let data = try JSONEncoder().encode(value)
        return try JSONDecoder().decode(MCPCancelledParams.self, from: data)
    }

    func startConfigObservationIfNeeded() async {
        guard !isRestoringDatabase, configObservationCancellable == nil else { return }
        observationGeneration &+= 1
        let generation = observationGeneration
        let subscription = await Task.detached(priority: .utility) { [weak self] in
            MCPServerStore.observeConfigurationSignature(
                onError: { [weak self] error in
                    Task { @MainActor [weak self] in
                        guard let self, self.observationGeneration == generation else { return }
                        self.appendGovernanceLog(
                            level: .warning,
                            category: .lifecycle,
                            message: String(format: NSLocalizedString("MCP 配置监听失败，将保留当前状态：%@", comment: "MCP governance config observation failed"), error.localizedDescription)
                        )
                    }
                },
                onChange: { [weak self] latestSignature in
                    Task { @MainActor [weak self] in
                        guard let self, self.observationGeneration == generation else { return }
                        self.handleConfigObservationSignature(latestSignature)
                    }
                }
            )
        }.value
        guard !isRestoringDatabase, generation == observationGeneration else {
            subscription?.cancel()
            return
        }
        configObservationCancellable = subscription
        if configObservationCancellable == nil {
            appendGovernanceLog(
                level: .warning,
                category: .lifecycle,
                message: NSLocalizedString("MCP 配置监听未启用：将仅在应用内触发保存时刷新。", comment: "MCP governance config observation unavailable")
            )
        }
    }

    func handleConfigObservationSignature(_ latestSignature: String) {
        guard latestSignature != configSnapshotSignature else { return }
        appendGovernanceLog(
            level: .info,
            category: .lifecycle,
            message: NSLocalizedString("检测到 MCP 配置数据库变化，自动刷新。", comment: "MCP governance config database changed")
        )
        reloadServers()
    }

    func latestProgressTimestamp(for tokenKey: String) -> Date? {
        progressTimestampsByToken[tokenKey]
    }

    func markToolCallCancelling(callID: UUID, serverID: UUID, message: String) {
        if var call = activeToolCalls[callID] {
            call.state = .cancelling
            activeToolCalls[callID] = call
        }
        appendGovernanceLog(
            level: .warning,
            category: .toolCall,
            serverID: serverID,
            message: message
        )
    }

    func completeTrackedToolCall(callID: UUID, state: MCPToolCallState) {
        if var call = activeToolCalls[callID] {
            call.state = state
            activeToolCalls[callID] = call
        }
        trackedToolCallTasks[callID] = nil
        trackedToolCallObservers[callID] = nil
        if let tokenKey = trackedToolCallTokenKeys.removeValue(forKey: callID),
           !trackedToolCallTokenKeys.values.contains(tokenKey) {
            progressTimestampsByToken.removeValue(forKey: tokenKey)
            progressByToken.removeValue(forKey: tokenKey)
        }
        Task { [weak self] in
            guard let self else { return }
            await self.pruneCompletedToolCall(callID: callID)
        }
    }

    func pruneCompletedToolCall(callID: UUID) async {
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        activeToolCalls.removeValue(forKey: callID)
    }

    func cancelTrackedToolCalls(for serverID: UUID, reason: String) {
        let callIDs = activeToolCalls
            .filter { $0.value.serverID == serverID }
            .map(\.key)
        for callID in callIDs {
            cancelToolCall(callID: callID, reason: reason)
        }
    }

    func persistResumptionToken(for serverID: UUID) {
        guard !isRestoringDatabase, let client = clients[serverID],
              let transport = streamingTransports[serverID] as? MCPResumptionControllableTransport else {
            return
        }
        Task { [weak self] in
            let token = await transport.currentResumptionToken()
            guard let self, !self.isRestoringDatabase, self.clients[serverID] === client else { return }
            self.persistResumptionToken(token, for: serverID)
        }
    }

    func persistResumptionToken(_ token: String?, for serverID: UUID) {
        guard !isRestoringDatabase, let index = servers.firstIndex(where: { $0.id == serverID }) else { return }
        var server = servers[index]
        let previous = server.streamResumptionToken
        server.setResumptionToken(token)
        guard previous != server.streamResumptionToken else { return }
        var updatedServers = servers
        updatedServers[index] = server
        servers = updatedServers
        MCPServerStore.save(server)
        appendGovernanceLog(
            level: .info,
            category: .lifecycle,
            serverID: serverID,
            message: NSLocalizedString("流式重连令牌已更新。", comment: "MCP governance stream resumption token updated")
        )
    }
}
