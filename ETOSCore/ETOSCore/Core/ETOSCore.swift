// ============================================================================
// ETOSCore.swift
// ============================================================================
// ETOS LLM Studio 核心模块通用文件
//
// 定义内容:
// - (当前为空，可用于存放核心层的扩展、辅助函数等)
// ============================================================================

import Foundation
import Combine
#if canImport(ObjectiveC)
import ObjectiveC
#endif

public enum AppLanguagePreference: String, CaseIterable, Identifiable {
    case system = "system"
    case simplifiedChinese = "zh-Hans"
    case traditionalChinese = "zh-Hant-HK"
    case english = "en"
    case japanese = "ja"
    case russian = "ru"
    case french = "fr"
    case spanish = "es"
    case arabic = "ar"

    public static let storageKey = "ui.appLanguage"
    public static let defaultLanguage: AppLanguagePreference = .system

    public var id: String { rawValue }

    public var localizationIdentifier: String? {
        switch self {
        case .system:
            return nil
        default:
            return rawValue
        }
    }

    public var localeIdentifier: String {
        switch self {
        case .system:
            return Locale.autoupdatingCurrent.identifier
        case .simplifiedChinese:
            return "zh_Hans"
        case .traditionalChinese:
            return "zh_Hant_HK"
        case .english:
            return "en"
        case .japanese:
            return "ja"
        case .russian:
            return "ru"
        case .french:
            return "fr"
        case .spanish:
            return "es"
        case .arabic:
            return "ar"
        }
    }

    public var nativeDisplayName: String {
        switch self {
        case .system:
            return NSLocalizedString("跟随系统", comment: "Follow system language option")
        case .simplifiedChinese:
            return "简体中文"
        case .traditionalChinese:
            return "繁體中文（香港）"
        case .english:
            return "English"
        case .japanese:
            return "日本語"
        case .russian:
            return "Русский"
        case .french:
            return "Français"
        case .spanish:
            return "Español"
        case .arabic:
            return "العربية"
        }
    }

    public static func resolved(rawValue: String) -> AppLanguagePreference {
        AppLanguagePreference(rawValue: rawValue) ?? defaultLanguage
    }

    public static func preferredLocale(rawValue: String) -> Locale {
        let preference = resolved(rawValue: rawValue)
        if preference == .system {
            return .autoupdatingCurrent
        }
        return Locale(identifier: preference.localeIdentifier)
    }

    public static var storedPreference: AppLanguagePreference {
        let rawValue = Persistence.readAppConfigText(key: AppConfigKey.appLanguage.rawValue) ?? defaultLanguage.rawValue
        return resolved(rawValue: rawValue)
    }
}

public enum AppLanguageRuntime {
    public static func applyConfiguredLanguage() {
        let rawValue = Persistence.readAppConfigText(key: AppConfigKey.appLanguage.rawValue)
            ?? (AppConfigStore.persistentSnapshot()[AppConfigKey.appLanguage.rawValue] as? String)
        apply(rawValue: rawValue ?? AppLanguagePreference.defaultLanguage.rawValue)
    }

