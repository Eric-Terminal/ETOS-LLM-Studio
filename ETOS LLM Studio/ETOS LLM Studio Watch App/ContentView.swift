// ============================================================================
// ContentView.swift
// ============================================================================
// ETOS LLM Studio Watch App 主视图入口。
// ============================================================================

import SwiftUI
import Foundation
import Combine
import ETOSCore

struct ContentView: View {
    @Environment(\.displayScale) var displayScale
    @Environment(\.scenePhase) var scenePhase

    @Environment(\.colorScheme) var colorScheme
    @Environment(\.accessibilityReduceMotion) var accessibilityReduceMotion
    @EnvironmentObject var launchStateMachine: AppLaunchStateMachine
    @StateObject var viewModel = ChatViewModel()
    @StateObject var guideController = GuideConversationController(historyStore: .contextualHelp)
    @StateObject var announcementManager = AnnouncementManager.shared
    @StateObject var surveyManager = SurveyManager.shared
    @StateObject var deviceMessages = DeviceMessageManager.shared
    @StateObject var legacyJSONMigrationManager = LegacyJSONMigrationManager.shared
    @StateObject var quarantineRecovery = WatchQuarantineAutoRecoveryCoordinator()
    @ObservedObject var notificationCenter = AppLocalNotificationCenter.shared
    @ObservedObject var appConfig = AppConfigStore.shared
    @ObservedObject var appLockManager = AppLockManager.shared
    @ObservedObject var toolPermissionCenter = ToolPermissionCenter.shared
    @State var isAtBottom = true
    @State var showScrollToBottomButton = false
    @State var fullErrorContent: String?
    @ObservedObject var setupPresentation = GuideSetupPresentation.shared
    @State var pendingGuideTarget: GuideNavigationDestination?
    @State var settingsStackID = UUID()
    @State var isSettingsPresented = false
    @State var settingsDestination: WatchSettingsNavigationDestination?
    @State var isSessionListPresented = false
    @State var messageActionsTarget: WatchMessageActionsNavigationTarget?
    @State var fullMessageContentTarget: ChatMessage?
    @State var messageRewriteTarget: WatchMessageRewriteNavigationTarget?
    @State var isMessageSelectionMode = false
    @State var selectedMessageIDs: Set<UUID> = []
    @State var selectedMessagesExportTarget: WatchSelectedMessagesExportNavigationTarget?
    @State var showMessageSelectionActions = false
    @State var showSelectedMessagesDeleteConfirm = false
    @State var dailyPulsePreparationTask: Task<Void, Never>?
    @State var shouldForceScrollToBottom = false
    @State var shouldKeepBottomPinned = true
    @State var suppressAutoScrollOnce = false
    @State var pendingHistoryResetWorkItem: DispatchWorkItem?
    @State var pendingBottomSnapTask: Task<Void, Never>?
    @State var watchInputLayoutSettleTask: Task<Void, Never>?
    @State var needsImmediateBottomSnap = true
    @State var isWatchInputLayoutSettling = false
    @State var bottomAnchorVisibilityWorkItem: DispatchWorkItem?
    @State var shouldRestorePendingJumpOnAppear = false
    @State var pendingJumpRequest: MessageJumpRequest?
    @State var pendingAutomaticHistoryLoadRequest: WatchAutomaticHistoryLoadRequest?
    @State var automaticHistoryAnchorTask: Task<Void, Never>?
    @State var isAutomaticHistoryLoadInFlight = false
    @State var lastAutomaticHistoryLoadAnchorID: UUID?
    @State var automaticHistoryBoundaryBlockedAnchorID: UUID?
    @State var deferredAutomaticHistoryBoundaryRequest: WatchAutomaticHistoryLoadRequest?
    @State var launchRecoveryNoticeMessage: String?
    @State var retainedStartupOverlayMode: WatchDatabaseStartupOverlayView.Mode?
    @State var queuedLaunchRecoveryNotices: [String] = []
    @Environment(\.sizeCategory) var sizeCategory
    @State var rootBodyFont: Font = .body
    @State var rootFontPreparationTask: Task<Void, Never>?
    @State var legacyMigrationErrorMessage: String?
    @State var didEnterBackgroundSinceLastActivation = false
    @State var isRequestControlsPresented = false
    @State var isAttachmentImportPresented = false
    @State var attachmentSourceText: String = ""
    @State var importSourceHistory: [String] = []
    @State var presentedAskUserInputRequest: AppToolAskUserInputRequest?
    @State var continuationContext: ConversationContinuationContext?
    @State var outgoingContinuationContextsByMessageID: [UUID: [ConversationContinuationContext]] = [:]
    @State var unanchoredOutgoingContinuationContexts: [ConversationContinuationContext] = []
    @State var continuationSessionNamesByID: [UUID: String] = [:]
    @State var isContextCompressionPresented = false
    @State var watchInputQuickActionDestination: WatchInputQuickAction?
    @State var contextCompressionReminderSourceSession: ChatSession?
    @State var contextCompressionReminderNotificationKeys: Set<WatchContextCompressionReminderNotificationKey> = []
    @State var chatTransientNotice: WatchChatTransientNotice?
    @State var chatTransientNoticeDismissTask: Task<Void, Never>?
    @State var watchChatPage: WatchChatPage = .chat
    @State var activeUserTerminalJobIDs: [UUID] = []

