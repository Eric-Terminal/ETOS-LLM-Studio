// ============================================================================
// ChatViewConversation.swift
// ============================================================================
// iOS 聊天会话主体、消息列表与界面生命周期。
// ============================================================================

import SwiftUI
import Foundation
import Combine
import ETOSCore
import UIKit
import PhotosUI
import Photos
import AVFoundation
import UniformTypeIdentifiers

extension ChatView {
    // 阻断 Release 跨视图内联并擦除深层修饰器泛型类型，避免主线程实例化视图元数据与动态栈分配溢出真机 1MB 栈预算。
    @inline(never)
    func adaptiveConversationLayout(layout: ChatAdaptiveLayout) -> AnyView {
        AnyView(
            ZStack {
                telegramBackgroundLayer
                    .ignoresSafeArea()

                HStack(spacing: 0) {
                    if layout.sidebarWidth > 0 {
                        chatLandscapeSidebarColumn(width: layout.sidebarWidth)
                        Color.clear.frame(width: layout.sidebarGap)
                    }

                    chatConversationContent(
                        chatViewportWidth: layout.detailWidth,
                        chatViewportSize: CGSize(width: layout.detailWidth, height: layout.size.height),
                        composerWidth: layout.composerWidth,
                        composerOnLeadingSide: layout.composerOnLeadingSide,
                        composerHeightLimit: layout.composerHeightLimit,
                        composerBottomInset: layout.composerBottomInset
                    )
                    .frame(width: layout.detailWidth)
                    .frame(maxHeight: .infinity)
                }
                .frame(width: layout.size.width, alignment: .leading)
                .frame(maxHeight: .infinity)
            }
        )
    }

    @inline(never)
    private func chatLandscapeSidebarColumn(width: CGFloat) -> AnyView {
        AnyView(
            landscapeSessionSidebar
                .frame(width: width)
                .frame(maxHeight: .infinity)
                .background(.regularMaterial)
                .overlay(alignment: .trailing) {
                    Color(uiColor: .separator)
                        .frame(width: 0.5)
                        .frame(maxHeight: .infinity)
                }
        )
    }

    @inline(never)
    func chatConversationContent(
        chatViewportWidth: CGFloat,
        chatViewportSize: CGSize,
        composerWidth: CGFloat,
        composerOnLeadingSide: Bool,
        composerHeightLimit: CGFloat,
        composerBottomInset: CGFloat
    ) -> AnyView {
        let displayedMessages = viewModel.displayMessages
        let sessionMessages = viewModel.allMessagesForSession
        let reasoningPreviewMaxHeight = responsiveReasoningPreviewMaxHeight(for: chatViewportSize.height)
        let composerAvailableHeight = max(0, min(composerHeightLimit, chatViewportSize.height
            - (usesSystemChatToolbar ? 0 : navBarHeight)) - 8)
        let stack = AnyView(
            ZStack {
                chatMessageListInsetContainerView(
                    sessionMessagesEmpty: sessionMessages.isEmpty,
                    reasoningPreviewMaxHeight: reasoningPreviewMaxHeight,
                    chatViewportWidth: chatViewportWidth,
                    composerWidth: composerWidth,
                    composerAvailableHeight: composerAvailableHeight,
                    composerOnLeadingSide: composerOnLeadingSide,
                    composerBottomInset: composerBottomInset
                )

                if !usesSystemChatToolbar && selectedChatQuickActions.count > 1 {
                    chatQuickActionOverlayElement(viewportWidth: chatViewportWidth)
                        .zIndex(40)
                }

                if shouldShowLocalResourceUsageFloatingPanel {
                    chatResourceUsagePanelElement(chatViewportSize: chatViewportSize)
                        .zIndex(24)
                }

                if LocalLinuxChatPreviewPlacement.normalized(appConfig.localLinuxChatPreviewPlacement) == .floating {
                    chatLocalLinuxFloatingElement(chatViewportSize: chatViewportSize)
                        .zIndex(25)
                }

                chatToolWidgetFloatingElement(chatViewportSize: chatViewportSize)
                    .zIndex(26)

                chatTTSFloatingElement()

                chatMemoryRetryNoticeElement()
                    .zIndex(30)

                if let notice = chatTransientNotice {
                    chatTransientNoticeElement(notice)
                        .zIndex(35)
                }

                // 发送飞行气泡覆盖层：从输入框变形飞入落点气泡（置于最顶层）
                chatFlightOverlayElement()

                chatRoleplayScriptHostElement(
                    displayedMessages: displayedMessages,
                    sessionMessages: sessionMessages
                )
            }
        )
        let withLifecycle = applyConversationEnvironmentAndLifecycle(to: stack)
        return applyConversationKeyboardAndNavigationChrome(to: withLifecycle)
    }

