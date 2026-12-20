// ============================================================================
// ChatView.swift
// ============================================================================
// ETOS LLM Studio
//
// 聊天主界面 (iOS) - Telegram 风格
// - Telegram 风格的顶部导航栏（标题 + 副标题）
// - Telegram 风格的底部输入栏（圆角输入框 + 附件 + 发送按钮）
// - 支持壁纸背景、消息气泡
// ============================================================================

import SwiftUI
import Foundation
import MarkdownUI
import ETOSCore
import UIKit
import PhotosUI
import Photos
import AVFoundation
import UniformTypeIdentifiers

struct ChatView: View {
    @Environment(\.displayScale) var displayScale
    @EnvironmentObject var viewModel: ChatViewModel
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.sizeCategory) var sizeCategory
    @Environment(\.accessibilityReduceMotion) var accessibilityReduceMotion
    @Environment(\.accessibilityReduceTransparency) var accessibilityReduceTransparency
    @Environment(\.accessibilityVoiceOverEnabled) var accessibilityVoiceOverEnabled
    @Environment(\.scenePhase) var scenePhase
    @ObservedObject var appConfig = AppConfigStore.shared
    @ObservedObject var toolPermissionCenter = ToolPermissionCenter.shared
    var ttsManager: TTSManager { TTSManager.shared }
    @Environment(\.openURL) var openChatURL
    @State var chatListPresentation = ChatListPresentationState()
    @Namespace var chatImageNamespace
    @ObservedObject var localNotificationCenter = AppLocalNotificationCenter.shared
    @State var isChatVisible = false
    @StateObject var scrollCoordinator = ChatScrollCoordinator()
    @State var navigationDestination: ChatQuickAction?
    @State var fullMessageContentTarget: ChatMessage?
    @State var selectedChatQuickActions: [ChatQuickAction] = ChatQuickActionSelection.fallback
    @State var chatToolbarActions: [ChatQuickAction] = [.temporaryChat, .modelPicker]
    @State var chatOverflowActions: [ChatQuickAction] = []
    @State var isChatQuickActionFolderPresented = false
    @State var isTemporaryChatEnabled = false
    @State var temporaryChatMemoryMode: TemporaryChatMemoryMode = .enabled
    @State var chatTransientNotice: ChatTransientNotice?
    @State var chatTransientNoticeDismissTask: Task<Void, Never>?
    @State var editingMessage: ChatMessage?
    @State var showBranchOptions = false
    @State var messageToBranch: ChatMessage?
    @State var messageToDelete: ChatMessage?
    @State var turnStepsToDelete: Set<UUID>?
    @State var messageVersionToDelete: MessageVersionDeletePayload?
    @State var messageActionSheetPayload: MessageActionSheetPayload?
    @State var pendingMessageActionJumpIndex: Int?
    @State var fullErrorContent: FullErrorContentPayload?
    @State var editingSessionID: UUID?
    @State var sessionDraftName: String = ""
    @State var sessionToDelete: ChatSession?
    @State var sessionInfo: SessionPickerInfoPayload?
    @State var contextCompressionSourceSession: ChatSession?
    @State var pendingContextCompressionSourceSession: ChatSession?
    @State var contextCompressionReminderSourceSession: ChatSession?
    @State var contextCompressionReminderNotificationKeys: Set<ContextCompressionReminderNotificationKey> = []
    @State var continuationContext: ConversationContinuationContext?
    @State var outgoingContinuationContextsByMessageID: [UUID: [ConversationContinuationContext]] = [:]
    @State var unanchoredOutgoingContinuationContexts: [ConversationContinuationContext] = []
    @State var continuationSessionNamesByID: [UUID: String] = [:]
    @State var continuationExpansionState: ConversationContinuationExpansionState = .collapsed
    @State var showGhostSessionAlert = false
    @State var ghostSession: ChatSession?
    @State var sessionPickerSearchText: String = ""
    @State var sessionPickerSearchHits: [UUID: SessionHistorySearchHit] = [:]
    @State var sessionPickerFolderID: UUID?
    @State var isSessionPickerSearching: Bool = false
    @State var sessionPickerLatestSearchToken: Int = 0
    @State var sessionPickerPendingSearchWorkItem: DispatchWorkItem?
    @State var loadedSessionPickerSessions: [ChatSession] = []
    @State var loadedSessionPickerSearchResults: [SessionHistorySearchResult] = []
    @State var isLoadingMoreSessionPickerSessions: Bool = false
    @State var isLoadingMoreSessionPickerSearchResults: Bool = false
    @State var pendingLoadMoreSessionPickerSessionsTask: Task<Void, Never>?
    @State var pendingLoadMoreSessionPickerSearchResultsTask: Task<Void, Never>?
    @State var imageDownloadAlertMessage: String?
    @State var exportSharePayload: ChatExportSharePayload?
    @State var exportErrorMessage: String?
    @State var isMessageSelectionMode = false
    @State var selectedMessageIDs: Set<UUID> = []
    @State var isSelectedMessagesExportPresented = false
    @State var showSelectedMessagesDeleteConfirm = false
    @State var activeChatPickerSheet: ChatPickerSheet?
    @State var awaitsChatPickerDismissalForMessageJump = false
    @State var chatPickerDismissDestination: ChatQuickAction?
    @State var activeChatPickerDetent: PresentationDetent = .medium
    @State var quickModelSettingsTarget: RunnableModel?
    @State var isQuickPromptEditorPresented = false
    @State var isQuickWorldbookBindingPresented = false
    @State var selectedModelPickerProviderID: UUID?
    @State var modelPickerShowsAllModels = false
    @State var isChatLayoutWide = false
    @State var isLandscapeSessionSidebarPresented = true
    @State var transcriptSourceWindow = ChatTranscriptSourceWindow()
    @State var isKeyboardVisible = false
    @State var chatInputBarHeight: CGFloat = 0
    @State var isComposerRequestControlsExpanded = false
    @State var localResourceUsagePanelOffset: CGSize = .zero
    @State var localTerminalPreviewOffset: CGSize = .zero
    @State var localTerminalInitialJobID: UUID?
    @State var currentLocalAgentMode = LocalAgentMode.chat
    @State var localAgentModeSelectionRevision: UInt = 0
    // 快照和逐帧几何留在原生控制器，只把消息身份和交接状态交给 SwiftUI。
    @State var flightState: SendFlightState?
    @State var sendFlightSources = ChatSendFlightSources()
    @State var sendFlightController = ChatSendFlightController()
    @FocusState var composerFocused: Bool
    @FocusState var sessionPickerSearchFocused: Bool
    @ScaledMetric(relativeTo: .body) var modelPickerProviderIconSize: CGFloat = 40
    @ScaledMetric(relativeTo: .caption2) var modelPickerProviderStripHeight: CGFloat = 68

    @MainActor
    init() {
        _scrollCoordinator = StateObject(wrappedValue: ChatScrollCoordinator())
    }

    @MainActor
    init(scrollCoordinator: ChatScrollCoordinator) {
        _scrollCoordinator = StateObject(wrappedValue: scrollCoordinator)
    }

    var draftText: String {
        get { appConfig.chatComposerDraft }
        nonmutating set { appConfig.chatComposerDraft = newValue }
    }

    private enum LayoutConstants {
        static let navBarTitleFont = UIFont.systemFont(ofSize: 16, weight: .semibold)
        static let navBarSubtitleFont = UIFont.systemFont(ofSize: 12)
        static let navBarVerticalPadding: CGFloat = 8
        static let navBarPillVerticalPadding: CGFloat = 6
        static let navBarPillSpacing: CGFloat = 1
        static let navBarBlurFadeMinHeight: CGFloat = 44
        static let navBarBlurFadeMaxHeight: CGFloat = 96
        static let navBarBlurFadeHeightRatio: CGFloat = 0.06
        static let chatPickerAnimation = Animation.spring(response: 0.42, dampingFraction: 0.82)
        static let scrollToBottomButtonAnimation = Animation.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.52)
        static let scrollToBottomButtonSize: CGFloat = 40
        static let scrollNavigationButtonHitSize: CGFloat = 44
        static let scrollNavigationButtonSpacing: CGFloat = 4
        static let scrollToBottomButtonInputSpacing: CGFloat = 16
        static let reasoningPreviewHeightRatio: CGFloat = 0.208
        static let reasoningPreviewMinHeight: CGFloat = 118
        static let reasoningPreviewMaxHeightLimit: CGFloat = 220
        static let sessionPickerMaxSessionsPerPage = 100
        static let sessionPickerInfiniteScrollTriggerRemainingCount = 5
    }

    var chatListSheet: ChatListSheet? {
        get { chatListPresentation.sheet }
        nonmutating set { chatListPresentation.sheet = newValue }
    }
    var chatCodePreview: ChatListCodePreview? {
        get { chatListPresentation.codePreview }
        nonmutating set { chatListPresentation.codePreview = newValue }
    }
    var chatImagePreview: ImagePreviewPayload? {
        get { chatListPresentation.imagePreview }
        nonmutating set { chatListPresentation.imagePreview = newValue }
    }
    var chatImageSourceFrame: CGRect {
        get { chatListPresentation.imageSourceFrame }
        nonmutating set { chatListPresentation.imageSourceFrame = newValue }
    }
    var chatQuickLookURL: URL? {
        get { chatListPresentation.quickLookURL }
        nonmutating set { chatListPresentation.quickLookURL = newValue }
    }
    var chatListFileTask: Task<Void, Never>? {
        get { chatListPresentation.fileTask }
        nonmutating set { chatListPresentation.fileTask = newValue }
    }
    var chatListSearchHit: UUID? {
        get { chatListPresentation.searchHit }
        nonmutating set { chatListPresentation.searchHit = newValue }
    }
    var chatListSearchQuery: String? {
        get { chatListPresentation.searchQuery }
        nonmutating set { chatListPresentation.searchQuery = newValue }
    }

    var navBarTitleFont: UIFont { LayoutConstants.navBarTitleFont }
    var navBarSubtitleFont: UIFont { LayoutConstants.navBarSubtitleFont }
    var navBarVerticalPadding: CGFloat { LayoutConstants.navBarVerticalPadding }
    var navBarPillVerticalPadding: CGFloat { LayoutConstants.navBarPillVerticalPadding }
    var navBarPillSpacing: CGFloat { LayoutConstants.navBarPillSpacing }
    var navBarBlurFadeMinHeight: CGFloat { LayoutConstants.navBarBlurFadeMinHeight }
    var navBarBlurFadeMaxHeight: CGFloat { LayoutConstants.navBarBlurFadeMaxHeight }
    var navBarBlurFadeHeightRatio: CGFloat { LayoutConstants.navBarBlurFadeHeightRatio }
    var chatPickerAnimation: Animation { LayoutConstants.chatPickerAnimation }
    var scrollToBottomButtonAnimation: Animation { LayoutConstants.scrollToBottomButtonAnimation }
    var scrollToBottomButtonSize: CGFloat { LayoutConstants.scrollToBottomButtonSize }
    var scrollNavigationButtonHitSize: CGFloat { LayoutConstants.scrollNavigationButtonHitSize }
    var scrollNavigationButtonSpacing: CGFloat { LayoutConstants.scrollNavigationButtonSpacing }
    var scrollToBottomButtonInputSpacing: CGFloat { LayoutConstants.scrollToBottomButtonInputSpacing }
    var reasoningPreviewHeightRatio: CGFloat { LayoutConstants.reasoningPreviewHeightRatio }
    var reasoningPreviewMinHeight: CGFloat { LayoutConstants.reasoningPreviewMinHeight }
    var reasoningPreviewMaxHeightLimit: CGFloat { LayoutConstants.reasoningPreviewMaxHeightLimit }
    var sessionPickerMaxSessionsPerPage: Int { LayoutConstants.sessionPickerMaxSessionsPerPage }
    var sessionPickerInfiniteScrollTriggerRemainingCount: Int { LayoutConstants.sessionPickerInfiniteScrollTriggerRemainingCount }
    var navBarPillHeight: CGFloat {
        navBarTitleFont.lineHeight
            + navBarSubtitleFont.lineHeight
            + navBarPillSpacing
            + navBarPillVerticalPadding * 2
    }
    var navBarHeight: CGFloat {
        navBarPillHeight + navBarVerticalPadding * 2
    }
    var navBarIconSize: CGFloat {
        navBarPillHeight
    }
    func responsiveReasoningPreviewMaxHeight(for viewportHeight: CGFloat) -> CGFloat {
        let viewportHeight = max(1, viewportHeight)
        guard appConfig.enableResponsiveReasoningPreviewHeight else {
            let percent = appConfig.reasoningPreviewHeightPercent
            let safePercent = percent.isFinite ? max(0, percent) : 0
            return viewportHeight * CGFloat(safePercent / 100)
        }
        let scaledHeight = viewportHeight * reasoningPreviewHeightRatio
        return min(max(scaledHeight, reasoningPreviewMinHeight), reasoningPreviewMaxHeightLimit)
    }
    var usesLandscapeSessionSidebar: Bool {
        isChatLayoutWide
    }
    var usesSystemChatToolbar: Bool {
        ChatToolbarDevicePolicy.currentUsesSystemToolbar
    }
    var isModelPickerPresented: Bool {
        activeChatPickerSheet == .model
    }
    var isSessionPickerPresented: Bool {
        if usesLandscapeSessionSidebar {
            return isLandscapeSessionSidebarPresented
        }
        return activeChatPickerSheet == .session
    }
    var isLiquidGlassEnabled: Bool {
        if #available(iOS 26.0, *) {
            return viewModel.enableLiquidGlass
        }
        return false
    }
    var shouldShowLocalResourceUsageFloatingPanel: Bool {
        appConfig.localModelPerformanceMonitorEnabled
            && LocalModelProviderBridge.isLocalRunnableModel(viewModel.selectedModel)
    }
    var messageDeleteAlertPresented: Binding<Bool> {
        Binding(
            get: { messageToDelete != nil },
            set: { if !$0 { messageToDelete = nil } }
        )
    }
    var turnStepsDeleteAlertPresented: Binding<Bool> {
        Binding(
            get: { turnStepsToDelete != nil },
            set: { if !$0 { turnStepsToDelete = nil } }
        )
    }
    var messageVersionDeleteAlertPresented: Binding<Bool> {
        Binding(
            get: { messageVersionToDelete != nil },
            set: { if !$0 { messageVersionToDelete = nil } }
        )
    }
    var sessionDeleteAlertPresented: Binding<Bool> {
        Binding(
            get: { sessionToDelete != nil },
            set: { isPresented in
                if !isPresented {
                    sessionToDelete = nil
                }
            }
        )
    }
    var exportErrorAlertPresented: Binding<Bool> {
        Binding(
            get: { exportErrorMessage != nil },
            set: { isPresented in
                if !isPresented {
                    exportErrorMessage = nil
                }
            }
        )
    }
    var imageDownloadAlertPresented: Binding<Bool> {
        Binding(
            get: { imageDownloadAlertMessage != nil },
            set: { isPresented in
                if !isPresented {
                    imageDownloadAlertMessage = nil
                }
            }
        )
    }
    var resolvedTopChromeColorScheme: ColorScheme {
        guard viewModel.enableBackground,
              !accessibilityReduceTransparency,
              let profile = viewModel.currentBackgroundLuminanceProfile else {
            return colorScheme
        }
        return profile.resolvedColorScheme(
            in: ChatBackdropLuminanceProfile.topChromeRange,
            backgroundOpacity: viewModel.backgroundOpacity,
            glassTintOpacity: appConfig.liquidGlassTintOpacity,
            usesClearGlass: isLiquidGlassEnabled,
            systemColorScheme: colorScheme
        )
    }
    var resolvedBottomChromeColorScheme: ColorScheme {
        guard viewModel.enableBackground,
              !accessibilityReduceTransparency,
              let profile = viewModel.currentBackgroundLuminanceProfile else {
            return colorScheme
        }
        let range = isKeyboardVisible
            ? ChatBackdropLuminanceProfile.keyboardRaisedComposerRange
            : ChatBackdropLuminanceProfile.bottomComposerRange
        return profile.resolvedColorScheme(
            in: range,
            backgroundOpacity: viewModel.backgroundOpacity,
            glassTintOpacity: appConfig.liquidGlassTintOpacity,
            usesClearGlass: isLiquidGlassEnabled,
            systemColorScheme: colorScheme
        )
    }
    var navBarGlassOverlayColor: Color {
        // 玻璃底色遮罩始终维持系统外观（深色模式保持黑玻璃，绝不反刷成白色药丸）。
        TelegramColors.glassOverlay(
            for: colorScheme,
            tintOpacity: appConfig.liquidGlassTintOpacity
        )
    }
    var scrollToBottomButtonIconColor: Color {
        TelegramColors.controlTint(for: resolvedBottomChromeColorScheme)
    }
    var scrollToBottomButtonMaterialOverlayColor: Color {
        TelegramColors.glassOverlay(
            for: colorScheme,
            tintOpacity: appConfig.liquidGlassTintOpacity
        )
    }
    var scrollToBottomButtonMaterialStrokeColor: Color {
        TelegramColors.glassStroke(
            for: resolvedBottomChromeColorScheme,
            systemScheme: colorScheme
        )
    }
    var scrollToBottomButtonMaterialShadowColor: Color {
        TelegramColors.glassShadow(for: colorScheme)
    }
    var totalSessionPickerCount: Int {
        sessionPickerChildFolders.count + sessionPickerDirectSessions.count
    }
    var sessionPickerSearchResults: [SessionHistorySearchResult] {
        SessionHistorySearchSupport.flattenedResults(
            sessions: sessionPickerSearchSourceSessions,
            hits: sessionPickerSearchHits
        )
    }
    var totalSessionPickerSearchResultCount: Int {
        sessionPickerSearchResults.count
    }
    var hasMoreSessionPickerSessions: Bool {
        loadedSessionPickerSessions.count < sessionPickerDirectSessions.count
    }
    var hasMoreSessionPickerSearchResults: Bool {
        loadedSessionPickerSearchResults.count < totalSessionPickerSearchResultCount
    }
    func isLoadingMoreSessionPickerItems(queryActive: Bool) -> Bool {
        queryActive ? isLoadingMoreSessionPickerSearchResults : isLoadingMoreSessionPickerSessions
    }
    func hasMoreSessionPickerItems(queryActive: Bool) -> Bool {
        queryActive ? hasMoreSessionPickerSearchResults : hasMoreSessionPickerSessions
    }
    var pagedSessionPickerEntries: [SessionMergedEntry] {
        sessionPickerMergedEntries
    }
    var pagedSessionPickerSearchResults: [SessionHistorySearchResult] {
        loadedSessionPickerSearchResults
    }
    var body: some View {
        applyChatSessionTasks(to: applyChatLifecycleObservers(to: chatWithListPresentations))
    }

    @inline(never)
    private func applyChatLifecycleObservers(to content: AnyView) -> AnyView {
        AnyView(
            content
                .environment(\.floatingWidgetSessionID, viewModel.currentSession?.id)
                .task { ToolWidgetFloatingController.shared.observe(viewModel.chatService) }
                .copyCompletionNoticeAction {
                    showChatTransientNotice(.copyCompleted, duration: .seconds(1.4))
                }
                .onAppear {
                    isChatVisible = true
                    reloadChatQuickActions()
                    refreshTemporaryChatState()
                    refreshChatToolPermissionAutoPresentationBlocker()
                    resolvePendingSearchJumpIfNeeded()
                }
                .onDisappear {
                    isChatVisible = false
                    setChatToolPermissionAutoPresentationBlocked(false)
                }
                .onChange(of: chatToolPermissionAutoPresentationBlocked) { _, _ in
                    refreshChatToolPermissionAutoPresentationBlocker()
                }
                .onChange(of: appConfig.chatQuickActionIDs) { _, _ in
                    reloadChatQuickActions()
                }
                .onChange(of: appConfig.chatToolbarActionIDs) { _, _ in
                    reloadChatQuickActions()
                }
        )
    }

    @inline(never)
    private func applyChatSessionTasks(to content: AnyView) -> AnyView {
        AnyView(
            content
                .onChange(of: viewModel.currentSession?.id) { _, _ in
                    localAgentModeSelectionRevision &+= 1
                    currentLocalAgentMode = .chat
                    refreshTemporaryChatState()
                    continuationExpansionState = .collapsed
                    if isMessageSelectionMode {
                        exitMessageSelection()
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: .temporaryChatStateDidChange)) { _ in
                    refreshTemporaryChatState()
                }
                .onReceive(NotificationCenter.default.publisher(for: .cloudSyncLocalDataDidChange)) { _ in
                    Task { await reloadCurrentLocalAgentMode() }
                }
                .task(id: viewModel.currentSession?.id) {
                    await reloadCurrentLocalAgentMode()
                }
                .task(id: conversationContinuationRelationshipRefreshKey) {
                    await reloadConversationContinuationRelationships()
                }
                .task(id: contextCompressionReminderRefreshKey) {
                    await refreshContextCompressionReminderEstimate()
                }
                .task(id: localNotificationCenter.pendingContextCompressionSessionID) {
                    await presentPendingContextCompressionNotification()
                }
                .onChange(of: viewModel.chatSessions) { _, _ in
                    Task { @MainActor in
                        await reloadConversationContinuationRelationships()
                    }
                    if localNotificationCenter.pendingContextCompressionSessionID != nil {
                        Task { @MainActor in
                            await presentPendingContextCompressionNotification()
                        }
                    }
                }
        )
    }

    var chatToolPermissionAutoPresentationBlocked: Bool {
        navigationDestination != nil
            || fullMessageContentTarget != nil
            || chatListSheet != nil
            || chatQuickLookURL != nil
            || chatImagePreview != nil
            || chatCodePreview != nil
            || isChatQuickActionFolderPresented
            || editingMessage != nil
            || viewModel.messageRewritePayload != nil
            || messageActionSheetPayload != nil
            || fullErrorContent != nil
            || sessionInfo != nil
            || contextCompressionSourceSession != nil
            || contextCompressionReminderSourceSession != nil
            || exportSharePayload != nil
            || activeChatPickerSheet != nil
            || showBranchOptions
            || messageToDelete != nil
            || turnStepsToDelete != nil
            || messageVersionToDelete != nil
            || sessionToDelete != nil
            || showGhostSessionAlert
            || exportErrorMessage != nil
            || isMessageSelectionMode
            || viewModel.messageRewriteErrorMessage != nil
            || imageDownloadAlertMessage != nil
            || viewModel.showMemoryEmbeddingErrorAlert
            || viewModel.activeAskUserInputRequest != nil
    }

    func setChatToolPermissionAutoPresentationBlocked(_ blocked: Bool) {
        toolPermissionCenter.setAutoPresentationBlocked(blocked, reason: "ios.chat.presentation")
    }

    func refreshChatToolPermissionAutoPresentationBlocker() {
        setChatToolPermissionAutoPresentationBlocked(chatToolPermissionAutoPresentationBlocked)
    }

    @inline(never)
    var adaptiveChatLayout: AnyView {
        AnyView(
            GeometryReader { proxy in
                let layout = ChatAdaptiveLayout.resolve(
                    size: proxy.size,
                    showsSidebar: isLandscapeSessionSidebarPresented && activeChatPickerSheet != .session,
                    safeAreaInsets: proxy.safeAreaInsets,
                    division: chatDivision(in: proxy)
                )

                // 始终保留同一棵会话子树；宽度变化不能取消录音、附件导入或重建文本编辑器。
                adaptiveConversationLayout(layout: layout)
                    .onAppear {
                        handleChatLayoutChange(isWide: layout.canShowSidebar)
                    }
                    .onChange(of: layout.canShowSidebar) { _, newValue in
                        handleChatLayoutChange(isWide: newValue)
                    }
            }
        )
    }

}

