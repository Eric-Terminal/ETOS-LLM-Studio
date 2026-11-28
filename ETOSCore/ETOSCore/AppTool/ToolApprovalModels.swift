// ============================================================================
// ToolApprovalModels.swift
// ============================================================================
// ETOS LLM Studio
//
// 定义统一的工具审批模式、会话级覆盖策略、AI 智能审查结果与通用审批上下文元数据。
// ============================================================================

import Foundation

/// 全局工具审批自动化模式
public enum ToolApprovalAutomationMode: String, CaseIterable, Identifiable, Codable, Sendable {
    /// 每次需要审批的工具均等待人工确认
    case manual = "manual"
    /// 先过本地零开销确定性快筛，再由审查模型结合对话意图与工具定义自动判断
    case smartAuto = "smart_auto"
    /// 在设定秒数内无人工操作则按倒计时自动放行（强制确认项除外）
    case countdown = "countdown"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .manual:
            return NSLocalizedString("tool.approval.mode.manual", value: "Manual Approval", comment: "Manual tool approval mode")
        case .smartAuto:
            return NSLocalizedString("tool.approval.mode.smartAuto", value: "AI Smart Auto-Approval", comment: "AI smart tool auto-approval mode")
        case .countdown:
            return NSLocalizedString("tool.approval.mode.countdown", value: "Countdown Auto-Approve", comment: "Countdown tool auto-approve mode")
        }
    }

    public var summaryText: String {
        switch self {
        case .manual:
            return NSLocalizedString(
                "tool.approval.mode.manual.summary",
                value: "Prompt for confirmation whenever a tool requires approval.",
                comment: "Manual tool approval mode summary"
            )
        case .smartAuto:
            return NSLocalizedString(
                "tool.approval.mode.smartAuto.summary",
                value: "Fast-pass safe read-only operations locally, and let the reviewer model evaluate side effects against your instructions.",
                comment: "AI smart tool auto-approval mode summary"
            )
        case .countdown:
            return NSLocalizedString(
                "tool.approval.mode.countdown.summary",
                value: "Automatically allow non-forced tool calls when the countdown finishes.",
                comment: "Countdown tool auto-approve mode summary"
            )
        }
    }

    public static func normalized(_ rawValue: String?) -> ToolApprovalAutomationMode? {
        guard let rawValue else { return nil }
        return ToolApprovalAutomationMode(rawValue: rawValue.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

/// 单个聊天会话的工具审批模式覆盖策略
public enum SessionToolApprovalMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case followGlobal = "follow_global"
    case manual = "manual"
    case smartAuto = "smart_auto"
    case countdown = "countdown"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .followGlobal:
            return NSLocalizedString("tool.approval.sessionMode.followGlobal", value: "Follow Global", comment: "Follow global tool approval mode")
        case .manual:
            return ToolApprovalAutomationMode.manual.displayName
        case .smartAuto:
            return ToolApprovalAutomationMode.smartAuto.displayName
        case .countdown:
            return ToolApprovalAutomationMode.countdown.displayName
        }
    }

    public func resolvedMode(globalMode: ToolApprovalAutomationMode) -> ToolApprovalAutomationMode {
        switch self {
        case .followGlobal:
            return globalMode
        case .manual:
            return .manual
        case .smartAuto:
            return .smartAuto
        case .countdown:
            return .countdown
        }
    }
}

/// AI 智能自动审查未通过（或审查异常）时的处理方式
public enum ToolSmartApprovalDenialPolicy: String, CaseIterable, Identifiable, Codable, Sendable {
    /// 转交人工审批，并在审批卡片上展示 AI 给出的风险原因
    case askUser = "ask_user"
    /// 无人值守时直接拒绝调用，并将拒绝原因返回给主模型以引导安全替代方案
    case rejectToModel = "reject_to_model"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .askUser:
            return NSLocalizedString(
                "tool.approval.denialPolicy.askUser",
                value: "Ask Me with Risk Reason",
                comment: "Fallback to manual approval when smart review denies"
            )
        case .rejectToModel:
            return NSLocalizedString(
                "tool.approval.denialPolicy.rejectToModel",
                value: "Reject Directly to Model (Unattended)",
                comment: "Reject directly and return reason to model when smart review denies"
            )
        }
    }

    public static func normalized(_ rawValue: String?) -> ToolSmartApprovalDenialPolicy {
        guard let rawValue,
              let policy = ToolSmartApprovalDenialPolicy(rawValue: rawValue.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return .askUser
        }
        return policy
    }
}

