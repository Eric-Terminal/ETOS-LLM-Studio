// ============================================================================
// LocalLinuxBackgroundTaskManager.swift
// ============================================================================
// ETOS LLM Studio
//
// 负责 iOS 进入后台后的本地 Linux / 本地 Stdio MCP / Browser Agent 生命周期协调：
// 1. 后台驻留期间持续观察运行时快照，覆盖多轮自动审批在后台新启动的命令；
// 2. 短期后台断言（beginBackgroundTask）到期时，若定位保活或音频保活仍在生效，
//    仅归还短期断言而不中断任务，保证后台长程多轮调用不断链；
// 3. 当短期窗口耗尽且无任何长程保活时，才取消 guest 进程组并记录挂起中断归因。
// ============================================================================

import Combine
import ETOSCore
import UIKit

@MainActor
final class LocalLinuxBackgroundTaskManager {
    static let shared = LocalLinuxBackgroundTaskManager()

    private var isInBackground = false
    private var hasExhaustedShortBackgroundWindow = false
    private var taskIdentifier: UIBackgroundTaskIdentifier = .invalid
    private var latestRuntimeSnapshot: LocalLinuxRuntimeSnapshot?
    private var runtimeMonitorTask: Task<Void, Never>?
    private var reconcileTask: Task<Void, Never>?
    private var keepAliveCancellables: Set<AnyCancellable> = []
    private var reconcileRevision: UInt64 = 0

    private init() {}

    func sceneDidEnterBackground() {
        guard !isInBackground else {
            scheduleReconcile()
            return
        }
        isInBackground = true
        hasExhaustedShortBackgroundWindow = false
        bindKeepAliveObservers()
        startRuntimeMonitor()
        scheduleReconcile()
    }

    func sceneDidBecomeActive() {
        isInBackground = false
        hasExhaustedShortBackgroundWindow = false
        reconcileRevision &+= 1
        reconcileTask?.cancel()
        reconcileTask = nil
        runtimeMonitorTask?.cancel()
        runtimeMonitorTask = nil
        keepAliveCancellables.removeAll()
        endBackgroundTaskIfNeeded()
    }

    private func bindKeepAliveObservers() {
        keepAliveCancellables.removeAll()

        BackgroundGenerationKeepAliveManager.shared.$isActivitySessionActive
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.scheduleReconcile()
            }
            .store(in: &keepAliveCancellables)

        let audioKeepAlive = BackgroundGenerationAudioKeepAliveManager.shared
        Publishers.Merge4(
            audioKeepAlive.$isGenerationActive.map { _ in () },
            audioKeepAlive.$isPlaying.map { _ in () },
            audioKeepAlive.$isPreparing.map { _ in () },
            audioKeepAlive.$hasPlaybackError.map { _ in () }
        )
        .sink { [weak self] _ in
            self?.scheduleReconcile()
        }
        .store(in: &keepAliveCancellables)

        TTSManager.shared.$playbackState
            .map(\.status)
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.scheduleReconcile()
            }
            .store(in: &keepAliveCancellables)
    }

    private func startRuntimeMonitor() {
        runtimeMonitorTask?.cancel()
        runtimeMonitorTask = Task { @MainActor [weak self] in
            let stream = await LocalLinuxRuntimeController.shared.updates()
            for await snapshot in stream {
                guard !Task.isCancelled, let self, self.isInBackground else { return }
                self.latestRuntimeSnapshot = snapshot
                await self.reconcileBackgroundState(snapshot: snapshot)
            }
        }
    }

    private func scheduleReconcile() {
        guard isInBackground else { return }
        reconcileTask?.cancel()
        let snapshot = latestRuntimeSnapshot
        reconcileTask = Task { @MainActor [weak self] in
            await self?.reconcileBackgroundState(snapshot: snapshot)
        }
    }

    private func reconcileBackgroundState(snapshot: LocalLinuxRuntimeSnapshot?) async {
        guard isInBackground else { return }
        reconcileRevision &+= 1
        let expectedRevision = reconcileRevision

        let schedulerHasActiveJobs = await LocalLinuxJobScheduler.shared.hasActiveJobs()
        guard !Task.isCancelled, isInBackground, expectedRevision == reconcileRevision else { return }

        let hasActiveWork = LocalLinuxBackgroundLifecyclePolicy.hasActiveRuntimeWork(
            snapshot: snapshot ?? latestRuntimeSnapshot,
            schedulerHasActiveJobs: schedulerHasActiveJobs
        )
        guard hasActiveWork else {
            endBackgroundTaskIfNeeded()
            return
        }

        let state = currentKeepAliveState(hasActiveRuntimeWork: true)
        if LocalLinuxBackgroundLifecyclePolicy.shouldBeginShortBackgroundTask(
            state: state,
            hasActiveBackgroundTask: taskIdentifier != .invalid,
            hasExhaustedShortBackgroundWindow: hasExhaustedShortBackgroundWindow
        ) {
            beginShortBackgroundTaskIfPossible()
        }

        let decision = LocalLinuxBackgroundLifecyclePolicy.decisionOnBackgroundStateChange(
            state: state,
            hasShortBackgroundTaskGraceWindow: true,
            hasExhaustedShortBackgroundWindow: hasExhaustedShortBackgroundWindow
        )
        if decision == .interruptForSuspension {
            await LocalLinuxJobScheduler.shared.interruptForSystemSuspension()
            endBackgroundTaskIfNeeded()
        }
    }

    private func beginShortBackgroundTaskIfPossible() {
        guard taskIdentifier == .invalid, !hasExhaustedShortBackgroundWindow else { return }
        let identifier = UIApplication.shared.beginBackgroundTask(withName: "local-linux.jobs") { [weak self] in
            Task { @MainActor [weak self] in
                await self?.handleShortBackgroundTaskExpiration()
            }
        }
        if identifier == .invalid {
            hasExhaustedShortBackgroundWindow = true
        } else {
            taskIdentifier = identifier
        }
    }

    private func handleShortBackgroundTaskExpiration() async {
        hasExhaustedShortBackgroundWindow = true
        defer {
            endBackgroundTaskIfNeeded()
        }
        guard isInBackground else { return }

        let schedulerHasActiveJobs = await LocalLinuxJobScheduler.shared.hasActiveJobs()
        guard isInBackground else { return }
        let hasActiveWork = LocalLinuxBackgroundLifecyclePolicy.hasActiveRuntimeWork(
            snapshot: latestRuntimeSnapshot,
            schedulerHasActiveJobs: schedulerHasActiveJobs
        )
        let state = currentKeepAliveState(hasActiveRuntimeWork: hasActiveWork)
        if LocalLinuxBackgroundLifecyclePolicy.decisionOnShortBackgroundTaskExpiration(state: state) == .interruptForSuspension {
            await LocalLinuxJobScheduler.shared.interruptForSystemSuspension()
        }
    }

    private func currentKeepAliveState(hasActiveRuntimeWork: Bool) -> LocalLinuxBackgroundKeepAliveState {
        LocalLinuxBackgroundKeepAliveState(
            isInBackground: isInBackground,
            hasActiveRuntimeWork: hasActiveRuntimeWork,
            hasLocationKeepAlive: BackgroundGenerationKeepAliveManager.shared.isActivitySessionActive,
            hasAudioKeepAlive: BackgroundGenerationAudioKeepAliveManager.shared.hasActiveKeepAlive
        )
    }

    private func endBackgroundTaskIfNeeded() {
        guard taskIdentifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(taskIdentifier)
        taskIdentifier = .invalid
    }
}
