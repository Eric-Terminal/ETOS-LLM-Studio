// ============================================================================
// ETOS_LLM_Studio_iOS_AppApp.swift
// ============================================================================
// ETOS LLM Studio iOS App 应用入口文件
//
// 定义内容:
// - 定义 App 的主体 (@main)
// - 初始化 ChatViewModel 并将其注入到环境中
// - 设置应用的根视图为 ContentView
// - 启动时自动同步（如果已启用）
// ============================================================================

import SwiftUI
import BackgroundTasks
import Combine
import ETOSCore
#if canImport(UIKit)
import UIKit
#endif

#if canImport(UIKit)
final class ETOSCloudSyncAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        application.registerForRemoteNotifications()
        Task { @MainActor in
            await CloudSyncManager.shared.ensureRemoteChangeSubscriptionIfEnabled()
        }
        return true
    }

    func application(
        _: UIApplication,
        didReceiveRemoteNotification _: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        Task { @MainActor in
            let imported = await CloudSyncManager.shared.performAutoSyncNowIfEnabled()
            WatchSyncManager.shared.relayCloudSyncSignalToCompanion()
            completionHandler(imported ? .newData : .noData)
        }
    }
}
#endif

@main
struct ETOS_LLM_Studio_iOS_AppApp: App {
#if canImport(UIKit)
    @UIApplicationDelegateAdaptor(ETOSCloudSyncAppDelegate.self) private var appDelegate
#endif
    @StateObject private var launchStateMachine = AppLaunchStateMachine()
    @StateObject private var syncManager = WatchSyncManager.shared
    @StateObject private var cloudSyncManager = CloudSyncManager.shared
    @StateObject private var mcpManager = MCPManager.shared
    @StateObject private var dailyPulseManager = DailyPulseManager.shared
    @StateObject private var dailyPulseDeliveryCoordinator = DailyPulseDeliveryCoordinator.shared
    @StateObject private var updateTimelineManager = UpdateTimelineManager.shared
    @StateObject private var feedbackService = FeedbackService.shared
    @StateObject private var viewModel = ChatViewModel()
    @StateObject private var appConfig = AppConfigStore.shared
    @StateObject private var appLockWindowPresenter = AppLockWindowPresenter()
    @StateObject private var quarantineRecovery = QuarantineAutoRecoveryCoordinator()
    @State private var hasTriggeredFeedbackRefreshOnLaunch = false
    @State private var retainedStartupOverlayMode: DatabaseStartupOverlayView.Mode?
    @State private var queuedLaunchRecoveryNotices: [String] = []
    @State private var launchRecoveryNoticeMessage: String?

