// ============================================================================
// LocalLinuxBackgroundLifecyclePolicy.swift
// ============================================================================
// ETOS LLM Studio
//
// 定义 iOS 与 watchOS 在切入后台期间，如何结合短期后台窗口与长程后台保活
// （位置活动、等待音/朗读音频、watchOS 扩展运行时）决定本地 Linux、
// 本地 Stdio MCP 及 Browser Agent 任务的继续执行与挂起收尾。
// ============================================================================

import Foundation

public enum LocalLinuxBackgroundKeepAliveDecision: Equatable, Sendable {
    /// 继续在后台运行，不中断活跃的本地运行时任务。
    case keepRunning
    /// 系统即将冻结进程且不存在持续后台保活，立即中断并记录挂起归因。
    case interruptForSuspension
}

public struct LocalLinuxBackgroundKeepAliveState: Equatable, Sendable {
    public var isInBackground: Bool
    public var hasActiveRuntimeWork: Bool
    public var hasLocationKeepAlive: Bool
    public var hasAudioKeepAlive: Bool
    public var hasExtendedRuntimeKeepAlive: Bool

    public init(
        isInBackground: Bool,
        hasActiveRuntimeWork: Bool,
        hasLocationKeepAlive: Bool,
        hasAudioKeepAlive: Bool,
        hasExtendedRuntimeKeepAlive: Bool = false
    ) {
        self.isInBackground = isInBackground
        self.hasActiveRuntimeWork = hasActiveRuntimeWork
        self.hasLocationKeepAlive = hasLocationKeepAlive
        self.hasAudioKeepAlive = hasAudioKeepAlive
        self.hasExtendedRuntimeKeepAlive = hasExtendedRuntimeKeepAlive
    }

    /// 是否存在能够跨过常规后台挂起时限的持续保活能力。
    public var hasContinuousKeepAlive: Bool {
        hasLocationKeepAlive || hasAudioKeepAlive || hasExtendedRuntimeKeepAlive
    }
}

public enum LocalLinuxBackgroundLifecyclePolicy {
    /// 结合运行时快照与调度器实时状态，判断是否存在需要后台守护的本地任务。
    public static func hasActiveRuntimeWork(
        snapshot: LocalLinuxRuntimeSnapshot?,
        schedulerHasActiveJobs: Bool
    ) -> Bool {
        if schedulerHasActiveJobs {
            return true
        }
        guard let snapshot else {
            return false
        }
        return snapshot.activeJobCount > 0
            || snapshot.activeTerminalCount > 0
            || snapshot.activeMCPProcessCount > 0
    }

    /// 判断 iOS 在后台是否应按需申请短期收尾任务断言（`UIApplication.beginBackgroundTask`）。
    public static func shouldBeginShortBackgroundTask(
        state: LocalLinuxBackgroundKeepAliveState,
        hasActiveBackgroundTask: Bool,
        hasExhaustedShortBackgroundWindow: Bool
    ) -> Bool {
        state.isInBackground
            && state.hasActiveRuntimeWork
            && !hasActiveBackgroundTask
            && !hasExhaustedShortBackgroundWindow
    }

    /// iOS 短期后台任务断言到期时，决定是否中断活跃的本地任务。
    /// 当用户已开启定位或音频长程保活时，短期断言只需归还给系统，不能误杀仍在长程运行的任务。
    public static func decisionOnShortBackgroundTaskExpiration(
        state: LocalLinuxBackgroundKeepAliveState
    ) -> LocalLinuxBackgroundKeepAliveDecision {
        guard state.isInBackground, state.hasActiveRuntimeWork else {
            return .keepRunning
        }
        return state.hasContinuousKeepAlive ? .keepRunning : .interruptForSuspension
    }

    /// 进入后台或后台保活状态变化时，决定是否需要立即中断本地任务。
    public static func decisionOnBackgroundStateChange(
        state: LocalLinuxBackgroundKeepAliveState,
        hasShortBackgroundTaskGraceWindow: Bool,
        hasExhaustedShortBackgroundWindow: Bool
    ) -> LocalLinuxBackgroundKeepAliveDecision {
        guard state.isInBackground, state.hasActiveRuntimeWork else {
            return .keepRunning
        }
        if state.hasContinuousKeepAlive {
            return .keepRunning
        }
        if hasShortBackgroundTaskGraceWindow && !hasExhaustedShortBackgroundWindow {
            return .keepRunning
        }
        return .interruptForSuspension
    }
}
