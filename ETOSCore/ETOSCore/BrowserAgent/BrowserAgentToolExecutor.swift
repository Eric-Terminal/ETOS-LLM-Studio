// ============================================================================
// BrowserAgentToolExecutor.swift
// ============================================================================
// ETOS LLM Studio
//
// Browser Agent 使用路由层注入的 session/run/tool 身份。每个操作都进入统一
// 任务表和取消作用域；跨域、脚本、截图与下载在真正执行前经过额外审批。
// ============================================================================

import Foundation

public actor BrowserAgentToolExecutor {
    public static let shared = BrowserAgentToolExecutor()

    private struct Arguments: Decodable, Sendable {
        let action: BrowserAgentAction
        let tab_id: String?
        let url: String?
        let element_index: Int?
        let element_id: String?
        let dom_revision: Int?
        let selector: String?
        let text: String?
        let submit: Bool?
        let delta_x: Double?
        let delta_y: Double?
        let script: String?
        let filename: String?
        let full_page: Bool?
        let user_agent: BrowserAgentUserAgentProfile?
        let viewport_width: Int?
        let viewport_height: Int?
        let reset: Bool?
        let max_depth: Int?
        let max_nodes: Int?
        let scroll_count: Int?
        let item_selector: String?
        let dedupe_key: String?
        let timeout_seconds: Double?
        let quiet_period_seconds: Double?
    }

    private struct ActiveBrowserJob {
        var job: LocalLinuxJob
        let task: Task<String, Error>
    }

    private let scheduler: LocalLinuxJobScheduler
    private let executorDeviceID: String
    private var activeJobs: [UUID: ActiveBrowserJob] = [:]
    private var suspensionInterruptedJobIDs: Set<UUID> = []
    private var isSuspendedForDataOperation = false
    private var finishingJobCount = 0
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []

    public init(
        scheduler: LocalLinuxJobScheduler = .shared,
        executorDeviceID: String = UsageAnalyticsRuntimeContext.currentDeviceIdentifier()
    ) {
        self.scheduler = scheduler
        self.executorDeviceID = executorDeviceID
    }

    public func execute(
        toolName: String,
        argumentsJSON: String,
        sessionID: UUID,
        runID: UUID,
        triggeringMessageID: UUID?,
        toolCallID: String,
        selectedMCPServerIDs: [UUID],
        allowCompanionDelegation: Bool = true
    ) async throws -> String {
        guard !isSuspendedForDataOperation else { throw CancellationError() }
        #if canImport(WebKit) && (canImport(UIKit) || os(macOS)) && !os(watchOS)
        guard await BrowserSessionManager.shared.isSuspended == false else { throw CancellationError() }
        guard !isSuspendedForDataOperation else { throw CancellationError() }
        #endif
        guard BrowserAgentToolDefinitions.contains(toolName) else {
            throw BrowserAgentError.invalidArguments(
                NSLocalizedString("未知的浏览器工具。", comment: "Unknown Browser Agent tool")
            )
        }
        let arguments: Arguments
        do {
            arguments = try JSONDecoder().decode(Arguments.self, from: Data(argumentsJSON.utf8))
        } catch {
            throw BrowserAgentError.invalidArguments(
                NSLocalizedString("无法解析浏览器工具参数。", comment: "Invalid Browser Agent arguments")
            )
        }

        #if os(watchOS)
        if allowCompanionDelegation,
           AppConfigStore.boolValue(for: .browserAgentDelegateToIPhone) {
            return try await BrowserAgentCompanionRelay.shared.execute(
                argumentsJSON: argumentsJSON,
                sessionID: sessionID,
                runID: runID,
                triggeringMessageID: triggeringMessageID,
                toolCallID: toolCallID,
                selectedMCPServerIDs: selectedMCPServerIDs
            )
        }
        #endif

        let conversationRun = Persistence.loadConversationRun(id: runID)
        let dataProfile = conversationRun?.requestConfiguration.browserDataProfile
            ?? Persistence.browserAgentDataProfile(sessionID: sessionID)
        let requestID = await scheduler.reserveRequestID()
        try Task.checkCancellation()
        #if canImport(WebKit) && (canImport(UIKit) || os(macOS)) && !os(watchOS)
        guard await BrowserSessionManager.shared.isSuspended == false else { throw CancellationError() }
        #endif
        guard !isSuspendedForDataOperation else { throw CancellationError() }
        var job = LocalLinuxJob(
            requestID: requestID,
            kind: .browser,
            sessionID: sessionID,
            runID: runID,
            rootRunID: conversationRun?.rootRunID ?? runID,
            parentRunID: conversationRun?.parentRunID,
            toolCallID: toolCallID,
            workspaceID: nil,
            executorDeviceID: executorDeviceID,
            request: persistedRequest(for: arguments),
            state: .starting
        )
        job.startedAt = Date()
        guard Persistence.saveLocalLinuxJob(job) else {
            throw LocalLinuxRuntimeError.runtimeUnavailable(
                NSLocalizedString("无法保存 Browser Agent 任务。", comment: "Save Browser Agent job failure")
            )
        }

        let task = Task<String, Error> { [weak self] in
            guard let self else { throw CancellationError() }
            return try await self.perform(
                arguments,
                sessionID: sessionID,
                dataProfile: dataProfile,
                toolCallID: toolCallID
            )
        }
        job.state = .running
        _ = Persistence.saveLocalLinuxJob(job)
        activeJobs[job.id] = ActiveBrowserJob(job: job, task: task)
        await scheduler.refreshActivityCounts()

        do {
            let result = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            guard !task.isCancelled else { throw CancellationError() }
            await finish(jobID: job.id, state: .completed, reason: .exited, exitCode: 0)
            return result
        } catch is CancellationError {
            let interrupted = suspensionInterruptedJobIDs.remove(job.id) != nil
            await finish(
                jobID: job.id,
                state: interrupted ? .interrupted : .cancelled,
                reason: interrupted ? .interruptedBySuspension : .cancelled,
                exitCode: nil
            )
            throw CancellationError()
        } catch {
            await finish(jobID: job.id, state: .failed, reason: .runtimeFailure, exitCode: nil)
            throw error
        }
    }

    public func cancel(jobID: UUID) {
        activeJobs[jobID]?.task.cancel()
    }

    public func cancel(runID: UUID) {
        activeJobs.values
            .filter { $0.job.runID == runID }
            .forEach { $0.task.cancel() }
    }

    public func cancel(sessionID: UUID) {
        activeJobs.values
            .filter { $0.job.sessionID == sessionID }
            .forEach { $0.task.cancel() }
    }

    public func cancelAll() {
        activeJobs.values.forEach { $0.task.cancel() }
    }

    /// 不只等待 WebKit 返回，还等待任务的最终状态落库，避免迟到写入恢复后的数据库。
    public func suspendAndWait() async {
        isSuspendedForDataOperation = true
        cancelAll()
        guard !activeJobs.isEmpty || finishingJobCount > 0 else { return }
        await withCheckedContinuation { idleWaiters.append($0) }
    }

    public func resumeAfterDataOperation() { isSuspendedForDataOperation = false }

    public func interruptForSystemSuspension() -> Set<UUID> {
        let jobs = Array(activeJobs.values)
        suspensionInterruptedJobIDs.formUnion(jobs.map(\.job.id))
        jobs.forEach { $0.task.cancel() }
        return Set(jobs.compactMap(\.job.runID))
    }

    private func perform(
        _ arguments: Arguments,
        sessionID: UUID,
        dataProfile: BrowserAgentDataProfile,
        toolCallID: String
    ) async throws -> String {
        try Task.checkCancellation()
        let manager = await BrowserSessionManager.shared
        if arguments.action != .capabilities,
           arguments.action != .listTabs,
           await manager.isUserControlling(sessionID: sessionID) {
            throw BrowserAgentError.userTakeover
        }
        let selectedTabID = try tabID(arguments.tab_id)
        let tracksControl = arguments.action != .capabilities && arguments.action != .listTabs
        if tracksControl {
            await manager.beginAgentAction(
                sessionID: sessionID,
                tabID: selectedTabID,
                action: arguments.action
            )
        }
        do {
            let allowedNavigationHosts = try await authorizeSensitiveBoundary(
                arguments,
                sessionID: sessionID,
                toolCallID: toolCallID,
                manager: manager
            )
            try Task.checkCancellation()
            guard !isSuspendedForDataOperation else { throw CancellationError() }
            if tracksControl, await manager.isUserControlling(sessionID: sessionID) { throw BrowserAgentError.userTakeover }
            #if canImport(WebKit) && (canImport(UIKit) || os(macOS)) && !os(watchOS)
            guard await manager.isSuspended == false else { throw CancellationError() }
            #endif
            let result = try await performAction(
                arguments,
                sessionID: sessionID,
                tabID: selectedTabID,
                dataProfile: dataProfile,
                allowedNavigationHosts: allowedNavigationHosts,
                manager: manager
            )
            if tracksControl {
                await manager.finishAgentAction(
                    sessionID: sessionID,
                    action: arguments.action,
                    status: .completed,
                    detail: NSLocalizedString("浏览器操作已完成", comment: "Browser Agent action completed")
                )
            }
            return result
        } catch {
            if tracksControl {
                await manager.finishAgentAction(
                    sessionID: sessionID,
                    action: arguments.action,
                    status: error is CancellationError ? .interrupted : .failed,
                    detail: error.localizedDescription
                )
            }
            throw error
        }
    }

    private func performAction(
        _ arguments: Arguments,
        sessionID: UUID,
        tabID: UUID?,
        dataProfile: BrowserAgentDataProfile,
        allowedNavigationHosts: Set<String>,
        manager: BrowserSessionManager
    ) async throws -> String {
        switch arguments.action {
        case .capabilities:
            return encode(["capabilities": .dictionary(jsonObject(await manager.capabilities()))])
        case .listTabs:
            return encodeTabs(await manager.tabs(sessionID: sessionID))
        case .openTab:
            let tab = try await manager.openTab(
                sessionID: sessionID,
                url: try arguments.url.map(validatedURL),
                dataProfile: dataProfile,
                allowedAgentNavigationHosts: allowedNavigationHosts
            )
            return encodeTab(tab)
        case .navigate:
            let tab = try await manager.navigate(
                sessionID: sessionID,
                tabID: tabID,
                url: try requiredURL(arguments.url),
                allowedAgentNavigationHosts: allowedNavigationHosts
            )
            return encodeTab(tab)
        case .snapshot:
            return encode(["snapshot": .dictionary(jsonObject(
                try await manager.snapshot(sessionID: sessionID, tabID: tabID)
            ))])
        case .getText:
            return encode(["result": try await manager.getText(
                sessionID: sessionID,
                tabID: tabID,
                selector: arguments.selector
            )])
        case .getPageInfo:
            return encode(["page_info": .dictionary(jsonObject(
                try await manager.getPageInfo(sessionID: sessionID, tabID: tabID)
            ))])
        case .findElements:
            let result = try await manager.findElements(
                sessionID: sessionID,
                tabID: tabID,
                selector: arguments.selector,
                maximumElements: min(max(arguments.max_nodes ?? 300, 1), 1_000)
            )
            return encode(["result": .dictionary(jsonObject(result))])
        case .click:
            let target = try interactionTarget(arguments, action: "click")
            try await manager.click(
                sessionID: sessionID,
                tabID: tabID,
                elementID: target.id,
                elementIndex: target.index,
                domRevision: target.revision,
                allowedAgentNavigationHosts: allowedNavigationHosts
            )
            return encode(["clicked": .bool(true), "element_id": target.id.map(JSONValue.string) ?? .null])
        case .type:
            let target = try interactionTarget(arguments, action: "type")
            guard let text = arguments.text else {
                throw BrowserAgentError.invalidArguments(
                    NSLocalizedString("type 需要 text。", comment: "Browser Agent type missing text")
                )
            }
            try await manager.type(
                sessionID: sessionID,
                tabID: tabID,
                elementID: target.id,
                elementIndex: target.index,
                domRevision: target.revision,
                text: text,
                submit: arguments.submit ?? false,
                allowedAgentNavigationHosts: allowedNavigationHosts
            )
            return encode(["typed": .bool(true), "submitted": .bool(arguments.submit ?? false)])
        case .hover:
            let target = try interactionTarget(arguments, action: "hover")
            try await manager.hover(
                sessionID: sessionID,
                tabID: tabID,
                elementID: target.id,
                elementIndex: target.index,
                domRevision: target.revision,
                allowedAgentNavigationHosts: allowedNavigationHosts
            )
            return encode(["hovered": .bool(true)])
        case .scroll:
            let deltaX = arguments.delta_x ?? 0
            let deltaY = arguments.delta_y ?? 0
            try await manager.scroll(
                sessionID: sessionID,
                tabID: tabID,
                deltaX: deltaX,
                deltaY: deltaY,
                allowedAgentNavigationHosts: allowedNavigationHosts
            )
            return encode(["scrolled": .bool(true), "delta_x": .double(deltaX), "delta_y": .double(deltaY)])
        case .scrollAndCollect:
            guard let selector = arguments.item_selector?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !selector.isEmpty else {
                throw BrowserAgentError.invalidArguments(
                    NSLocalizedString("scroll_and_collect 需要 item_selector。", comment: "Browser Agent collection selector missing")
                )
            }
            return encode(["result": try await manager.scrollAndCollect(
                sessionID: sessionID,
                tabID: tabID,
                deltaY: arguments.delta_y ?? 600,
                scrollCount: min(max(arguments.scroll_count ?? 5, 1), 20),
                itemSelector: selector,
                dedupeKey: arguments.dedupe_key,
                allowedAgentNavigationHosts: allowedNavigationHosts
            )])
        case .waitForDOMStable:
            let timeout = min(max(arguments.timeout_seconds ?? 10, 0.2), 30)
            let quiet = min(max(arguments.quiet_period_seconds ?? 0.5, 0.1), min(timeout, 5))
            return encode(["result": try await manager.waitForDOMStable(
                sessionID: sessionID,
                tabID: tabID,
                timeoutSeconds: timeout,
                quietPeriodSeconds: quiet
            )])
        case .getReadable:
            return encode(["readable": .dictionary(jsonObject(
                try await manager.getReadable(sessionID: sessionID, tabID: tabID)
            ))])
        case .getBackbone:
            return encode(["backbone": try await manager.getBackbone(
                sessionID: sessionID,
                tabID: tabID,
                selector: arguments.selector,
                maximumDepth: min(max(arguments.max_depth ?? 5, 1), 12),
                maximumNodes: min(max(arguments.max_nodes ?? 300, 1), 1_000)
            )])
        case .setUserAgent:
            guard let profile = arguments.user_agent else {
                throw BrowserAgentError.invalidArguments(
                    NSLocalizedString("set_user_agent 需要 user_agent。", comment: "Browser Agent user agent missing")
                )
            }
            return encodeTab(try await manager.setUserAgent(
                sessionID: sessionID,
                tabID: tabID,
                profile: profile
            ))
        case .setViewport:
            let reset = arguments.reset == true
            if !reset {
                guard let width = arguments.viewport_width,
                      let height = arguments.viewport_height,
                      (320...1_920).contains(width),
                      (320...2_160).contains(height) else {
                    throw BrowserAgentError.invalidArguments(
                        NSLocalizedString("视口宽高必须成对提供，范围分别为 320...1920 与 320...2160。", comment: "Browser Agent viewport invalid")
                    )
                }
            }
            return encodeTab(try await manager.setViewport(
                sessionID: sessionID,
                tabID: tabID,
                width: arguments.viewport_width,
                height: arguments.viewport_height,
                reset: reset
            ))
        case .evaluateJavaScript:
            guard let script = arguments.script, !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw BrowserAgentError.invalidArguments(
                    NSLocalizedString("evaluate_javascript 需要 script。", comment: "Browser Agent JavaScript missing script")
                )
            }
            return encode(["result": try await manager.evaluateJavaScript(
                sessionID: sessionID,
                tabID: tabID,
                script: script,
                allowedAgentNavigationHosts: allowedNavigationHosts
            )])
        case .screenshot:
            #if canImport(WebKit) && (canImport(UIKit) || os(macOS)) && !os(watchOS)
            return encode(["screenshot": .dictionary(jsonObject(
                try await manager.screenshot(
                    sessionID: sessionID,
                    tabID: tabID,
                    fullPage: arguments.full_page ?? false
                )
            ))])
            #else
            throw BrowserAgentError.unsupported(
                NSLocalizedString("本机截图；可在设置中启用 iPhone 委托。", comment: "Browser Agent watch screenshot unsupported")
            )
            #endif
        case .fetch:
            #if canImport(WebKit) && (canImport(UIKit) || os(macOS)) && !os(watchOS)
            let result = try await manager.fetch(
                sessionID: sessionID,
                tabID: tabID,
                url: try requiredURL(arguments.url),
                filename: arguments.filename
            )
            return encode(["fetch": .dictionary(jsonObject(result))])
            #else
            throw BrowserAgentError.unsupported(
                NSLocalizedString("本机会话获取；可在设置中启用 iPhone 委托。", comment: "Browser Agent watch fetch unsupported")
            )
            #endif
        case .download:
            #if canImport(WebKit) && (canImport(UIKit) || os(macOS)) && !os(watchOS)
            let result = try await manager.download(
                sessionID: sessionID,
                tabID: tabID,
                url: try requiredURL(arguments.url),
                filename: arguments.filename
            )
            return encode(["download": .dictionary(jsonObject(result))])
            #else
            throw BrowserAgentError.unsupported(
                NSLocalizedString("本机直接下载；可在设置中启用 iPhone 委托。", comment: "Browser Agent watch download unsupported")
            )
            #endif
        case .closeTab:
            return encode(["closed_tab": .dictionary(jsonObject(
                try await manager.closeTab(sessionID: sessionID, tabID: tabID)
            ))])
        }
    }

    private func interactionTarget(
        _ arguments: Arguments,
        action: String
    ) throws -> (id: String?, index: Int?, revision: Int?) {
        let id = arguments.element_id?.trimmingCharacters(in: .whitespacesAndNewlines)
        let index = arguments.element_index
        guard id?.isEmpty == false || (index.map { $0 >= 0 } == true) else {
            throw BrowserAgentError.invalidArguments(
                String(
                    format: NSLocalizedString("%@ 需要 element_id，或为已有会话兼容提供非负 element_index。", comment: "Browser Agent interaction target missing"),
                    action
                )
            )
        }
        if id?.isEmpty == false, arguments.dom_revision == nil {
            throw BrowserAgentError.invalidArguments(
                NSLocalizedString("使用 element_id 时必须同时提供 dom_revision。", comment: "Browser Agent DOM revision missing")
            )
        }
        return (id?.isEmpty == false ? id : nil, index, arguments.dom_revision)
    }

    private func authorizeSensitiveBoundary(
        _ arguments: Arguments,
        sessionID: UUID,
        toolCallID: String,
        manager: BrowserSessionManager
    ) async throws -> Set<String> {
        let selectedTabID = try tabID(arguments.tab_id)
        let currentURL = try? await manager.currentURL(sessionID: sessionID, tabID: selectedTabID)
        var allowedHosts = Set<String>()

        switch arguments.action {
        case .openTab:
            if let target = try arguments.url.map(validatedURL) {
                try await requestPermission(
                    kind: "domain",
                    targetURL: target,
                    sourceURL: nil,
                    sessionID: sessionID,
                    toolCallID: toolCallID
                )
                if let host = host(of: target) { allowedHosts.insert(host) }
            }
        case .navigate:
            let target = try requiredURL(arguments.url)
            if host(of: currentURL ?? nil) != host(of: target) {
                try await requestPermission(
                    kind: "domain",
                    targetURL: target,
                    sourceURL: currentURL ?? nil,
                    sessionID: sessionID,
                    toolCallID: toolCallID
                )
            }
            if let host = host(of: target) { allowedHosts.insert(host) }
        case .click:
            let interaction = try interactionTarget(arguments, action: "click")
            if let target = try await manager.interactionDestination(
                    sessionID: sessionID,
                    tabID: selectedTabID,
                    elementID: interaction.id,
                    elementIndex: interaction.index,
                    domRevision: interaction.revision,
                    submittingForm: false
               ), host(of: currentURL ?? nil) != host(of: target) {
                try await requestPermission(
                    kind: "domain",
                    targetURL: target,
                    sourceURL: currentURL ?? nil,
                    sessionID: sessionID,
                    toolCallID: toolCallID
                )
                if let host = host(of: target) { allowedHosts.insert(host) }
            }
        case .type where arguments.submit == true:
            let interaction = try interactionTarget(arguments, action: "type")
            if let target = try await manager.interactionDestination(
                    sessionID: sessionID,
                    tabID: selectedTabID,
                    elementID: interaction.id,
                    elementIndex: interaction.index,
                    domRevision: interaction.revision,
                    submittingForm: true
               ), host(of: currentURL ?? nil) != host(of: target) {
                try await requestPermission(
                    kind: "domain",
                    targetURL: target,
                    sourceURL: currentURL ?? nil,
                    sessionID: sessionID,
                    toolCallID: toolCallID
                )
                if let host = host(of: target) { allowedHosts.insert(host) }
            }
        case .evaluateJavaScript:
            try await requestPermission(
                kind: "javascript",
                targetURL: currentURL ?? nil,
                sourceURL: currentURL ?? nil,
                sessionID: sessionID,
                toolCallID: toolCallID
            )
        case .screenshot:
            try await requestPermission(
                kind: "screenshot",
                targetURL: currentURL ?? nil,
                sourceURL: currentURL ?? nil,
                sessionID: sessionID,
                toolCallID: toolCallID
            )
        case .fetch, .download:
            try await requestPermission(
                kind: arguments.action.rawValue,
                targetURL: try requiredURL(arguments.url),
                sourceURL: currentURL ?? nil,
                sessionID: sessionID,
                toolCallID: toolCallID,
                destination: BrowserAgentStorage.downloadDirectoryURI(sessionID: sessionID)
            )
        case .capabilities, .listTabs, .snapshot, .getText, .getPageInfo,
             .findElements, .hover, .scroll, .scrollAndCollect,
             .waitForDOMStable, .getReadable, .getBackbone,
             .setUserAgent, .setViewport, .type, .closeTab:
            break
        }
        return allowedHosts
    }

    private func requestPermission(
        kind: String,
        targetURL: URL?,
        sourceURL: URL?,
        sessionID: UUID,
        toolCallID: String,
        destination: String? = nil
    ) async throws {
        let targetHost = host(of: targetURL) ?? NSLocalizedString("未知域名", comment: "Unknown Browser Agent host")
        let displayName: String
        switch kind {
        case "javascript":
            displayName = String(
                format: NSLocalizedString("Browser Agent：在 %@ 执行 JavaScript", comment: "Browser Agent JavaScript approval title"),
                targetHost
            )
        case "screenshot":
            displayName = String(
                format: NSLocalizedString("Browser Agent：截取 %@", comment: "Browser Agent screenshot approval title"),
                targetHost
            )
        case "fetch", "download":
            displayName = String(
                format: NSLocalizedString("Browser Agent：从 %@ 下载到 %@", comment: "Browser Agent download approval title"),
                targetHost,
                destination ?? ""
            )
        default:
            displayName = String(
                format: NSLocalizedString("Browser Agent：访问 %@", comment: "Browser Agent domain approval title"),
                targetHost
            )
        }
        var detailValues: [String: JSONValue] = [
            "operation": .string(kind),
            "source_domain": .string(host(of: sourceURL) ?? ""),
            "target_domain": .string(targetHost)
        ]
        if let destination {
            detailValues["destination"] = .string(destination)
        }
        let details = encode(detailValues)
        let outcome = await ToolPermissionCenter.shared.requestPermissionOutcome(
            toolName: "browser_agent.\(kind).\(targetHost.lowercased())",
            displayName: displayName,
            arguments: details,
            sourceSessionID: sessionID,
            toolCallID: toolCallID,
            reviewMetadata: ToolApprovalReviewMetadata(
                categoryHint: "browser_agent",
                toolDescription: "Browser Agent \(kind) operation targeting host '\(targetHost)'."
            )
        )
        switch outcome.decision {
        case .allowOnce, .allowForTool, .allowAll:
            return
        case .deny:
            if let autoReason = outcome.autoReviewRejectionReason {
                throw BrowserAgentError.autoReviewDenied(autoReason)
            }
            throw BrowserAgentError.permissionDenied
        case .supplement:
            throw BrowserAgentError.permissionDenied
        }
    }

    private func persistedRequest(for arguments: Arguments) -> LocalLinuxJobRequest {
        var summary = [arguments.action.rawValue]
        if let rawURL = arguments.url,
           let url = URL(string: rawURL),
           let host = host(of: url) {
            summary.append(host)
        }
        return LocalLinuxJobRequest(
            executable: BrowserAgentToolDefinitions.toolName,
            arguments: summary
        )
    }

    private func finish(
        jobID: UUID,
        state: LocalLinuxJobState,
        reason: LocalLinuxCompletionReason,
        exitCode: Int32?
    ) async {
        guard var active = activeJobs.removeValue(forKey: jobID) else { return }
        finishingJobCount += 1
        active.job.state = state
        active.job.completionReason = reason
        active.job.exitCode = exitCode
        active.job.finishedAt = Date()
        _ = Persistence.saveLocalLinuxJob(active.job)
        await scheduler.refreshActivityCounts()
        finishingJobCount -= 1
        if activeJobs.isEmpty && finishingJobCount == 0 {
            let waiters = idleWaiters
            idleWaiters.removeAll()
            waiters.forEach { $0.resume() }
        }
    }

    private func tabID(_ rawValue: String?) throws -> UUID? {
        guard let rawValue else { return nil }
        guard let id = UUID(uuidString: rawValue) else {
            throw BrowserAgentError.invalidArguments(
                NSLocalizedString("tab_id 不是有效的 UUID。", comment: "Browser Agent invalid tab ID")
            )
        }
        return id
    }

    private func requiredURL(_ rawValue: String?) throws -> URL {
        guard let rawValue else {
            throw BrowserAgentError.invalidArguments(
                NSLocalizedString("该操作需要 url。", comment: "Browser Agent missing URL")
            )
        }
        return try validatedURL(rawValue)
    }

    private func validatedURL(_ rawValue: String) throws -> URL {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed) else {
            throw BrowserAgentError.invalidArguments(
                NSLocalizedString("浏览器支持 http、https 和 etos 本地网页地址。", comment: "浏览器地址协议限制")
            )
        }
        return try BrowserLocalResource.validatedNavigationURL(url)
    }

    private func host(of url: URL?) -> String? {
        BrowserLocalResource.navigationHost(url)
    }

    private func encodeTabs(_ tabs: [BrowserAgentTabSummary]) -> String {
        encode(["tabs": .array(tabs.map { .dictionary(jsonObject($0)) })])
    }

    private func encodeTab(_ tab: BrowserAgentTabSummary) -> String {
        encode(["tab": .dictionary(jsonObject(tab))])
    }

    private func encode(_ dictionary: [String: JSONValue]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(dictionary),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }

    private func jsonObject<T: Encodable>(_ value: T) -> [String: JSONValue] {
        guard let data = try? JSONEncoder().encode(value),
              let object = try? JSONDecoder().decode([String: JSONValue].self, from: data) else { return [:] }
        return object
    }

}
