import Foundation
import GRDB

public enum ToolApprovalPreferenceChange: Sendable {
    case enabled(Bool)
    case mode(ToolApprovalAutomationMode)
    case countdown(Int)
    case denialPolicy(ToolSmartApprovalDenialPolicy)
    case reviewerModelIdentifier(String)
    case automation(
        enabled: Bool? = nil,
        mode: ToolApprovalAutomationMode? = nil,
        countdown: Int? = nil,
        denialPolicy: ToolSmartApprovalDenialPolicy? = nil,
        reviewerModelIdentifier: String? = nil
    )
    case disableForTool(String, Bool)
    case clearDisabledTools
}

public enum ToolApprovalSettingsError: LocalizedError {
    case invalidValue, persistenceFailed
    public var errorDescription: String? { NSLocalizedString("工具审批设置更新失败，请重试。", comment: "") }
}

struct ToolApprovalPreferences: Sendable, Equatable {
    enum Keys {
        static let autoApproveEnabled = "tool.permission.autoApproveEnabled"
        static let approvalMode = "tool.permission.approvalMode"
        static let autoApproveCountdownSeconds = "tool.permission.autoApproveCountdownSeconds"
        static let disabledAutoApproveTools = "tool.permission.disabledAutoApproveTools"
        static let smartDenialPolicy = "tool.permission.smartDenialPolicy"
        static let reviewerModelIdentifier = "tool.permission.reviewerModelIdentifier"
    }

    let mode: ToolApprovalAutomationMode
    /// 保持倒计时自动批准开关语义兼容既有调用与测试
    var enabled: Bool { mode == .countdown }
    /// 当前是否启用了任一自动审批模式（AI 智能审批或倒计时自动批准）
    var isAutomationActive: Bool { mode != .manual }
    let countdown: Int
    let denialPolicy: ToolSmartApprovalDenialPolicy
    let reviewerModelIdentifier: String
    let disabledTools: [String]
    let disabledSet: Set<String>