    public static func apply(rawValue: String) {
        let preference = AppLanguagePreference.resolved(rawValue: rawValue)

        #if canImport(ObjectiveC)
        if object_getClass(Bundle.main) !== AppLanguageBundle.self {
            object_setClass(Bundle.main, AppLanguageBundle.self)
        }
        objc_setAssociatedObject(Bundle.main, &appLanguageSnapshotKey, nil, .OBJC_ASSOCIATION_RETAIN)

        if let identifier = preference.localizationIdentifier,
           let path = Bundle.main.path(forResource: identifier, ofType: "lproj"),
           let bundle = Bundle(path: path) {
            objc_setAssociatedObject(Bundle.main, &appLanguageBundleKey, bundle, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        } else {
            objc_setAssociatedObject(Bundle.main, &appLanguageBundleKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        #endif
    }

    @MainActor
    static func installCompressedSnapshot(_ snapshot: AppLocalizationSnapshot) {
        #if canImport(ObjectiveC)
        if object_getClass(Bundle.main) !== AppLanguageBundle.self {
            object_setClass(Bundle.main, AppLanguageBundle.self)
        }
        objc_setAssociatedObject(Bundle.main, &appLanguageBundleKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        objc_setAssociatedObject(Bundle.main, &appLanguageSnapshotKey, snapshot, .OBJC_ASSOCIATION_RETAIN)
        #endif
    }
}

#if canImport(ObjectiveC)
private var appLanguageBundleKey: UInt8 = 0
private var appLanguageSnapshotKey: UInt8 = 0

private final class AppLanguageBundle: Bundle, @unchecked Sendable {
    override func localizedString(forKey key: String, value: String?, table tableName: String?) -> String {
        if tableName == nil || tableName == "Localizable",
           let snapshot = objc_getAssociatedObject(self, &appLanguageSnapshotKey) as? AppLocalizationSnapshot {
            return snapshot.localizedString(forKey: key, value: value)
        }
        if let bundle = objc_getAssociatedObject(self, &appLanguageBundleKey) as? Bundle {
            return bundle.localizedString(forKey: key, value: value, table: tableName)
        }
        return super.localizedString(forKey: key, value: value, table: tableName)
    }
}
#endif

public enum ToolPermissionDecision: String, Sendable {
    case deny
    case allowOnce
    case allowForTool
    case allowAll
    case supplement
}

public struct ToolPermissionRequest: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let toolName: String
    public let displayName: String?
    public let arguments: String
    public let sourceSessionID: UUID?
    public let toolCallID: String?
    public let forcePrompt: Bool
    public let reviewMetadata: ToolApprovalReviewMetadata?
    public let autoReviewSummary: String?
    public let autoReviewRiskLevel: ToolSmartReviewRiskLevel?
    
    public init(
        id: UUID = UUID(),
        toolName: String,
        displayName: String?,
        arguments: String,
        sourceSessionID: UUID? = nil,
        toolCallID: String? = nil,
        forcePrompt: Bool = false,
        reviewMetadata: ToolApprovalReviewMetadata? = nil,
        autoReviewSummary: String? = nil,
        autoReviewRiskLevel: ToolSmartReviewRiskLevel? = nil
    ) {
        self.id = id
        self.toolName = toolName
        self.displayName = displayName
        self.arguments = arguments
        self.sourceSessionID = sourceSessionID
        self.toolCallID = toolCallID
        self.forcePrompt = forcePrompt
        self.reviewMetadata = reviewMetadata
        let trimmedSummary = autoReviewSummary?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.autoReviewSummary = (trimmedSummary?.isEmpty == false) ? trimmedSummary : nil
        self.autoReviewRiskLevel = autoReviewRiskLevel
    }

    func withAutoReviewFeedback(summary: String?, riskLevel: ToolSmartReviewRiskLevel?) -> ToolPermissionRequest {
        ToolPermissionRequest(
            id: id,
            toolName: toolName,
            displayName: displayName,
            arguments: arguments,
            sourceSessionID: sourceSessionID,
            toolCallID: toolCallID,
            forcePrompt: forcePrompt,
            reviewMetadata: reviewMetadata,
            autoReviewSummary: summary,
            autoReviewRiskLevel: riskLevel
        )
    }
}

public struct SessionMessageJumpTarget: Equatable, Sendable {
    public let sessionID: UUID
    public let messageOrdinal: Int

    public init(sessionID: UUID, messageOrdinal: Int) {
        self.sessionID = sessionID
        self.messageOrdinal = messageOrdinal
    }
}

@MainActor
public final class ToolPermissionCenter: ObservableObject {
    private static var sharedInstance: ToolPermissionCenter?
    public static var shared: ToolPermissionCenter {
        if let sharedInstance { return sharedInstance }
        let center = ToolPermissionCenter(defaults: .standard)
        sharedInstance = center
        return center
    }
    // 注意：这里必须使用系统合成的 objectWillChange，
    // 否则聊天里的工具审批弹窗与倒计时不会稳定自动刷新。
    
    @Published public private(set) var activeRequest: ToolPermissionRequest?
    @Published public private(set) var approvalMode: ToolApprovalAutomationMode
    /// 保持倒计时自动批准开关语义兼容既有调用与测试
    @Published public private(set) var autoApproveEnabled: Bool
    @Published public private(set) var autoApproveCountdownSeconds: Int
    @Published public private(set) var autoApproveRemainingSeconds: Int?
    @Published public private(set) var smartDenialPolicy: ToolSmartApprovalDenialPolicy
    @Published public private(set) var reviewerModelIdentifier: String
    @Published public private(set) var disabledAutoApproveTools: [String]
    @Published public private(set) var activeSmartReviewCount: Int = 0
    @Published public private(set) var autoPresentationBlockerIDs: Set<String> = []

    /// 当前是否开启了任一自动审批模式（AI 智能自动审批或倒计时自动批准）
    public var isAutomationActive: Bool {
        approvalMode != .manual
    }
    
    private var allowAll = false
    private var allowedTools: Set<String> = []
    private var disabledAutoApproveToolSet: Set<String>
    private var activeSessionModeOverride: SessionToolApprovalMode = .followGlobal
    private var queuedRequests: [QueuedRequest] = []
    private var activeContinuation: CheckedContinuation<ToolPermissionDecision, Never>?
    private var autoApproveTask: Task<Void, Never>?
    private var autoApproveCountdownID = UUID()
    private let defaults: UserDefaults

    private typealias DefaultsKey = ToolApprovalPreferences.Keys
    private let settingsWorker: ToolApprovalSettingsWorker
    private let smartEvaluator: any ToolSmartReviewEvaluating
    private let sessionApprovalModeResolver: @Sendable (UUID) -> SessionToolApprovalMode
    private var settingsRevision: UInt64 = 0
    private var settingsWritesInFlight = 0

    private let autoApproveCountdownMin = 1
    private let autoApproveCountdownMax = 30

    public var canAutoPresentRequestDetails: Bool {
        autoPresentationBlockerIDs.isEmpty
    }

    convenience init(
        defaults: UserDefaults,
        smartEvaluator: any ToolSmartReviewEvaluating = DefaultToolSmartApprovalEvaluator.shared,
        sessionApprovalModeResolver: @escaping @Sendable (UUID) -> SessionToolApprovalMode = { Persistence.sessionToolApprovalMode(sessionID: $0) }
    ) {
        self.init(
            defaults: defaults,
            preferences: Self.loadPreferences(defaults: defaults),
            smartEvaluator: smartEvaluator,
            sessionApprovalModeResolver: sessionApprovalModeResolver
        )
    }

    init(
        defaults: UserDefaults,
        preferences: ToolApprovalPreferences,
        settingsWorker: ToolApprovalSettingsWorker = ToolApprovalSettingsWorker(),
        smartEvaluator: any ToolSmartReviewEvaluating = DefaultToolSmartApprovalEvaluator.shared,
        sessionApprovalModeResolver: @escaping @Sendable (UUID) -> SessionToolApprovalMode = { Persistence.sessionToolApprovalMode(sessionID: $0) }
    ) {
        self.defaults = defaults
        self.settingsWorker = settingsWorker
        self.smartEvaluator = smartEvaluator
        self.sessionApprovalModeResolver = sessionApprovalModeResolver
        approvalMode = preferences.mode
        autoApproveEnabled = preferences.enabled
        autoApproveCountdownSeconds = preferences.countdown
        smartDenialPolicy = preferences.denialPolicy
        reviewerModelIdentifier = preferences.reviewerModelIdentifier
        disabledAutoApproveToolSet = preferences.disabledSet
        disabledAutoApproveTools = preferences.disabledTools
    }

    nonisolated private static func loadPreferences(defaults: UserDefaults) -> ToolApprovalPreferences {
        let legacyEnabled = boolValue(forKey: DefaultsKey.autoApproveEnabled, defaults: defaults, defaultValue: false)
        let explicitMode = ToolApprovalAutomationMode.normalized(textValue(forKey: DefaultsKey.approvalMode, defaults: defaults))
        let rawDenialPolicy = textValue(forKey: DefaultsKey.smartDenialPolicy, defaults: defaults)
        let reviewerModelID = textValue(forKey: DefaultsKey.reviewerModelIdentifier, defaults: defaults) ?? ""
        return ToolApprovalPreferences(
            mode: explicitMode ?? (legacyEnabled ? .countdown : .manual),
            countdown: integerValue(forKey: DefaultsKey.autoApproveCountdownSeconds, defaults: defaults, defaultValue: 8),
            disabledTools: stringArrayValue(forKey: DefaultsKey.disabledAutoApproveTools, defaults: defaults),
            denialPolicy: ToolSmartApprovalDenialPolicy.normalized(rawDenialPolicy),
            reviewerModelIdentifier: reviewerModelID
        )
    }

    public static func prepareSharedInBackground() async -> ToolPermissionCenter {
        if let sharedInstance { return sharedInstance }
        let preferences = await Task.detached(priority: .userInitiated) { loadPreferences(defaults: .standard) }.value
        if let sharedInstance { return sharedInstance }
        let center = ToolPermissionCenter(defaults: .standard, preferences: preferences)
        sharedInstance = center
        return center
    }

    public func updatePreferencesInBackground(_ change: ToolApprovalPreferenceChange) async throws {
        settingsWritesInFlight += 1
        cancelAutoApproveCountdown()
        var saved = false
        defer {
            settingsWritesInFlight -= 1
            if saved, settingsWritesInFlight == 0, let activeRequest { scheduleAutoApproveIfNeeded(for: activeRequest) }
        }
        let result = try await settingsWorker.update(change)
        applyPreferences(result)
        saved = true
    }

    public func reloadPreferencesInBackground() async throws {
        // 数据库已被替换时先停止旧授权计时，读取失败也不能沿用旧库的自动批准。
        approvalMode = .manual
        autoApproveEnabled = false
        cancelAutoApproveCountdown()
        allowAll = false
        allowedTools.removeAll()
        let result = try await settingsWorker.load()
        guard !Task.isCancelled else { return }
        applyPreferences(result)
    }

    private func applyPreferences(_ result: ToolApprovalSettingsResult) {
        guard result.revision > settingsRevision else { return }
        settingsRevision = result.revision
        approvalMode = result.preferences.mode
        autoApproveEnabled = result.preferences.enabled
        autoApproveCountdownSeconds = result.preferences.countdown
        smartDenialPolicy = result.preferences.denialPolicy
        reviewerModelIdentifier = result.preferences.reviewerModelIdentifier
        disabledAutoApproveToolSet = result.preferences.disabledSet
        disabledAutoApproveTools = result.preferences.disabledTools
        if let activeRequest { scheduleAutoApproveIfNeeded(for: activeRequest) }
        else { cancelAutoApproveCountdown() }
    }

    public func effectiveApprovalMode(for sessionID: UUID?) -> ToolApprovalAutomationMode {
        guard let sessionID else { return approvalMode }
        return sessionApprovalModeResolver(sessionID).resolvedMode(globalMode: approvalMode)
    }

    public func isAutomationActive(for sessionID: UUID?) -> Bool {
        effectiveApprovalMode(for: sessionID) != .manual
    }

    public func requestPermissionOutcome(
        toolName: String,
        displayName: String?,
        arguments: String,
        sourceSessionID: UUID? = nil,
        toolCallID: String? = nil,
        forcePrompt: Bool = false,
        reviewMetadata: ToolApprovalReviewMetadata? = nil
    ) async -> ToolPermissionOutcome {
        guard !Task.isCancelled else { return ToolPermissionOutcome(decision: .deny) }
        if !forcePrompt, allowAll || allowedTools.contains(toolName) {
            return ToolPermissionOutcome(decision: .allowOnce)
        }

        var request = ToolPermissionRequest(
            toolName: toolName,
            displayName: displayName,
            arguments: arguments,
            sourceSessionID: sourceSessionID,
            toolCallID: toolCallID,
            forcePrompt: forcePrompt,
            reviewMetadata: reviewMetadata
        )

        let sessionMode: SessionToolApprovalMode
        if let sourceSessionID {
            let resolver = sessionApprovalModeResolver
            sessionMode = await Task.detached(priority: .userInitiated) {
                resolver(sourceSessionID)
            }.value
        } else {
            sessionMode = .followGlobal
        }

        let resolvedMode: ToolApprovalAutomationMode
        if settingsWritesInFlight > 0 || isAutoApproveDisabled(for: toolName) {
            resolvedMode = .manual
        } else {
            resolvedMode = sessionMode.resolvedMode(globalMode: approvalMode)
        }

        guard !Task.isCancelled else { return ToolPermissionOutcome(decision: .deny) }

        if resolvedMode == .smartAuto {
            activeSmartReviewCount += 1
            let configuredModelID = reviewerModelIdentifier
            let evaluator = smartEvaluator
            let assessment = await evaluator.evaluate(
                request: request,
                reviewerModelIdentifier: configuredModelID
            )
            activeSmartReviewCount = max(0, activeSmartReviewCount - 1)

            guard !Task.isCancelled else { return ToolPermissionOutcome(decision: .deny) }

            // 审查返回后再次核对工具未在等待期间被排除、且后台无未决设置写入
            if assessment.decision == .allow,
               settingsWritesInFlight == 0,
               !isAutoApproveDisabled(for: toolName) {
                return ToolPermissionOutcome(decision: .allowOnce)
            }

            let fallbackReason = assessment.reason ?? NSLocalizedString(
                "tool.approval.reason.defaultDenied",
                value: "This operation could not be verified as safe for automatic execution.",
                comment: "Default fallback reason when smart auto-review denies"
            )
            if smartDenialPolicy == .rejectToModel {
                return ToolPermissionOutcome(
                    decision: .deny,
                    autoReviewRejectionReason: fallbackReason
                )
            }

            request = request.withAutoReviewFeedback(
                summary: fallbackReason,
                riskLevel: assessment.riskLevel
            )
        }

        let decision = await enqueueManualPermissionRequest(request, sessionModeOverride: sessionMode)
        return ToolPermissionOutcome(decision: decision)
    }

    public func requestPermission(
        toolName: String,
        displayName: String?,
        arguments: String,
        sourceSessionID: UUID? = nil,
        toolCallID: String? = nil,
        forcePrompt: Bool = false,
        reviewMetadata: ToolApprovalReviewMetadata? = nil
    ) async -> ToolPermissionDecision {
        await requestPermissionOutcome(
            toolName: toolName,
            displayName: displayName,
            arguments: arguments,
            sourceSessionID: sourceSessionID,
            toolCallID: toolCallID,
            forcePrompt: forcePrompt,
            reviewMetadata: reviewMetadata
        ).decision
    }

    private func enqueueManualPermissionRequest(
        _ request: ToolPermissionRequest,
        sessionModeOverride: SessionToolApprovalMode
    ) async -> ToolPermissionDecision {
        let decision: ToolPermissionDecision = await withTaskCancellationHandler {
            guard !Task.isCancelled else { return .deny }
            return await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: .deny)
                    return
                }
                if activeRequest == nil {
                    activeRequest = request
                    activeSessionModeOverride = sessionModeOverride
                    activeContinuation = continuation
                    scheduleAutoApproveIfNeeded(for: request)
                } else {
                    queuedRequests.append(QueuedRequest(
                        request: request,
                        sessionModeOverride: sessionModeOverride,
                        continuation: continuation
                    ))
                }
            }
        } onCancel: { [weak self] in
            Task { @MainActor [weak self] in
                self?.cancelRequest(withID: request.id)
            }
        }
        return Task.isCancelled ? .deny : decision
    }

