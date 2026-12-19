// ============================================================================
// ChatViewAdaptiveMessageComposer.swift
// ============================================================================
// ETOS LLM Studio
//
// 本文件承载 iOS 自适应输入栏的状态映射、连续形变和请求控制面板。
// ============================================================================

import Foundation
import SwiftUI
import UIKit
import ETOSCore

enum AdaptiveComposerPresentation: Equatable {
    case idle
    case editing
    case expandedText
    case requestControls
    case speech
}

struct ComposerPressButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let usesSystemGlassFeedback: Bool

    init(usesSystemGlassFeedback: Bool = false) {
        self.usesSystemGlassFeedback = usesSystemGlassFeedback
    }

    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        if usesSystemGlassFeedback {
            // 交互式 Liquid Glass 已提供完整按压反馈，避免叠加反向缩放削弱系统高光。
            configuration.label
        } else {
            configuration.label
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.94 : 1)
                .opacity(configuration.isPressed ? 0.78 : 1)
                .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
        }
    }
}

extension TelegramMessageComposer {
    var adaptiveControlSize: CGFloat { 44 }

    var adaptiveComposerAnimation: Animation? {
        // 输入框高度和相邻控件位置共用此事务；减少动态效果时不能只换成更短的位移动画。
        accessibilityReduceMotion
            ? nil
            : .spring(response: 0.34, dampingFraction: 0.94)
    }

    var adaptivePresentation: AdaptiveComposerPresentation {
        if inlineSpeechRecorder.phase.isActive {
            return .speech
        }
        if isRequestControlsExpanded {
            return .requestControls
        }
        if isExpandedComposer {
            return .expandedText
        }
        if focus.wrappedValue {
            return .editing
        }
        return .idle
    }