    var effectiveFontScale: CGFloat {
        CGFloat(FontLibrary.effectiveFontScale(appConfig.fontCustomScale, isCustomFontEnabled: appConfig.fontUseCustomFonts))
    }

    var inputControlHeight: CGFloat {
        max(38, 38 * effectiveFontScale)
    }

    let inputBubbleVerticalPadding: CGFloat = 8
    let emptyStateSpacerHeight: CGFloat = 120
    let bottomAnchorID = "inputBubble"
    let watchBottomPinnedDistanceThreshold: CGFloat = 24
    let watchScrollToBottomButtonRevealDistance: CGFloat = 48
    let watchAutomaticHistoryLoadTriggerDistance: CGFloat = 32

    var isLiquidGlassEnabled: Bool {
        if #available(watchOS 26.0, *) {
            return viewModel.enableLiquidGlass
        } else {
            return false
        }
    }

    var body: some View {
        ZStack {
            chatBackgroundLayer
                .ignoresSafeArea()

            NavigationStack {
                legacyChatRootView
            }
            .disabled(isRestoringQuarantineSuggestion)
            .cloudOverwriteBrowser()
            .environmentObject(guideController)
            .onReceive(GuideNavigationCoordinator.shared.navigationRequests) { target in
                guideController.discardPendingProposalForNavigation()
                WatchGuideSheetNavigation.shared.dismissThen { routeFromGuide(to: target) }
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
            .onReceive(NotificationCenter.default.publisher(for: .requestContinueDailyPulseChat)) { _ in
                Task { @MainActor in
                    applyDailyPulseContinuationIfNeeded()
                }
            }
            .onChange(of: viewModel.activeSheet) {
                if viewModel.activeSheet == nil {
                    viewModel.saveCurrentSessionDetails()
                }
            }

            if let notice = viewModel.memoryRetryStoppedNoticeMessage {
                VStack {
                    memoryRetryStoppedNoticeBanner(text: notice)
                        .padding(.top, 8)
                        .padding(.horizontal, 8)
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(20)
            }

            if let notice = chatTransientNotice {
                VStack {
                    Spacer()
                    chatTransientNoticeBanner(notice)
                        .padding(.horizontal, 8)
                        .padding(.bottom, inputControlHeight + 16)
                }
                .allowsHitTesting(false)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .zIndex(24)
            }

            VStack {
                Spacer()
                TTSFloatingController()
            }

            if appLockManager.state == .locked {
                AppLockOverlayView()
                    .zIndex(1_000)
            }

            if launchStateMachine.phase == .waitingForDatabaseUnlock {
                DatabaseUnlockOverlayView {
                    handleDatabaseUnlocked()
                }
                .zIndex(2_000)
            } else if let overlayMode = activeStartupOverlayMode {
                WatchDatabaseStartupOverlayView(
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

            if isRestoringQuarantineSuggestion {
                WatchQuarantineAutoRecoveryProgressOverlay()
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
        .copyCompletionNoticeAction {
            showChatTransientNotice(.copyCompleted, duration: .seconds(1.4))
        }
        .environment(\.font, rootBodyFont)
        .onChange(of: sizeCategory) { _, _ in
            refreshRootBodyFont()
        }
        .onAppear {
            refreshRootBodyFont()
            refreshAttachmentSourceHistory()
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
        .localLinuxDiagnosticFeedback(blocked: watchToolPermissionAutoPresentationBlocked || toolPermissionCenter.activeRequest != nil)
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
        .onChange(of: appConfig.watchAttachmentSourceHistory) { _, _ in
            refreshAttachmentSourceHistory()
        }
        .onChange(of: appConfig.watchAttachmentLastSource) { _, _ in
            refreshAttachmentSourceHistory()
        }
        .task(id: conversationContinuationRelationshipRefreshKey) {
            await reloadConversationContinuationRelationships()
        }
        .task(id: contextCompressionReminderRefreshKey) {
            await refreshContextCompressionReminderEstimate()
        }
        .onChange(of: viewModel.chatSessions) { _, _ in
            Task { @MainActor in
                await reloadConversationContinuationRelationships()
            }
            if notificationCenter.pendingContextCompressionSessionID != nil {
                Task { @MainActor in
                    openContextCompressionFromNotification()
                }
            }
        }
        .onDisappear {
            pendingHistoryResetWorkItem?.cancel()
            pendingHistoryResetWorkItem = nil
            pendingBottomSnapTask?.cancel()
            pendingBottomSnapTask = nil
            watchInputLayoutSettleTask?.cancel()
            watchInputLayoutSettleTask = nil
            cancelAutomaticHistoryNavigation()
            bottomAnchorVisibilityWorkItem?.cancel()
            bottomAnchorVisibilityWorkItem = nil
            chatTransientNoticeDismissTask?.cancel()
            chatTransientNoticeDismissTask = nil
        }
        .sheet(isPresented: $legacyJSONMigrationManager.isMigrationPromptPresented) {
            NavigationStack {
                legacyJSONMigrationPromptSheet
            }
            .interactiveDismissDisabled(true)
            .appLockOverlayLayer()
        }
        .sheet(isPresented: Binding(
            get: { legacyJSONMigrationManager.isMigrating },
            set: { _ in }
        )) {
            NavigationStack {
                legacyJSONMigrationProgressSheet
            }
            .interactiveDismissDisabled(true)
            .appLockOverlayLayer()
        }
        .alert(NSLocalizedString("是否清理旧版 JSON 文件？", comment: ""),
            isPresented: $legacyJSONMigrationManager.isCleanupPromptPresented
        ) {
            Button(NSLocalizedString("保留", comment: ""), role: .cancel) {
                legacyJSONMigrationManager.keepLegacyJSONForNow()
            }
            Button(NSLocalizedString("删除", comment: "")) {
                legacyJSONMigrationManager.cleanupLegacyJSONArtifacts()
            }
        } message: {
            Text(NSLocalizedString("SQLite 迁移完成后，建议删除旧 JSON 释放空间。", comment: ""))
        }
        .alert(NSLocalizedString("迁移失败", comment: ""), isPresented: Binding(
            get: { legacyMigrationErrorMessage != nil },
            set: { if !$0 { legacyMigrationErrorMessage = nil } }
        )) {
            Button(NSLocalizedString("好的", comment: ""), role: .cancel) {}
        } message: {
            Text(legacyMigrationErrorMessage ?? "")
        }
        .onReceive(legacyJSONMigrationManager.$errorMessage) { message in
            guard let message, !message.isEmpty else { return }
            legacyMigrationErrorMessage = message
        }
        .onReceive(NotificationCenter.default.publisher(for: .legacyJSONMigrationDidFinish)) { _ in
            viewModel.reloadPersistedDataAfterLegacyJSONMigration()
        }
        .onReceive(NotificationCenter.default.publisher(for: .databaseEncryptionDidUnlock)) { _ in
            handleDatabaseUnlocked()
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .active:
                WatchLocalLinuxBackgroundCoordinator.shared.sceneDidBecomeActive()
                TTSManager.shared.setApplicationIsInBackground(false)
                appLockManager.handleSceneDidBecomeActive()
                if didEnterBackgroundSinceLastActivation {
                    ChatService.shared.openNewSessionIfRestoreWindowExpired()
                    didEnterBackgroundSinceLastActivation = false
                }
            case .background:
                Task {
                    await guideController.persistHistory()
                }
                TTSManager.shared.setApplicationIsInBackground(true)
                appLockManager.handleSceneDidEnterBackground()
                ChatService.recordAppDidEnterBackground()
                didEnterBackgroundSinceLastActivation = true
                Task {
                    // 仅在无位置/音频/扩展会话保活时立即归因中断，保留长程后台自动审批与命令连续执行。
                    await WatchLocalLinuxBackgroundCoordinator.shared.sceneDidEnterBackground()
                    await AppConfigStore.shared.flushPendingWrites()
                }
            default:
                break
            }
        }
        .task {
            appLockManager.refreshState()
        }
        .animation(.easeInOut(duration: 0.2), value: viewModel.memoryRetryStoppedNoticeMessage)
        .animation(.easeInOut(duration: 0.18), value: chatTransientNotice?.message)
    }

    private var activeStartupOverlayMode: WatchDatabaseStartupOverlayView.Mode? {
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

    private func handleDatabaseUnlocked() {
        guard launchStateMachine.phase == .waitingForDatabaseUnlock else { return }
        appConfig.reloadFromPersistentStore()
        viewModel.reloadPersistedDataAfterLegacyJSONMigration()
        launchStateMachine.continueAfterDatabaseUnlock()
    }
}

enum WatchAutomaticHistoryDirection: Equatable {
    case earlier
    case later
}

struct WatchAutomaticHistoryLoadRequest: Equatable {
    let direction: WatchAutomaticHistoryDirection
    let anchorMessageID: UUID
}