    @inline(never)
    private func chatMessageListCoreView(previewHeight: CGFloat) -> AnyView {
        AnyView(
            ChatMessageListHost(chat: self, previewHeight: previewHeight)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilitySortPriority(3)
                .background(ChatSendFlightLayoutAnchor(controller: sendFlightController, region: .viewport))
                .accessibilityActions {
                    if appConfig.chatTimelineNavigationEnabled {
                        if canNavigateToTimelineTop {
                            Button(NSLocalizedString("滚动到顶部", comment: "")) {
                                handleScrollToTopButtonTap()
                            }
                        }
                        if canNavigateOnePageUp {
                            Button(NSLocalizedString("上一页", comment: "")) {
                                handleViewportPageNavigation(.upward)
                            }
                        }
                        if canNavigateOnePageDown {
                            Button(NSLocalizedString("下一页", comment: "")) {
                                handleViewportPageNavigation(.downward)
                            }
                        }
                        if canNavigateToTimelineBottom {
                            Button(NSLocalizedString("滚动到底部", comment: "")) {
                                handleScrollToBottomButtonTap()
                            }
                        }
                    }
                }
        )
    }

    @inline(never)
    private func chatMessageListObservedView(previewHeight: CGFloat) -> AnyView {
        AnyView(
            chatMessageListCoreView(previewHeight: previewHeight)
                .onChange(of: viewModel.currentSession?.id) { oldID, newID in
                    // 首条消息可能先起飞，随后服务才分配会话身份。
                    if oldID != nil || (flightState?.sessionID != nil && flightState?.sessionID != newID) {
                        cancelSendFlight()
                    }
                    scrollCoordinator.resetForSessionChange()
                    chatListSearchHit = nil
                    chatListSearchQuery = nil
                    chatListSheet = nil
                    chatQuickLookURL = nil
                    chatCodePreview = nil
                    chatImagePreview = nil
                    chatListFileTask?.cancel()
                    scrollCoordinator.messageListController?.requestBuild()
                    resolvePendingSearchJumpIfNeeded()
                }
                .onChange(of: viewModel.pendingSearchJumpTarget) { _, _ in
                    resolvePendingSearchJumpIfNeeded()
                }
                .onChange(of: viewModel.displayMessageIdentityVersion) { _, _ in
                    resolvePendingSearchJumpIfNeeded()
                    if accessibilityVoiceOverEnabled { revealScrollNavigationPanel() }
                }
                .onChange(of: accessibilityVoiceOverEnabled) { _, enabled in
                    if enabled { revealScrollNavigationPanel() } else { scheduleScrollNavigationPanelHide() }
                }
                .onChange(of: appConfig.chatTimelineNavigationEnabled) { _, enabled in
                    if !enabled { hideScrollNavigationPanel() }
                    else if accessibilityVoiceOverEnabled { revealScrollNavigationPanel() }
                }
                .onAppear {
                    if accessibilityVoiceOverEnabled { revealScrollNavigationPanel() }
                    resolvePendingSearchJumpIfNeeded()
                }
        )
    }