    init(
        enabled: Bool? = nil,
        mode: ToolApprovalAutomationMode? = nil,
        countdown: Int,
        disabledTools: [String],
        denialPolicy: ToolSmartApprovalDenialPolicy = .askUser,
        reviewerModelIdentifier: String = ""
    ) {
        if let mode {
            self.mode = mode
        } else if let enabled {
            self.mode = enabled ? .countdown : .manual
        } else {
            self.mode = .manual
        }
        self.countdown = countdown > 0 ? min(30, countdown) : 8
        self.denialPolicy = denialPolicy
        self.reviewerModelIdentifier = reviewerModelIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        disabledSet = Set(disabledTools.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        self.disabledTools = disabledSet.sorted()
    }
}

struct ToolApprovalSettingsResult: Sendable {
    let revision: UInt64
    let preferences: ToolApprovalPreferences
}

actor ToolApprovalSettingsWorker {
    private var revision: UInt64 = 0
    private let read: @Sendable () throws -> ToolApprovalPreferences
    private let save: @Sendable (ToolApprovalPreferenceChange) throws -> ToolApprovalPreferences

    init(
        read: @escaping @Sendable () throws -> ToolApprovalPreferences = {
            guard let preferences = Persistence.withConfigDatabaseRead({ try ToolApprovalSettingsWorker.load(from: $0) }) else {
                throw ToolApprovalSettingsError.persistenceFailed
            }
            return preferences
        },
        save: @escaping @Sendable (ToolApprovalPreferenceChange) throws -> ToolApprovalPreferences = { change in
            guard let preferences = Persistence.withConfigDatabaseWrite({ try ToolApprovalSettingsWorker.update(change, in: $0) }) else {
                throw ToolApprovalSettingsError.persistenceFailed
            }
            return preferences
        }
    ) {
        self.read = read; self.save = save
    }

    func load() throws -> ToolApprovalSettingsResult {
        result(try read())
    }

    func update(_ change: ToolApprovalPreferenceChange) throws -> ToolApprovalSettingsResult {
        // 审批沿用原来的本机数据库键，不加入普通配置的快速同步白名单。
        return result(try save(change))
    }

    private func result(_ preferences: ToolApprovalPreferences) -> ToolApprovalSettingsResult {
        revision &+= 1
        return ToolApprovalSettingsResult(revision: revision, preferences: preferences)
    }

    nonisolated static func load(from db: Database) throws -> ToolApprovalPreferences {
        let legacyEnabled = try Int.fetchOne(db, sql: "SELECT value_integer FROM app_config WHERE key = ?", arguments: [ToolApprovalPreferences.Keys.autoApproveEnabled]) ?? 0
        let rawMode = try String.fetchOne(db, sql: "SELECT value_text FROM app_config WHERE key = ?", arguments: [ToolApprovalPreferences.Keys.approvalMode])
        let resolvedMode: ToolApprovalAutomationMode
        if let explicitMode = ToolApprovalAutomationMode.normalized(rawMode) {
            resolvedMode = explicitMode
        } else {
            resolvedMode = legacyEnabled != 0 ? .countdown : .manual
        }

        let countdown = try Int.fetchOne(db, sql: "SELECT value_integer FROM app_config WHERE key = ?", arguments: [ToolApprovalPreferences.Keys.autoApproveCountdownSeconds]) ?? 8
        let rawDenialPolicy = try String.fetchOne(db, sql: "SELECT value_text FROM app_config WHERE key = ?", arguments: [ToolApprovalPreferences.Keys.smartDenialPolicy])
        let reviewerModelID = try String.fetchOne(db, sql: "SELECT value_text FROM app_config WHERE key = ?", arguments: [ToolApprovalPreferences.Keys.reviewerModelIdentifier]) ?? ""
        let raw = try String.fetchOne(db, sql: "SELECT value_text FROM app_config WHERE key = ?", arguments: [ToolApprovalPreferences.Keys.disabledAutoApproveTools])
        let disabled: [String]
        if let raw {
            guard let decoded = AppConfigStore.decodeStringArray(from: raw) else { throw ToolApprovalSettingsError.invalidValue }
            disabled = decoded
        } else { disabled = [] }
        return ToolApprovalPreferences(
            mode: resolvedMode,
            countdown: countdown,
            disabledTools: disabled,
            denialPolicy: ToolSmartApprovalDenialPolicy.normalized(rawDenialPolicy),
            reviewerModelIdentifier: reviewerModelID
        )
    }

    nonisolated static func update(_ change: ToolApprovalPreferenceChange, in db: Database) throws -> ToolApprovalPreferences {
        let current = try load(from: db)
        switch change {
        case .enabled(let enabled):
            return try update(.mode(enabled ? .countdown : .manual), in: db)
        case .mode(let mode):
            try upsert(key: ToolApprovalPreferences.Keys.approvalMode, text: mode.rawValue, integer: nil, type: "text", in: db)
            try upsert(key: ToolApprovalPreferences.Keys.autoApproveEnabled, text: nil, integer: mode == .countdown ? 1 : 0, type: "bool", in: db)
            return try load(from: db)
        case .countdown(let seconds):
            guard (1...30).contains(seconds) else { throw ToolApprovalSettingsError.invalidValue }
            try upsert(key: ToolApprovalPreferences.Keys.autoApproveCountdownSeconds, text: nil, integer: seconds, type: "integer", in: db)
            return try load(from: db)
        case .denialPolicy(let policy):
            try upsert(key: ToolApprovalPreferences.Keys.smartDenialPolicy, text: policy.rawValue, integer: nil, type: "text", in: db)
            return try load(from: db)
        case .reviewerModelIdentifier(let identifier):
            let normalized = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
            try upsert(key: ToolApprovalPreferences.Keys.reviewerModelIdentifier, text: normalized, integer: nil, type: "text", in: db)
            return try load(from: db)
        case .automation(let enabled, let mode, let countdown, let denialPolicy, let reviewerModelIdentifier):
            let targetMode = mode ?? enabled.map { $0 ? ToolApprovalAutomationMode.countdown : .manual }
            guard targetMode != nil || countdown != nil || denialPolicy != nil || reviewerModelIdentifier != nil else {
                throw ToolApprovalSettingsError.invalidValue
            }
            if let countdown {
                guard (1...30).contains(countdown) else { throw ToolApprovalSettingsError.invalidValue }
                _ = try update(.countdown(countdown), in: db)
            }
            if let denialPolicy {
                _ = try update(.denialPolicy(denialPolicy), in: db)
            }
            if let reviewerModelIdentifier {
                _ = try update(.reviewerModelIdentifier(reviewerModelIdentifier), in: db)
            }
            if let targetMode {
                _ = try update(.mode(targetMode), in: db)
            }
            return try load(from: db)
        case .disableForTool(let name, let disabled):
            let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { throw ToolApprovalSettingsError.invalidValue }
            var names = current.disabledSet
            if disabled { names.insert(name) } else { names.remove(name) }
            try upsert(
                key: ToolApprovalPreferences.Keys.disabledAutoApproveTools,
                text: AppConfigStore.encodeStringArray(names.sorted()),
                integer: nil,
                type: "text",
                in: db
            )
            return try load(from: db)
        case .clearDisabledTools:
            try upsert(key: ToolApprovalPreferences.Keys.disabledAutoApproveTools, text: "[]", integer: nil, type: "text", in: db)
            return try load(from: db)
        }
    }

    nonisolated private static func upsert(
        key: String,
        text: String?,
        integer: Int?,
        type: String,
        in db: Database
    ) throws {
        try db.execute(sql: """
            INSERT INTO app_config (key, value_text, value_real, value_integer, type_hint, updated_at)
            VALUES (?, ?, NULL, ?, ?, ?)
            ON CONFLICT(key) DO UPDATE SET value_text = excluded.value_text, value_real = NULL,
                value_integer = excluded.value_integer, type_hint = excluded.type_hint, updated_at = excluded.updated_at
            """, arguments: [key, text, integer, type, Date().timeIntervalSince1970])
    }
}