/// 智能审查识别出的风险等级
public enum ToolSmartReviewRiskLevel: String, Codable, Sendable, Equatable {
    case low = "low"
    case medium = "medium"
    case high = "high"

    public var displayName: String {
        switch self {
        case .low:
            return NSLocalizedString("tool.approval.risk.low", value: "Low Risk", comment: "Low risk badge")
        case .medium:
            return NSLocalizedString("tool.approval.risk.medium", value: "Medium Risk", comment: "Medium risk badge")
        case .high:
            return NSLocalizedString("tool.approval.risk.high", value: "High Risk", comment: "High risk badge")
        }
    }
}

/// 单次工具调用的智能安全审查结论
public struct ToolSmartReviewAssessment: Equatable, Sendable {
    public enum Decision: String, Codable, Sendable, Equatable {
        case allow = "allow"
        case deny = "deny"
    }

    public enum Source: String, Codable, Sendable, Equatable {
        case staticFastPass = "static_fast_pass"
        case staticGuardrail = "static_guardrail"
        case aiModel = "ai_model"
        case reviewerFailure = "reviewer_failure"
    }

    public let riskLevel: ToolSmartReviewRiskLevel
    public let decision: Decision
    public let reason: String?
    public let source: Source

    public init(
        riskLevel: ToolSmartReviewRiskLevel,
        decision: Decision,
        reason: String? = nil,
        source: Source
    ) {
        self.riskLevel = riskLevel
        self.decision = decision
        let trimmed = reason?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.reason = (trimmed?.isEmpty == false) ? trimmed : nil
        self.source = source
    }
}

/// 调用方向通用审批中心提供的可选工具定义与执行上下文元数据。
/// 即使调用方未显式提供，智能审查器也会尝试按工具名自动补齐描述与参数 Schema。
public struct ToolApprovalReviewMetadata: Equatable, Sendable {
    public let categoryHint: String?
    public let toolDescription: String?
    public let parametersSchemaJSON: String?
    public let workingDirectory: String?
    public let matchedCommandRuleName: String?

    public init(
        categoryHint: String? = nil,
        toolDescription: String? = nil,
        parametersSchemaJSON: String? = nil,
        workingDirectory: String? = nil,
        matchedCommandRuleName: String? = nil
    ) {
        self.categoryHint = categoryHint
        self.toolDescription = toolDescription
        self.parametersSchemaJSON = parametersSchemaJSON
        self.workingDirectory = workingDirectory
        self.matchedCommandRuleName = matchedCommandRuleName
    }
}

/// 包含无人值守自动审查拒绝原因的完整审批结果
public struct ToolPermissionOutcome: Equatable, Sendable {
    public let decision: ToolPermissionDecision
    public let autoReviewRejectionReason: String?

    public init(decision: ToolPermissionDecision, autoReviewRejectionReason: String? = nil) {
        self.decision = decision
        let trimmed = autoReviewRejectionReason?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.autoReviewRejectionReason = (trimmed?.isEmpty == false) ? trimmed : nil
    }

    public var isAllowed: Bool {
        switch decision {
        case .allowOnce, .allowForTool, .allowAll:
            return true
        case .deny, .supplement:
            return false
        }
    }

    /// 生成写回给主模型的拒绝文本：若由无人值守自动审查拦截，则附带明确原因帮助模型收敛到安全方案。
    public func formattedDenialMessage(toolLabel: String, fallbackUserDeniedText: String) -> String {
        guard decision == .deny, let reason = autoReviewRejectionReason, !reason.isEmpty else {
            return fallbackUserDeniedText
        }
        return String(
            format: NSLocalizedString(
                "tool.approval.autoRejectedWithReason",
                value: "%@ was blocked by automatic safety review: %@",
                comment: "Tool result when unattended smart auto-review rejects a tool call"
            ),
            toolLabel,
            reason
        )
    }
}
