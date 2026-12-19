// ============================================================================
// ChatViewVisuals.swift
// ============================================================================
// ETOS LLM Studio
//
// 本文件承载 ChatView 的背景、提示条、滚动按钮和顶部模糊视觉层。
// ============================================================================

import SwiftUI
import UIKit
import AVFoundation
import ETOSCore

/// 聊天页短暂显示的轻量状态通知，由调用方决定内容与强调色。
struct ChatTransientNotice {
    let message: String
    let systemImage: String
    let tint: Color

    static var copyCompleted: ChatTransientNotice {
        ChatTransientNotice(
            message: NSLocalizedString("已复制", comment: "Copy completion notice"),
            systemImage: "checkmark.circle.fill",
            tint: .green
        )
    }
}

extension ChatView {
    func showChatTransientNotice(
        _ notice: ChatTransientNotice,
        duration: Duration = .seconds(2)
    ) {
        chatTransientNoticeDismissTask?.cancel()

        if accessibilityReduceMotion {
            withAnimation(.easeInOut(duration: 0.16)) {
                chatTransientNotice = notice
            }
        } else {
            withAnimation(.spring(response: 0.30, dampingFraction: 1.0)) {
                chatTransientNotice = notice
            }
        }

        chatTransientNoticeDismissTask = Task { @MainActor in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }

            if accessibilityReduceMotion {
                withAnimation(.easeInOut(duration: 0.16)) {
                    chatTransientNotice = nil
                }
            } else {
                withAnimation(.easeIn(duration: 0.18)) {
                    chatTransientNotice = nil
                }
            }
            chatTransientNoticeDismissTask = nil
        }
    }

    func chatTransientNoticeBanner(_ notice: ChatTransientNotice) -> some View {
        let shape = Capsule()

        return HStack(spacing: 8) {
            Image(systemName: notice.systemImage)
                .foregroundStyle(notice.tint)
                .symbolRenderingMode(.hierarchical)

            Text(notice.message)
                .foregroundStyle(TelegramColors.primaryText(for: resolvedBottomChromeColorScheme))
        }
        .environment(\.colorScheme, resolvedBottomChromeColorScheme)
        .etFont(.footnote.weight(.semibold))
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background {
            if #available(iOS 26.0, *), isLiquidGlassEnabled {
                shape
                    .fill(scrollToBottomButtonMaterialOverlayColor)
                    .glassEffect(.clear, in: shape)
            } else {
                shape.fill(.ultraThinMaterial)
            }
        }
        .overlay(shape.stroke(notice.tint.opacity(0.25), lineWidth: 0.5))
        .shadow(color: scrollToBottomButtonMaterialShadowColor, radius: 8, x: 0, y: 3)
        .environment(\.colorScheme, resolvedBottomChromeColorScheme)
    }

    func memoryRetryStoppedNoticeBanner(text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .etFont(.system(size: 14, weight: .semibold))
                .foregroundStyle(.orange)
                .padding(.top, 1)

            Text(text)
                .etFont(.footnote)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                viewModel.memoryRetryStoppedNoticeMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .etFont(.system(size: 11, weight: .bold))
                    .foregroundStyle(.secondary)
                    .padding(6)
                    .background(
                        Circle()
                            .fill(Color.primary.opacity(0.08))
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(NSLocalizedString("关闭提示", comment: ""))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(.ultraThinMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.orange.opacity(0.25), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.08), radius: 8, x: 0, y: 3)
    }

    /// Telegram 风格的背景层
    var telegramBackgroundLayer: some View {
        GeometryReader { geometry in
            Group {
                if viewModel.enableBackground,
                   viewModel.currentBackgroundIsVideo,
                   let videoURL = viewModel.currentBackgroundMediaURL {
                    ZStack {
                        if viewModel.backgroundContentMode == "fit" {
                            colorScheme == .dark ? Color.black : Color(uiColor: .systemBackground)
                        }

                        LoopingBackgroundVideoView(
                            url: videoURL,
                            contentMode: viewModel.backgroundContentMode,
                            shouldPlay: scenePhase == .active && (
                                isChatVisible || appConfig.continueVideoBackgroundPlaybackWhenChatHidden
                            )
                        )
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
                        .clipped()
                        .blur(radius: viewModel.backgroundBlur)
                        .opacity(viewModel.backgroundOpacity)
                    }
                } else if viewModel.enableBackground,
                          let image = viewModel.currentBackgroundImageBlurredUIImage {
                    ZStack {
                        if viewModel.backgroundContentMode == "fit" {
                            colorScheme == .dark ? Color.black : Color(uiColor: .systemBackground)
                        }

                        Image(uiImage: image)
                            .resizable()
                            .aspectRatio(
                                contentMode: viewModel.backgroundContentMode == "fill" ? .fill : .fit
                            )
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
                            .clipped()
                            .opacity(viewModel.backgroundOpacity)
                    }
                } else {
                    TelegramDefaultBackground()
                }
            }
            .task(id: DisplayImageTarget(
                size: geometry.size, scale: displayScale,
                fillsBounds: viewModel.backgroundContentMode == "fill",
                crop: viewModel.currentBackgroundCrop
            )) {
                viewModel.updateBackgroundDisplayTarget(size: geometry.size, scale: displayScale)
            }
        }
    }

    var navBarFadeBlurOverlay: some View {
        GeometryReader { proxy in
            let adaptiveHeight = min(
                navBarBlurFadeMaxHeight,
                max(navBarBlurFadeMinHeight, proxy.size.height * navBarBlurFadeHeightRatio)
            )
            BlurView(style: .regular)
                .mask(
                    LinearGradient(
                        gradient: Gradient(stops: [
                            .init(color: Color.black, location: 0),
                            .init(color: Color.black.opacity(0.88), location: 0.28),
                            .init(color: Color.black.opacity(0.22), location: 0.72),
                            .init(color: Color.black.opacity(0), location: 1)
                        ]),
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(maxWidth: .infinity)
                .frame(height: navBarHeight + adaptiveHeight)
                .ignoresSafeArea(.container, edges: [.top, .horizontal])
                .allowsHitTesting(false)
        }
    }

    var scrollNavigationPanelHeight: CGFloat {
        scrollNavigationButtonHitSize * 4 + scrollNavigationButtonSpacing * 3
    }

    var canPresentExpandedScrollNavigationPanel: Bool {
        Self.canPresentExpandedScrollNavigation(
            viewportHeight: scrollCoordinator.chatScrollViewportHeight,
            panelHeight: scrollNavigationPanelHeight
        )
    }

    var scrollNavigationPanelTransition: AnyTransition {
        if accessibilityReduceMotion {
            return .opacity
        }
        return .asymmetric(
            insertion: .opacity
                .combined(with: .scale(scale: 0.90, anchor: .bottomTrailing))
                .combined(with: .offset(y: 8)),
            removal: .opacity
                .combined(with: .scale(scale: 0.94, anchor: .bottomTrailing))
                .combined(with: .offset(y: 4))
        )
    }

    @ViewBuilder
    var telegramScrollNavigationButtons: some View {
        VStack(spacing: scrollNavigationButtonSpacing) {
            telegramScrollNavigationButton(
                systemName: "arrow.up.to.line",
                accessibilityLabel: NSLocalizedString("滚动到顶部", comment: ""),
                isEnabled: canNavigateToTimelineTop
            ) {
                handleScrollToTopButtonTap()
            }
            telegramScrollNavigationButton(
                systemName: "chevron.up",
                accessibilityLabel: NSLocalizedString("上一页", comment: ""),
                isEnabled: canNavigateOnePageUp
            ) {
                handleViewportPageNavigation(.upward)
            }
            telegramScrollNavigationButton(
                systemName: "chevron.down",
                accessibilityLabel: NSLocalizedString("下一页", comment: ""),
                isEnabled: canNavigateOnePageDown
            ) {
                handleViewportPageNavigation(.downward)
            }
            telegramScrollToBottomButton(isEnabled: canNavigateToTimelineBottom) {
                handleScrollToBottomButtonTap()
            }
        }
    }

    /// 保留原有圆形材质，只扩展为四个一致的时间线导航动作。
    @ViewBuilder
    func telegramScrollToBottomButton(
        isEnabled: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        telegramScrollNavigationButton(
            systemName: "arrow.down.to.line",
            accessibilityLabel: NSLocalizedString("滚动到底部", comment: ""),
            isEnabled: isEnabled,
            action: action
        )
    }

    @ViewBuilder
    func telegramScrollNavigationButton(
        systemName: String,
        accessibilityLabel: String,
        isEnabled: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            if isLiquidGlassEnabled {
                if #available(iOS 26.0, *) {
                    scrollNavigationButtonIcon(systemName: systemName)
                        .background(
                            Circle()
                                .fill(scrollToBottomButtonMaterialOverlayColor)
                        )
                        .glassEffect(.clear.interactive(), in: Circle())
                        .overlay(
                            Circle()
                                .stroke(scrollToBottomButtonMaterialStrokeColor, lineWidth: 0.5)
                        )
                        .shadow(color: scrollToBottomButtonMaterialShadowColor, radius: 6, x: 0, y: 2)
                } else {
                    scrollNavigationButtonIcon(systemName: systemName)
                        .background(scrollToBottomButtonBackground)
                }
            } else {
                scrollNavigationButtonIcon(systemName: systemName)
                    .background(scrollToBottomButtonBackground)
            }
        }
        .buttonStyle(ScrollNavigationButtonStyle(reduceMotion: accessibilityReduceMotion))
        .frame(width: scrollNavigationButtonHitSize, height: scrollNavigationButtonHitSize)
        .contentShape(Rectangle())
        .accessibilityLabel(accessibilityLabel)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.36)
    }

    func scrollNavigationButtonIcon(systemName: String) -> some View {
        Image(systemName: systemName)
            .etFont(.system(size: 16, weight: .semibold))
            .foregroundColor(scrollToBottomButtonIconColor)
            .environment(\.colorScheme, resolvedBottomChromeColorScheme)
            .frame(width: scrollToBottomButtonSize, height: scrollToBottomButtonSize)
            .contentShape(Circle())
    }

    var scrollToBottomButtonBackground: some View {
        Circle()
            .fill(.ultraThinMaterial)
            .overlay(
                Circle()
                    .fill(scrollToBottomButtonMaterialOverlayColor)
            )
            .overlay(
                Circle()
                    .stroke(scrollToBottomButtonMaterialStrokeColor, lineWidth: 0.5)
            )
            .shadow(color: scrollToBottomButtonMaterialShadowColor, radius: 6, x: 0, y: 2)
    }

    /// Telegram 风格历史加载提示
    @ViewBuilder
    var historyBanner: some View {
        let remainingCount = viewModel.remainingHistoryCount
        if viewModel.usesManualHistoryLoading && remainingCount > 0 && !viewModel.isHistoryFullyLoaded {
            let chunk = viewModel.historyLoadChunkCount
            Button {
                performManualHistoryLoad()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.up.circle")
                        .etFont(.system(size: 14))
                    Text(String(format: NSLocalizedString("加载更早的 %d 条消息", comment: ""), chunk))
                        .etFont(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                }
                .foregroundColor(TelegramColors.controlTint(for: resolvedTopChromeColorScheme))
                .padding(.vertical, 8)
                .padding(.horizontal, 14)
                .background {
                    historyBannerBackground
                }
                .overlay(
                    Capsule()
                        .stroke(TelegramColors.glassStroke(for: resolvedTopChromeColorScheme), lineWidth: 0.5)
                )
                .shadow(color: TelegramColors.glassShadow(for: resolvedTopChromeColorScheme), radius: 6, x: 0, y: 2)
                .environment(\.colorScheme, resolvedTopChromeColorScheme)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        } else {
            EmptyView()
        }
    }

    @ViewBuilder
    var historyBannerBackground: some View {
        let shape = Capsule()
        if isLiquidGlassEnabled {
            if #available(iOS 26.0, *) {
                shape
                    .fill(Color.clear)
                    .glassEffect(.clear.interactive(), in: shape)
                    .overlay(shape.fill(navBarGlassOverlayColor))
            } else {
                shape
                    .fill(.ultraThinMaterial)
                    .overlay(shape.fill(navBarGlassOverlayColor))
            }
        } else {
            shape
                .fill(.ultraThinMaterial)
                .overlay(shape.fill(navBarGlassOverlayColor))
        }
    }
}

