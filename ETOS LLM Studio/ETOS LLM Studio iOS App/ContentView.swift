// ============================================================================
// ContentView.swift (iOS)
// ============================================================================
// 应用根视图:
// - 构建聊天根视图，统一承接通知与页面跳转
// - 通过环境注入的 ChatViewModel 在各子视图间共享状态
// ============================================================================

import SwiftUI
import Foundation
import Combine
import ETOSCore
#if canImport(UIKit)
import UIKit
#endif
#if canImport(CoreText)
import CoreText
#endif

enum GuideOverlayPresentationPolicy {
    static func shouldPresent(isEnabled: Bool, activeMode: GuideMode?) -> Bool {
        isEnabled && activeMode == .contextualHelp
    }
}

private enum NativeSettingsRoute: Hashable {
    case root
    // 即使目标相同，再次点击也应退出上次留在该目标之上的编辑器。
    case page(SettingsNavigationDestination, UUID)

    var destination: SettingsNavigationDestination? {
        if case .page(let destination, _) = self { return destination }
        return nil
    }
}

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.sizeCategory) private var sizeCategory
    @EnvironmentObject private var launchStateMachine: AppLaunchStateMachine
    @EnvironmentObject private var viewModel: ChatViewModel
    @Binding var launchRecoveryNoticeMessage: String?
    @ObservedObject private var quarantineRecovery: QuarantineAutoRecoveryCoordinator
    @StateObject private var announcementManager = AnnouncementManager.shared
    @StateObject private var surveyManager = SurveyManager.shared
    @StateObject private var deviceMessages = DeviceMessageManager.shared
    @StateObject private var legacyJSONMigrationManager = LegacyJSONMigrationManager.shared
    @ObservedObject private var notificationCenter = AppLocalNotificationCenter.shared
    @ObservedObject private var appConfig = AppConfigStore.shared
    @ObservedObject private var appLockManager = AppLockManager.shared
    @ObservedObject private var toolPermissionCenter = ToolPermissionCenter.shared
    @ObservedObject private var guideCoordinator = GuideContextCoordinator.shared
    @StateObject private var guideController = GuideConversationController(historyStore: .contextualHelp)
    @State private var settingsPath: [NativeSettingsRoute] = []
    @State private var homeGuide: ChatOnboardingTopic?
    @State private var fullOverlayPresented = false
    @State private var pendingGuideDestination: GuideNavigationDestination?
    @State private var dailyPulsePreparationTask: Task<Void, Never>?
    @State private var rootBodyFont: Font = .body
    @State private var hasExecutedDeferredLaunchTasks = false

    init(
        launchRecoveryNoticeMessage: Binding<String?> = .constant(nil),
        quarantineRecovery: QuarantineAutoRecoveryCoordinator = QuarantineAutoRecoveryCoordinator()
    ) {
        self._launchRecoveryNoticeMessage = launchRecoveryNoticeMessage
        self.quarantineRecovery = quarantineRecovery
    }
    @State private var rootFontPreparationTask: Task<Void, Never>?
    @State private var legacyMigrationErrorMessage: String?
    @State private var isLegacyMigrationErrorPresented: Bool = false
    private var isNativeSettingsPresented: Bool { !settingsPath.isEmpty }
    @State private var incomingSnapshotRestorePayload: IncomingSnapshotRestorePayload?
    @State private var systemEntryInboxPayload: SystemEntryInboxPayload?
    @State private var systemEntryRoute: SystemEntryRoute?
    @State private var newAPIProviderImportNoticeMessage: String?
    @State private var newAPIProviderImportErrorMessage: String?
    @State private var didEnterBackgroundSinceLastActivation = false
    @State private var settingsGuideContextToken: GuideContextCoordinator.RegistrationToken?
    
    var body: some View {
        contentWithMigrationOverlays
            .modifier(
                QuarantineAutoRecoveryPresentationModifier(
                    coordinator: quarantineRecovery,
                    isLaunchPhaseReady: launchStateMachine.phase == .ready,
                    isAppLocked: appLockManager.state == .locked,
                    launchRecoveryNoticeMessage: $launchRecoveryNoticeMessage,
                    onReloadAfterRestore: {
                        viewModel.reloadAfterSnapshotRestore()
                    },
                    onPerformAutoSync: {
                        WatchSyncManager.shared.performAutoSyncIfEnabled()
                        CloudSyncManager.shared.performAutoSyncIfEnabled()
                    }
                )
            )
            .localLinuxDiagnosticFeedback(
                blocked: rootToolPermissionAutoPresentationBlocked
                    || toolPermissionCenter.activeRequest != nil
                    || toolPermissionCenter.hasAutoPresentationBlockers(excluding: ["ios.root.presentation"])
            )
            // 待启动持久化与隔离自动恢复提示处理完毕后再检查公告、问卷与设备消息，避免抢占恢复焦点
            .task(id: canRunDeferredLaunchTasks) {
                guard canRunDeferredLaunchTasks, !hasExecutedDeferredLaunchTasks else { return }
                hasExecutedDeferredLaunchTasks = true
                await handleLaunchTasks()
            }
            .task(id: canPresentDeviceMessage) {
                guard canPresentDeviceMessage else { return }
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                guard canPresentDeviceMessage else { return }
                deviceMessages.presentIfPossible()
            }
            .onAppear {
                refreshRootToolPermissionAutoPresentationBlocker()
                updateSettingsGuideContext(isPresented: isNativeSettingsPresented)
            }
            .onDisappear {
                setRootToolPermissionAutoPresentationBlocked(false)
                updateSettingsGuideContext(isPresented: false)
            }
            .onChange(of: rootToolPermissionAutoPresentationBlocked) { _, _ in
                refreshRootToolPermissionAutoPresentationBlocker()
            }
            .onChange(of: isNativeSettingsPresented) { _, isPresented in
                updateSettingsGuideContext(isPresented: isPresented)
            }
            .onChange(of: announcementManager.shouldShowAlert) { _, isPresented in
                guard !isPresented else { return }
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 350_000_000)
                    guard !announcementManager.shouldShowAlert else { return }
                    surveyManager.presentPendingSurveyIfPossible()
                }
            }
            .onChange(of: scenePhase) { _, newPhase in
                switch newPhase {
                case .active:
                    LocalLinuxBackgroundTaskManager.shared.sceneDidBecomeActive()
                    TTSManager.shared.setApplicationIsInBackground(false)
                    appLockManager.handleSceneDidBecomeActive()
                    ChatAppearanceProfileManager.shared.handleAppBecameActive()
                    if didEnterBackgroundSinceLastActivation {
                        ChatService.shared.openNewSessionIfRestoreWindowExpired()
                        didEnterBackgroundSinceLastActivation = false
                    }
                    scheduleDailyPulsePreparation(after: 1_500_000_000)
                case .background:
                    Task {
                        await guideController.persistHistory()
                        await GuideConversationController.modelSetup.persistHistory()
                    }
                    LocalLinuxBackgroundTaskManager.shared.sceneDidEnterBackground()
                    TTSManager.shared.setApplicationIsInBackground(true)
                    appLockManager.handleSceneDidEnterBackground()
                    ChatService.recordAppDidEnterBackground()
                    didEnterBackgroundSinceLastActivation = true
                    Task {
                        await AppConfigStore.shared.flushPendingWrites()
                    }
                    cancelDailyPulsePreparation()
                default:
                    cancelDailyPulsePreparation()
                }
            }
    }

    private var baseContent: some View {
        notificationAwareContent
        .alert(NSLocalizedString("记忆系统需要更新", comment: ""), isPresented: $viewModel.showDimensionMismatchAlert) {
            Button(NSLocalizedString("确定", comment: ""), role: .cancel) {}
        } message: {
            Text(viewModel.dimensionMismatchMessage)
        }
        .alert(NSLocalizedString("数据库已恢复", comment: ""), isPresented: launchRecoveryNoticePresented) {
            Button(NSLocalizedString("好的", comment: ""), role: .cancel) {
                launchRecoveryNoticeMessage = nil
            }
        } message: {
            Text(launchRecoveryNoticeMessage ?? "")
        }
        .alert(NSLocalizedString("导入失败", comment: ""), isPresented: externalDocumentImportErrorPresented) {
            Button(NSLocalizedString("好的", comment: ""), role: .cancel) {
                viewModel.externalDocumentImportErrorMessage = nil
            }
        } message: {
            Text(viewModel.externalDocumentImportErrorMessage ?? "")
        }
        // MARK: - 公告弹窗
        .sheet(isPresented: $announcementManager.shouldShowAlert) {
            if let announcement = announcementManager.currentAnnouncement {
                AnnouncementAlertView(
                    announcement: announcement,
                    onDismiss: {
                        announcementManager.dismissAlert()
                    }
                )
            }
        }
        .sheet(isPresented: surveyPresentationBinding) {
            if let survey = surveyManager.currentSurvey {
                SurveyResponseSheet(survey: survey, manager: surveyManager)
            }
        }
        .sheet(item: Binding(get: { deviceMessages.currentMessage }, set: { _ in deviceMessages.postpone() })) { message in
            NavigationStack {
                DeviceMessageResponseView(message: message, manager: deviceMessages)
            }
            .appLockOverlayLayer()
        }
        .sheet(item: $incomingSnapshotRestorePayload) { payload in
            NavigationStack {
                IncomingSnapshotRestoreView(fileURL: payload.fileURL) {
                    incomingSnapshotRestorePayload = nil
                }
            }
        }
        .sheet(item: $systemEntryInboxPayload) { payload in
            SystemEntryInboxPreviewView(payload: payload) { sessionID in
                systemEntryInboxPayload = nil
                if let sessionID { openChatSession(sessionID: sessionID) }
            }
        }
        .sheet(item: $systemEntryRoute) { route in
            NavigationStack {
                switch route {
                case .browser:
                    BrowserAgentFeatureView(sessionID: viewModel.currentSession?.id)
                case .terminal:
                    LocalLinuxFeatureView(sessionID: viewModel.currentSession?.id)
                case .memory(let memory):
                    if let memory {
                        MemoryEditView(memory: memory)
                            .environmentObject(viewModel)
                    } else {
                        LongTermMemoryFeatureView()
                    }
                }
            }
        }
    }

    private var notificationAwareContent: some View {
        fontAndLanguageAwareContent
        .onReceive(NotificationCenter.default.publisher(for: .requestSwitchToChatTab)) { _ in
            pushNativeChatIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: .requestOpenDailyPulse)) { _ in
            openDailyPulse()
        }
        .onReceive(NotificationCenter.default.publisher(for: .requestOpenFeedback)) { _ in
            openFeedbackFromNotification()
        }
        .onReceive(NotificationCenter.default.publisher(for: .requestOpenChatSession)) { _ in
            openChatSessionFromNotification()
        }
        .onReceive(NotificationCenter.default.publisher(for: .requestContextCompression)) { _ in
            openContextCompressionFromNotification()
        }
        .onReceive(NotificationCenter.default.publisher(for: .requestOpenAchievementJournal)) { _ in
            openAchievementJournalFromNotification()
        }
        .onReceive(NotificationCenter.default.publisher(for: .requestOpenUpdateTimeline)) { _ in
            openUpdateTimelineFromNotification()
        }
        .onReceive(GuideNavigationCoordinator.shared.navigationRequests) { target in
            guideController.discardPendingProposalForNavigation()
            pendingGuideDestination = target
            if homeGuide != nil { homeGuide = nil }
            else if fullOverlayPresented { fullOverlayPresented = false }
            else { finishGuideNavigation() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .requestGuideModelManagement)) { _ in
            fullOverlayPresented = false
            pushNativeSettings(destination: .modelManagement)
        }
        .onReceive(
            NotificationCenter.default.publisher(for: .requestIncomingSnapshotRestore),
            perform: handleIncomingSnapshotRestore
        )
        .onReceive(NotificationCenter.default.publisher(for: .requestSystemEntryInboxPreview)) { notification in
            systemEntryInboxPayload = notification.object as? SystemEntryInboxPayload
        }
        .onReceive(NotificationCenter.default.publisher(for: .requestSystemEntryRoute)) { notification in
            systemEntryRoute = notification.object as? SystemEntryRoute
        }
        .onReceive(NotificationCenter.default.publisher(for: .requestContinueDailyPulseChat)) { _ in
            Task { @MainActor in
                openDailyPulseContinuationIfNeeded()
            }
        }
    }

    private var fontAndLanguageAwareContent: some View {
        appNavigationContent
            .environment(\.font, rootBodyFont)
            .onChange(of: sizeCategory) { _, _ in
                refreshRootBodyFont()
            }
            .environment(\.locale, AppLanguagePreference.preferredLocale(rawValue: appConfig.appLanguage))
            .onAppear {
                AppLanguageRuntime.apply(rawValue: appConfig.appLanguage)
                refreshRootBodyFont()
            }
            .onReceive(
                NotificationCenter.default.publisher(for: .syncFontsUpdated)
                    .receive(on: DispatchQueue.main)
            ) { _ in
                refreshRootBodyFont()
            }
            .onChange(of: appConfig.fontUseCustomFonts) { _, isEnabled in
                _ = isEnabled
                FontLibrary.preloadRuntimeCacheAsync(forceReload: true)
                refreshRootBodyFont()
            }
            .onChange(of: appConfig.fontFallbackScope) { _, _ in
                refreshRootBodyFont()
            }
            .onChange(of: appConfig.fontCustomScale) { _, newValue in
                let normalizedValue = FontLibrary.normalizedFontScale(newValue)
                if normalizedValue != newValue {
                    appConfig.fontCustomScale = normalizedValue
                }
                refreshRootBodyFont()
            }
            .onChange(of: appConfig.appLanguage) { _, newValue in
                AppLanguageRuntime.apply(rawValue: newValue)
            }
    }

    private func handleIncomingSnapshotRestore(_ notification: Notification) {
        guard let fileURL = notification.object as? URL else { return }
        incomingSnapshotRestorePayload = IncomingSnapshotRestorePayload(fileURL: fileURL)
    }

    private var appNavigationContent: some View {
        NavigationStack(path: $settingsPath) {
            ChatView()
                .environment(\.openChatOnboardingGuide, OpenChatOnboardingGuideAction(router: guideController.router, selection: $homeGuide))
                .navigationDestination(for: NativeSettingsRoute.self) { route in
                    SettingsView(requestedDestination: route.destination)
                }
        }
        .environmentObject(guideController)
        .environment(\.feedbackGuidePresentation, $fullOverlayPresented)
        .sheet(isPresented: $fullOverlayPresented, onDismiss: {
            guideCoordinator.unpinActivePage()
            finishGuideNavigation()
        }) {
            NavigationStack {
                GuideFullConversationView(controller: guideController)
            }
            .environmentObject(viewModel)
        }
        .sheet(item: $homeGuide, onDismiss: finishGuideNavigation) { topic in
            NavigationStack {
                GuideFullConversationView(controller: guideController)
                    .modifier(GuideOnboardingContext(controller: guideController, pageID: "chat-home", prompt: topic.prompt))
            }
        }
        .overlay {
            if homeGuide == nil, guideCoordinator.activePage?.id != "chat-home", GuideOverlayPresentationPolicy.shouldPresent(
                isEnabled: appConfig.guideOverlayEnabled,
                activeMode: guideCoordinator.activePage?.mode
            ) {
                GuideFloatingOverlay(controller: guideController, isFullConversationPresented: $fullOverlayPresented)
                    .environmentObject(viewModel)
                    .zIndex(100)
            }
        }
    }

    private var contentWithNewAPIImportAlerts: some View {
        baseContent
            .sheet(item: globalToolPermissionRequestBinding) { request in
                GlobalToolPermissionSheet(request: request) { decision in
                    toolPermissionCenter.resolveRequest(withID: request.id, decision: decision)
                }
                .interactiveDismissDisabled(true)
            }
            .onReceive(NotificationCenter.default.publisher(for: .newAPIProviderImportDidFinish)) { notification in
                newAPIProviderImportNoticeMessage = notification.object as? String
                    ?? NSLocalizedString("已导入 New API 连接信息。", comment: "New API deeplink import fallback success message")
            }
            .onReceive(NotificationCenter.default.publisher(for: .newAPIProviderImportDidFail)) { notification in
                newAPIProviderImportErrorMessage = notification.object as? String
                    ?? NSLocalizedString("无法导入 New API 连接信息。", comment: "New API deeplink import fallback error message")
            }
            .alert(NSLocalizedString("连接信息已导入", comment: "New API deeplink import success title"), isPresented: newAPIProviderImportNoticePresented) {
                Button(NSLocalizedString("好的", comment: ""), role: .cancel) {
                    newAPIProviderImportNoticeMessage = nil
                }
            } message: {
                Text(newAPIProviderImportNoticeMessage ?? "")
            }
            .alert(NSLocalizedString("New API 导入失败", comment: "New API deeplink import failure title"), isPresented: newAPIProviderImportErrorPresented) {
                Button(NSLocalizedString("好的", comment: ""), role: .cancel) {
                    newAPIProviderImportErrorMessage = nil
                }
            } message: {
                Text(newAPIProviderImportErrorMessage ?? "")
            }
    }

    private var contentWithMigrationOverlays: some View {
        contentWithNewAPIImportAlerts
            .sheet(isPresented: $legacyJSONMigrationManager.isMigrationPromptPresented) {
                NavigationStack {
                    legacyJSONMigrationPromptSheet
                }
                .interactiveDismissDisabled(true)
            }
            .sheet(isPresented: migrationInProgressPresented) {
                NavigationStack {
                    legacyJSONMigrationProgressSheet
                }
                .interactiveDismissDisabled(true)
            }
            .alert(NSLocalizedString("是否清理旧版 JSON 文件？", comment: ""),
                isPresented: $legacyJSONMigrationManager.isCleanupPromptPresented
            ) {
                Button(NSLocalizedString("保留 JSON（稍后再说）", comment: ""), role: .cancel) {
                    legacyJSONMigrationManager.keepLegacyJSONForNow()
                }
                Button(NSLocalizedString("删除 JSON", comment: "")) {
                    legacyJSONMigrationManager.cleanupLegacyJSONArtifacts()
                }
            } message: {
                Text(NSLocalizedString("SQLite 迁移已完成。建议删除旧 JSON 文件释放空间，后续版本可能不再支持旧格式。", comment: ""))
            }
            .alert(NSLocalizedString("迁移失败", comment: ""), isPresented: $isLegacyMigrationErrorPresented) {
                Button(NSLocalizedString("好的", comment: ""), role: .cancel) {
                    legacyMigrationErrorMessage = nil
                }
            } message: {
                Text(legacyMigrationErrorMessage ?? "")
            }
            .onReceive(legacyJSONMigrationManager.$errorMessage) { message in
                guard let message, !message.isEmpty else { return }
                legacyMigrationErrorMessage = message
                isLegacyMigrationErrorPresented = true
            }
            .onReceive(NotificationCenter.default.publisher(for: .legacyJSONMigrationDidFinish)) { _ in
                viewModel.reloadPersistedDataAfterLegacyJSONMigration()
            }
    }

    private var globalToolPermissionRequestBinding: Binding<ToolPermissionRequest?> {
        Binding(
            get: { globalToolPermissionRequest },
            set: { _ in }
        )
    }

    private var globalToolPermissionRequest: ToolPermissionRequest? {
        guard toolPermissionCenter.canAutoPresentRequestDetails,
              let request = toolPermissionCenter.activeRequest,
              let sourceSessionID = request.sourceSessionID,
              sourceSessionID != viewModel.currentSession?.id else {
            return nil
        }
        return request
    }

    private var quarantineAutoRecoverySuggestion: QuarantinedDatabaseAutoRecoverySuggestion? {
        quarantineRecovery.quarantineAutoRecoverySuggestion
    }

    private var isRestoringQuarantineSuggestion: Bool {
        quarantineRecovery.isRestoringQuarantineSuggestion
    }

    private var quarantineAutoRecoveryErrorMessage: String? {
        quarantineRecovery.quarantineAutoRecoveryErrorMessage
    }

    private var canRunDeferredLaunchTasks: Bool {
        launchStateMachine.phase == .ready
            && quarantineRecovery.hasCompletedInitialCheck
            && quarantineAutoRecoverySuggestion == nil
            && !isRestoringQuarantineSuggestion
            && quarantineAutoRecoveryErrorMessage == nil
            && launchRecoveryNoticeMessage == nil
    }

    private var rootToolPermissionAutoPresentationBlocked: Bool {
        launchStateMachine.phase != .ready
            || !quarantineRecovery.hasCompletedInitialCheck
            || quarantineAutoRecoverySuggestion != nil
            || isRestoringQuarantineSuggestion
            || quarantineAutoRecoveryErrorMessage != nil
            || isNativeSettingsPresented
            || announcementManager.shouldShowAlert
            || surveyManager.shouldShowSurvey
            || deviceMessages.currentMessage != nil
            || incomingSnapshotRestorePayload != nil
            || viewModel.showDimensionMismatchAlert
            || viewModel.externalDocumentImportErrorMessage != nil
            || launchRecoveryNoticeMessage != nil
            || newAPIProviderImportNoticeMessage != nil
            || newAPIProviderImportErrorMessage != nil
            || legacyJSONMigrationManager.isMigrationPromptPresented
            || legacyJSONMigrationManager.isMigrating
            || legacyJSONMigrationManager.isCleanupPromptPresented
            || isLegacyMigrationErrorPresented
            || appLockManager.state == .locked
    }

    private func setRootToolPermissionAutoPresentationBlocked(_ blocked: Bool) {
        toolPermissionCenter.setAutoPresentationBlocked(blocked, reason: "ios.root.presentation")
    }

    private var canPresentDeviceMessage: Bool {
        deviceMessages.hasPendingMessage
            && scenePhase == .active
            && !rootToolPermissionAutoPresentationBlocked
            && toolPermissionCenter.activeRequest == nil
            && !toolPermissionCenter.hasAutoPresentationBlockers(excluding: ["ios.root.presentation"])
            && incomingSnapshotRestorePayload == nil
            && systemEntryInboxPayload == nil
            && systemEntryRoute == nil
    }

    private func refreshRootToolPermissionAutoPresentationBlocker() {
        setRootToolPermissionAutoPresentationBlocked(rootToolPermissionAutoPresentationBlocked)
    }

    private var surveyPresentationBinding: Binding<Bool> {
        Binding(
            get: { surveyManager.shouldShowSurvey },
            set: { isPresented in
                if !isPresented {
                    surveyManager.dismissCurrentSurvey()
                }
            }
        )
    }

    private func openDailyPulse() {
        _ = notificationCenter.consumePendingRoute()
        if let selection = notificationCenter.consumePendingDailyPulseSelection() {
            pushNativeSettings(
                destination: .dailyPulseCard(
                    runID: selection.runID,
                    cardID: selection.cardID
                )
            )
        } else {
            pushNativeSettings(destination: .dailyPulse)
        }
    }

    private var launchRecoveryNoticePresented: Binding<Bool> {
        Binding(
            get: { launchRecoveryNoticeMessage != nil },
            set: { newValue in
                if !newValue {
                    launchRecoveryNoticeMessage = nil
                }
            }
        )
    }

    private var externalDocumentImportErrorPresented: Binding<Bool> {
        Binding(
            get: { viewModel.externalDocumentImportErrorMessage != nil },
            set: { isPresented in
                if !isPresented {
                    viewModel.externalDocumentImportErrorMessage = nil
                }
            }
        )
    }

    private var newAPIProviderImportNoticePresented: Binding<Bool> {
        Binding(
            get: { newAPIProviderImportNoticeMessage != nil },
            set: { isPresented in
                if !isPresented {
                    newAPIProviderImportNoticeMessage = nil
                }
            }
        )
    }

    private var newAPIProviderImportErrorPresented: Binding<Bool> {
        Binding(
            get: { newAPIProviderImportErrorMessage != nil },
            set: { isPresented in
                if !isPresented {
                    newAPIProviderImportErrorMessage = nil
                }
            }
        )
    }

    private var migrationInProgressPresented: Binding<Bool> {
        Binding(
            get: { legacyJSONMigrationManager.isMigrating },
            set: { _ in }
        )
    }

    private func openFeedbackFromNotification() {
        _ = notificationCenter.consumePendingRoute()
        openFeedback(issueNumber: notificationCenter.consumePendingFeedbackIssueNumber())
    }

    private func openChatSessionFromNotification() {
        _ = notificationCenter.consumePendingRoute()
        guard let sessionID = notificationCenter.consumePendingChatSessionID() else { return }
        openChatSession(sessionID: sessionID)
    }

    private func openContextCompressionFromNotification() {
        _ = notificationCenter.consumePendingRoute()
        guard let sessionID = notificationCenter.pendingContextCompressionSessionID else { return }
        openChatSession(sessionID: sessionID)
    }

    private func openAchievementJournalFromNotification() {
        _ = notificationCenter.consumePendingRoute()
        openAchievementJournal()
    }

    private func openUpdateTimelineFromNotification() {
        _ = notificationCenter.consumePendingRoute()
        openUpdateTimeline()
    }

    private func openChatSession(sessionID: UUID) {
        guard viewModel.setCurrentSessionIfExists(sessionID: sessionID) else { return }
        pushNativeChatIfNeeded()
    }

    private func openFeedback(issueNumber: Int?) {
        let destination: SettingsNavigationDestination
        if let issueNumber,
           FeedbackService.shared.tickets.contains(where: { $0.issueNumber == issueNumber }) {
            destination = .feedbackIssue(issueNumber: issueNumber)
        } else {
            destination = .feedbackCenter
        }
        pushNativeSettings(destination: destination)
    }

    private func openAchievementJournal() {
        pushNativeSettings(destination: .achievementJournal)
    }

    private func openUpdateTimeline() {
        pushNativeSettings(destination: .updateTimeline)
    }

    private func handleLaunchTasks() async {
        legacyJSONMigrationManager.refreshStatus()
        await announcementManager.checkAnnouncement()
        await surveyManager.checkSurveys(canPresent: !announcementManager.shouldShowAlert)
        await deviceMessages.checkMessages()
        scheduleDailyPulsePreparation(after: 1_500_000_000)
        if openDailyPulseContinuationIfNeeded() {
            return
        }
        if let pendingRoute = notificationCenter.consumePendingRoute() {
            switch pendingRoute {
            case .dailyPulse:
                openDailyPulse()
            case .feedback:
                openFeedback(issueNumber: notificationCenter.consumePendingFeedbackIssueNumber())
            case .chatSession:
                if let sessionID = notificationCenter.consumePendingChatSessionID() {
                    openChatSession(sessionID: sessionID)
                }
            case .contextCompression:
                if let sessionID = notificationCenter.pendingContextCompressionSessionID {
                    openChatSession(sessionID: sessionID)
                }
            case .achievementJournal:
                openAchievementJournal()
            case .updateTimeline:
                openUpdateTimeline()
            }
        }
    }

    @discardableResult
    private func openDailyPulseContinuationIfNeeded() -> Bool {
        guard let continuation = notificationCenter.consumePendingDailyPulseContinuation() else {
            return false
        }
        viewModel.applyDailyPulseContinuation(
            sessionID: continuation.sessionID,
            prompt: continuation.prompt
        )
        pushNativeChatIfNeeded()
        return true
    }

    private func pushNativeSettings(destination: SettingsNavigationDestination?) {
        settingsPath = destination.map { [.root, .page($0, UUID())] } ?? [.root]
    }

    private func finishGuideNavigation() {
        guard let target = pendingGuideDestination else { return }
        pendingGuideDestination = nil
        pushNativeSettings(destination: .guide(target))
    }

    private func pushNativeChatIfNeeded() {
        settingsPath.removeAll()
    }

    private func updateSettingsGuideContext(isPresented: Bool) {
        guard isPresented else {
            if let settingsGuideContextToken {
                guideCoordinator.unregister(settingsGuideContextToken)
                self.settingsGuideContextToken = nil
            }
            return
        }
        guard settingsGuideContextToken == nil else { return }

        let settingsViewModel = viewModel
        settingsGuideContextToken = guideCoordinator.register(
            descriptor: GuidePageDescriptor(
                id: "settings-navigation",
                title: NSLocalizedString("设置", comment: "设置导航向导后备上下文标题"),
                documents: [GuideDocumentReference(id: "guide-overview", title: "Guide Overview")]
            ),
            isFallback: true,
            snapshot: {
                GuidePageSnapshot(fields: [
                    "provider_count": GuideSnapshotField(
                        label: NSLocalizedString("提供商数量", comment: "设置导航向导后备快照字段"),
                        value: .int(settingsViewModel.providers.count),
                        access: .readOnly
                    ),
                    "selected_model": GuideSnapshotField(
                        label: NSLocalizedString("当前模型", comment: "设置导航向导后备快照字段"),
                        value: .string(settingsViewModel.selectedModel?.model.displayName ?? ""),
                        access: .readOnly
                    )
                ])
            },
            buildProposal: { _, _ in throw GuideError.invalidToolArguments },
            execute: { _ in throw GuideError.invalidToolArguments }
        )
    }

    private func scheduleDailyPulsePreparation(after delayNanoseconds: UInt64) {
        dailyPulsePreparationTask?.cancel()
        dailyPulsePreparationTask = Task(priority: .utility) {
            if delayNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: delayNanoseconds)
            }
            guard !Task.isCancelled else { return }
            let isSceneActive = await MainActor.run { scenePhase == .active }
            guard isSceneActive else { return }
            await viewModel.prepareDailyPulseIfNeeded()
            guard !Task.isCancelled else { return }
            await viewModel.prepareMorningDailyPulseDeliveryIfNeeded()
            guard !Task.isCancelled else { return }
            await MainActor.run {
                dailyPulsePreparationTask = nil
            }
        }
    }

    private func cancelDailyPulsePreparation() {
        dailyPulsePreparationTask?.cancel()
        dailyPulsePreparationTask = nil
    }

    private func refreshRootBodyFont() {
        rootFontPreparationTask?.cancel()
        rootFontPreparationTask = Task { @MainActor in
            let font = await ETFontResolver.shared.font(for: .body, sizeCategory: sizeCategory)
            guard !Task.isCancelled else { return }
            rootBodyFont = font
            rootFontPreparationTask = nil
        }
    }

    private var legacyJSONMigrationPromptSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(NSLocalizedString("检测到旧版 JSON 聊天数据", comment: ""))
                .etFont(.title3.bold())
            Text(NSLocalizedString("为避免后续兼容风险，强烈建议现在迁移到 SQLite。迁移会在后台分批进行，不会阻塞当前界面。", comment: ""))
                .foregroundStyle(.secondary)

            if let status = legacyJSONMigrationManager.status {
                VStack(alignment: .leading, spacing: 6) {
                    Text(String(format: NSLocalizedString("预计会话数：%d", comment: ""), status.estimatedSessionCount))
                    Text(String(format: NSLocalizedString("预计数据量：%.1f MB", comment: ""), status.estimatedLegacyMegabytes))
                }
                .etFont(.footnote)
                .foregroundStyle(.secondary)
            }

            Spacer()

            VStack(spacing: 10) {
                Button(NSLocalizedString("立即迁移（推荐）", comment: "")) {
                    legacyJSONMigrationManager.startMigration()
                }
                .buttonStyle(.borderedProminent)
                .frame(maxWidth: .infinity)

                Button(NSLocalizedString("稍后再说", comment: "")) {
                    legacyJSONMigrationManager.postponeMigrationPrompt()
                }
                .buttonStyle(.bordered)
                .frame(maxWidth: .infinity)
            }
        }
        .padding(20)
        .navigationTitle(NSLocalizedString("数据迁移", comment: ""))
        .navigationBarTitleDisplayMode(.inline)
    }

    private var legacyJSONMigrationProgressSheet: some View {
        VStack(spacing: 16) {
            Text(NSLocalizedString("正在迁移聊天数据", comment: ""))
                .etFont(.title3.bold())
            if let progress = legacyJSONMigrationManager.progress {
                ProgressView(value: progress.fractionCompleted)
                    .progressViewStyle(.linear)
                Text(String(format: NSLocalizedString("已处理会话 %d/%d", comment: ""), progress.processedSessions, max(progress.totalSessions, progress.processedSessions)))
                    .etFont(.footnote)
                    .foregroundStyle(.secondary)
                Text(String(format: NSLocalizedString("已导入消息 %d", comment: ""), progress.importedMessages))
                    .etFont(.footnote)
                    .foregroundStyle(.secondary)
                let currentSessionName = progress.currentSessionName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let currentSessionDisplayName = currentSessionName.isEmpty ? NSLocalizedString("正在整理会话…", comment: "") : currentSessionName
                Text(String(format: NSLocalizedString("当前：%@", comment: ""), currentSessionDisplayName))
                    .etFont(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                ProgressView()
                Text(NSLocalizedString("当前：正在准备迁移…", comment: ""))
                    .etFont(.footnote)
                    .foregroundStyle(.secondary)
            }
            Text(NSLocalizedString("迁移完成后会再次询问是否删除旧 JSON 文件。", comment: ""))
                .etFont(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(20)
        .navigationTitle(NSLocalizedString("迁移中", comment: ""))
        .navigationBarTitleDisplayMode(.inline)
    }
}
