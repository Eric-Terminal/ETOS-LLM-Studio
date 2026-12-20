// ============================================================================
// ChatViewTelegramMessageComposer.swift
// ============================================================================
// ETOS LLM Studio
//
// 本文件承载 ChatView 中 Telegram 风格的新输入栏组件。
// ============================================================================

import SwiftUI
import Foundation
import CoreTransferable
import PhotosUI
import UIKit
import UniformTypeIdentifiers
import ETOSCore

/// Telegram 风格的消息输入框
struct TelegramMessageComposer: View {
    @EnvironmentObject var viewModel: ChatViewModel
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.accessibilityReduceMotion) var accessibilityReduceMotion
    @ObservedObject var appConfig = AppConfigStore.shared
    @ObservedObject var avatarModel = ChatAvatarModel.shared
    @ObservedObject private var composerDraftState = AppConfigStore.shared.composerDraftState
    @ObservedObject private var customSlashCommandStore = CustomChatSlashCommandStore.shared
    @ObservedObject var submissionState: ChatSendSubmissionState
    let sendFlightController: ChatSendFlightController
    @Binding var text: String
    @Binding var isRequestControlsExpanded: Bool
    @Binding var localAgentMode: LocalAgentMode
    var isSendActionPending: Bool { submissionState.isPending(for: viewModel.currentSession?.id) }
    var isSending: Bool { viewModel.isSendingMessage || viewModel.isSendDelayPending || isSendActionPending }
    let sendAction: () -> Bool
    let stopAction: () -> Void
    let slashCommandAction: (ChatSlashCommand) -> Void
    let focus: FocusState<Bool>.Binding
    let availableWidth: CGFloat
    let availableHeight: CGFloat
    var foregroundColorScheme: ColorScheme? = nil

    var resolvedForegroundScheme: ColorScheme {
        foregroundColorScheme ?? colorScheme
    }

    @State private var showImagePicker = false
    @State private var showCamera = false
    @State private var showAudioRecorder = false
    @State private var audioRecorderSheetDetent: PresentationDetent = .fraction(0.5)
    @State private var audioRecorderEntryMode: AudioRecorderEntryMode = .attachment
    @State private var showAudioImporter = false
    @State private var showFileImporter = false
    @State private var selectedPhotos: [PhotosPickerItem] = []
    @State private var photoImportTask: Task<Void, Never>?
    @State private var cameraImagePreparationTask: Task<Void, Never>?
    @State private var autoExpandTask: Task<Void, Never>?
    @State var isExpandedComposer = false
    @State var adaptiveRequestControls: [ModelRequestBodyControl] = []
    @State var adaptiveHasSendableText = false
    @State var adaptiveRecognizedSlashCommand: ChatSlashCommandSuggestion?
    @State var slashCommandSuggestions: [ChatSlashCommandSuggestion] = []
    @State private var customSlashCommandPrefilledPrompt: String?
    @StateObject var inlineSpeechRecorder = InlineSpeechRecorderController()
    @Namespace var adaptiveGlassNamespace
    @State private var inlineSpeechFinalizeTask: Task<Void, Never>?
    @State var inlineSpeechPreparedTranscript: String?
    @State private var showInlineSpeechError = false
    @State private var inlineSpeechErrorMessage: String?
    @State private var hasGroupDirectorOverlay = false
    @State private var showGroupSettingsSheet = false

    private let inputBasePointSize: CGFloat = 16
    private var measuredInputPointSize: CGFloat {
        CGFloat(FontLibrary.scaledPointSize(Double(inputBasePointSize), scale: appConfig.fontCustomScale, isCustomFontEnabled: appConfig.fontUseCustomFonts))
    }
    var showsGroupDirectorButton: Bool {
        avatarModel.isGroupSession(viewModel.currentSession?.id)
    }
    var hasUpperComposerContent: Bool {
        hasGroupDirectorOverlay
            || !viewModel.pendingImageAttachments.isEmpty || viewModel.pendingAudioAttachment != nil
            || !viewModel.pendingFileAttachments.isEmpty
            || (!slashCommandSuggestions.isEmpty && !isRequestControlsExpanded)
    }
    private var estimatedCompactInputWidth: CGFloat {
        let outerButtonCount: CGFloat = showsGroupDirectorButton ? 3 : 2
        return max(0, availableWidth - 16 * 2 - adaptiveControlSize * outerButtonCount - 10 * outerButtonCount)
    }
    private let textContainerInset: CGFloat = 8
    private let textHorizontalPadding: CGFloat = 10
    var compactTextEdgeInset: CGFloat { 6 }
    private var isLiquidGlassEnabled: Bool {
        if #available(iOS 26.0, *) {
            return viewModel.enableLiquidGlass
        }
        return false
    }
    private var isCameraAvailable: Bool {
        UIImagePickerController.isSourceTypeAvailable(.camera)
    }
    var body: some View {
        ChatComposerHeightLimit(maximumHeight: availableHeight) {
            VStack(spacing: 8) {
                if let id = viewModel.currentSession?.id {
                    RoleplayGroupDirector(
                        sessionID: id,
                        text: $text,
                        isEditing: focus.wrappedValue,
                        onVisibilityChange: { hasGroupDirectorOverlay = $0 }
                    )
                    .padding(.horizontal, 16)
                    .layoutPriority(1)
                    .id(id)
                }
                if !viewModel.pendingImageAttachments.isEmpty || viewModel.pendingAudioAttachment != nil || !viewModel.pendingFileAttachments.isEmpty {
                    telegramAttachmentPreview
                        .padding(.horizontal, 16)
                        .fixedSize(horizontal: false, vertical: true)
                        .layoutPriority(1)
                }

                if !slashCommandSuggestions.isEmpty && !isRequestControlsExpanded {
                    ChatSlashCommandSuggestionPanel(
                        commands: slashCommandSuggestions,
                        usesLiquidGlass: viewModel.enableLiquidGlass,
                        glassTintOpacity: appConfig.liquidGlassTintOpacity,
                        foregroundColorScheme: resolvedForegroundScheme,
                        onSelect: performSuggestedSlashCommand
                    )
                    .padding(.horizontal, 16)
                    .layoutPriority(1)
                    .transition(
                        accessibilityReduceMotion ? .opacity : .scale(scale: 0.98, anchor: .bottom)
                            .combined(with: .opacity)
                    )
                }

                if usesCardComposer {
                    cardComposerLayout
                        .zIndex(1)
                } else {
                    // 停靠区负责整体滚动；展开编辑器必须报告真实高度，不能溢出占位后被裁切。
                    composerOverlayContent
                        .zIndex(1)
                }
            }
            .padding(.bottom, 6)
        }
        .animation(
            accessibilityReduceMotion
                ? nil
                : .spring(response: 0.3, dampingFraction: 1),
            value: slashCommandSuggestions
        )
        .photosPicker(
            isPresented: $showImagePicker,
            selection: $selectedPhotos,
            matching: .any(of: [.images, .videos])
        )
        .onChange(of: selectedPhotos) { _, newItems in
            photoImportTask?.cancel()
            guard !newItems.isEmpty else {
                photoImportTask = nil
                return
            }
            let sessionID = viewModel.currentSession?.id
            photoImportTask = Task {
                defer {
                    // A→B→A 的旧 A 即使值相同，也不能清掉新选择。
                    if !Task.isCancelled, selectedPhotos == newItems { selectedPhotos = [] }
                }
                for item in newItems {
                    guard !Task.isCancelled, viewModel.currentSession?.id == sessionID else { return }
                    let videoType = item.supportedContentTypes.first { $0.conforms(to: .movie) }
                    if let videoType {
                        guard let video = try? await item.loadTransferable(
                            type: PickedChatVideo.self
                        ) else {
                            continue
                        }
                        let fileExtension = video.fileExtension
                        let mimeType = videoType.preferredMIMEType ?? video.mimeType
                        let fileName = "video_\(UUID().uuidString).\(fileExtension)"
                        guard !Task.isCancelled, viewModel.currentSession?.id == sessionID else { return }
                        viewModel.addFileAttachment(FileAttachment(
                            data: video.data,
                            mimeType: mimeType,
                            fileName: fileName
                        ))
                    } else if let data = try? await item.loadTransferable(type: Data.self) {
                        await viewModel.addImageAttachment(data: data, forSessionID: sessionID)
                    }
                }
            }
        }
        .onChange(of: text) { _, newValue in
            handleAutoExpand(for: newValue)
        }
        .onChange(of: availableWidth) { _, _ in
            // 折叠和侧栏变化也会重新换行，不能等下一次输入才更新展开状态。
            handleAutoExpand(for: text)
        }
        .onChange(of: showsGroupDirectorButton) { _, _ in
            handleAutoExpand(for: text)
        }
        .onChange(of: viewModel.currentSession?.id) { _, _ in
            hasGroupDirectorOverlay = false
            showGroupSettingsSheet = false
        }
        .onChange(of: appConfig.enableSlashCommands) { _, _ in
            refreshSlashCommandState(for: text)
        }
        .onChange(of: appConfig.chatComposerStyle) { _, _ in
            withAnimation(adaptiveComposerAnimation) {
                isExpandedComposer = false
                isRequestControlsExpanded = false
            }
            handleAutoExpand(for: text)
        }
        .onChange(of: customSlashCommandStore.commands) { _, _ in
            refreshSlashCommandState(for: text)
        }
        .onChange(of: showAudioRecorder) { _, presented in
            if presented {
                audioRecorderSheetDetent = .fraction(0.5)
            }
        }
        .onChange(of: focus.wrappedValue) { _, isFocused in
            if isFocused {
                if isRequestControlsExpanded {
                    withAnimation(adaptiveComposerAnimation) {
                        isRequestControlsExpanded = false
                    }
                }
                handleAutoExpand(for: text)
            } else {
                autoExpandTask?.cancel()
                autoExpandTask = nil
                if isExpandedComposer {
                    withAnimation(adaptiveComposerAnimation) {
                        isExpandedComposer = false
                    }
                }
            }
        }
        .alert(NSLocalizedString("语音输入错误", comment: ""), isPresented: $showInlineSpeechError) {
            Button(NSLocalizedString("好的", comment: ""), role: .cancel) { }
        } message: {
            Text(inlineSpeechErrorMessage ?? NSLocalizedString("发生未知错误，请稍后重试。", comment: ""))
        }
        .onDisappear {
            autoExpandTask?.cancel()
            autoExpandTask = nil
            photoImportTask?.cancel()
            photoImportTask = nil
            cameraImagePreparationTask?.cancel()
            cameraImagePreparationTask = nil
            isRequestControlsExpanded = false
            inlineSpeechFinalizeTask?.cancel()
            inlineSpeechFinalizeTask = nil
            inlineSpeechPreparedTranscript = nil
            inlineSpeechRecorder.cancel()
        }
        .onAppear {
            refreshSlashCommandState(for: text)
        }
        .fullScreenCover(isPresented: $showCamera) {
            ZStack {
                // 系统相机使用黑色舞台；覆盖安全区，避免 Hosting 容器露出白边。
                Color.black
                    .ignoresSafeArea()

                CameraImagePicker(isPresented: $showCamera) { image in
                    cameraImagePreparationTask?.cancel()
                    if let image {
                        let sessionID = viewModel.currentSession?.id
                        cameraImagePreparationTask = Task {
                            await viewModel.addImageAttachment(image, forSessionID: sessionID)
                        }
                    } else {
                        cameraImagePreparationTask = nil
                    }
                }
                .ignoresSafeArea()
            }
        }
        .sheet(isPresented: $showAudioRecorder) {
            AudioRecorderSheet(
                format: viewModel.audioRecordingFormat,
                mode: recorderMode,
                transcribeRemotely: { model, attachment in
                    try await viewModel.transcribeAudioAttachment(using: model, attachment: attachment)
                },
                onCompleteAudio: { attachment in
                    viewModel.setAudioAttachment(attachment)
                },
                onCompleteTranscript: { transcript in
                    appendTranscribedTextToComposer(transcript)
                }
            )
            .presentationDetents([.fraction(0.5), .large], selection: $audioRecorderSheetDetent)
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showGroupSettingsSheet) {
            if let sessionID = viewModel.currentSession?.id {
                NavigationStack {
                    RoleplayGroupEditorView(sessionID: sessionID, showsCancelButton: true)
                }
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
            }
        }
        .fileImporter(
            isPresented: $showAudioImporter,
            allowedContentTypes: [.audio],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                importAudioAttachment(from: url)
            case .failure(let error):
                print(String(format: NSLocalizedString("无法加载音频文件: %@", comment: ""), error.localizedDescription))
            }
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                for url in urls {
                    importFileAttachment(from: url)
                }
            case .failure(let error):
                print(String(format: NSLocalizedString("无法加载文件: %@", comment: ""), error.localizedDescription))
            }
        }
    }

    private var composerOverlayContent: some View {
        // 无附件时使用已限制的理想高度；有兄弟时接受剩余提案，让正文在编辑器内滚动。
        adaptiveComposerContent
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .fixedSize(horizontal: false, vertical: !hasUpperComposerContent)
            .frame(maxWidth: .infinity, alignment: .bottom)
            // 发送动画始终取实际编辑区边界。
            .background(ChatSendFlightLayoutAnchor(controller: sendFlightController, region: .composerContent))
            .animation(adaptiveComposerAnimation, value: isExpandedComposer)
            .animation(adaptiveComposerAnimation, value: inlineSpeechRecorder.phase)
            .animation(adaptiveComposerAnimation, value: isRequestControlsExpanded)
    }

    func attachmentMenuButton(
        size: CGFloat,
        participatesInGlassContainer: Bool = false,
        embeddedInCard: Bool = false
    ) -> some View {
        Menu {
            Button {
                showImagePicker = true
            } label: {
                Label(NSLocalizedString("选择照片或视频", comment: ""), systemImage: "photo.on.rectangle")
            }

            Button {
                showCamera = true
            } label: {
                Label(NSLocalizedString("拍照", comment: ""), systemImage: "camera")
            }
            .disabled(!isCameraAvailable)

            Button {
                audioRecorderEntryMode = .attachment
                showAudioRecorder = true
            } label: {
                Label(NSLocalizedString("录制语音", comment: ""), systemImage: "waveform")
            }

            Button {
                showAudioImporter = true
            } label: {
                Label(NSLocalizedString("从录音备忘录上传", comment: ""), systemImage: "music.note.list")
            }

            Button {
                showFileImporter = true
            } label: {
                Label(NSLocalizedString("选择文件", comment: ""), systemImage: "doc")
            }
        } label: {
            attachmentMenuLabel(
                size: size,
                participatesInGlassContainer: participatesInGlassContainer,
                embeddedInCard: embeddedInCard
            )
        }
        .buttonStyle(
            ComposerPressButtonStyle(
                usesSystemGlassFeedback: participatesInGlassContainer
                    && isLiquidGlassEnabled
            )
        )
        .accessibilityLabel(NSLocalizedString("添加附件", comment: "聊天输入栏附件菜单"))
    }

    @ViewBuilder
    private func attachmentMenuLabel(
        size: CGFloat,
        participatesInGlassContainer: Bool,
        embeddedInCard: Bool
    ) -> some View {
        let label = Image(systemName: embeddedInCard ? "plus" : "paperclip")
            .etFont(.system(size: max(14, size * 0.45), weight: .semibold))
            .foregroundColor(composerControlIconColor)
            .frame(width: size, height: size)

        if embeddedInCard {
            label
                .background(Circle().fill(Color.primary.opacity(0.08)))
        } else if #available(iOS 26.0, *),
           isLiquidGlassEnabled,
           participatesInGlassContainer {
            label
                .background(Circle().fill(glassOverlayColor))
                .glassEffect(.clear.interactive(), in: Circle())
                .overlay(Circle().stroke(glassStrokeColor, lineWidth: 0.5))
                .shadow(color: glassShadowColor, radius: 6, x: 0, y: 2)
        } else {
            label
                .background(glassCircleBackground)
        }
    }

    @ViewBuilder
    func groupDirectorMenuButton(
        size: CGFloat,
        participatesInGlassContainer: Bool = false,
        embeddedInCard: Bool = false
    ) -> some View {
        if let sessionID = viewModel.currentSession?.id {
            RoleplayGroupDirectorMenu(
                sessionID: sessionID,
                text: $text,
                isEditing: focus.wrappedValue,
                onOpenSettings: { showGroupSettingsSheet = true }
            ) { isAutoActive in
                groupDirectorMenuLabel(
                    size: size,
                    isAutoActive: isAutoActive,
                    participatesInGlassContainer: participatesInGlassContainer,
                    embeddedInCard: embeddedInCard
                )
            }
            .buttonStyle(
                ComposerPressButtonStyle(
                    usesSystemGlassFeedback: participatesInGlassContainer
                        && isLiquidGlassEnabled
                )
            )
            .accessibilityLabel(RoleplayGroupText.group)
        }
    }

    @ViewBuilder
    private func groupDirectorMenuLabel(
        size: CGFloat,
        isAutoActive: Bool,
        participatesInGlassContainer: Bool,
        embeddedInCard: Bool
    ) -> some View {
        let label = Image(systemName: isAutoActive ? "person.2.wave.2.fill" : "person.2.wave.2")
            .etFont(.system(size: max(13, size * 0.4), weight: .semibold))
            .foregroundColor(isAutoActive ? Color.accentColor : composerControlIconColor)
            .frame(width: size, height: size)

        if embeddedInCard {
            label
                .background(Circle().fill(Color.primary.opacity(0.08)))
        } else if #available(iOS 26.0, *),
           isLiquidGlassEnabled,
           participatesInGlassContainer {
            label
                .background(Circle().fill(glassOverlayColor))
                .glassEffect(.clear.interactive(), in: Circle())
                .overlay(Circle().stroke(glassStrokeColor, lineWidth: 0.5))
                .shadow(color: glassShadowColor, radius: 6, x: 0, y: 2)
        } else {
            label
                .background(glassCircleBackground)
        }
    }

    private var recorderMode: AudioRecorderSheet.Mode {
        guard audioRecorderEntryMode == .speechInput, viewModel.enableSpeechInput else {
            return .audioAttachment
        }
        guard !viewModel.sendSpeechAsAudio else {
            return .audioAttachment
        }
        if let model = viewModel.selectedSpeechModel ?? viewModel.speechModels.first {
            return .speechToText(model: model)
        }
        return .audioAttachment
    }

    func startInlineSpeechRecording() {
        inlineSpeechFinalizeTask?.cancel()
        inlineSpeechFinalizeTask = nil
        inlineSpeechPreparedTranscript = nil
        audioRecorderEntryMode = .speechInput
        inlineSpeechRecorder.prepareForRecording()
        focus.wrappedValue = false
        Task { @MainActor in
            do {
                try validateInlineSpeechInput()
                await Task.yield()
                try await inlineSpeechRecorder.start(format: viewModel.audioRecordingFormat)
            } catch {
                inlineSpeechErrorMessage = error.localizedDescription
                showInlineSpeechError = true
                inlineSpeechRecorder.cancel()
            }
        }
    }

    func stopInlineSpeechRecording() {
        inlineSpeechRecorder.stopForPreview()
        if viewModel.sendSpeechAsAudio {
            scheduleInlineAudioAttachment()
        } else {
            transcribeInlineSpeechRecording()
        }
    }

    func confirmInlineSpeechRecording() {
        inlineSpeechFinalizeTask?.cancel()
        inlineSpeechFinalizeTask = nil
        if viewModel.sendSpeechAsAudio {
            completeInlineAudioAttachment()
        } else if let preparedTranscript = inlineSpeechPreparedTranscript, !preparedTranscript.isEmpty {
            appendTranscribedTextToComposer(preparedTranscript)
            inlineSpeechPreparedTranscript = nil
            inlineSpeechRecorder.cancel()
        } else {
            transcribeInlineSpeechRecording()
        }
    }

    func cancelInlineSpeechRecording() {
        inlineSpeechFinalizeTask?.cancel()
        inlineSpeechFinalizeTask = nil
        inlineSpeechPreparedTranscript = nil
        inlineSpeechRecorder.cancel()
    }

    private func scheduleInlineAudioAttachment() {
        inlineSpeechFinalizeTask?.cancel()
        inlineSpeechFinalizeTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            completeInlineAudioAttachment()
        }
    }

    private func completeInlineAudioAttachment() {
        do {
            if inlineSpeechRecorder.phase == .recording {
                inlineSpeechRecorder.stopForPreview()
            }
            let attachment = try inlineSpeechRecorder.makeAttachment(format: viewModel.audioRecordingFormat)
            viewModel.setAudioAttachment(attachment)
            inlineSpeechPreparedTranscript = nil
            inlineSpeechRecorder.cancel()
        } catch {
            inlineSpeechErrorMessage = error.localizedDescription
            showInlineSpeechError = true
            inlineSpeechPreparedTranscript = nil
            inlineSpeechRecorder.cancel()
        }
    }

    private func transcribeInlineSpeechRecording() {
        inlineSpeechFinalizeTask?.cancel()
        inlineSpeechFinalizeTask = nil
        inlineSpeechPreparedTranscript = nil
        inlineSpeechRecorder.beginTranscribing()
        Task { @MainActor in
            do {
                let model = try selectedInlineSpeechModel()
                let attachment = try inlineSpeechRecorder.makeAttachment(format: viewModel.audioRecordingFormat)
                let transcript: String
                if ChatService.isSystemSpeechRecognizerModel(model) {
                    transcript = try await SystemSpeechRecognizerService.transcribe(
                        audioData: attachment.data,
                        fileExtension: attachment.format
                    )
                } else {
                    transcript = try await viewModel.transcribeAudioAttachment(using: model, attachment: attachment)
                }
                let trimmedTranscript = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedTranscript.isEmpty else {
                    throw NSError(
                        domain: "InlineSpeechRecorder",
                        code: -2,
                        userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("未识别到有效语音内容。", comment: "")]
                    )
                }
                inlineSpeechPreparedTranscript = trimmedTranscript
                inlineSpeechRecorder.showTranscriptPreview()
            } catch {
                inlineSpeechErrorMessage = error.localizedDescription
                showInlineSpeechError = true
                inlineSpeechPreparedTranscript = nil
                inlineSpeechRecorder.cancel()
            }
        }
    }

    private func validateInlineSpeechInput() throws {
        guard viewModel.enableSpeechInput else {
            throw NSError(
                domain: "InlineSpeechRecorder",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("语言输入已被关闭。", comment: "")]
            )
        }
        guard viewModel.sendSpeechAsAudio || (viewModel.selectedSpeechModel ?? viewModel.speechModels.first) != nil else {
            throw NSError(
                domain: "InlineSpeechRecorder",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("请选择一个语音转文字模型。", comment: "")]
            )
        }
    }

    private func selectedInlineSpeechModel() throws -> RunnableModel {
        if let model = viewModel.selectedSpeechModel ?? viewModel.speechModels.first {
            return model
        }
        throw NSError(
            domain: "InlineSpeechRecorder",
            code: -1,
            userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("请选择一个语音转文字模型。", comment: "")]
        )
    }

    private func appendTranscribedTextToComposer(_ transcript: String) {
        viewModel.appendTranscribedText(transcript)
        text = viewModel.userInput
    }

    private func handleAutoExpand(for newValue: String) {
        autoExpandTask?.cancel()
        autoExpandTask = nil
        refreshSlashCommandState(for: newValue)
        let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
        // 复用自动展开时的文本规整结果，避免视图渲染时重复扫描草稿。
        adaptiveHasSendableText = !trimmed.isEmpty
        guard !usesCardComposer else {
            isExpandedComposer = false
            return
        }
        if trimmed.isEmpty {
            if isExpandedComposer {
                withAnimation(adaptiveComposerAnimation) {
                    isExpandedComposer = false
                }
            }
            return
        }

        let baseAvailableWidth = estimatedCompactInputWidth
            - textHorizontalPadding * 2
            - textContainerInset * 2
        let availableWidth = baseAvailableWidth - Self.compactInlineControlsReservedWidth(
            controlSize: adaptiveControlSize,
            textEdgeInset: compactTextEdgeInset,
            showsRequestControls: !adaptiveRequestControls.isEmpty,
            showsSpeechButton: viewModel.enableSpeechInput
        )
        let pointSize = measuredInputPointSize
        autoExpandTask = Task { @MainActor in
            // 窗口连续缩放时只应用最后一次测量，长草稿的 TextKit 排版不占用主线程。
            let measurement = Task.detached(priority: .userInitiated) {
                newValue.contains("\n") || (
                    availableWidth > 0 && Self.measuredTextLineCount(
                        for: newValue,
                        width: availableWidth,
                        pointSize: pointSize
                    ) > 1
                )
            }
            let shouldExpand = await withTaskCancellationHandler {
                await measurement.value
            } onCancel: {
                measurement.cancel()
            }
            guard !Task.isCancelled else { return }
            if shouldExpand != isExpandedComposer {
                withAnimation(adaptiveComposerAnimation) {
                    isExpandedComposer = shouldExpand
                }
            }
            autoExpandTask = nil
        }
    }

    private func refreshSlashCommandState(for value: String) {
        guard appConfig.enableSlashCommands else {
            adaptiveRecognizedSlashCommand = nil
            slashCommandSuggestions = []
            return
        }

        if customSlashCommandPrefilledPrompt == value {
            adaptiveRecognizedSlashCommand = nil
            slashCommandSuggestions = []
            return
        }
        customSlashCommandPrefilledPrompt = nil
        adaptiveRecognizedSlashCommand = ChatSlashCommandParser.recognizedSuggestion(
            in: value,
            customCommands: customSlashCommandStore.commands
        )
        slashCommandSuggestions = ChatSlashCommandParser.suggestions(
            for: value,
            customCommands: customSlashCommandStore.commands
        )
    }

    private func performSuggestedSlashCommand(_ command: ChatSlashCommandSuggestion) {
        performSelectedSlashCommand(command)
    }

    func performSelectedSlashCommand(_ command: ChatSlashCommandSuggestion) {
        adaptiveRecognizedSlashCommand = nil
        slashCommandSuggestions = []

        switch command {
        case .builtIn(let builtInCommand):
            customSlashCommandPrefilledPrompt = nil
            text = ""
            slashCommandAction(builtInCommand)
        case .custom(let customCommand):
            customSlashCommandPrefilledPrompt = customCommand.prompt
            text = customCommand.prompt
            focus.wrappedValue = true
        }
    }

    nonisolated private static func measuredTextLineCount(for value: String, width: CGFloat, pointSize: CGFloat) -> Int {
        guard !Task.isCancelled else { return 1 }
        let textStorage = NSTextStorage(string: value, attributes: [.font: UIFont.systemFont(ofSize: pointSize)])
        let layoutManager = NSLayoutManager()
        layoutManager.usesFontLeading = true

        let textContainer = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        // 数实际行片段，避免单行字体 leading 被高度换算误判成两行。
        textContainer.lineFragmentPadding = 0
        // 只需区分单行与多行，避免为展开判定排版整份长草稿。
        textContainer.maximumNumberOfLines = 2
        textContainer.lineBreakMode = .byWordWrapping

        layoutManager.addTextContainer(textContainer)
        textStorage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: textContainer)

        var lineCount = 0
        layoutManager.enumerateLineFragments(forGlyphRange: layoutManager.glyphRange(for: textContainer)) { _, _, _, _, _ in
            lineCount += 1
        }
        return max(lineCount, 1)
    }

    /// 返回紧凑态内置按钮相对普通文本边距额外占用的宽度。
    static func compactInlineControlsReservedWidth(
        controlSize: CGFloat,
        textEdgeInset: CGFloat,
        showsRequestControls: Bool,
        showsSpeechButton: Bool
    ) -> CGFloat {
        let controlCount = (showsRequestControls ? 1 : 0) + (showsSpeechButton ? 1 : 0)
        return CGFloat(controlCount) * max(0, controlSize - textEdgeInset)
    }

    @ViewBuilder
    func actionCircleBackground(fill: Color) -> some View {
        if isLiquidGlassEnabled {
            if #available(iOS 26.0, *) {
                Circle()
                    .fill(Color.clear)
                    .glassEffect(.clear.interactive(), in: Circle())
                    .overlay(
                        Circle()
                            .fill(fill.opacity(0.82))
                    )
                    .overlay(
                        Circle()
                            .stroke(glassStrokeColor, lineWidth: 0.5)
                    )
                    .shadow(color: glassShadowColor, radius: 6, x: 0, y: 2)
            } else {
                Circle()
                    .fill(fill)
                    .shadow(color: glassShadowColor, radius: 6, x: 0, y: 2)
            }
        } else {
            Circle()
                .fill(fill)
                .shadow(color: glassShadowColor, radius: 6, x: 0, y: 2)
        }
    }

    var glassCircleBackground: some View {
        Group {
            if isLiquidGlassEnabled {
                if #available(iOS 26.0, *) {
                    Circle()
                        .fill(Color.clear)
                        .glassEffect(.clear.interactive(), in: Circle())
                        .overlay(
                            Circle()
                                .fill(glassOverlayColor)
                        )
                        .overlay(
                            Circle()
                                .stroke(glassStrokeColor, lineWidth: 0.5)
                        )
                        .shadow(color: glassShadowColor, radius: 6, x: 0, y: 2)
                } else {
                    Circle()
                        .fill(.ultraThinMaterial)
                        .overlay(
                            Circle()
                                .fill(glassOverlayColor)
                        )
                        .overlay(
                            Circle()
                                .stroke(glassStrokeColor, lineWidth: 0.5)
                        )
                        .shadow(color: glassShadowColor, radius: 6, x: 0, y: 2)
                }
            } else {
                Circle()
                    .fill(.ultraThinMaterial)
                    .overlay(
                        Circle()
                            .fill(glassOverlayColor)
                    )
                    .overlay(
                        Circle()
                            .stroke(glassStrokeColor, lineWidth: 0.5)
                    )
                    .shadow(color: glassShadowColor, radius: 6, x: 0, y: 2)
            }
        }
    }

    func glassRoundedBackground(cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return Group {
            if isLiquidGlassEnabled {
                if #available(iOS 26.0, *) {
                    shape
                        .fill(Color.clear)
                        .glassEffect(.clear, in: shape)
                        .overlay(
                            shape
                                .fill(glassOverlayColor)
                        )
                        .overlay(
                            shape
                                .stroke(glassStrokeColor, lineWidth: 0.5)
                        )
                        .shadow(color: glassShadowColor, radius: 6, x: 0, y: 2)
                } else {
                    shape
                        .fill(.ultraThinMaterial)
                        .overlay(
                            shape
                                .fill(glassOverlayColor)
                        )
                        .overlay(
                            shape
                                .stroke(glassStrokeColor, lineWidth: 0.5)
                        )
                        .shadow(color: glassShadowColor, radius: 6, x: 0, y: 2)
                }
            } else {
                shape
                    .fill(.ultraThinMaterial)
                    .overlay(
                        shape
                            .fill(glassOverlayColor)
                    )
                    .overlay(
                        shape
                            .stroke(glassStrokeColor, lineWidth: 0.5)
                    )
                    .shadow(color: glassShadowColor, radius: 6, x: 0, y: 2)
            }
        }
    }

    var composerPrimaryTextColor: Color {
        TelegramColors.primaryText(for: resolvedForegroundScheme)
    }

    var composerSecondaryTextColor: Color {
        TelegramColors.secondaryText(for: resolvedForegroundScheme)
    }

    var composerPlaceholderColor: Color {
        TelegramColors.placeholderText(for: resolvedForegroundScheme)
    }

    var composerControlIconColor: Color {
        TelegramColors.controlTint(for: resolvedForegroundScheme)
    }

    var glassOverlayColor: Color {
        // 玻璃底色遮罩固定跟随系统深浅外观，避免深色模式下刷出刺眼白色底板。
        TelegramColors.glassOverlay(
            for: colorScheme,
            tintOpacity: appConfig.liquidGlassTintOpacity
        )
    }

    var glassStrokeColor: Color {
        TelegramColors.glassStroke(
            for: resolvedForegroundScheme,
            systemScheme: colorScheme
        )
    }

    var glassShadowColor: Color {
        TelegramColors.glassShadow(for: colorScheme)
    }
}

private struct PickedChatVideo: Transferable {
    let data: Data
    let mimeType: String
    let fileExtension: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { receivedFile in
            let rawExtension = receivedFile.file.pathExtension.lowercased()
            let fileExtension = rawExtension.isEmpty ? "mov" : rawExtension
            let mimeType = UTType(filenameExtension: fileExtension)?.preferredMIMEType
                ?? "video/quicktime"
            return PickedChatVideo(
                data: try Data(contentsOf: receivedFile.file),
                mimeType: mimeType,
                fileExtension: fileExtension
            )
        }
    }
}
