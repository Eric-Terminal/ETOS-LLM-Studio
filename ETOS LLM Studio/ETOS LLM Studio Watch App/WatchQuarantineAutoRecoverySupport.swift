// ============================================================================
// WatchQuarantineAutoRecoverySupport.swift
// ============================================================================
// ETOS LLM Studio Watch App
//
// 收口表端进入 .ready 后的启动恢复通知消费、隔离数据库自动恢复提示、恢复遮罩与延迟自动同步。
// ============================================================================

import Combine
import ETOSCore
import Foundation
import SwiftUI

@MainActor
final class WatchQuarantineAutoRecoveryCoordinator: ObservableObject {
    @Published var quarantineAutoRecoverySuggestion: QuarantinedDatabaseAutoRecoverySuggestion?
    @Published private(set) var isRestoringQuarantineSuggestion = false
    @Published var quarantineAutoRecoveryErrorMessage: String?
    @Published private(set) var hasCompletedInitialCheck = false
    @Published var hasExecutedDeferredLaunchTasks = false

    private var deferredAutoSyncPending = false
    private var activeReadyCheckToken: UUID?

    var isBlockingPresentation: Bool {
        quarantineAutoRecoverySuggestion != nil
            || isRestoringQuarantineSuggestion
            || quarantineAutoRecoveryErrorMessage != nil
    }

    func resetForNonReadyPhase() {
        activeReadyCheckToken = nil
        hasCompletedInitialCheck = false
    }

    func handleReadyPhase(
        queuedNotices: [String],
        setLaunchRecoveryNotice: @escaping @MainActor (String) -> Void,
        performAutoSync: @escaping @MainActor () -> Void
    ) async {
        guard !Persistence.hasPendingLaunchRecoveryRequest() else { return }
        guard activeReadyCheckToken == nil else { return }
        let token = UUID()
        activeReadyCheckToken = token

        let (persistedNotice, suggestion) = await Task.detached(priority: .utility) {
            let notice = Persistence.consumeLaunchRecoveryNotice()
            let recoverySuggestion = Persistence.suggestedQuarantinedDatabaseRecovery()
            return (notice, recoverySuggestion)
        }.value

        guard activeReadyCheckToken == token else { return }

        var notices = queuedNotices
        if let persistedNotice, !persistedNotice.isEmpty, !notices.contains(persistedNotice) {
            notices.append(persistedNotice)
        }
        if !notices.isEmpty {
            setLaunchRecoveryNotice(notices.joined(separator: "\n"))
        }

        quarantineAutoRecoverySuggestion = suggestion
        hasCompletedInitialCheck = true

        if suggestion == nil {
            deferredAutoSyncPending = false
            performAutoSync()
        } else {
            // 待确认隔离恢复建议期间暂缓启动同步，防止空主库先发起同步。
            deferredAutoSyncPending = true
        }
    }

    func confirmRecovery(
        suggestion: QuarantinedDatabaseAutoRecoverySuggestion,
        reloadAfterRestore: @escaping @MainActor () -> Void,
        setLaunchRecoveryNotice: @escaping @MainActor (String) -> Void,
        performAutoSync: @escaping @MainActor () -> Void
    ) {
        guard !isRestoringQuarantineSuggestion else { return }
        let ids = suggestion.items.map(\.id)
        quarantineAutoRecoverySuggestion = nil
        isRestoringQuarantineSuggestion = true
        quarantineAutoRecoveryErrorMessage = nil

        Task { @MainActor in
            do {
                let message = try await Task.detached(priority: .userInitiated) {
                    try Persistence.restoreQuarantinedDatabases(ids: ids)
                }.value
                reloadAfterRestore()
                isRestoringQuarantineSuggestion = false
                if !message.isEmpty {
                    setLaunchRecoveryNotice(message)
                }
                consumeDeferredAutoSyncIfNeeded(performAutoSync)
            } catch {
                isRestoringQuarantineSuggestion = false
                quarantineAutoRecoveryErrorMessage = error.localizedDescription
                consumeDeferredAutoSyncIfNeeded(performAutoSync)
            }
        }
    }