private struct LoopingBackgroundVideoView: UIViewRepresentable {
    let url: URL
    let contentMode: String
    let shouldPlay: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> PlayerContainerView {
        let view = PlayerContainerView()
        context.coordinator.configure(
            view: view,
            url: url,
            contentMode: contentMode,
            shouldPlay: shouldPlay
        )
        return view
    }

    func updateUIView(_ uiView: PlayerContainerView, context: Context) {
        context.coordinator.configure(
            view: uiView,
            url: url,
            contentMode: contentMode,
            shouldPlay: shouldPlay
        )
    }

    static func dismantleUIView(_ uiView: PlayerContainerView, coordinator: Coordinator) {
        coordinator.stop()
        uiView.playerLayer.player = nil
    }

    final class Coordinator {
        private var currentURL: URL?
        private var player: AVQueuePlayer?
        private var looper: AVPlayerLooper?

        func configure(
            view: PlayerContainerView,
            url: URL,
            contentMode: String,
            shouldPlay: Bool
        ) {
            view.playerLayer.videoGravity = contentMode == "fit" ? .resizeAspect : .resizeAspectFill
            if currentURL == url, view.playerLayer.player === player {
                updatePlayback(shouldPlay: shouldPlay)
                return
            }

            let item = AVPlayerItem(url: url)
            let player = AVQueuePlayer()
            player.isMuted = true
            player.actionAtItemEnd = .none
            looper = AVPlayerLooper(player: player, templateItem: item)
            view.playerLayer.player = player
            self.player = player
            currentURL = url
            updatePlayback(shouldPlay: shouldPlay)
        }

        private func updatePlayback(shouldPlay: Bool) {
            if shouldPlay {
                player?.play()
            } else {
                player?.pause()
            }
        }

        func stop() {
            player?.pause()
            player = nil
            looper = nil
            currentURL = nil
        }
    }

    final class PlayerContainerView: UIView {
        override static var layerClass: AnyClass {
            AVPlayerLayer.self
        }

        var playerLayer: AVPlayerLayer {
            layer as! AVPlayerLayer
        }
    }
}

private struct ScrollNavigationButtonStyle: ButtonStyle {
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.90 : 1.0)
            .opacity(configuration.isPressed ? 0.78 : 1.0)
            .animation(
                reduceMotion
                    ? .easeOut(duration: 0.1)
                    : .spring(response: 0.22, dampingFraction: 0.85),
                value: configuration.isPressed
            )
    }
}
