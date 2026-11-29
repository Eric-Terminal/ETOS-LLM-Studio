// ============================================================================
// LocalLinuxBackgroundLifecyclePolicyTests.swift
// ============================================================================
// ETOS LLM Studio
//
// 验证 iOS 与 watchOS 在切屏后台连续自动审批与多轮工具执行场景下的
// 本地 Linux / 本地 Stdio MCP / Browser Agent 生命周期保护与挂起收尾策略。
// ============================================================================

import Foundation
import Testing
@testable import ETOSCore

@Suite("本地 Linux 后台保活与挂起收尾策略测试")
struct LocalLinuxBackgroundLifecyclePolicyTests {

    @Test("切后台后后续轮次新启动的命令、终端与本地 MCP 均被识别为活跃任务")
    func detectsActiveRuntimeWorkAcrossSnapshotAndScheduler() {
        let idleSnapshot = LocalLinuxRuntimeSnapshot(phase: .ready)
        #expect(
            !LocalLinuxBackgroundLifecyclePolicy.hasActiveRuntimeWork(
                snapshot: nil,
                schedulerHasActiveJobs: false
            )
        )
        #expect(
            !LocalLinuxBackgroundLifecyclePolicy.hasActiveRuntimeWork(
                snapshot: idleSnapshot,
                schedulerHasActiveJobs: false
            )
        )
        #expect(
            LocalLinuxBackgroundLifecyclePolicy.hasActiveRuntimeWork(
                snapshot: idleSnapshot,
                schedulerHasActiveJobs: true
            )
        )
        #expect(
            LocalLinuxBackgroundLifecyclePolicy.hasActiveRuntimeWork(
                snapshot: LocalLinuxRuntimeSnapshot(phase: .ready, activeJobCount: 1),
                schedulerHasActiveJobs: false
            )
        )
        #expect(
            LocalLinuxBackgroundLifecyclePolicy.hasActiveRuntimeWork(
                snapshot: LocalLinuxRuntimeSnapshot(phase: .ready, activeTerminalCount: 1),
                schedulerHasActiveJobs: false
            )
        )
        #expect(
            LocalLinuxBackgroundLifecyclePolicy.hasActiveRuntimeWork(
                snapshot: LocalLinuxRuntimeSnapshot(phase: .ready, activeMCPProcessCount: 1),
                schedulerHasActiveJobs: false
            )
        )
    }

    @Test("iOS 仅在后台有活跃任务且短期窗口未耗尽时按需申领短期后台断言")
    func requestsShortBackgroundTaskOnDemand() {
        let activeBackgroundState = LocalLinuxBackgroundKeepAliveState(
            isInBackground: true,
            hasActiveRuntimeWork: true,
            hasLocationKeepAlive: false,
            hasAudioKeepAlive: false
        )
        #expect(
            LocalLinuxBackgroundLifecyclePolicy.shouldBeginShortBackgroundTask(
                state: activeBackgroundState,
                hasActiveBackgroundTask: false,
                hasExhaustedShortBackgroundWindow: false
            )
        )
        #expect(
            !LocalLinuxBackgroundLifecyclePolicy.shouldBeginShortBackgroundTask(
                state: activeBackgroundState,
                hasActiveBackgroundTask: true,
                hasExhaustedShortBackgroundWindow: false
            )
        )
        #expect(
            !LocalLinuxBackgroundLifecyclePolicy.shouldBeginShortBackgroundTask(
                state: activeBackgroundState,
                hasActiveBackgroundTask: false,
                hasExhaustedShortBackgroundWindow: true
            )
        )

        let idleBackgroundState = LocalLinuxBackgroundKeepAliveState(
            isInBackground: true,
            hasActiveRuntimeWork: false,
            hasLocationKeepAlive: false,
            hasAudioKeepAlive: false
        )
        #expect(
            !LocalLinuxBackgroundLifecyclePolicy.shouldBeginShortBackgroundTask(
                state: idleBackgroundState,
                hasActiveBackgroundTask: false,
                hasExhaustedShortBackgroundWindow: false
            )
        )
    }

    @Test("iOS 短期后台窗口到期时，开启定位保活或音频保活不会误杀长程任务")
    func preservesLongRunningTasksWhenShortBackgroundTaskExpiresWithKeepAlive() {
        let withLocationKeepAlive = LocalLinuxBackgroundKeepAliveState(
            isInBackground: true,
            hasActiveRuntimeWork: true,
            hasLocationKeepAlive: true,
            hasAudioKeepAlive: false
        )
        #expect(
            LocalLinuxBackgroundLifecyclePolicy.decisionOnShortBackgroundTaskExpiration(
                state: withLocationKeepAlive
            ) == .keepRunning
        )

        let withAudioKeepAlive = LocalLinuxBackgroundKeepAliveState(
            isInBackground: true,
            hasActiveRuntimeWork: true,
            hasLocationKeepAlive: false,
            hasAudioKeepAlive: true
        )
        #expect(
            LocalLinuxBackgroundLifecyclePolicy.decisionOnShortBackgroundTaskExpiration(
                state: withAudioKeepAlive
            ) == .keepRunning
        )

        let withoutKeepAlive = LocalLinuxBackgroundKeepAliveState(
            isInBackground: true,
            hasActiveRuntimeWork: true,
            hasLocationKeepAlive: false,
            hasAudioKeepAlive: false
        )
        #expect(
            LocalLinuxBackgroundLifecyclePolicy.decisionOnShortBackgroundTaskExpiration(
                state: withoutKeepAlive
            ) == .interruptForSuspension
        )
    }

    @Test("iOS 短期窗口尚未耗尽时先走缓冲，耗尽且长程保活失效后立即挂起收尾")
    func reconcilesBackgroundStateChangesOnIOS() {
        let noKeepAliveState = LocalLinuxBackgroundKeepAliveState(
            isInBackground: true,
            hasActiveRuntimeWork: true,
            hasLocationKeepAlive: false,
            hasAudioKeepAlive: false
        )
        #expect(
            LocalLinuxBackgroundLifecyclePolicy.decisionOnBackgroundStateChange(
                state: noKeepAliveState,
                hasShortBackgroundTaskGraceWindow: true,
                hasExhaustedShortBackgroundWindow: false
            ) == .keepRunning
        )
        #expect(
            LocalLinuxBackgroundLifecyclePolicy.decisionOnBackgroundStateChange(
                state: noKeepAliveState,
                hasShortBackgroundTaskGraceWindow: true,
                hasExhaustedShortBackgroundWindow: true
            ) == .interruptForSuspension
        )
    }

    @Test("watchOS 垂腕进入后台时有保活则保持多轮运行，无保活则立即收敛为系统挂起")
    func reconcilesBackgroundStateChangesOnWatchOS() {
        let watchWithLocation = LocalLinuxBackgroundKeepAliveState(
            isInBackground: true,
            hasActiveRuntimeWork: true,
            hasLocationKeepAlive: true,
            hasAudioKeepAlive: false,
            hasExtendedRuntimeKeepAlive: false
        )
        #expect(
            LocalLinuxBackgroundLifecyclePolicy.decisionOnBackgroundStateChange(
                state: watchWithLocation,
                hasShortBackgroundTaskGraceWindow: false,
                hasExhaustedShortBackgroundWindow: true
            ) == .keepRunning
        )

        let watchWithExtendedRuntime = LocalLinuxBackgroundKeepAliveState(
            isInBackground: true,
            hasActiveRuntimeWork: true,
            hasLocationKeepAlive: false,
            hasAudioKeepAlive: false,
            hasExtendedRuntimeKeepAlive: true
        )
        #expect(
            LocalLinuxBackgroundLifecyclePolicy.decisionOnBackgroundStateChange(
                state: watchWithExtendedRuntime,
                hasShortBackgroundTaskGraceWindow: false,
                hasExhaustedShortBackgroundWindow: true
            ) == .keepRunning
        )

        let watchWithoutKeepAlive = LocalLinuxBackgroundKeepAliveState(
            isInBackground: true,
            hasActiveRuntimeWork: true,
            hasLocationKeepAlive: false,
            hasAudioKeepAlive: false,
            hasExtendedRuntimeKeepAlive: false
        )
        #expect(
            LocalLinuxBackgroundLifecyclePolicy.decisionOnBackgroundStateChange(
                state: watchWithoutKeepAlive,
                hasShortBackgroundTaskGraceWindow: false,
                hasExhaustedShortBackgroundWindow: true
            ) == .interruptForSuspension
        )
    }
}