struct LocalResourceUsageFloatingPanel: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var resourceUsageMonitor = LocalResourceUsageMonitor.shared
    let containerSize: CGSize
    let topPadding: CGFloat
    let leadingPadding: CGFloat
    @Binding var offset: CGSize
    let isLiquidGlassEnabled: Bool

    @State private var isExpanded = false
    @State private var resourceUsageTask: Task<Void, Never>?
    @State private var dragStartOffset: CGSize?

    private var panelWidth: CGFloat {
        isExpanded ? 248 : 188
    }

    private var panelHeight: CGFloat {
        isExpanded ? max(64, CGFloat(expandedMetricRowCount) * 28 + 20) : 40
    }

    private var panelSize: CGSize {
        CGSize(width: panelWidth, height: panelHeight)
    }

    var body: some View {
        let currentOffset = clampedOffset(offset, panelSize: panelSize)

        panelContent
            .frame(width: panelWidth, height: panelHeight, alignment: .topLeading)
            .contentShape(RoundedRectangle(cornerRadius: isExpanded ? 14 : 18, style: .continuous))
            .onTapGesture {
                withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                    isExpanded.toggle()
                    offset = self.clampedOffset(offset, panelSize: panelSize)
                }
            }
            .simultaneousGesture(dragGesture(panelSize: panelSize))
            .position(
                x: defaultCenter(for: panelSize).x + currentOffset.width,
                y: defaultCenter(for: panelSize).y + currentOffset.height
            )
            .onAppear {
                startSampling()
            }
            .onDisappear {
                stopSampling()
            }
            .animation(.spring(response: 0.26, dampingFraction: 0.86), value: isExpanded)
            .accessibilityLabel(resourceUsageMonitor.snapshot.displayText)
            .accessibilityAddTraits(.isButton)
    }

    private var panelContent: some View {
        VStack(alignment: .leading, spacing: isExpanded ? 8 : 0) {
            if isExpanded {
                VStack(spacing: 6) {
                    if let cpuPercent = resourceUsageMonitor.snapshot.cpuPercent {
                        resourceUsageMetricRow(
                            iconName: "cpu",
                            title: NSLocalizedString("CPU", comment: "Local resource CPU title"),
                            value: String(format: NSLocalizedString("%.0f%%", comment: "Local resource CPU percent value"), cpuPercent)
                        )
                    }
                    if let gpuAllocatedBytes = resourceUsageMonitor.snapshot.gpuAllocatedBytes,
                       gpuAllocatedBytes > 0 {
                        resourceUsageMetricRow(
                            iconName: "display",
                            title: NSLocalizedString("Metal", comment: "Local resource Metal allocated memory title"),
                            value: formatBytes(gpuAllocatedBytes)
                        )
                    }
                    if let memoryBytes = resourceUsageMonitor.snapshot.memoryBytes {
                        resourceUsageMetricRow(
                            iconName: "memorychip",
                            title: NSLocalizedString("内存", comment: "Local resource memory title"),
                            value: formatBytes(memoryBytes)
                        )
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            } else {
                compactHeader
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, isExpanded ? 10 : 8)
        .background(panelBackground(cornerRadius: isExpanded ? 14 : 18))
    }

    private var compactHeader: some View {
        HStack(spacing: 7) {
            Image(systemName: "speedometer")
                .etFont(.system(size: 12, weight: .semibold))
                .foregroundColor(TelegramColors.attachButtonColor)

            Text(compactDisplayText)
                .etFont(.system(size: 12, weight: .semibold), sampleText: compactDisplayText)
                .foregroundColor(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
                .allowsTightening(true)
                .layoutPriority(1)

            Spacer(minLength: 4)

            Image(systemName: "chevron.up")
                .etFont(.system(size: 10, weight: .semibold))
                .foregroundColor(.secondary)
        }
    }

    private var expandedMetricRowCount: Int {
        var count = 0
        if resourceUsageMonitor.snapshot.cpuPercent != nil {
            count += 1
        }
        if let gpuAllocatedBytes = resourceUsageMonitor.snapshot.gpuAllocatedBytes, gpuAllocatedBytes > 0 {
            count += 1
        }
        if resourceUsageMonitor.snapshot.memoryBytes != nil {
            count += 1
        }
        return count
    }

    private var compactDisplayText: String {
        var parts: [String] = []
        if let cpuPercent = resourceUsageMonitor.snapshot.cpuPercent {
            parts.append(String(format: NSLocalizedString("%.0f%%", comment: "Local resource compact CPU percent"), cpuPercent))
        }
        if let memoryBytes = resourceUsageMonitor.snapshot.memoryBytes {
            parts.append(formatBytes(memoryBytes))
        }
        return parts.isEmpty ? resourceUsageMonitor.snapshot.displayText : parts.joined(separator: " / ")
    }

    private func resourceUsageMetricRow(iconName: String, title: String, value: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: iconName)
                .etFont(.system(size: 11, weight: .semibold))
                .foregroundColor(TelegramColors.attachButtonColor)
                .frame(width: 14)

            Text(title)
                .etFont(.system(size: 12))
                .foregroundColor(.secondary)

            Spacer(minLength: 12)

            Text(value)
                .etFont(.system(size: 12, weight: .semibold), sampleText: value)
                .foregroundColor(.primary)
                .lineLimit(1)
        }
    }

    private func dragGesture(panelSize: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { value in
                if dragStartOffset == nil {
                    dragStartOffset = offset
                }
                let startOffset = dragStartOffset ?? offset
                offset = clampedOffset(
                    CGSize(
                        width: startOffset.width + value.translation.width,
                        height: startOffset.height + value.translation.height
                    ),
                    panelSize: panelSize
                )
            }
            .onEnded { value in
                let startOffset = dragStartOffset ?? offset
                offset = clampedOffset(
                    CGSize(
                        width: startOffset.width + value.translation.width,
                        height: startOffset.height + value.translation.height
                    ),
                    panelSize: panelSize
                )
                dragStartOffset = nil
            }
    }

    private func clampedOffset(_ candidate: CGSize, panelSize: CGSize) -> CGSize {
        let defaultCenter = defaultCenter(for: panelSize)
        let minX = panelSize.width / 2 + 12
        let maxX = max(minX, containerSize.width - panelSize.width / 2 - 12)
        let minY = topPadding + panelSize.height / 2
        let maxY = max(minY, containerSize.height - panelSize.height / 2 - 12)
        let clampedX = min(max(defaultCenter.x + candidate.width, minX), maxX)
        let clampedY = min(max(defaultCenter.y + candidate.height, minY), maxY)
        return CGSize(width: clampedX - defaultCenter.x, height: clampedY - defaultCenter.y)
    }

    private func defaultCenter(for panelSize: CGSize) -> CGPoint {
        CGPoint(
            x: leadingPadding + panelSize.width / 2,
            y: topPadding + panelSize.height / 2
        )
    }

    private func formatBytes(_ bytes: UInt64) -> String {
        bytes == 0 ? "0 B" : StorageUtility.formatSize(Int64(bytes))
    }

    private func startSampling() {
        guard resourceUsageTask == nil else { return }
        resourceUsageTask = Task { @MainActor in
            while !Task.isCancelled {
                await resourceUsageMonitor.refresh()
                do {
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                } catch {
                    return
                }
            }
        }
    }

    private func stopSampling() {
        resourceUsageTask?.cancel()
        resourceUsageTask = nil
    }

    private func panelBackground(cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return Group {
            if isLiquidGlassEnabled {
                if #available(iOS 26.0, *) {
                    shape
                        .fill(Color.clear)
                        .glassEffect(.clear, in: shape)
                        .overlay(shape.fill(glassOverlayColor))
                        .overlay(shape.stroke(glassStrokeColor, lineWidth: 0.5))
                        .shadow(color: glassShadowColor, radius: 8, x: 0, y: 3)
                } else {
                    materialPanelBackground(shape: shape)
                }
            } else {
                materialPanelBackground(shape: shape)
            }
        }
    }

    private func materialPanelBackground(shape: RoundedRectangle) -> some View {
        shape
            .fill(.ultraThinMaterial)
            .overlay(shape.fill(glassOverlayColor))
            .overlay(shape.stroke(glassStrokeColor, lineWidth: 0.5))
            .shadow(color: glassShadowColor, radius: 8, x: 0, y: 3)
    }

    private var glassOverlayColor: Color {
        colorScheme == .dark ? Color.black.opacity(0.24) : Color.white.opacity(0.2)
    }

    private var glassStrokeColor: Color {
        Color.white.opacity(colorScheme == .dark ? 0.18 : 0.28)
    }

    private var glassShadowColor: Color {
        Color.black.opacity(colorScheme == .dark ? 0.3 : 0.1)
    }
}
