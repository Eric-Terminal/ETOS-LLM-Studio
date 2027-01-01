import SwiftUI
import UIKit
import QuickLook
import ETOSCore

struct ChatListCodePreview: Identifiable {
    let id = UUID()
    let code: String
    let language: String?
}

enum ChatListSheet: Identifiable {
    case tool(ChatToolPresentation, ChatMessageRenderState)
    case file(FileAttachmentPreviewPayload, URL?)

    var id: String {
        switch self {
        case .tool(let tool, _): return "\(tool.sourceID)#\(tool.call.id)"
        case .file(let payload, _): return payload.id.uuidString
        }
    }
}

struct ChatListPresentationState {
    var sheet: ChatListSheet?
    var codePreview: ChatListCodePreview?
    var imagePreview: ImagePreviewPayload?
    var imageSourceFrame: CGRect = .zero
    var quickLookURL: URL?
    var fileTask: Task<Void, Never>?
    var searchHit: UUID?
    var searchQuery: String?
}

extension ChatView {
    // 弹窗归聊天页所有，来源单元格离屏、版本切换或被吸收均不应意外关闭预览。
    // 通过 @inline(never) 与 AnyView 截断跨层泛型嵌套深度，防止真机 Release 主线程栈溢出。
    @inline(never)
    var chatWithListPresentations: AnyView {
        AnyView(
            applyPresentationModifiers(to: adaptiveChatLayout)
                .overlay { chatImageTransitionSource }
                .sheet(item: $chatListPresentation.sheet) { sheet in
                    switch sheet {
                    case .tool(let tool, let state):
                        ChatListToolDetails(tool: tool, state: state)
                    case .file(let payload, let url):
                        ChatFileAttachmentPreviewSheet(payload: payload, shareURL: url)
                    }
                }
                .fullScreenCover(item: $chatListPresentation.codePreview) { preview in
                    ETCodePreviewSheet(content: preview.code, language: preview.language, prefersDarkPalette: colorScheme == .dark)
                }
                .fullScreenCover(item: $chatListPresentation.imagePreview) { payload in
                    ChatAttachmentImagePreview(payload: payload)
                        .modifier(ChatAttachmentImagePreviewTransition(sourceID: payload.transitionSourceID, namespace: chatImageNamespace))
                }
                .quickLookPreview($chatListPresentation.quickLookURL)
        )
    }

