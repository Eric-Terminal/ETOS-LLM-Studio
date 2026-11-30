// ============================================================================
// ChatViewConversation.swift
// ============================================================================
// iOS 聊天会话主体、消息列表与界面生命周期。
// ============================================================================

import SwiftUI
import Foundation
import Combine
import MarkdownUI
import ETOSCore
import UIKit
import PhotosUI
import Photos
import AVFoundation
import UniformTypeIdentifiers

extension ChatView {
    func adaptiveConversationLayout(layout: ChatAdaptiveLayout) -> some View {
        ZStack {
            telegramBackgroundLayer
                .ignoresSafeArea()

            HStack(spacing: 0) {
                if layout.sidebarWidth > 0 {
                    landscapeSessionSidebar
                        .frame(width: layout.sidebarWidth)
                        .frame(maxHeight: .infinity)
                        .background(.regularMaterial)
                        .overlay(alignment: .trailing) {
                            Color(uiColor: .separator)
                                .frame(width: 0.5)
                                .frame(maxHeight: .infinity)
                        }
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
    }

    @ViewBuilder
    func chatConversationContent(
        chatViewportWidth: CGFloat,
        chatViewportSize: CGSize,
        composerWidth: CGFloat,
        composerOnLeadingSide: Bool,
        composerHeightLimit: CGFloat,
        composerBottomInset: CGFloat
    ) -> some View {
        let displayedMessages = viewModel.displayMessages
        let sessionMessages = viewModel.allMessagesForSession
        let retryableMessageIDs = viewModel.retryableMessageIDs
        let messageLayoutWidth = max(1, chatViewportWidth - 16)
        let reasoningPreviewMaxHeight = responsiveReasoningPreviewMaxHeight(for: chatViewportSize.height)
        let composerAvailableHeight = max(0, min(composerHeightLimit, chatViewportSize.height
            - (usesSystemChatToolbar ? 0 : navBarHeight)) - 8)
        ZStack {
                // Z-Index 1: 消息列表
                ScrollViewReader { chatScrollProxy in
                ScrollView {
                    VStack(spacing: 0) {
                        ChatScrollMetricsObserver(
                            keepsBottomPinned: scrollCoordinator.keepsBottomPinnedBinding,
                            isStreaming: viewModel.isSendingMessage,
                            streamingDisplayMode: ChatStreamingDisplayMode.normalized(
                                appConfig.chatStreamingDisplayMode
                            ),
                            reduceMotion: accessibilityReduceMotion,
                            metricsRefreshGeneration: scrollCoordinator.bottomScrollCommandGeneration,
                            metricThresholds: ChatScrollMetricThresholds(
                                arrival: bottomScrollCommandArrivalTolerance,
                                bottomPinned: bottomPinnedDistanceThreshold,
                                bottomButton: scrollToBottomButtonRevealDistance,
                                historyLoading: automaticHistoryLoadTriggerDistance
                            ),
                            isViewportTransitioning: scrollCoordinator.isChatLayoutSettling,
                            hasProgrammaticScrollCommand: hasChatProgrammaticScrollOwnership,
                            anchorAdjustment: pendingChatAnchorAdjustment,
                            onAnchorAdjustmentApplied: { adjustmentID in
                                completeChatAnchorAdjustment(id: adjustmentID)
                            },
                            viewportPageRequest: scrollCoordinator.pendingViewportPageRequest,
                            onViewportPageRequestCompleted: { requestID in
                                scrollCoordinator.completeViewportPageRequest(id: requestID)
                            },
                            onUserPanBegan: {
                                cancelSendFlight()
                                handleChatScrollPanBegan()
                            },
                            isViewportActive: isChatVisible && scenePhase == .active,
                            layoutTransitionRevision: scrollCoordinator.layoutTransitionRevision,
                            onViewportLayoutSettled: { revision in
                                scrollCoordinator.completeLayoutTransition(revision: revision)
                            },
                            onStreamingFollowActivityChange: { isActive in
                                if scrollCoordinator.isStreamingViewportFollowing != isActive {
                                    scrollCoordinator.isStreamingViewportFollowing = isActive
                                }
                            },
                            timelineEdgeNavigationEnabled: appConfig.chatTimelineNavigationEnabled,
                            onTimelineEdgeReveal: {
                                guard !scrollCoordinator.showScrollNavigationPanel else { return }
                                revealScrollNavigationPanel()
                            },
                            onTimelineEdgeGestureEnded: {
                                guard scrollCoordinator.showScrollNavigationPanel else { return }
                                scheduleScrollNavigationPanelHide()
                            }
                        ) { distanceToBottom, distanceToTop, isUserInteracting in
                            handleChatScrollMetrics(
                                distanceToBottom: distanceToBottom,
                                distanceToTop: distanceToTop,
                                isUserInteracting: isUserInteracting
                            )
                        }
                        .frame(width: 0, height: 0)

                        LazyVStack(spacing: 0) {
                            // 顶部留白（为导航栏留出空间）
                            Color.clear
                                .frame(height: 8)
                                .id(ChatScrollTargetID.top)

                            // 历史加载提示
                            historyBanner

                            if let continuationContext,
                               !continuationContext.isSourceSessionLinkHidden {
                                ConversationContinuationLinkBubble(
                                    kind: .sourceSession,
                                    linkedSessionName: continuationSourceSessionName(
                                        for: continuationContext
                                    ),
                                    linkedSessionAvailable: continuationSessionNamesByID[
                                        continuationContext.sourceSessionID
                                    ] != nil,
                                    onOpen: {
                                        _ = viewModel.setCurrentSessionIfExists(
                                            sessionID: continuationContext.sourceSessionID
                                        )
                                    },
                                    onDelete: {
                                        hideConversationContinuationLink(
                                            in: continuationContext,
                                            kind: .sourceSession
                                        )
                                    }
                                )
                                .id(continuationContext.id)
                            }

                            if let continuationContext {
                                ConversationContinuationBubble(
                                    context: continuationContext,
                                    expansionState: $continuationExpansionState,
                                    enableAdvancedRenderer: viewModel.enableAdvancedRenderer,
                                    enableBackground: viewModel.enableBackground,
                                    enableLiquidGlass: isLiquidGlassEnabled,
                                    enableNoBubbleUI: viewModel.enableNoBubbleUI,
                                    onExpansionStateChange: handleContinuationExpansionStateChange
                                )
                                .padding(.horizontal, 12)
                                .padding(.bottom, 8)
                            }

                            // 消息列表
                            ForEach(Array(displayedMessages.enumerated()), id: \.element.id) { index, state in
                                let message = state.message
                                let previousMessage = index > 0 ? displayedMessages[index - 1].message : nil
                                let nextMessage = index + 1 < displayedMessages.count ? displayedMessages[index + 1].message : nil
                                let mergeWithPrevious = shouldMergeTurnMessages(previousMessage, with: message)
                                let mergeWithNext = shouldMergeTurnMessages(message, with: nextMessage)
                                let messageActionBarContinuesToNext = shouldContinueMessageActionBar(message, with: nextMessage)
                                let connectsTimelineFromPrevious = shouldConnectTimeline(previousMessage, with: message)
                                let connectsTimelineToNext = shouldConnectTimeline(message, with: nextMessage)
                                let showsStreamingIndicators = viewModel.isActivelyStreaming(message)
                                // 贴底流式气泡只跟随真实滚动偏移，避免相位弹簧与吸底校正互相拉扯。
                                let isBottomPinnedStreamingBubble = showsStreamingIndicators && scrollCoordinator.shouldKeepBottomPinned
                                let sendFlightTarget = self.sendFlightTarget(for: message.id)
                                let reportsSendFlightTarget = sendFlightTarget != nil
                                let sendFlightOpacity = sendFlightMessageOpacity(for: message)
                                let preparedMarkdownPayload = viewModel.preparedMarkdownByMessageID[message.id]
                                let preparedReasoningMarkdownPayload = viewModel.preparedReasoningMarkdownByMessageID[message.id]
                                let layoutIntegrityMetadata: ChatMessageLayoutMetadata? = if
                                    shouldReportChatViewportLayoutFrames
                                {
                                    ChatMessageLayoutMetadata(
                                        role: message.role.rawValue,
                                        contentUTF8Length: preparedMarkdownPayload?.sourceUTF8Length ?? 0,
                                        reasoningUTF8Length:
                                            preparedReasoningMarkdownPayload?.sourceUTF8Length ?? 0,
                                        isAwaitingStaticHandoff: state.streamingMarkdownState
                                            .isAwaitingStaticHandoff(channel: .content)
                                            || state.streamingMarkdownState
                                                .isAwaitingStaticHandoff(channel: .reasoning),
                                        hasPreparedMarkdown: preparedMarkdownPayload != nil,
                                        hasPreparedReasoningMarkdown: preparedReasoningMarkdownPayload != nil,
                                        layoutRevision: state.layoutRevision,
                                        recoveryRevision: scrollCoordinator.chatLayoutIntegrityMonitor.recoveryRevision(for: message.id),
                                        rendererHandoffRevision: state.rendererHandoffRevision,
                                        rendererHandoffAt: state.lastRendererHandoffAt,
                                        usesNoBubbleStyle: viewModel.enableNoBubbleUI
                                            && message.role != .error
                                            && !(message.role == .user && message.authorKind == .user),
                                        contentRenderer: ChatBubbleRendererIdentity.resolved(
                                            hasContent: !message.content.isEmpty,
                                            enableMarkdown: viewModel.enableMarkdown,
                                            isStreaming: showsStreamingIndicators,
                                            isAwaitingStaticHandoff: state.streamingMarkdownState
                                                .isAwaitingStaticHandoff(channel: .content),
                                            hasPreparedMarkdown: preparedMarkdownPayload != nil,
                                            usesWebRenderer: viewModel.enableAdvancedRenderer
                                                && preparedMarkdownPayload?.containsMermaidContent == true,
                                            hasRoleplayHTML: state.roleplayHTML?.containsHTML == true
                                        ),
                                        reasoningRenderer: ChatBubbleRendererIdentity.resolved(
                                            hasContent: !(message.reasoningContent?.isEmpty ?? true),
                                            enableMarkdown: viewModel.enableMarkdown,
                                            isStreaming: showsStreamingIndicators,
                                            isAwaitingStaticHandoff: state.streamingMarkdownState
                                                .isAwaitingStaticHandoff(channel: .reasoning),
                                            hasPreparedMarkdown: preparedReasoningMarkdownPayload != nil,
                                            usesWebRenderer: viewModel.enableAdvancedRenderer
                                                && preparedReasoningMarkdownPayload?.containsMermaidContent == true
                                        ),
                                        layoutWidthBucket: ChatBubbleLayoutIdentity.widthBucket(
                                            for: messageLayoutWidth
                                        )
                                    )
                                } else {
                                    nil
                                }
                                ChatBubble(
                                    messageState: state,
                                    roleplaySessionID: viewModel.currentSession?.id,
                                    roleplayMessages: sessionMessages,
                                    layoutWidth: messageLayoutWidth,
                                    reasoningPreviewMaxHeight: reasoningPreviewMaxHeight,
                                    preparedMarkdownPayload: preparedMarkdownPayload,
                                    preparedReasoningMarkdownPayload: preparedReasoningMarkdownPayload,
                                    preparedReasoningByMessageID: viewModel.preparedReasoningMarkdownByMessageID,
                                    reasoningThinkingTitle: viewModel.reasoningThinkingTitleByMessageID[message.id],
                                    reasoningThinkingTitlesByMessageID: viewModel.reasoningThinkingTitleByMessageID,
                                    isReasoningExpanded: Binding(
                                        get: { viewModel.reasoningExpandedState[message.id, default: false] },
                                        set: { isExpanded in
                                            viewModel.setReasoningExpanded(isExpanded, for: message.id)
                                            if isExpanded {
                                                scrollCoordinator.shouldKeepBottomPinned = false
                                            }
                                        }
                                    ),
                                    isReasoningAutoPreview: viewModel.isAutoReasoningPreview(for: message.id),
                                    mergedProcessExpandedState: { groupID in
                                        viewModel.mergedProcessExpandedState[groupID, default: false]
                                    },
                                    setMergedProcessExpanded: { isExpanded, groupID in
                                        viewModel.setMergedProcessExpanded(isExpanded, for: groupID)
                                        if isExpanded {
                                            scrollCoordinator.shouldKeepBottomPinned = false
                                        }
                                    },
                                    isMergedProcessAutoPreview: { groupID in
                                        viewModel.isAutoMergedProcessPreview(for: groupID)
                                    },
                                    isToolCallsExpanded: Binding(
                                        get: { viewModel.toolCallsExpandedState[message.id, default: false] },
                                        set: { isExpanded in
                                            viewModel.toolCallsExpandedState[message.id] = isExpanded
                                            if isExpanded {
                                                scrollCoordinator.shouldKeepBottomPinned = false
                                            }
                                        }
                                    ),
                                    enableMarkdown: viewModel.enableMarkdown,
                                    enableBackground: viewModel.enableBackground,
                                    enableLiquidGlass: isLiquidGlassEnabled,
                                    enableNoBubbleUI: viewModel.enableNoBubbleUI,
                                    enableAdvancedRenderer: viewModel.enableAdvancedRenderer,
                                    enableExperimentalToolResultDisplay: true,
                                    enableMathRendering: viewModel.enableAdvancedRenderer,
                                    isCurrentResponse: viewModel.isSendingMessage
                                        && viewModel.latestAssistantMessageID == state.id,
                                    mergeWithPrevious: mergeWithPrevious,
                                    mergeWithNext: mergeWithNext,
                                    messageActionBarContinuesToNext: messageActionBarContinuesToNext,
                                    connectsTimelineFromPrevious: connectsTimelineFromPrevious,
                                    connectsTimelineToNext: connectsTimelineToNext,
                                    responseAttemptVersionInfo: viewModel.responseAttemptVersionInfo(for: message),
                                    hasAutoOpenedPendingToolCall: { toolCallID in
                                        viewModel.hasAutoOpenedPendingToolCall(toolCallID)
                                    },
                                    markPendingToolCallAutoOpened: { toolCallID in
                                        viewModel.markPendingToolCallAutoOpened(toolCallID)
                                    },
                                    canRetry: retryableMessageIDs.contains(message.id),
                                    onRetry: {
                                        performDeferredRetry(message)
                                    },
                                    onCopy: {
                                        UIPasteboard.general.string = state.message.content
                                    },
                                    onSwitchToPreviousVersion: {
                                        viewModel.switchToPreviousVersion(of: message)
                                    },
                                    onSwitchToNextVersion: {
                                        viewModel.switchToNextVersion(of: message)
                                    },
                                    isSelectionMode: isMessageSelectionMode,
                                    isSelected: selectedMessageIDs.contains(message.id),
                                    onToggleSelection: {
                                        toggleMessageSelection(message.id)
                                    },
                                    onOpenMore: { latestMessage in
                                        messageActionSheetPayload = MessageActionSheetPayload(message: latestMessage)
                                    },
                                    onOpenTurnSelectionMore: { turnChoices, initialMessage, prefersAllTurns in
                                        messageActionSheetPayload = MessageActionSheetPayload(
                                            message: initialMessage,
                                            turnChoices: turnChoices,
                                            prefersAllTurnsScopeInitially: prefersAllTurns
                                        )
                                    },
                                    onOpenFullContent: { latestMessage in
                                        fullMessageContentTarget = latestMessage
                                    },
                                    onDownloadImageAttachment: { fileName in
                                        Task {
                                            await downloadImagesToPhotoLibrary(fileNames: [fileName])
                                        }
                                    },
                                    onDeleteImageAttachment: { fileName in
                                        viewModel.removeImageAttachment(
                                            fileName: fileName,
                                            fromMessageID: message.id
                                        )
                                    },
                                    sourceConversationName: message.sourceSessionID.flatMap { sourceSessionID in
                                        viewModel.chatSessions.first(where: { $0.id == sourceSessionID })?.name
                                    },
                                    onOpenSourceConversation: message.sourceSessionID.map { sourceSessionID in
                                        { _ = viewModel.setCurrentSessionIfExists(sessionID: sourceSessionID) }
                                    },
                                    onOpenConversation: { sessionID in
                                        _ = viewModel.setCurrentSessionIfExists(sessionID: sessionID)
                                    },
                                    sendFlightTarget: sendFlightTarget,
                                    sendFlightContentOpacity: reportsSendFlightTarget ? sendFlightOpacity : 1,
                                    reportsLayoutIntegrityFrame: scrollCoordinator.chatLayoutIntegrityMonitor
                                        .isContentFrameProbeActive,
                                    layoutRecoveryRevision: scrollCoordinator.chatLayoutIntegrityMonitor.recoveryRevision(
                                        for: message.id
                                    ),
                                    providers: viewModel.providers
                                )
                                .background {
                                    ZStack {
                                        ChatHistoryAnchorFrameReporter(messageID: message.id)
                                        if let layoutIntegrityMetadata {
                                            ChatMessageLayoutFrameReporter(
                                                messageID: message.id,
                                                metadata: layoutIntegrityMetadata,
                                                probeRevision: scrollCoordinator.chatLayoutIntegrityMonitor.layoutProbeRevision,
                                                stackRecoveryRevision: scrollCoordinator.chatLayoutIntegrityMonitor.stackRecoveryRevision
                                            )
                                        }
                                    }
                                }
                                // 发送入场动画：用户气泡走 Overlay 飞行（见 flightOverlayLayer），
                                // 真实气泡在飞行期间无动画隐身，避免两份白字文本叠加。
                                .transition(
                                    message.role == .user && flightState != nil
                                    ? .identity
                                    : .asymmetric(
                                        insertion: .move(edge: .bottom)
                                            .combined(with: .scale(scale: 0.92, anchor: .bottomLeading))
                                            .combined(with: .opacity),
                                        removal: .opacity
                                    )
                                )
                                // 精确来源在气泡内部仅隐藏实际内容，保持共同 carrier 可见；同轮回复仍整行显隐。
                                .opacity(reportsSendFlightTarget ? 1 : sendFlightOpacity)
                                .allowsHitTesting(sendFlightOpacity > 0)
                                .accessibilityHidden(sendFlightOpacity == 0)
                                .id(ChatScrollTargetID.message(state.id))
                                // iMessage 风格滚动波浪：纯位置偏移驱动弹性交错
                                .scrollTransition(
                                    topLeading: .animated(.smooth(duration: 0.4)),
                                    bottomTrailing: .animated(.spring(
                                        response: appConfig.chatScrollAnimationSpringResponse,
                                        dampingFraction: appConfig.chatScrollAnimationSpringDamping
                                    ))
                                ) { [scrollAnimEnabled = appConfig.chatScrollAnimationEnabled && !accessibilityReduceMotion,
                                     scrollAnimOffset = appConfig.chatScrollAnimationOffset,
                                     layoutSettling = scrollCoordinator.isChatLayoutSettling,
                                     keepsBottomPinned = scrollCoordinator.shouldKeepBottomPinned,
                                     scrollUserInteracting = scrollCoordinator.isChatScrollUserInteracting,
                                     timelineNavigationActive = appConfig.chatTimelineNavigationEnabled
                                        && (hasChatProgrammaticScrollOwnership
                                            || scrollCoordinator.messageNavigationCursorID != nil)] content, phase in
                                    content
                                        .offset(
                                            y: Self.chatScrollTransitionOffset(
                                                phaseValue: phase.value,
                                                configuredOffset: scrollAnimOffset,
                                                isEnabled: scrollAnimEnabled,
                                                isConnectedToAdjacentBubble: mergeWithPrevious || mergeWithNext,
                                                isBottomPinnedStreamingBubble: isBottomPinnedStreamingBubble,
                                                isViewportTransitioning: Self
                                                    .shouldSuppressScrollTransitionForViewportChange(
                                                        isLayoutSettling: layoutSettling,
                                                        keepsBottomPinned: keepsBottomPinned,
                                                        isUserInteracting: scrollUserInteracting
                                                    ),
                                                isTimelineNavigationActive: timelineNavigationActive,
                                                keepsBottomPinned: keepsBottomPinned,
                                                isUserInteracting: scrollUserInteracting,
                                                isSendFlightTarget: reportsSendFlightTarget
                                            )
                                        )
                                }

                                if let contexts = outgoingContinuationContextsByMessageID[message.id] {
                                    ForEach(contexts) { context in
                                        outgoingContinuationLinkBubble(context)
                                    }
                                }
                            }

                            ForEach(unanchoredOutgoingContinuationContexts) { context in
                                outgoingContinuationLinkBubble(context)
                            }

                            Color.clear
                                .frame(height: 8)
                                .id(ChatScrollTargetID.bottom)
                        }
                        .id(scrollCoordinator.chatLayoutIntegrityMonitor.stackRecoveryRevision)
                        .scrollTargetLayout()
                        .coordinateSpace(.named(ChatHistoryAnchorLayout.coordinateSpaceName))
                    }
                    .padding(.horizontal, 8)
                    // 短列表必须占满滚动视口，避免流式增长时底部锚点搬动整段内容。
                    .frame(minHeight: scrollCoordinator.chatScrollViewportHeight, alignment: .top)
                    .frame(width: chatViewportWidth, alignment: .top)
                }
                .frame(width: chatViewportWidth)
                .background(ChatSendFlightLayoutAnchor(controller: sendFlightController, region: .viewport))
                .coordinateSpace(.named(ChatMessageLayoutAudit.coordinateSpaceName))
                .onPreferenceChange(ChatHistoryAnchorFramePreferenceKey.self) { frames in
                    let controller = scrollCoordinator.chatHistoryViewportAnchorController
                    let displayedMessageIDs = viewModel.displayMessages.map(\.id)
                    controller.updateFrames(
                        frames,
                        displayedMessageIDs: displayedMessageIDs
                    )
                    if let anchorID = controller.takeAnchorRealizationRequest(displayedMessageIDs: displayedMessageIDs) {
                        var transaction = Transaction()
                        transaction.disablesAnimations = true
                        withTransaction(transaction) {
                            chatScrollProxy.scrollTo(ChatScrollTargetID.message(anchorID), anchor: .top)
                        }
                    }
                }
                .onPreferenceChange(ChatMessageLayoutFramePreferenceKey.self) { frames in
                    let displayedMessageIDs = viewModel.displayMessages.map(\.id)
                    scrollCoordinator.chatLayoutIntegrityMonitor.updateSnapshot(
                        frames,
                        orderedMessageIDs: displayedMessageIDs
                    )
                    refreshMessageNavigationTargets()
                }
                .onChange(of: chatLayoutAuditContext) { _, context in
                    scrollCoordinator.chatLayoutIntegrityMonitor.updateContext(context)
                }
                .onChange(of: accessibilityVoiceOverEnabled) { _, isEnabled in
                    if isEnabled {
                        revealScrollNavigationPanel()
                    } else {
                        scheduleScrollNavigationPanelHide()
                    }
                }
                .onChange(of: scrollCoordinator.chatLayoutIntegrityMonitor.anchorScrollTargetMessageID) { oldValue, newValue in
                    if let newValue {
                        guard !scrollCoordinator.isChatScrollUserInteracting,
                              !hasExclusiveChatViewportCommand else { return }
                        scrollCoordinator.chatScrollPositionController.issueCommand(
                            to: .message(newValue),
                            anchor: .center,
                            owner: .layoutRecovery
                        )
                    } else if let oldValue {
                        scrollCoordinator.chatScrollPositionController.releaseCommand(
                            expectedTarget: .message(oldValue),
                            expectedOwner: .layoutRecovery
                        )
                    }
                }
                // 静态尺寸变化由 SwiftUI 锚定；流式增长改由 UIKit 只动画 contentOffset。
                // 两套机制不会同时接管，用户主动离底后也不会抢回阅读位置。
                .chatDefaultSizeChangeScrollAnchor(
                    Self.chatSizeChangeScrollAnchor(
                        keepsBottomPinned: scrollCoordinator.shouldKeepBottomPinned
                            && !isMessageJumpInFlight
                            && !scrollCoordinator.hasRetainedTimelineNavigationTarget,
                        isStreaming: viewModel.isSendingMessage,
                        isStreamingViewportFollowing: scrollCoordinator.isStreamingViewportFollowing
                    )
                )
                .onGeometryChange(for: CGSize.self) { proxy in
                    proxy.size
                } action: { newSize in
                    scrollCoordinator.chatScrollViewportWidth = newSize.width
                    scrollCoordinator.chatScrollViewportHeight = newSize.height
                    refreshMessageNavigationTargets()
                }
                .onChange(of: scrollCoordinator.chatScrollPositionController.activeCommandRevision) { _, _ in
                    consumeChatScrollCommand(using: chatScrollProxy)
                }
                .chatOnScrollIdle {
                    updateChatScrollInteractionState(false)
                }
                .scrollDismissesKeyboard(.interactively)
                .scrollIndicators(.hidden)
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
                .simultaneousGesture(
                    TapGesture().onEnded {
                        dismissComposerInput()
                    }
                )
                .onChange(of: toolPermissionCenter.activeRequest?.id) { _, newValue in
                    guard newValue != nil,
                          scrollCoordinator.shouldKeepBottomPinned else { return }
                    scrollToBottom()
                }
                .onChange(of: viewModel.pendingSearchJumpTarget) { _, _ in
                    resolvePendingSearchJumpIfNeeded()
                }
                .onChange(of: viewModel.automaticHistoryLoadingEnabled) { _, _ in
                    cancelAutomaticHistoryNavigation()
                }
                .onChange(of: viewModel.lazyLoadMessageCount) { _, _ in
                    cancelAutomaticHistoryNavigation()
                }
                .onChange(of: viewModel.currentSession?.id) { _, _ in
                    cancelSendFlight()
                    cancelPendingScrollTargetCommand()
                    scrollCoordinator.resetForSessionChange()
                    shouldRestorePendingJumpOnAppear = false
                    pendingJumpRequest = nil
                    isMessageJumpInFlight = false
                    scrollCoordinator.chatLayoutIntegrityMonitor.updateContext(chatLayoutAuditContext)
                    resolvePendingSearchJumpIfNeeded()
                }
                .onChange(of: viewModel.displayMessageIdentityVersion) { _, _ in
                    handleDisplayedMessageIdentityChange()
                    refreshMessageNavigationIndex()
                    if accessibilityVoiceOverEnabled {
                        revealScrollNavigationPanel()
                    }
                }
                .onChange(of: appConfig.chatTimelineNavigationEnabled) { _, isEnabled in
                    if isEnabled {
                        refreshMessageNavigationIndex()
                        if accessibilityVoiceOverEnabled {
                            revealScrollNavigationPanel()
                        }
                    } else {
                        hideScrollNavigationPanel()
                    }
                }
                .onAppear {
                    scrollCoordinator.chatLayoutIntegrityMonitor.updateContext(chatLayoutAuditContext)
                    refreshMessageNavigationIndex()
                    if accessibilityVoiceOverEnabled {
                        revealScrollNavigationPanel()
                    }
                    if shouldRestorePendingJumpOnAppear {
                        shouldRestorePendingJumpOnAppear = false
                        resolvePendingSearchJumpIfNeeded()
                        restorePendingMessageJumpIfNeeded()
                        return
                    }
                    resolvePendingSearchJumpIfNeeded()
                    if scrollCoordinator.needsImmediateBottomSnap {
                        scrollCoordinator.shouldKeepBottomPinned = true
                        scheduleImmediateBottomSnap()
                    }
                }
                .overlay(alignment: .top) {
                    if viewModel.enableChatTopBlurFade && !usesSystemChatToolbar {
                        navBarFadeBlurOverlay
                    }
                }
                .overlay {
                    let shouldShowOnboardingCard = sessionMessages.isEmpty && continuationContext == nil
                    ZStack {
                        if shouldShowOnboardingCard {
                            ChatOnboardingCardView(isLiquidGlassEnabled: isLiquidGlassEnabled)
                                .opacity(isComposerRequestControlsExpanded ? 0.55 : 1)
                                .allowsHitTesting(!isComposerRequestControlsExpanded)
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
                            .frame(width: chatViewportWidth)
                    }
                }
                // Telegram 风格：底部输入栏
                .safeAreaInset(edge: .bottom) {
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
                }
                .onPreferenceChange(ChatInputBarHeightPreferenceKey.self) { newHeight in
                    handleChatInputBarHeightChange(newHeight)
                }
                }

                if !usesSystemChatToolbar && selectedChatQuickActions.count > 1 {
                    chatQuickActionFolderOverlay(viewportWidth: chatViewportWidth)
                        .zIndex(40)
                }

                if shouldShowLocalResourceUsageFloatingPanel {
                    LocalResourceUsageFloatingPanel(
                        containerSize: chatViewportSize,
                        topPadding: (usesSystemChatToolbar ? 0 : navBarHeight) + 12,
                        leadingPadding: 16,
                        offset: $localResourceUsagePanelOffset,
                        isLiquidGlassEnabled: isLiquidGlassEnabled
                    )
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    .zIndex(24)
                }

                if LocalLinuxChatPreviewPlacement.normalized(appConfig.localLinuxChatPreviewPlacement) == .floating {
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
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    .zIndex(25)
                }

                ToolWidgetFloatingHost(
                    sessionID: viewModel.currentSession?.id,
                    containerSize: chatViewportSize,
                    topPadding: (usesSystemChatToolbar ? 0 : navBarHeight) + 12,
                    bottomPadding: max(16, chatInputBarHeight + 16),
                    isLiquidGlassEnabled: isLiquidGlassEnabled
                )
                .zIndex(26)

                VStack {
                    Spacer()
                    TTSFloatingController()
                }

                if let notice = viewModel.memoryRetryStoppedNoticeMessage {
                    VStack {
                        memoryRetryStoppedNoticeBanner(text: notice)
                            .padding(.top, 12)
                            .padding(.horizontal, 12)
                        Spacer()
                    }
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(30)
                }

                if let notice = chatTransientNotice {
                    VStack {
                        Spacer()
                        chatTransientNoticeBanner(notice)
                            .padding(.horizontal, 16)
                            .padding(.bottom, chatInputBarHeight + 12)
                    }
                    .allowsHitTesting(false)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(35)
                }

                // 发送飞行气泡覆盖层：从输入框变形飞入落点气泡（置于最顶层）
                flightOverlayLayer

                RoleplaySessionScriptHost(
                    sessionID: viewModel.currentSession?.id,
                    messageID: displayedMessages.last?.message.id,
                    versionIndex: displayedMessages.last?.message.getCurrentVersionIndex() ?? 0,
                    chatMessages: sessionMessages
                )
            }
            .coordinateSpace(.named(ChatView.flightCoordinateSpace))
            .environment(\.chatSendFlightSources, sendFlightSources)
            .environment(\.chatSendFlightController, sendFlightController)
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { cancelSendFlight() }
            }
            .onChange(of: accessibilityReduceMotion) { _, isEnabled in
                if isEnabled { cancelSendFlight() }
            }
            .onPreferenceChange(FlightTargetRectKey.self) { rect in
                handleFlightTargetRect(rect)
            }
            .background(ChatTranscriptSourceWindowReader(source: transcriptSourceWindow))
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                beginChatLayoutSettling(
                    keepBottomPinned: resolvedBottomPinIntentForViewportChange(),
                    awaitsKeyboardCompletion: true
                )
                if !isKeyboardVisible {
                    isKeyboardVisible = true
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                beginChatLayoutSettling(
                    keepBottomPinned: resolvedBottomPinIntentForViewportChange(),
                    awaitsKeyboardCompletion: true
                )
                if isKeyboardVisible {
                    isKeyboardVisible = false
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { _ in
                beginChatLayoutSettling(
                    keepBottomPinned: resolvedBottomPinIntentForViewportChange(),
                    awaitsKeyboardCompletion: true
                )
            }
            .onReceive(
                NotificationCenter.default.publisher(for: UIResponder.keyboardDidChangeFrameNotification)
                    .merge(with: NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification))
                    .merge(with: NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification))
            ) { _ in
                scrollCoordinator.keyboardLayoutTransitionDidEnd()
            }
            .onDisappear {
                scrollCoordinator.prepareForDisappearance()
                if isMessageJumpInFlight,
                   case .message(let messageID)? = scrollCoordinator.chatScrollPositionController.activeCommandTarget {
                    pendingJumpRequest = MessageJumpRequest(messageID: messageID)
                    shouldRestorePendingJumpOnAppear = true
                } else if isMessageJumpInFlight {
                    pendingJumpRequest = nil
                    shouldRestorePendingJumpOnAppear = false
                    isMessageJumpInFlight = false
                }
                cancelPendingScrollTargetCommand(preservingMessageJump: true)
                cancelSendFlight()
                chatTransientNoticeDismissTask?.cancel()
                chatTransientNoticeDismissTask = nil
                chatTransientNotice = nil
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
            .animation(.easeInOut(duration: 0.2), value: viewModel.memoryRetryStoppedNoticeMessage)
        }
    }