    @inline(never)
    private func chatMessageListInsetContainerView(
        sessionMessagesEmpty: Bool,
        reasoningPreviewMaxHeight: CGFloat,
        chatViewportWidth: CGFloat,
        composerWidth: CGFloat,
        composerAvailableHeight: CGFloat,
        composerOnLeadingSide: Bool,
        composerBottomInset: CGFloat
    ) -> AnyView {
        let shouldShowOnboardingCard = sessionMessagesEmpty && continuationContext == nil
            && (viewModel.currentSession == nil || viewModel.preparedMessageSnapshot != nil)
        return AnyView(
            chatMessageListObservedView(previewHeight: reasoningPreviewMaxHeight)
                .overlay(alignment: .top) {
                    if viewModel.enableChatTopBlurFade && !usesSystemChatToolbar {
                        navBarFadeBlurOverlay
                    }
                }
                .overlay {
                    chatOnboardingOverlayView(shouldShowOnboardingCard: shouldShowOnboardingCard)
                }
                // 请求控制抽屉展开时，遮罩必须置于起步卡之上，使轻点空白或卡片区域都能优先收起输入抽屉。
                .overlay {
                    if isComposerRequestControlsExpanded {
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture(perform: dismissComposerInput)
                            .accessibilityHidden(true)
                    }
                }
                // Telegram 风格：顶部导航栏
                .safeAreaInset(edge: .top) {
                    if !usesSystemChatToolbar {
                        telegramNavBar
                            .environment(\.colorScheme, resolvedTopChromeColorScheme)
                            .frame(width: chatViewportWidth)
                            .accessibilitySortPriority(4)
                    }
                }
                // Telegram 风格：底部输入栏
                .safeAreaInset(edge: .bottom) {
                    chatBottomComposerDock(
                        chatViewportWidth: chatViewportWidth,
                        composerWidth: composerWidth,
                        composerAvailableHeight: composerAvailableHeight,
                        composerOnLeadingSide: composerOnLeadingSide,
                        composerBottomInset: composerBottomInset
                    )
                    .environment(\.colorScheme, resolvedBottomChromeColorScheme)
                }
                .onPreferenceChange(ChatInputBarHeightPreferenceKey.self) { newHeight in
                    if chatInputBarHeight != newHeight { chatInputBarHeight = newHeight }
                }
        )
    }

    @inline(never)
    private func chatOnboardingOverlayView(shouldShowOnboardingCard: Bool) -> AnyView {
        AnyView(
            ZStack {
                if shouldShowOnboardingCard {
                    ChatOnboardingCardView(isLiquidGlassEnabled: isLiquidGlassEnabled)
                        .opacity(isComposerRequestControlsExpanded ? 0.55 : 1)
                        .allowsHitTesting(!isComposerRequestControlsExpanded)
                        .transition(
                            accessibilityReduceMotion
                                ? .opacity
                                : .opacity.combined(with: .scale(scale: 0.97))
                        )
                        .accessibilitySortPriority(3)
                }
            }
            .animation(
                accessibilityReduceMotion
                    ? .easeInOut(duration: 0.18)
                    : .spring(response: 0.36, dampingFraction: 1.0),
                value: shouldShowOnboardingCard
            )
            .animation(
                accessibilityReduceMotion
                    ? .easeInOut(duration: 0.18)
                    : .spring(response: 0.3, dampingFraction: 1.0),
                value: isComposerRequestControlsExpanded
            )
        )
    }