    // 用点击时的真实按钮坐标建立转场源，不持有随时可能被回收的图片单元格。
    @ViewBuilder
    var chatImageTransitionSource: some View {
        if let sourceID = chatImagePreview?.transitionSourceID {
            GeometryReader { geometry in
                let frame = geometry.frame(in: .global)
                Color.clear
                    .frame(width: chatImageSourceFrame.width, height: chatImageSourceFrame.height)
                    .modifier(ChatAttachmentImageSourceModifier(
                        sourceID: sourceID, namespace: chatImageNamespace, cornerRadius: 16
                    ))
                    .position(x: chatImageSourceFrame.midX - frame.minX, y: chatImageSourceFrame.midY - frame.minY)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    func handleListAction(_ action: ChatCellAction, _ revision: ChatItemRevision, _ snapshot: ChatPresentationSnapshot) {
        let message = revision.messageID.flatMap { snapshot.rows[$0]?.message }
        switch action {
        case .dismissKeyboard:
            dismissComposerInput()
        case .openURL(let url):
            openChatURL(url)
        case .inlineCodeCopied, .copyCode, .copied:
            showChatTransientNotice(.copyCompleted, duration: .seconds(1.4))
        case .menu(let turns, let selected):
            guard let initial = selected?.message ?? message else { return }
            messageActionSheetPayload = MessageActionSheetPayload(
                message: initial, turnChoices: turns,
                prefersAllTurnsScopeInitially: selected == nil && turns.count > 1
            )
        case .toggleSelection:
            if let id = revision.messageID { toggleMessageSelection(id) }
        case .showFullContent:
            fullMessageContentTarget = message
        case .toggleProcess(let group):
            let expand = viewModel.isAutoMergedProcessPreview(for: group) || viewModel.mergedProcessExpandedState[group] != true
            viewModel.setMergedProcessExpanded(expand, for: group)
        case .toggleReasoning:
            guard let id = revision.messageID else { return }
            let expand = viewModel.isAutoReasoningPreview(for: id) || viewModel.reasoningExpandedState[id] != true
            viewModel.setReasoningExpanded(expand, for: id)
        case .toggleTool(let id, _):
            viewModel.toolCallsExpandedState[id, default: false].toggle()
        case .toolDetails(let tool):
            guard let id = revision.messageID, let state = viewModel.messageStateByID[id] else { return }
            chatListSheet = .tool(tool, state)
        case .permission(let id, let decision):
            toolPermissionCenter.resolveRequest(withID: id, decision: decision)
        case .autoApprove(let name, let enabled):
            guard let request = toolPermissionCenter.activeRequest, request.id == snapshot.approval?.id,
                  request.toolName == name, !request.forcePrompt else { return }
            toolPermissionCenter.setAutoApproveDisabled(!enabled, for: name)
        case .previewCode(let code, let language):
            chatCodePreview = ChatListCodePreview(code: code, language: language)
        case .image(let name, let image, let source):
            chatImageSourceFrame = source.convert(source.bounds, to: source.window)
            chatImagePreview = ImagePreviewPayload(image: image, fileName: name)
        case .remoteImage(let url, let image, let source):
            chatImageSourceFrame = source.convert(source.bounds, to: source.window)
            chatImagePreview = ImagePreviewPayload(image: image, remoteURL: url)
        case .downloadImage(let name):
            Task { await downloadImagesToPhotoLibrary(fileNames: [name]) }
        case .downloadRemoteImage(let url):
            Task { await downloadRemoteMarkdownImageToPhotoLibrary(url: url) }
        case .deleteImage(let name):
            if let id = revision.messageID { viewModel.removeImageAttachment(fileName: name, fromMessageID: id) }
        case .file(let name):
            presentListFile(name, revision: revision)
        case .audioFailed(let reason):
            imageDownloadAlertMessage = String(format: NSLocalizedString("播放音频失败: %@", comment: ""), reason)
        case .messageAction(let item):
            if let message { performListAction(item, message: message) }
        case .version(let index):
            guard let message else { return }
            let current = viewModel.displayCurrentVersionIndex(for: message)
            if index == current - 1 { viewModel.switchToPreviousVersion(of: message) }
            if index == current + 1 { viewModel.switchToNextVersion(of: message) }
        case .loadHistory:
            performManualHistoryLoad()
        case .openSession(let id):
            _ = viewModel.setCurrentSessionIfExists(sessionID: id)
        case .removeContinuation(let id):
            guard let context = snapshot.continuations[id] else { return }
            let kind: ConversationContinuationLinkKind = id == continuationContext?.id ? .sourceSession : .continuationSession
            hideConversationContinuationLink(in: context, kind: kind)
        case .continuation(let disclosure):
            switch disclosure {
            case .collapsed: continuationExpansionState = .collapsed
            case .preview: continuationExpansionState = .preview
            case .expanded: continuationExpansionState = .full
            }
        case .toggleCode, .toggleAudio, .seekAudio:
            // 折叠状态和共享播放器均由列表持有，不能重复切换。
            break
        }
    }

    private func performListAction(_ action: MessageActionBarItem, message: ChatMessage) {
        switch action {
        case .copyMessage:
            UIPasteboard.general.string = message.content
            showChatTransientNotice(.copyCompleted, duration: .seconds(1.4))
        case .readAloud:
            if ttsManager.currentSpeakingMessageID == message.id {
                switch ttsManager.playbackState.status {
                case .playing: viewModel.pauseSpeakingMessage()
                case .paused: viewModel.resumeSpeakingMessage()
                case .buffering: viewModel.stopSpeakingMessage()
                default: viewModel.speakMessage(message)
                }
            } else { viewModel.speakMessage(message) }
        case .quickRetry:
            performDeferredRetry(message)
        case .requestTime, .inputTokens, .outputTokens, .costEstimate, .versionSwitcher:
            messageActionSheetPayload = MessageActionSheetPayload(message: message)
        @unknown default: break
        }
    }

    private func presentListFile(_ name: String, revision: ChatItemRevision) {
        chatListFileTask?.cancel()
        chatListFileTask = Task { @MainActor in
            let url = await Task.detached(priority: .userInitiated) { () -> URL? in
                let directory = Persistence.getFileDirectory().resolvingSymlinksInPath()
                let url = directory.appendingPathComponent(name).resolvingSymlinksInPath()
                guard url.deletingLastPathComponent().path == directory.path, url.lastPathComponent == name,
                      FileManager.default.fileExists(atPath: url.path) else { return nil }
                return url
            }.value
            guard !Task.isCancelled, revision.sessionID == viewModel.currentSession?.id else { return }
            if let url, QLPreviewController.canPreview(url as NSURL) {
                chatQuickLookURL = url
                return
            }
            guard let url else {
                imageDownloadAlertMessage = NSLocalizedString("无法读取此文件的内容。", comment: "")
                return
            }
            let payload = await Self.loadListFile(name)
            guard !Task.isCancelled, revision.sessionID == viewModel.currentSession?.id else { return }
            chatListSheet = .file(payload, url)
        }
    }

    // 预览负载没有声明 Sendable，将后台独占创建的值一次性转移到主执行器。
    @concurrent
    nonisolated private static func loadListFile(_ name: String) async -> sending FileAttachmentPreviewPayload {
        FileAttachmentPreviewLoader.load(fileName: name)
    }
}

struct ChatListToolDetails: View {
    let tool: ChatToolPresentation
    @ObservedObject var state: ChatMessageRenderState
    @ObservedObject private var center = ToolPermissionCenter.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var arguments = ""
    @State private var primary: String?
    @State private var raw = ""
    @State private var showRaw = false

    private var permission: ToolPermissionRequest? {
        guard let request = center.activeRequest, request.id == tool.approvalID else { return nil }
        return request
    }

    private func status(_ call: InternalToolCall) -> ChatBubble.ToolCallBubbleStatus {
        if permission != nil { return .pendingApproval }
        if call.wasRejected { return .rejected }
        if call.executionFailed { return .failed }
        return raw.isEmpty ? .running : .finished
    }

    var body: some View {
        let call = state.resolvedToolCall(id: tool.call.id, messageID: tool.sourceID, fallback: tool.call)
        let status = self.status(call)
        let displayName = tool.displayTitle ?? ChatBubble.resolvedToolDisplayLabel(for: tool.effectiveName)
        let argumentTitle = NSLocalizedString("工具参数", comment: "")
        let resultTitle = NSLocalizedString("工具结果", comment: "")
        NavigationStack {
            Form {
                Section {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: status.iconName)
                            .font(.title3.weight(.semibold))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(status.accentColor)
                            .frame(width: 28, height: 28)
                            .padding(.top, 2)

                        VStack(alignment: .leading, spacing: 6) {
                            Text(displayName)
                                .font(.headline)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)

                            Text(status.title)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(status.accentColor)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    Capsule()
                                        .fill(status.accentColor.opacity(0.14))
                                )

                            if let permission {
                                Text(NSLocalizedString("等待你的审批后继续执行。", comment: ""))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)

                                if let reviewSummary = permission.autoReviewSummary {
                                    let riskColor: Color = permission.autoReviewRiskLevel == .high ? .red : .orange
                                    let riskIcon = permission.autoReviewRiskLevel == .high
                                        ? "exclamationmark.shield.fill"
                                        : "shield.lefthalf.filled.badge.checkmark"
                                    Label {
                                        Text(reviewSummary)
                                    } icon: {
                                        Image(systemName: riskIcon)
                                    }
                                    .font(.caption)
                                    .foregroundStyle(riskColor)
                                    .fixedSize(horizontal: false, vertical: true)
                                }

                                if let seconds = center.autoApproveRemainingSeconds(for: permission) {
                                    Label(
                                        String(format: NSLocalizedString("将在 %ds 后自动允许", comment: ""), seconds),
                                        systemImage: "timer"
                                    )
                                    .font(.caption.weight(.medium))
                                    .monospacedDigit()
                                    .foregroundStyle(.orange)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }

                Section {
                    ToolCallLongTextPreview(title: argumentTitle, text: arguments, usesMonospacedFont: true)
                } header: {
                    Text(argumentTitle)
                }

                if let permission {
                    Section {
                        ToolPermissionInlineView(request: permission) { decision in
                            center.resolveRequest(withID: permission.id, decision: decision)
                            dismiss()
                        }
                    } header: {
                        Text(NSLocalizedString("审批操作", comment: ""))
                    }
                } else {
                    Section {
                        if raw.isEmpty {
                            Text(NSLocalizedString("暂无返回结果。", comment: ""))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        } else {
                            ToolCallLongTextPreview(
                                title: resultTitle,
                                text: showRaw ? raw : primary ?? raw,
                                usesMonospacedFont: showRaw || primary == nil
                            )

                            if primary != nil {
                                // 独立成行并显式使用 .borderless，避免与长文本预览内的 NavigationLink 产生行内点击粘连。
                                Button {
                                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                                        showRaw.toggle()
                                    }
                                } label: {
                                    Label(
                                        showRaw
                                            ? NSLocalizedString("显示整理结果", comment: "")
                                            : NSLocalizedString("显示原文", comment: ""),
                                        systemImage: showRaw ? "doc.plaintext" : "curlybraces"
                                    )
                                    .font(.subheadline.weight(.medium))
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    } header: {
                        Text(resultTitle)
                    }
                }
            }
            .navigationTitle(displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(NSLocalizedString("关闭", comment: "")) { dismiss() }
                }
            }
        }
        .task(id: call) {
            let result = call.result ?? tool.result
            let experimental = tool.experimental
            let fields = await Task.detached(priority: .userInitiated) { () -> (String, String?, String) in
                let arguments = formattedToolCallJSONOrRaw(call.arguments)
                guard experimental, !result.isEmpty, result.count <= ToolCallTextPreviewConstants.previewLimit else {
                    return (arguments, nil, result)
                }
                let display = MCPToolResultFormatter.displayModel(from: result)
                return (arguments, display.shouldShowRawSection ? display.primaryContentText : nil, display.rawDisplayText)
            }.value
            guard !Task.isCancelled else { return }
            (arguments, primary, raw) = fields
        }
    }
}