    init() {
        _ = ChatBackgroundStartupCache.shared
        AppLanguageRuntime.applyConfiguredLanguage()
        SyncTemporaryFileCleaner.cleanupResidualTemporaryDirectoriesInBackground()
        DailyPulseDeliveryCoordinator.shared.activate()
        FontLibrary.preloadRuntimeCacheAsync(forceReload: true)
        let performanceTelemetryEnabled = PerformanceTelemetryCenter.resolveLaunchEnabled(
            requiresManualUnlock: DatabaseEncryptionManager.shared.requiresManualUnlock
        ) {
            AppConfigStore.boolValue(for: .performanceTelemetryEnabled)
        }
        PerformanceTelemetryCenter.shared.prepareLaunchMeasurement(
            enabled: performanceTelemetryEnabled
        )
        Task { @MainActor in
            ChatAppearanceProfileManager.shared.activate()
            await PerformanceTelemetryCenter.shared.configure(
                enabled: performanceTelemetryEnabled
            )
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView(
                launchRecoveryNoticeMessage: $launchRecoveryNoticeMessage,
                quarantineRecovery: quarantineRecovery
            )
                .networkConnectionApprovalHost()
                .environmentObject(launchStateMachine)
                .environmentObject(viewModel)
                .environmentObject(appConfig)
                .environmentObject(syncManager)
                .environmentObject(cloudSyncManager)
                .overlay {
                    if launchStateMachine.phase == .waitingForDatabaseUnlock {
                        DatabaseUnlockOverlayView {
                            handleDatabaseUnlocked()
                        }
                        .zIndex(2_000)
                    } else if let overlayMode = activeStartupOverlayMode {
                        DatabaseStartupOverlayView(
                            mode: overlayMode,
                            isCheckingPersistence: isCheckingPersistenceDuringOverlay,
                            onRetry: {
                                launchStateMachine.retryPersistenceStartup()
                            },
                            onResolved: { message in
                                if !message.isEmpty, !queuedLaunchRecoveryNotices.contains(message) {
                                    queuedLaunchRecoveryNotices.append(message)
                                }
                                viewModel.reloadAfterSnapshotRestore()
                                launchStateMachine.retryPersistenceStartup()
                            }
                        )
                        .zIndex(2_000)
                    }
                }
                .onChange(of: launchStateMachine.phase) { _, newPhase in
                    if newPhase != .ready {
                        quarantineRecovery.resetForNonReadyPhase()
                    }
                    switch newPhase {
                    case .persistenceUnavailable(let issue):
                        retainedStartupOverlayMode = .unavailable(issue)
                    case .waitingForDatabaseRecovery(let request):
                        retainedStartupOverlayMode = .recovery(request)
                    case .waitingForDatabaseUnlock, .ready:
                        retainedStartupOverlayMode = nil
                    case .idle, .preparingPersistence, .warmingServices:
                        break
                    }
                }
                .onOpenURL { url in
                    Task { @MainActor in
                        if NewAPIProviderImportURLHandler.canHandle(url) {
                            await handleNewAPIProviderImport(url)
                            return
                        }
                        if await SystemEntryURLRouter.handle(url) {
                            return
                        }
                        let handledByShortcutRouter = await ShortcutURLRouter.shared.handleIncomingURL(url)
                        if !handledByShortcutRouter {
                            if IncomingSnapshotRestoreSupport.isSnapshotURL(url) {
                                NotificationCenter.default.post(name: .requestIncomingSnapshotRestore, object: url)
                            } else {
                                viewModel.handleIncomingDocumentURL(url)
                            }
                        }
                    }
                }
                .batchTaskLifecycle(isReady: launchStateMachine.phase == .ready)
                .onAppear {
                    PerformanceTelemetryCenter.shared.markFirstInterfaceReady()
                    appLockWindowPresenter.install()
                    // 启动时自动重连已加入聊天路由的 MCP 服务器
                    mcpManager.connectSelectedServersIfNeeded()
                    dailyPulseDeliveryCoordinator.activate()
                    DailyPulseBackgroundDeliveryScheduler.shared.activate()
                    updateTimelineManager.activateOnLaunchIfNeeded()
                    triggerFeedbackRefreshOnLaunchIfNeeded()
                    SystemEntrySnapshotPublisher.shared.activate()
                    SystemFileProviderDomainManager.activate()
                }
                .onChange(of: appConfig.performanceTelemetryEnabled) { _, enabled in
                    Task {
                        await PerformanceTelemetryCenter.shared.configure(enabled: enabled)
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: AppConfigStore.persistentStoreDidLoadNotification)) { _ in
                    guard !DatabaseEncryptionManager.shared.requiresManualUnlock else { return }
                    Task {
                        await PerformanceTelemetryCenter.shared.configure(
                            enabled: appConfig.performanceTelemetryEnabled
                        )
                    }
                }
                .onChange(of: dailyPulseDeliveryCoordinator.reminderEnabled) { _, _ in
                    DailyPulseBackgroundDeliveryScheduler.shared.refreshScheduleIfNeeded()
                }
                .onChange(of: dailyPulseManager.isDailyPulseEnabled) { _, _ in
                    DailyPulseBackgroundDeliveryScheduler.shared.refreshScheduleIfNeeded()
                }
                .onChange(of: dailyPulseManager.tomorrowRun?.dayKey) { _, _ in
                    DailyPulseBackgroundDeliveryScheduler.shared.refreshScheduleIfNeeded()
                }
                .task {
                    launchStateMachine.startIfNeeded()
                }
                .task(id: launchStateMachine.phase) {
                    guard launchStateMachine.phase == .ready else { return }
                    guard !Persistence.hasPendingLaunchRecoveryRequest() else { return }
                    let queuedNotices = queuedLaunchRecoveryNotices
                    queuedLaunchRecoveryNotices.removeAll()
                    await quarantineRecovery.handleReadyPhase(
                        queuedNotices: queuedNotices,
                        setLaunchRecoveryNotice: { message in
                            launchRecoveryNoticeMessage = message
                        },
                        performAutoSync: {
                            // 启动持久化预热及隔离恢复决策完成后再触发自动同步，避免空库抢先同步。
                            syncManager.performAutoSyncIfEnabled()
                            cloudSyncManager.performAutoSyncIfEnabled()
                        }
                    )
                }
        }
        .backgroundTask(.appRefresh(DailyPulseBackgroundDeliveryScheduler.taskIdentifier)) {
            await DailyPulseBackgroundDeliveryScheduler.shared.handleAppRefresh()
        }
    }

    private var activeStartupOverlayMode: DatabaseStartupOverlayView.Mode? {
        switch launchStateMachine.phase {
        case .persistenceUnavailable(let issue):
            return .unavailable(issue)
        case .waitingForDatabaseRecovery(let request):
            return .recovery(request)
        case .idle, .preparingPersistence, .warmingServices:
            return retainedStartupOverlayMode
        case .waitingForDatabaseUnlock, .ready:
            return nil
        }
    }

    private var isCheckingPersistenceDuringOverlay: Bool {
        switch launchStateMachine.phase {
        case .preparingPersistence, .warmingServices:
            return true
        default:
            return false
        }
    }

    @MainActor
    private func handleDatabaseUnlocked() {
        guard launchStateMachine.phase == .waitingForDatabaseUnlock else { return }
        appConfig.reloadFromPersistentStore()
        viewModel.reloadPersistedDataAfterLegacyJSONMigration()
        launchStateMachine.continueAfterDatabaseUnlock()
    }

    @MainActor
    private func handleNewAPIProviderImport(_ url: URL) async {
        do {
            let result = try await NewAPIProviderImportURLHandler.importProvider(from: url)
            let message = String(
                format: NSLocalizedString("已导入 New API 连接信息。新增提供商 %d，跳过 %d。", comment: "New API deeplink import success message"),
                result.summary.importedProviders,
                result.summary.skippedProviders
            )
            NotificationCenter.default.post(name: .newAPIProviderImportDidFinish, object: message)
        } catch {
            NotificationCenter.default.post(name: .newAPIProviderImportDidFail, object: error.localizedDescription)
        }
    }

    private func triggerFeedbackRefreshOnLaunchIfNeeded() {
        guard !hasTriggeredFeedbackRefreshOnLaunch else { return }
        hasTriggeredFeedbackRefreshOnLaunch = true
        Task(priority: .utility) {
            await feedbackService.refreshTicketsOnLaunch()
        }
    }
}