    /// 只解决调用方实际展示的请求，避免迟到或重复的按钮事件误批下一条排队请求。
    @discardableResult
    public func resolveRequest(
        withID requestID: UUID,
        decision: ToolPermissionDecision
    ) -> Bool {
        guard let activeRequest, activeRequest.id == requestID else { return false }
        cancelAutoApproveCountdown()
        
        switch decision {
        case .allowAll where !activeRequest.forcePrompt:
            allowAll = true
        case .allowForTool where !activeRequest.forcePrompt:
            allowedTools.insert(activeRequest.toolName)
        case .deny, .allowOnce, .allowForTool, .allowAll, .supplement:
            break
        }
        
        activeContinuation?.resume(returning: decision)
        activeContinuation = nil
        self.activeRequest = nil
        advanceQueueIfNeeded()
        return true
    }

    public func setApprovalMode(_ mode: ToolApprovalAutomationMode) {
        approvalMode = mode
        autoApproveEnabled = (mode == .countdown)
        Self.save(mode.rawValue, forKey: DefaultsKey.approvalMode, defaults: defaults)
        Self.save(mode == .countdown, forKey: DefaultsKey.autoApproveEnabled, defaults: defaults)
        if let activeRequest {
            scheduleAutoApproveIfNeeded(for: activeRequest)
        } else {
            cancelAutoApproveCountdown()
        }
    }