    @ViewBuilder
    var adaptiveComposerContent: some View {
        Group {
            if #available(iOS 26.0, *), viewModel.enableLiquidGlass {
                GlassEffectContainer(spacing: 8) {
                    adaptiveGlassComposerRow
                }
            } else {
                adaptiveComposerRow
            }
        }
        .onAppear {
            adaptiveRefreshRequestControls()
            adaptiveRefreshSendableText()
        }
        .onChange(of: viewModel.selectedModel?.id) { _, _ in
            adaptiveRefreshRequestControls()
        }
        .onChange(of: appConfig.localLinuxEnabled) { _, _ in
            adaptiveRefreshRequestControls()
        }
    }

    private var adaptiveComposerRow: some View {
        HStack(alignment: .bottom, spacing: 10) {
            if adaptiveShowsAttachmentButton {
                attachmentMenuButton(size: adaptiveControlSize)
                    .transition(
                        accessibilityReduceMotion ? .opacity : .scale(scale: 0.82, anchor: .trailing)
                            .combined(with: .opacity)
                    )

                if showsGroupDirectorButton {
                    groupDirectorMenuButton(size: adaptiveControlSize)
                        .transition(
                            accessibilityReduceMotion ? .opacity : .scale(scale: 0.82, anchor: .trailing)
                                .combined(with: .opacity)
                        )
                }
            }

            adaptiveCenterContainer(participatesInGlassContainer: false)

            if adaptiveShowsInlineActionButton {
                adaptiveActionButton(
                    size: adaptiveControlSize,
                    participatesInGlassContainer: false
                )
                    .transition(
                        accessibilityReduceMotion ? .opacity : .scale(scale: 0.82, anchor: .leading)
                            .combined(with: .opacity)
                    )
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if adaptiveShowsFloatingActionButton {
                adaptiveActionButton(
                    size: adaptiveControlSize,
                    participatesInGlassContainer: false
                )
                    .padding(.trailing, 8)
                    .padding(.bottom, 8)
                    .transition(accessibilityReduceMotion ? .opacity : .scale(scale: 0.82).combined(with: .opacity))
            }
        }
    }

    @available(iOS 26.0, *)
    private var adaptiveGlassComposerRow: some View {
        HStack(alignment: .bottom, spacing: 10) {
            if adaptiveShowsAttachmentButton {
                attachmentMenuButton(
                    size: adaptiveControlSize,
                    participatesInGlassContainer: true
                )
                    .glassEffectID("adaptive-attachment", in: adaptiveGlassNamespace)
                    .transition(
                        accessibilityReduceMotion ? .opacity : .scale(scale: 0.82, anchor: .trailing)
                            .combined(with: .opacity)
                    )

                if showsGroupDirectorButton {
                    groupDirectorMenuButton(
                        size: adaptiveControlSize,
                        participatesInGlassContainer: true
                    )
                        .glassEffectID("adaptive-group-director", in: adaptiveGlassNamespace)
                        .transition(
                            accessibilityReduceMotion ? .opacity : .scale(scale: 0.82, anchor: .trailing)
                                .combined(with: .opacity)
                        )
                }
            }

            adaptiveCenterContainer(participatesInGlassContainer: true)

            if adaptiveShowsInlineActionButton {
                adaptiveActionButton(
                    size: adaptiveControlSize,
                    participatesInGlassContainer: true
                )
                    .glassEffectID("adaptive-action", in: adaptiveGlassNamespace)
                    .transition(
                        accessibilityReduceMotion ? .opacity : .scale(scale: 0.82, anchor: .leading)
                            .combined(with: .opacity)
                    )
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if adaptiveShowsFloatingActionButton {
                adaptiveActionButton(
                    size: adaptiveControlSize,
                    participatesInGlassContainer: true
                )
                    .glassEffectID("adaptive-action", in: adaptiveGlassNamespace)
                    .padding(.trailing, 8)
                    .padding(.bottom, 8)
                    .transition(accessibilityReduceMotion ? .opacity : .scale(scale: 0.82).combined(with: .opacity))
            }
        }
    }

    private var adaptiveShowsAttachmentButton: Bool {
        adaptivePresentation != .expandedText
            && adaptivePresentation != .requestControls
            && adaptivePresentation != .speech
    }

    private var adaptiveShowsInlineActionButton: Bool {
        adaptivePresentation != .expandedText
            && adaptivePresentation != .requestControls
    }

    // 多行态改由 overlay 承载发送按钮，避免它参与横向测量并挤窄输入框。
    private var adaptiveShowsFloatingActionButton: Bool {
        adaptivePresentation == .expandedText
    }

    @ViewBuilder
    private func adaptiveCenterContainer(
        participatesInGlassContainer: Bool
    ) -> some View {
        let cornerRadius = adaptivePresentation == .requestControls
            ? CGFloat(24)
            : adaptiveControlSize / 2
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        if #available(iOS 26.0, *),
           viewModel.enableLiquidGlass,
           participatesInGlassContainer {
            adaptiveCenterForeground(shape: shape)
                .background {
                    shape
                        .fill(Color.clear)
                        .glassEffect(.clear, in: shape)
                        .glassEffectID("adaptive-center", in: adaptiveGlassNamespace)
                        .overlay(shape.fill(glassOverlayColor))
                        .overlay(shape.stroke(glassStrokeColor, lineWidth: 0.5))
                        .shadow(color: glassShadowColor, radius: 6, x: 0, y: 2)
                }
                .animation(adaptiveComposerAnimation, value: adaptivePresentation)
        } else {
            adaptiveCenterForeground(shape: shape)
                .background(glassRoundedBackground(cornerRadius: cornerRadius))
                .animation(adaptiveComposerAnimation, value: adaptivePresentation)
        }
    }

    private func adaptiveCenterForeground(
        shape: RoundedRectangle
    ) -> some View {
        VStack(spacing: 0) {
            if adaptivePresentation == .requestControls {
                adaptiveRequestControlsPanel
                    .transition(accessibilityReduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))

                Divider()
                    .padding(.horizontal)
                    .transition(.opacity)
            }

            if adaptivePresentation == .speech {
                adaptiveSpeechContent
                    .transition(accessibilityReduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
            } else {
                adaptiveInputStrip
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .bottom)
        .clipShape(shape)
        .contentShape(shape)
        // 置于 `.glassEffect(.clear)` 内侧，阻断清玻璃材质将前景文本与子控件覆写为浅色白字。
        .environment(\.colorScheme, colorScheme)
    }

    var adaptiveRequestControlsPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Image(systemName: "slider.horizontal.3")
                        .foregroundStyle(.tint)

                    Text(NSLocalizedString("请求控制", comment: ""))
                        .etFont(.headline)
                        .foregroundStyle(composerPrimaryTextColor)

                    Spacer()

                    Text(adaptiveModelName)
                        .etFont(.caption)
                        .foregroundStyle(composerSecondaryTextColor)
                        .lineLimit(1)
                }

                if let selectedModel = viewModel.selectedModel {
                    if let sessionID = viewModel.currentSession?.id {
                        if appConfig.localLinuxEnabled {
                            LocalAgentModePicker(
                                sessionID: sessionID,
                                isLocked: isSending,
                                mode: $localAgentMode
                            )
                        }

                        SessionToolApprovalModePicker(
                            sessionID: sessionID,
                            isLocked: isSending
                        )
                    }

                    if adaptiveRequestControls.isEmpty && viewModel.currentSession == nil {
                        Text(NSLocalizedString("当前模型没有可用的请求控制。", comment: ""))
                            .etFont(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else if !adaptiveRequestControls.isEmpty {
                        VStack(spacing: 14) {
                            ChatRequestBodyControlRows(
                                runnableModel: selectedModel,
                                controls: adaptiveRequestControls
                            )
                        }
                    }
                } else {
                    Text(NSLocalizedString("请先激活一个聊天模型。", comment: ""))
                        .etFont(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding()
        }
        .scrollIndicators(.hidden)
        .frame(height: adaptiveRequestControlsPanelHeight)
    }

    private var adaptiveRequestControlsPanelHeight: CGFloat {
        let agentModeHeight: CGFloat = appConfig.localLinuxEnabled && viewModel.currentSession != nil ? 76 : 0
        let approvalModeHeight: CGFloat = viewModel.currentSession != nil ? 64 : 0
        let estimatedContentHeight = 82 + agentModeHeight + approvalModeHeight + CGFloat(adaptiveRequestControls.count) * 68
        return ComposerViewportSizing.requestControlsHeight(
            availableHeight: availableHeight,
            estimatedContentHeight: estimatedContentHeight,
            inputHeight: usesCardComposer ? 100 : adaptiveControlSize
        )
    }

    private var adaptiveInputStrip: some View {
        let targetHeight = adaptivePresentation == .expandedText
            ? adaptiveExpandedInputHeight
            : adaptiveControlSize

        return ZStack(alignment: .topLeading) {
            adaptiveTextEditor

            HStack(spacing: 0) {
                if adaptiveShowsRequestControlsButton {
                    adaptiveRequestControlsButton
                        .transition(accessibilityReduceMotion ? .opacity : .scale(scale: 0.8).combined(with: .opacity))
                }

                Spacer(minLength: 0)

                if adaptiveShowsSpeechButton {
                    adaptiveSpeechButton
                        .transition(accessibilityReduceMotion ? .opacity : .scale(scale: 0.8).combined(with: .opacity))
                }
            }
            .frame(height: adaptiveControlSize, alignment: .top)
        }
        .frame(minHeight: min(adaptiveControlSize, targetHeight), idealHeight: targetHeight, maxHeight: targetHeight)
        .animation(adaptiveComposerAnimation, value: adaptiveShowsRequestControlsButton)
        .animation(adaptiveComposerAnimation, value: viewModel.enableSpeechInput)
    }

    private var adaptiveTextEditor: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: $text)
                .etFont(.system(size: 16))
                .foregroundStyle(composerPrimaryTextColor)
                .focused(focus)
                .onKeyPress(
                    .return,
                    phases: .down,
                    action: adaptiveHandleHardwareKeyboardReturn
                )
                .scrollContentBackground(.hidden)
                .scrollDisabled(adaptivePresentation != .expandedText)
                .background {
                    ChatSendSourceAnchor(id: .text)
                    ComposerEditorAppearanceSync(colorScheme: colorScheme)
                }
                // 折叠态补足垂直留白，让单行文字在 44pt 胶囊内保持视觉居中。
                .padding(.vertical, adaptivePresentation == .expandedText ? 8 : 4)
                .padding(.leading, adaptiveTextLeadingInset)
                .padding(.trailing, adaptiveTextTrailingInset)

            if text.isEmpty {
                Text(NSLocalizedString("Message", comment: "聊天输入框占位文本"))
                    .etFont(.system(size: 16))
                    .foregroundStyle(composerPlaceholderColor)
                    .lineLimit(1)
                    .padding(.top, adaptivePresentation == .expandedText ? 16 : 12)
                    .padding(.leading, adaptiveTextLeadingInset + 5)
                    .allowsHitTesting(false)
            }
        }
        .simultaneousGesture(
            TapGesture().onEnded {
                if isRequestControlsExpanded {
                    adaptiveBeginEditing()
                }
            }
        )
    }

    var adaptiveShowsRequestControlsButton: Bool {
        (!adaptiveRequestControls.isEmpty
            || (appConfig.localLinuxEnabled && viewModel.currentSession != nil && viewModel.selectedModel != nil))
            && adaptivePresentation != .expandedText
    }

    private var adaptiveShowsSpeechButton: Bool {
        viewModel.enableSpeechInput && adaptivePresentation != .expandedText
    }

    // 只为实际显示的内置按钮预留边距，多行态把横向空间完整还给正文。
    private var adaptiveTextLeadingInset: CGFloat {
        adaptiveShowsRequestControlsButton ? adaptiveControlSize : compactTextEdgeInset
    }

    private var adaptiveTextTrailingInset: CGFloat {
        adaptiveShowsSpeechButton ? adaptiveControlSize : compactTextEdgeInset
    }

    private var adaptiveExpandedInputHeight: CGFloat {
        let fontScale = CGFloat(
            FontLibrary.effectiveFontScale(
                appConfig.fontCustomScale,
                isCustomFontEnabled: appConfig.fontUseCustomFonts
            )
        )
        return ComposerViewportSizing.expandedTextHeight(
            availableHeight: availableHeight,
            fontScale: fontScale
        )
    }

    private var adaptiveRequestControlsButton: some View {
        Button(action: adaptiveToggleRequestControls) {
            Image(systemName: "slider.horizontal.3")
                .etFont(.system(size: 15, weight: .semibold))
                .foregroundStyle(
                    adaptivePresentation == .requestControls
                        ? Color.accentColor
                        : composerControlIconColor
                )
                .frame(width: adaptiveControlSize, height: adaptiveControlSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(ComposerPressButtonStyle())
        .accessibilityLabel(NSLocalizedString("请求控制", comment: ""))
    }

    private var adaptiveSpeechButton: some View {
        Button(action: adaptiveStartSpeechInput) {
            Image(systemName: "mic.fill")
                .etFont(.system(size: 15, weight: .semibold))
                .foregroundStyle(composerControlIconColor)
                .frame(width: adaptiveControlSize, height: adaptiveControlSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(ComposerPressButtonStyle())
        .accessibilityLabel(NSLocalizedString("开始语音输入", comment: ""))
    }

    @ViewBuilder
    var adaptiveSpeechContent: some View {
        switch inlineSpeechRecorder.phase {
        case .idle:
            EmptyView()
        case .preparing, .recording:
            HStack(spacing: 10) {
                InlineVoiceWaveformView(
                    samples: inlineSpeechRecorder.waveformSamples,
                    tint: .red,
                    minimumBarOpacity: 0.82,
                    isProcessing: false
                )
                .frame(height: 28)

                Text(adaptiveSpeechDuration)
                    .etFont(.system(size: 13, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(.red)

                Button(action: stopInlineSpeechRecording) {
                    Image(systemName: "stop.fill")
                        .etFont(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(Color.red.opacity(0.8)))
                        .frame(width: adaptiveControlSize, height: adaptiveControlSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ComposerPressButtonStyle())
                .accessibilityLabel(NSLocalizedString("停止录音", comment: ""))
                .disabled(inlineSpeechRecorder.phase == .preparing)
                .opacity(inlineSpeechRecorder.phase == .preparing ? 0.58 : 1)
            }
            .padding(.leading, 14)
            .padding(.trailing, 5)
            .frame(height: adaptiveControlSize)
        case .preview, .transcribing:
            HStack(spacing: 6) {
                Button(action: cancelInlineSpeechRecording) {
                    Image(systemName: "xmark")
                        .etFont(.system(size: 14, weight: .semibold))
                        .foregroundStyle(composerPrimaryTextColor)
                        .frame(width: adaptiveControlSize, height: adaptiveControlSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ComposerPressButtonStyle())
                .accessibilityLabel(NSLocalizedString("取消录音", comment: ""))
                .disabled(inlineSpeechRecorder.phase == .transcribing)

                if let transcript = inlineSpeechPreparedTranscript, !transcript.isEmpty {
                    Text(transcript)
                        .etFont(.footnote)
                        .foregroundStyle(composerPrimaryTextColor)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Button {
                        inlineSpeechRecorder.togglePreviewPlayback()
                    } label: {
                        Image(systemName: inlineSpeechRecorder.isPlayingPreview ? "pause.fill" : "play.fill")
                            .etFont(.system(size: 12, weight: .bold))
                            .foregroundStyle(composerPrimaryTextColor)
                            .frame(width: adaptiveControlSize, height: adaptiveControlSize)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(ComposerPressButtonStyle())
                    .accessibilityLabel(NSLocalizedString("播放录音", comment: ""))
                    .disabled(inlineSpeechRecorder.phase == .transcribing)

                    InlineVoiceWaveformView(
                        samples: inlineSpeechRecorder.waveformSamples,
                        tint: .secondary,
                        minimumBarOpacity: 0.52,
                        isProcessing: inlineSpeechRecorder.phase == .transcribing
                    )
                    .frame(height: 28)
                }

                if inlineSpeechRecorder.phase == .transcribing {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 34, height: 34)
                        .accessibilityLabel(NSLocalizedString("语音转写中", comment: ""))
                } else {
                    Button(action: confirmInlineSpeechRecording) {
                        Image(systemName: "checkmark")
                            .etFont(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(Color.accentColor))
                            .frame(width: adaptiveControlSize, height: adaptiveControlSize)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(ComposerPressButtonStyle())
                    .accessibilityLabel(NSLocalizedString("完成", comment: ""))
                }
            }
            .padding(.horizontal, 5)
            .frame(height: adaptiveControlSize)
        }
    }

    func adaptiveActionButton(
        size: CGFloat,
        participatesInGlassContainer: Bool,
        embeddedInCard: Bool = false
    ) -> some View {
        Button(action: adaptiveHandleAction) {
            adaptiveActionLabel(
                size: size,
                participatesInGlassContainer: participatesInGlassContainer,
                embeddedInCard: embeddedInCard
            )
        }
        .buttonStyle(
            ComposerPressButtonStyle(
                usesSystemGlassFeedback: participatesInGlassContainer
                    && viewModel.enableLiquidGlass
            )
        )
        .disabled(adaptiveActionIsDisabled)
        .accessibilityLabel(adaptiveActionAccessibilityLabel)
    }

    @ViewBuilder
    private func adaptiveActionLabel(
        size: CGFloat,
        participatesInGlassContainer: Bool,
        embeddedInCard: Bool
    ) -> some View {
        let label = Image(systemName: adaptiveActionIconName)
            .etFont(.system(size: min(17, max(14, size * 0.45)), weight: .semibold))
            .foregroundStyle(adaptiveActionForegroundColor)
            .environment(\.colorScheme, colorScheme)
            .frame(width: size, height: size)
        let emphasizesAction = (isSending && !adaptiveHasContent)
            || adaptiveHasContent
            || (viewModel.canQuickRetryLatestMessage && !inlineSpeechRecorder.phase.isActive)

        if embeddedInCard {
            label
                .background {
                    if emphasizesAction {
                        adaptiveActionBackground
                    } else {
                        Circle().fill(Color.primary.opacity(0.08))
                    }
                }
        } else if #available(iOS 26.0, *),
           viewModel.enableLiquidGlass,
           participatesInGlassContainer {
            label
                .background(Circle().fill(adaptiveGlassActionFill))
                .glassEffect(.clear.interactive(), in: Circle())
                .overlay(Circle().stroke(glassStrokeColor, lineWidth: 0.5))
                .shadow(color: glassShadowColor, radius: 6, x: 0, y: 2)
        } else {
            label
                .background(adaptiveActionBackground)
        }
    }

    private var adaptiveGlassActionFill: Color {
        if isSending && !adaptiveHasContent {
            return Color.red.opacity(0.85 * 0.82)
        }
        if adaptiveHasContent {
            let fill = adaptiveRecognizedSlashCommand != nil || viewModel.canSendMessage
                ? TelegramColors.sendButtonColor
                : Color.primary.opacity(0.12)
            return fill.opacity(0.82)
        }
        if viewModel.canQuickRetryLatestMessage,
           !inlineSpeechRecorder.phase.isActive {
            return TelegramColors.sendButtonColor.opacity(0.82)
        }
        return glassOverlayColor
    }

    private var adaptiveHasContent: Bool {
        adaptiveHasSendableText
            || viewModel.pendingAudioAttachment != nil
            || !viewModel.pendingImageAttachments.isEmpty
            || !viewModel.pendingFileAttachments.isEmpty
    }

    private var adaptiveActionIconName: String {
        if isSending && !adaptiveHasContent {
            return "stop.fill"
        }
        if adaptiveHasContent {
            return "arrow.up"
        }
        if viewModel.canQuickRetryLatestMessage, !inlineSpeechRecorder.phase.isActive {
            return "arrow.clockwise"
        }
        return "arrow.up"
    }

    private var adaptiveActionForegroundColor: Color {
        if isSending && !adaptiveHasContent
            || (viewModel.canQuickRetryLatestMessage
                && !adaptiveHasContent
                && !inlineSpeechRecorder.phase.isActive) {
            return .white
        }
        if adaptiveHasContent {
            return adaptiveRecognizedSlashCommand != nil || viewModel.canSendMessage
                ? .white
                : composerSecondaryTextColor
        }
        return composerControlIconColor
    }

    @ViewBuilder
    private var adaptiveActionBackground: some View {
        if isSending && !adaptiveHasContent {
            actionCircleBackground(fill: Color.red.opacity(0.85))
        } else if adaptiveHasContent {
            actionCircleBackground(
                fill: viewModel.canSendMessage
                    || adaptiveRecognizedSlashCommand != nil
                    ? TelegramColors.sendButtonColor
                    : Color.primary.opacity(0.12)
            )
        } else if viewModel.canQuickRetryLatestMessage, !inlineSpeechRecorder.phase.isActive {
            actionCircleBackground(fill: TelegramColors.sendButtonColor)
        } else {
            glassCircleBackground
        }
    }

    private var adaptiveActionIsDisabled: Bool {
        if isSendActionPending {
            return true
        }
        if inlineSpeechRecorder.phase.isActive, !isSending {
            return true
        }
        return !isSending
            && adaptiveHasContent
            && adaptiveRecognizedSlashCommand == nil
            && !viewModel.canSendMessage
    }

    private var adaptiveActionAccessibilityLabel: String {
        if isSending && !adaptiveHasContent {
            return NSLocalizedString("停止生成", comment: "")
        }
        if viewModel.canQuickRetryLatestMessage,
           !adaptiveHasContent,
           !inlineSpeechRecorder.phase.isActive {
            return NSLocalizedString("重试", comment: "")
        }
        return NSLocalizedString("发送", comment: "")
    }

    private var adaptiveModelName: String {
        viewModel.selectedModel?.model.displayName
            ?? NSLocalizedString("选择模型", comment: "")
    }

    private var adaptiveSpeechDuration: String {
        let totalSeconds = max(0, Int(inlineSpeechRecorder.recordingDuration.rounded(.down)))
        return String(format: "%d:%02d", totalSeconds / 60, totalSeconds % 60)
    }

    func adaptiveToggleRequestControls() {
        let willExpand = !isRequestControlsExpanded
        if willExpand {
            adaptiveRefreshRequestControls()
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(adaptiveComposerAnimation) {
            focus.wrappedValue = false
            isExpandedComposer = false
            isRequestControlsExpanded = willExpand
        }
    }

    private func adaptiveCloseRequestControls() {
        withAnimation(adaptiveComposerAnimation) {
            isRequestControlsExpanded = false
        }
    }

    private func adaptiveBeginEditing() {
        withAnimation(adaptiveComposerAnimation) {
            isRequestControlsExpanded = false
            focus.wrappedValue = true
        }
    }

    func adaptiveStartSpeechInput() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(adaptiveComposerAnimation) {
            isRequestControlsExpanded = false
            isExpandedComposer = false
            focus.wrappedValue = false
        }
        startInlineSpeechRecording()
    }

    private func adaptiveHandleAction() {
        if isSending && !adaptiveHasContent {
            stopAction()
        } else if adaptiveHasContent {
            adaptiveSubmitContent()
        } else if viewModel.canQuickRetryLatestMessage {
            adaptiveCloseRequestControls()
            viewModel.quickRetryLatestMessage()
        } else {
            adaptiveBeginEditing()
        }
    }

    func adaptiveHandleHardwareKeyboardReturn(_ keyPress: KeyPress) -> KeyPress.Result {
        let action = ChatComposerHardwareKeyboardReturnAction.resolve(
            returnSendsMessage: appConfig.iOSHardwareKeyboardReturnSendsMessage,
            modifiers: keyPress.modifiers
        )
        guard action == .send else {
            return .ignored
        }

        // 消费发送组合键，即使当前内容不可发送，也不能把它意外降级成换行。
        guard !isSendActionPending, adaptiveHasContent else {
            return .handled
        }
        adaptiveSubmitContent()
        return .handled
    }

    private func adaptiveSubmitContent() {
        guard adaptiveRecognizedSlashCommand != nil || viewModel.canSendMessage else { return }
        if let command = adaptiveRecognizedSlashCommand {
            adaptiveCloseRequestControls()
            performSelectedSlashCommand(command)
        } else if sendAction() {
            adaptiveCloseRequestControls()
            // 捕获已消费草稿，在同一发送事件交接输入状态，不等后续 onChange 再收起空框。
            isExpandedComposer = false
            adaptiveHasSendableText = false
        }
    }

    private func adaptiveRefreshRequestControls() {
        let controls = viewModel.selectedModel?.model.requestBodyControls.filter(\.isEnabled) ?? []
        adaptiveRequestControls = controls
        if controls.isEmpty,
           (!appConfig.localLinuxEnabled || viewModel.selectedModel == nil || viewModel.currentSession == nil),
           isRequestControlsExpanded {
            withAnimation(adaptiveComposerAnimation) {
                isRequestControlsExpanded = false
            }
        }
    }

    private func adaptiveRefreshSendableText() {
        adaptiveHasSendableText = !text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
    }
}

private struct LocalAgentModePicker: View {
    let sessionID: UUID
    let isLocked: Bool
    @EnvironmentObject private var viewModel: ChatViewModel
    @Binding var mode: LocalAgentMode
    @State private var hasActiveRun = false
    @State private var modeSaveTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading) {
            Picker(NSLocalizedString("会话模式", comment: "Chat or Agent session mode"), selection: $mode) {
                ForEach(LocalAgentMode.allCases) { value in
                    Text(value.displayName).tag(value)
                }
            }
            .pickerStyle(.segmented)
            .disabled(isLocked || hasActiveRun)
            .onChange(of: mode) { _, value in
                persistMode(value)
            }
            if hasActiveRun {
                Text(NSLocalizedString("当前 Agent Run 尚未结束；请先在任务页停止它，再切换会话模式。", comment: "Active Agent run mode switch guidance"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: sessionID) {
            await reloadRunState()
        }
        .onReceive(NotificationCenter.default.publisher(for: .cloudSyncLocalDataDidChange)) { _ in
            Task { await reloadRunState() }
        }
    }

    private func persistMode(_ value: LocalAgentMode) {
        modeSaveTask?.cancel()
        modeSaveTask = Task {
            await viewModel.chatService.waitForInitialPersistenceStateIfNeeded()
            guard !Task.isCancelled, mode == value else { return }
            _ = await Task.detached(priority: .userInitiated) {
                Persistence.saveLocalAgentMode(value, sessionID: sessionID)
            }.value
        }
    }

    private func reloadRunState() async {
        hasActiveRun = await Task.detached(priority: .userInitiated) {
            guard let run = Persistence.loadLatestConversationRun(sessionID: sessionID) else {
                return false
            }
            return !run.status.isTerminal
        }.value
    }
}