    func dismissRecovery(
        suggestion: QuarantinedDatabaseAutoRecoverySuggestion,
        performAutoSync: @escaping @MainActor () -> Void
    ) {
        guard !isRestoringQuarantineSuggestion else { return }
        let ids = suggestion.items.map(\.id)
        quarantineAutoRecoverySuggestion = nil

        Task { @MainActor in
            await Task.detached(priority: .utility) {
                Persistence.dismissQuarantinedDatabaseAutoRecovery(ids: ids)
            }.value
            consumeDeferredAutoSyncIfNeeded(performAutoSync)
        }
    }

    private func consumeDeferredAutoSyncIfNeeded(_ performAutoSync: @MainActor () -> Void) {
        guard deferredAutoSyncPending else { return }
        deferredAutoSyncPending = false
        performAutoSync()
    }
}

struct WatchQuarantineAutoRecoveryProgressOverlay: View {
    var body: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea()

            ProgressView(NSLocalizedString("正在恢复历史数据…", comment: ""))
                .multilineTextAlignment(.center)
                .padding()
        }
    }
}

struct WatchQuarantineAutoRecoveryModifier: ViewModifier {
    @ObservedObject var coordinator: WatchQuarantineAutoRecoveryCoordinator
    let launchPhase: AppLaunchStateMachine.Phase
    let isAppLocked: Bool
    @Binding var launchRecoveryNoticeMessage: String?
    let consumeQueuedNotices: @MainActor () -> [String]
    let onReloadAfterRestore: @MainActor @Sendable () -> Void
    let onPerformAutoSync: @MainActor @Sendable () -> Void
    let canRunDeferredLaunchTasks: Bool
    let onRunDeferredLaunchTasks: @MainActor () async -> Void

    private var suggestionAlertBinding: Binding<Bool> {
        Binding(
            get: {
                launchPhase == .ready
                    && !isAppLocked
                    && coordinator.quarantineAutoRecoverySuggestion != nil
                    && !coordinator.isRestoringQuarantineSuggestion
                    && launchRecoveryNoticeMessage == nil
                    && coordinator.quarantineAutoRecoveryErrorMessage == nil
            },
            set: { isPresented in
                if !isPresented,
                   launchPhase == .ready,
                   !isAppLocked,
                   !coordinator.isRestoringQuarantineSuggestion,
                   launchRecoveryNoticeMessage == nil,
                   coordinator.quarantineAutoRecoveryErrorMessage == nil {
                    coordinator.quarantineAutoRecoverySuggestion = nil
                }
            }
        )
    }

    private var errorAlertBinding: Binding<Bool> {
        Binding(
            get: {
                !isAppLocked
                    && coordinator.quarantineAutoRecoveryErrorMessage != nil
                    && launchRecoveryNoticeMessage == nil
            },
            set: { isPresented in
                if !isPresented {
                    coordinator.quarantineAutoRecoveryErrorMessage = nil
                }
            }
        )
    }