    public func setAutoApproveEnabled(_ enabled: Bool) {
        setApprovalMode(enabled ? .countdown : .manual)
    }

    public func setSmartDenialPolicy(_ policy: ToolSmartApprovalDenialPolicy) {
        smartDenialPolicy = policy
        Self.save(policy.rawValue, forKey: DefaultsKey.smartDenialPolicy, defaults: defaults)
    }

    public func setReviewerModelIdentifier(_ identifier: String) {
        let normalized = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        reviewerModelIdentifier = normalized
        Self.save(normalized, forKey: DefaultsKey.reviewerModelIdentifier, defaults: defaults)
    }

    public func setAutoApproveCountdownSeconds(_ seconds: Int) {
        let sanitized = min(max(seconds, autoApproveCountdownMin), autoApproveCountdownMax)
        autoApproveCountdownSeconds = sanitized
        Self.save(sanitized, forKey: DefaultsKey.autoApproveCountdownSeconds, defaults: defaults)
        if let activeRequest {
            scheduleAutoApproveIfNeeded(for: activeRequest)
        }
    }

    public func isAutoApproveDisabled(for toolName: String) -> Bool {
        let normalized = toolName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return false }
        return disabledAutoApproveToolSet.contains(normalized)
    }

    public func setAutoApproveDisabled(_ disabled: Bool, for toolName: String) {
        let normalized = toolName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return }
        if disabled {
            disabledAutoApproveToolSet.insert(normalized)
        } else {
            disabledAutoApproveToolSet.remove(normalized)
        }
        persistDisabledAutoApproveTools()
        if let activeRequest, activeRequest.toolName == normalized {
            scheduleAutoApproveIfNeeded(for: activeRequest)
        }
    }

    public func clearDisabledAutoApproveTools() {
        disabledAutoApproveToolSet.removeAll()
        persistDisabledAutoApproveTools()
        if let activeRequest {
            scheduleAutoApproveIfNeeded(for: activeRequest)
        }
    }

    public func disableAutoApproveForActiveTool() {
        guard let activeRequest else { return }
        setAutoApproveDisabled(true, for: activeRequest.toolName)
    }

    public func autoApproveRemainingSeconds(for request: ToolPermissionRequest) -> Int? {
        guard activeRequest?.id == request.id else { return nil }
        return autoApproveRemainingSeconds
    }

    public func setAutoPresentationBlocked(_ blocked: Bool, reason: String) {
        let normalizedReason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedReason.isEmpty else { return }

        var updatedBlockers = autoPresentationBlockerIDs
        if blocked {
            updatedBlockers.insert(normalizedReason)
        } else {
            updatedBlockers.remove(normalizedReason)
        }

        guard updatedBlockers != autoPresentationBlockerIDs else { return }
        autoPresentationBlockerIDs = updatedBlockers
    }

    public func hasAutoPresentationBlockers(excluding excludedIDs: Set<String> = []) -> Bool {
        !autoPresentationBlockerIDs.subtracting(excludedIDs).isEmpty
    }
    
    private func advanceQueueIfNeeded() {
        guard self.activeRequest == nil, !queuedRequests.isEmpty else { return }
        while !queuedRequests.isEmpty {
            let next = queuedRequests.removeFirst()
            if !next.request.forcePrompt,
               allowAll || allowedTools.contains(next.request.toolName) {
                next.continuation.resume(returning: .allowOnce)
                continue
            }
            self.activeRequest = next.request
            self.activeSessionModeOverride = next.sessionModeOverride
            activeContinuation = next.continuation
            scheduleAutoApproveIfNeeded(for: next.request)
            break
        }
        if self.activeRequest == nil {
            activeSessionModeOverride = .followGlobal
            cancelAutoApproveCountdown()
        }
    }

    private func scheduleAutoApproveIfNeeded(for request: ToolPermissionRequest) {
        cancelAutoApproveCountdown()
        let effectiveMode = activeSessionModeOverride.resolvedMode(globalMode: approvalMode)
        guard !request.forcePrompt,
              settingsWritesInFlight == 0,
              effectiveMode == .countdown,
              !isAutoApproveDisabled(for: request.toolName),
              autoApproveCountdownSeconds > 0 else {
            return
        }

        autoApproveRemainingSeconds = autoApproveCountdownSeconds
        let requestID = request.id
        let countdownID = autoApproveCountdownID
        autoApproveTask = Task { [weak self] in
            guard let self else { return }
            var remaining = autoApproveCountdownSeconds
            while remaining > 0 {
                do {
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                } catch {
                    return
                }
                if Task.isCancelled {
                    return
                }
                remaining -= 1
                await MainActor.run {
                    guard self.activeRequest?.id == requestID, self.autoApproveCountdownID == countdownID else { return }
                    self.autoApproveRemainingSeconds = remaining
                }
            }

            await MainActor.run {
                // 同一请求可能重新计时，旧计时器最后一次回调不能批准新的倒计时。
                guard self.activeRequest?.id == requestID, self.autoApproveCountdownID == countdownID, !Task.isCancelled else { return }
                self.resolveRequest(withID: requestID, decision: .allowOnce)
            }
        }
    }

    private func cancelRequest(withID requestID: UUID) {
        if activeRequest?.id == requestID {
            cancelAutoApproveCountdown()
            activeContinuation?.resume(returning: .deny)
            activeContinuation = nil
            activeRequest = nil
            activeSessionModeOverride = .followGlobal
            advanceQueueIfNeeded()
            return
        }

        guard let index = queuedRequests.firstIndex(where: { $0.request.id == requestID }) else {
            return
        }
        let cancelled = queuedRequests.remove(at: index)
        cancelled.continuation.resume(returning: .deny)
    }

    private func cancelAutoApproveCountdown() {
        autoApproveCountdownID = UUID()
        autoApproveTask?.cancel()
        autoApproveTask = nil
        autoApproveRemainingSeconds = nil
    }

    private func persistDisabledAutoApproveTools() {
        disabledAutoApproveTools = disabledAutoApproveToolSet.sorted()
        Self.save(disabledAutoApproveTools, forKey: DefaultsKey.disabledAutoApproveTools, defaults: defaults)
    }

    nonisolated private static func usesDatabase(defaults: UserDefaults) -> Bool {
        defaults === UserDefaults.standard
    }

    nonisolated private static func textValue(forKey key: String, defaults: UserDefaults) -> String? {
        guard usesDatabase(defaults: defaults) else {
            return defaults.string(forKey: key)
        }
        AppConfigLegacyUserDefaultsMigration.migrateStandardUserDefaults()
        return Persistence.readAppConfigText(key: key)
    }

    nonisolated private static func boolValue(forKey key: String, defaults: UserDefaults, defaultValue: Bool) -> Bool {
        guard usesDatabase(defaults: defaults) else {
            return defaults.object(forKey: key) as? Bool ?? defaultValue
        }
        AppConfigLegacyUserDefaultsMigration.migrateStandardUserDefaults()
        if let stored = Persistence.readAppConfigInteger(key: key) {
            return stored != 0
        }
        return defaultValue
    }

    nonisolated private static func integerValue(forKey key: String, defaults: UserDefaults, defaultValue: Int) -> Int {
        guard usesDatabase(defaults: defaults) else {
            return defaults.object(forKey: key) as? Int ?? defaultValue
        }
        AppConfigLegacyUserDefaultsMigration.migrateStandardUserDefaults()
        if let stored = Persistence.readAppConfigInteger(key: key) {
            return stored
        }
        return defaultValue
    }

    nonisolated private static func stringArrayValue(forKey key: String, defaults: UserDefaults) -> [String] {
        guard usesDatabase(defaults: defaults) else {
            return defaults.stringArray(forKey: key) ?? []
        }
        AppConfigLegacyUserDefaultsMigration.migrateStandardUserDefaults()
        if let stored = Persistence.readAppConfigText(key: key),
           let decoded = decodeStringArray(stored) {
            return decoded
        }
        return []
    }

    private static func save(_ value: String, forKey key: String, defaults: UserDefaults) {
        guard usesDatabase(defaults: defaults) else {
            defaults.set(value, forKey: key)
            return
        }
        Persistence.writeAppConfig(key: key, text: value, typeHint: "text")
    }

    private static func save(_ value: Bool, forKey key: String, defaults: UserDefaults) {
        guard usesDatabase(defaults: defaults) else {
            defaults.set(value, forKey: key)
            return
        }
        Persistence.writeAppConfig(key: key, integer: value ? 1 : 0, typeHint: "bool")
    }

    private static func save(_ value: Int, forKey key: String, defaults: UserDefaults) {
        guard usesDatabase(defaults: defaults) else {
            defaults.set(value, forKey: key)
            return
        }
        Persistence.writeAppConfig(key: key, integer: value, typeHint: "integer")
    }

    private static func save(_ value: [String], forKey key: String, defaults: UserDefaults) {
        guard usesDatabase(defaults: defaults) else {
            defaults.set(value, forKey: key)
            return
        }
        guard let encoded = encodeStringArray(value) else { return }
        Persistence.writeAppConfig(key: key, text: encoded, typeHint: "text")
    }

    private static func encodeStringArray(_ value: [String]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    nonisolated private static func decodeStringArray(_ value: String) -> [String]? {
        guard let data = value.data(using: .utf8) else { return nil }
        guard let object = try? JSONSerialization.jsonObject(with: data) else { return nil }
        return object as? [String]
    }
}

private struct QueuedRequest {
    let request: ToolPermissionRequest
    let sessionModeOverride: SessionToolApprovalMode
    let continuation: CheckedContinuation<ToolPermissionDecision, Never>
}