    @inline(never)
    private func chatBottomComposerDock(
        chatViewportWidth: CGFloat,
        composerWidth: CGFloat,
        composerAvailableHeight: CGFloat,
        composerOnLeadingSide: Bool,
        composerBottomInset: CGFloat
    ) -> AnyView {
        AnyView(
            ChatInputDock(maximumHeight: composerAvailableHeight) {
                VStack(spacing: 0) {
                    if LocalLinuxChatPreviewPlacement.normalized(appConfig.localLinuxChatPreviewPlacement) == .aboveInput {
                        LocalLinuxChatDockedPreview(
                            mode: LocalLinuxChatPreviewMode
                                .normalized(appConfig.localLinuxChatPreviewMode)
                                .resolved(for: currentLocalAgentMode),
                            isLocalLinuxEnabled: appConfig.localLinuxEnabled,
                            agentToolPreview: viewModel.latestAgentToolExecutionPreview,
                            isLiquidGlassEnabled: isLiquidGlassEnabled,
                            onOpenTerminal: { jobID in
                                localTerminalInitialJobID = jobID
                                navigationDestination = .localTerminal
                            },
                            onOpenBrowser: {
                                navigationDestination = .browser
                            }
                        )
                        .padding(.horizontal, 12)
                        .padding(.bottom, 6)
                    }

                    telegramInputBar(
                        availableSize: CGSize(width: composerWidth, height: composerAvailableHeight)
                    )
                    RoleplayScriptButtonBar(sessionID: viewModel.currentSession?.id)
                }
                .accessibilitySortPriority(1)
            }
            .animation(
                accessibilityReduceMotion
                    ? nil
                    : .spring(response: 0.32, dampingFraction: 1),
                value: appConfig.localLinuxChatPreviewPlacement
            )
            .frame(width: composerWidth)
            .frame(width: chatViewportWidth, alignment: composerOnLeadingSide ? .leading : .trailing)
            .padding(.bottom, composerBottomInset)
            .background(ChatSendFlightLayoutAnchor(controller: sendFlightController, region: .composer))
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: ChatInputBarHeightPreferenceKey.self,
                        value: proxy.size.height
                    )
                }
            )
            // 按钮锚定整个底部输入区顶部，角色脚本栏出现时与输入框同步上移。
            .overlay(alignment: .topTrailing) {
                chatScrollNavigationOverlay
            }
        )
    }

    @inline(never)
    private var chatScrollNavigationOverlay: AnyView {
        AnyView(
            Group {
                if appConfig.chatTimelineNavigationEnabled
                    && scrollCoordinator.showScrollNavigationPanel
                    && canPresentExpandedScrollNavigationPanel {
                    telegramScrollNavigationButtons
                        .padding(.trailing, 16)
                        .offset(y: -(scrollNavigationPanelHeight + scrollToBottomButtonInputSpacing))
                        .transition(scrollNavigationPanelTransition)
                } else if scrollCoordinator.showScrollToBottom || (
                    appConfig.chatTimelineNavigationEnabled
                        && scrollCoordinator.showScrollNavigationPanel
                        && canNavigateToTimelineBottom
                ) {
                    telegramScrollToBottomButton(isEnabled: canNavigateToTimelineBottom) {
                        handleScrollToBottomButtonTap()
                    }
                    .padding(.trailing, 16)
                    .offset(y: -(scrollNavigationButtonHitSize + scrollToBottomButtonInputSpacing))
                    .transition(scrollNavigationPanelTransition)
                }
            }
            .accessibilitySortPriority(2)
            .animation(
                accessibilityReduceMotion
                    ? .easeInOut(duration: 0.16)
                    : .spring(response: 0.32, dampingFraction: 0.92),
                value: scrollCoordinator.showScrollToBottom
            )
            .animation(
                accessibilityReduceMotion
                    ? .easeInOut(duration: 0.16)
                    : .spring(response: 0.30, dampingFraction: 1.0),
                value: scrollCoordinator.showScrollNavigationPanel
            )
            .animation(
                accessibilityReduceMotion
                    ? .easeInOut(duration: 0.16)
                    : .spring(response: 0.30, dampingFraction: 1.0),
                value: canPresentExpandedScrollNavigationPanel
            )
        )
    }

    @inline(never)
    private func chatQuickActionOverlayElement(viewportWidth: CGFloat) -> AnyView {
        AnyView(chatQuickActionFolderOverlay(viewportWidth: viewportWidth))
    }

    @inline(never)
    private func chatResourceUsagePanelElement(chatViewportSize: CGSize) -> AnyView {
        AnyView(
            LocalResourceUsageFloatingPanel(
                containerSize: chatViewportSize,
                topPadding: (usesSystemChatToolbar ? 0 : navBarHeight) + 12,
                leadingPadding: 16,
                offset: $localResourceUsagePanelOffset,
                isLiquidGlassEnabled: isLiquidGlassEnabled
            )
            .transition(accessibilityReduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
        )
    }

    @inline(never)
    private func chatLocalLinuxFloatingElement(chatViewportSize: CGSize) -> AnyView {
        AnyView(
            LocalLinuxChatFloatingPreview(
                mode: LocalLinuxChatPreviewMode
                    .normalized(appConfig.localLinuxChatPreviewMode)
                    .resolved(for: currentLocalAgentMode),
                isLocalLinuxEnabled: appConfig.localLinuxEnabled,
                agentToolPreview: viewModel.latestAgentToolExecutionPreview,
                sessionID: viewModel.currentSession?.id,
                containerSize: chatViewportSize,
                topPadding: (usesSystemChatToolbar ? 0 : navBarHeight) + 12,
                bottomPadding: max(16, chatInputBarHeight + 16),
                offset: $localTerminalPreviewOffset,
                isLiquidGlassEnabled: isLiquidGlassEnabled,
                onOpenTerminal: { jobID in
                    localTerminalInitialJobID = jobID
                    navigationDestination = .localTerminal
                },
                onOpenBrowser: {
                    navigationDestination = .browser
                }
            )
            .transition(accessibilityReduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
        )
    }

    @inline(never)
    private func chatToolWidgetFloatingElement(chatViewportSize: CGSize) -> AnyView {
        AnyView(
            ToolWidgetFloatingHost(
                sessionID: viewModel.currentSession?.id,
                containerSize: chatViewportSize,
                topPadding: (usesSystemChatToolbar ? 0 : navBarHeight) + 12,
                bottomPadding: max(16, chatInputBarHeight + 16),
                isLiquidGlassEnabled: isLiquidGlassEnabled
            )
        )
    }

    @inline(never)
    private func chatTTSFloatingElement() -> AnyView {
        AnyView(
            VStack {
                Spacer()
                TTSFloatingController()
            }
        )
    }

    @inline(never)
    private func chatMemoryRetryNoticeElement() -> AnyView {
        AnyView(
            ZStack {
                if let notice = viewModel.memoryRetryStoppedNoticeMessage {
                    VStack {
                        memoryRetryStoppedNoticeBanner(text: notice)
                            .padding(.top, 12)
                            .padding(.horizontal, 12)
                        Spacer()
                    }
                    .transition(
                        accessibilityReduceMotion
                            ? .opacity
                            : .move(edge: .top).combined(with: .opacity)
                    )
                }
            }
            .animation(
                accessibilityReduceMotion
                    ? .easeInOut(duration: 0.16)
                    : .spring(response: 0.32, dampingFraction: 1.0),
                value: viewModel.memoryRetryStoppedNoticeMessage
            )
        )
    }

    @inline(never)
    private func chatTransientNoticeElement(_ notice: ChatTransientNotice) -> AnyView {
        AnyView(
            VStack {
                Spacer()
                chatTransientNoticeBanner(notice)
                    .padding(.horizontal, 16)
                    .padding(.bottom, chatInputBarHeight + 12)
            }
            .allowsHitTesting(false)
            .transition(
                accessibilityReduceMotion
                    ? .opacity
                    : .move(edge: .bottom).combined(with: .opacity)
            )
        )
    }

    @inline(never)
    private func chatFlightOverlayElement() -> AnyView {
        AnyView(flightOverlayLayer)
    }

    @inline(never)
    private func chatRoleplayScriptHostElement(
        displayedMessages: [ChatMessageRenderState],
        sessionMessages: [ChatMessage]
    ) -> AnyView {
        AnyView(
            RoleplaySessionScriptHost(
                sessionID: viewModel.currentSession?.id,
                messageID: displayedMessages.last?.message.id,
                versionIndex: displayedMessages.last?.message.getCurrentVersionIndex() ?? 0,
                chatMessages: sessionMessages
            )
        )
    }

    @inline(never)
    private func applyConversationEnvironmentAndLifecycle(to content: AnyView) -> AnyView {
        AnyView(
            content
                .coordinateSpace(.named(ChatView.flightCoordinateSpace))
                .environment(\.chatSendFlightSources, sendFlightSources)
                .environment(\.chatSendFlightController, sendFlightController)
                .onChange(of: scenePhase) { _, phase in
                    if phase != .active { cancelSendFlight() }
                }
                .onChange(of: accessibilityReduceMotion) { _, isEnabled in
                    if isEnabled { cancelSendFlight() }
                }
                .background(ChatTranscriptSourceWindowReader(source: transcriptSourceWindow))
                .onDisappear {
                    scrollCoordinator.prepareForDisappearance()
                    chatListFileTask?.cancel()
                    cancelSendFlight()
                    chatTransientNoticeDismissTask?.cancel()
                    chatTransientNoticeDismissTask = nil
                    chatTransientNotice = nil
                }
        )
    }

    @inline(never)
    private func applyConversationKeyboardAndNavigationChrome(to content: AnyView) -> AnyView {
        AnyView(
            content
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                    isKeyboardVisible = true
                }
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                    isKeyboardVisible = false
                }
                .toolbar(usesSystemChatToolbar ? .visible : .hidden, for: .navigationBar)
                .navigationTitle(viewModel.currentSession?.name ?? NSLocalizedString("新的对话", comment: ""))
                .navigationBarTitleDisplayMode(.inline)
                .modifier(ChatNavigationSubtitle(modelName: modelSubtitle, isEnabled: usesSystemChatToolbar))
                .toolbar {
                    if #available(iOS 27.1, *), usesSystemChatToolbar {
                        adaptiveChatToolbar
                    }
                }
                .toolbar(.hidden, for: .tabBar)
        )
    }
}