    func body(content: Content) -> some View {
        content
            .alert(
                NSLocalizedString("发现可恢复的历史数据", comment: ""),
                isPresented: suggestionAlertBinding,
                presenting: coordinator.quarantineAutoRecoverySuggestion
            ) { suggestion in
                Button(NSLocalizedString("立即恢复", comment: "")) {
                    coordinator.confirmRecovery(
                        suggestion: suggestion,
                        reloadAfterRestore: onReloadAfterRestore,
                        setLaunchRecoveryNotice: { message in
                            launchRecoveryNoticeMessage = message
                        },
                        performAutoSync: onPerformAutoSync
                    )
                }
                Button(NSLocalizedString("暂不恢复", comment: ""), role: .cancel) {
                    coordinator.dismissRecovery(
                        suggestion: suggestion,
                        performAutoSync: onPerformAutoSync
                    )
                }
            } message: { suggestion in
                Text(suggestion.message)
            }
            .alert(
                NSLocalizedString("恢复失败", comment: ""),
                isPresented: errorAlertBinding
            ) {
                Button(NSLocalizedString("好的", comment: ""), role: .cancel) {
                    coordinator.quarantineAutoRecoveryErrorMessage = nil
                }
            } message: {
                Text(coordinator.quarantineAutoRecoveryErrorMessage ?? "")
            }
            .task(id: launchPhase) {
                guard launchPhase == .ready else { return }
                guard !Persistence.hasPendingLaunchRecoveryRequest() else { return }
                let queuedNotices = consumeQueuedNotices()
                await coordinator.handleReadyPhase(
                    queuedNotices: queuedNotices,
                    setLaunchRecoveryNotice: { message in
                        launchRecoveryNoticeMessage = message
                    },
                    performAutoSync: onPerformAutoSync
                )
            }
            .task(id: canRunDeferredLaunchTasks) {
                guard canRunDeferredLaunchTasks, !coordinator.hasExecutedDeferredLaunchTasks else { return }
                coordinator.hasExecutedDeferredLaunchTasks = true
                await onRunDeferredLaunchTasks()
            }
    }
}

extension ContentView {
    var quarantineAutoRecoverySuggestion: QuarantinedDatabaseAutoRecoverySuggestion? {
        quarantineRecovery.quarantineAutoRecoverySuggestion
    }

    var isRestoringQuarantineSuggestion: Bool {
        quarantineRecovery.isRestoringQuarantineSuggestion
    }

    var quarantineAutoRecoveryErrorMessage: String? {
        quarantineRecovery.quarantineAutoRecoveryErrorMessage
    }

    var canRunDeferredWatchLaunchTasks: Bool {
        launchStateMachine.phase == .ready
            && quarantineRecovery.hasCompletedInitialCheck
            && quarantineAutoRecoverySuggestion == nil
            && !isRestoringQuarantineSuggestion
            && quarantineAutoRecoveryErrorMessage == nil
            && launchRecoveryNoticeMessage == nil
    }

    var watchQuarantineAutoRecoveryModifier: WatchQuarantineAutoRecoveryModifier {
        WatchQuarantineAutoRecoveryModifier(
            coordinator: quarantineRecovery,
            launchPhase: launchStateMachine.phase,
            isAppLocked: appLockManager.state == .locked,
            launchRecoveryNoticeMessage: $launchRecoveryNoticeMessage,
            consumeQueuedNotices: {
                let notices = queuedLaunchRecoveryNotices
                queuedLaunchRecoveryNotices.removeAll()
                return notices
            },
            onReloadAfterRestore: {
                viewModel.reloadAfterSnapshotRestore()
            },
            onPerformAutoSync: {
                WatchSyncManager.shared.performAutoSyncIfEnabled()
                CloudSyncManager.shared.performAutoSyncIfEnabled()
            },
            canRunDeferredLaunchTasks: canRunDeferredWatchLaunchTasks,
            onRunDeferredLaunchTasks: {
                await performDeferredWatchLaunchTasks()
            }
        )
    }

    func performDeferredWatchLaunchTasks() async {
        legacyJSONMigrationManager.refreshStatus()
        await announcementManager.checkAnnouncement()
        await surveyManager.checkSurveys(canPresent: !announcementManager.shouldShowAlert)
        await deviceMessages.checkMessages()
        scheduleDailyPulsePreparation(after: 1_500_000_000)
        if applyDailyPulseContinuationIfNeeded() {
            return
        }
        if let pendingRoute = notificationCenter.consumePendingRoute() {
            switch pendingRoute {
            case .dailyPulse:
                openDailyPulse()
            case .feedback:
                openFeedbackFromNotification()
            case .chatSession:
                openChatSessionFromNotification()
            case .contextCompression:
                openContextCompressionFromNotification()
            case .achievementJournal:
                openAchievementJournalFromNotification()
            case .updateTimeline:
                openUpdateTimelineFromNotification()
            }
        }
    }
}
