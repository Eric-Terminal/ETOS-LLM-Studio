// ============================================================================
// WatchLocalLinuxBackgroundCoordinator.swift
// ============================================================================
// ETOS LLM Studio
//
// 协调 watchOS 切入后台后的本地 Linux / 本地 Stdio MCP 任务生命周期：
// 1. 当位置活动保活、音频保活或运行中的 WKExtendedRuntimeSession 生效时，
//    垂腕切入后台不中断本地任务，允许后台多轮自动审批与命令连续执行；
// 2. 当无持续后台保活，或后台保活/扩展运行时会话即将结束时，立即将活跃任务
//    收敛为系统挂起中断，避免冻结后残留伪运行态。
// ============================================================================

import Combine
import ETOSCore
import Foundation
import WatchKit

@MainActor
final class WatchLocalLinuxBackgroundCoordinator: NSObject {
    static let shared = WatchLocalLinuxBackgroundCoordinator()

    private var isInBackground = false
    private var trackedExtendedSessionIdentity: ObjectIdentifier?
    private var isExtendedRuntimeSessionRunning = false
    private var latestRuntimeSnapshot: LocalLinuxRuntimeSnapshot?
    private var runtimeMonitorTask: Task<Void, Never>?
    private var reconcileTask: Task<Void, Never>?
    private var keepAliveCancellables: Set<AnyCancellable> = []
    private var reconcileRevision: UInt64 = 0

    private override init() {
        super.init()
    }

    func attachExtendedRuntimeSession(_ session: WKExtendedRuntimeSession) {
        trackedExtendedSessionIdentity = ObjectIdentifier(session)
        isExtendedRuntimeSessionRunning = (session.state == .running)
        session.delegate = self
        scheduleReconcile()
    }

    func detachExtendedRuntimeSession(_ session: WKExtendedRuntimeSession?) {
        if let session {
            guard ObjectIdentifier(session) == trackedExtendedSessionIdentity else { return }
        }
        trackedExtendedSessionIdentity = nil
        isExtendedRuntimeSessionRunning = false
        scheduleReconcile()
    }

    func sceneDidBecomeActive() {
        isInBackground = false
        reconcileRevision &+= 1
        reconcileTask?.cancel()
        reconcileTask = nil
        runtimeMonitorTask?.cancel()
        runtimeMonitorTask = nil
        keepAliveCancellables.removeAll()
        WatchBackgroundGenerationKeepAliveManager.shared.refreshStatus()
    }

    func sceneDidEnterBackground() async {
        if !isInBackground {
            isInBackground = true
            bindKeepAliveObservers()
            startRuntimeMonitor()
        }
        reconcileTask?.cancel()
        reconcileTask = nil
        await reconcileBackgroundState(snapshot: latestRuntimeSnapshot)
    }

    private func bindKeepAliveObservers() {
        keepAliveCancellables.removeAll()

        WatchBackgroundGenerationKeepAliveManager.shared.$isActivitySessionActive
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
        let state = LocalLinuxBackgroundKeepAliveState(
            isInBackground: isInBackground,
            hasActiveRuntimeWork: hasActiveWork,
            hasLocationKeepAlive: WatchBackgroundGenerationKeepAliveManager.shared.isActivitySessionActive,
            hasAudioKeepAlive: BackgroundGenerationAudioKeepAliveManager.shared.hasActiveKeepAlive,
            hasExtendedRuntimeKeepAlive: isExtendedRuntimeSessionRunning
        )
        let decision = LocalLinuxBackgroundLifecyclePolicy.decisionOnBackgroundStateChange(
            state: state,
            hasShortBackgroundTaskGraceWindow: false,
            hasExhaustedShortBackgroundWindow: true
        )
        if decision == .interruptForSuspension {
            await LocalLinuxJobScheduler.shared.interruptForSystemSuspension()
        }
    }

    private func applyExtendedSessionStarted(identity: ObjectIdentifier) {
        guard identity == trackedExtendedSessionIdentity else { return }
        isExtendedRuntimeSessionRunning = true
        scheduleReconcile()
    }

    private func applyExtendedSessionExpiringOrInvalidated(identity: ObjectIdentifier) async {
        guard identity == trackedExtendedSessionIdentity else { return }
        isExtendedRuntimeSessionRunning = false
        reconcileTask?.cancel()
        reconcileTask = nil
        await reconcileBackgroundState(snapshot: latestRuntimeSnapshot)
    }
}

extension WatchLocalLinuxBackgroundCoordinator: WKExtendedRuntimeSessionDelegate {
    nonisolated func extendedRuntimeSessionDidStart(_ extendedRuntimeSession: WKExtendedRuntimeSession) {
        let identity = ObjectIdentifier(extendedRuntimeSession)
        Task { @MainActor [weak self] in
            self?.applyExtendedSessionStarted(identity: identity)
        }
    }

    nonisolated func extendedRuntimeSessionWillExpire(_ extendedRuntimeSession: WKExtendedRuntimeSession) {
        let identity = ObjectIdentifier(extendedRuntimeSession)
        Task { @MainActor [weak self] in
            await self?.applyExtendedSessionExpiringOrInvalidated(identity: identity)
        }
    }

    nonisolated func extendedRuntimeSession(
        _ extendedRuntimeSession: WKExtendedRuntimeSession,
        didInvalidateWith reason: WKExtendedRuntimeSessionInvalidationReason,
        error: (any Error)?
    ) {
        _ = reason
        _ = error
        let identity = ObjectIdentifier(extendedRuntimeSession)
        Task { @MainActor [weak self] in
            await self?.applyExtendedSessionExpiringOrInvalidated(identity: identity)
        }
    }
}
