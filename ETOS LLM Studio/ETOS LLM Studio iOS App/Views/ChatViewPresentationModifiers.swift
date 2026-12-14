// ============================================================================
// ChatViewPresentationModifiers.swift
// ============================================================================
// ETOS LLM Studio
//
// 聊天主界面的 Sheet、Dialog 与 Alert 修饰器。
// ============================================================================

import SwiftUI
import ETOSCore

extension ChatView {
    // 将 23 层弹窗与警告修饰器按职责切分为四段独立栈帧，避免单一超深 ModifiedContent 泛型树在真机 Release 下耗尽主线程栈。
    @inline(never)
    func applyPresentationModifiers<Content: View>(to content: Content) -> AnyView {
        let navigationStage = applyNavigationAndEditorPresentations(to: AnyView(content))
        let sessionStage = applySessionAndPickerPresentations(to: navigationStage)
        let deletionStage = applyDeletionConfirmationAlerts(to: sessionStage)
        return applySystemFeedbackAlerts(to: deletionStage)
    }

    @inline(never)
    private func applyNavigationAndEditorPresentations(to content: AnyView) -> AnyView {
        AnyView(
            content
                // 取消 Sheet 压暗后仍阻止底层聊天控件误触。
                .allowsHitTesting(messageActionSheetPayload == nil)
                .navigationDestination(item: $navigationDestination) { destination in
                    quickActionDestinationView(for: destination)
                }
                // 根页面持有导航，避开气泡身份重建；布尔绑定也避免导航框架对长正文做哈希。
                .navigationDestination(isPresented: Binding(
                    get: { fullMessageContentTarget != nil },
                    set: { if !$0 { fullMessageContentTarget = nil } }
                )) {
                    if let message = fullMessageContentTarget {
                        FullMessageContentView(content: message.content)
                    }
                }
                .sheet(item: $editingMessage) { message in
                    NavigationStack {
                        EditMessageView(message: message) { updatedMessage in
                            try await viewModel.commitEditedMessage(updatedMessage, original: message)
                        }
                    }
                    .presentationDetents([.medium, .large])
                }
                .sheet(item: $viewModel.messageRewritePayload) { payload in
                    NavigationStack {
                        RewriteMessageView(
                            message: payload.message,
                            selectionTarget: payload.selectionTarget,
                            referenceVersions: MessageRewriteReferenceSupport.referenceVersions(
                                for: payload.message,
                                in: viewModel.allMessagesForSession
                            )
                        ) { instruction, referenceVersions in
                            viewModel.rewriteMessage(
                                payload.message,
                                instruction: instruction,
                                referenceVersions: referenceVersions,
                                selectionTarget: payload.selectionTarget
                            )
                        }
                    }
                    .presentationDetents([.medium, .large])
                }
                .sheet(
                    item: $messageActionSheetPayload,
                    onDismiss: performPendingMessageActionJumpIfNeeded
                ) { payload in
                    MessageActionSheet(
                        payload: payload,
                        isUserContentTruncated: viewModel.messageStateByID[payload.message.id]?.isUserContentTruncated == true,
                        hasDisplayVersions: viewModel.hasDisplayVersions(for: payload.message),
                        displayVersionCount: viewModel.displayVersionCount(for: payload.message),
                        displayCurrentVersionIndex: viewModel.displayCurrentVersionIndex(for: payload.message),
                        canRetry: viewModel.canRetry(message: payload.message),
                        canRetryMessage: { target in viewModel.canRetry(message: target) },
                        canPrefill: viewModel.selectedModel?.canRequestAssistantPrefill == true,
                        canRewrite: viewModel.canRewrite(message: payload.message),
                        canRewriteMessage: { target in viewModel.canRewrite(message: target) },
                        allMessages: viewModel.allMessagesForSession,
                        providers: viewModel.providers,
                        ttsManager: ttsManager,
                        onEdit: { message in
                            dismissMessageActionSheet {
                                editingMessage = message
                            }
                        },
                        onRewrite: { message in
                            dismissMessageActionSheet {
                                viewModel.messageRewritePayload = ChatViewModel.MessageRewritePayload(message: message)
                            }
                        },
                        onRetry: { message in
                            messageActionSheetPayload = nil
                            performDeferredRetry(message)
                        },
                        onPrefill: { message in
                            messageActionSheetPayload = nil
                            performDeferredRetry(message, prefill: true)
                        },
                        onShowFullError: { content in
                            dismissMessageActionSheet {
                                fullErrorContent = FullErrorContentPayload(content: content)
                            }
                        },
                        onBranch: { message in
                            dismissMessageActionSheet {
                                messageToBranch = message
                                showBranchOptions = true
                            }
                        },
                        onExport: { format, includeReasoning, includeSystemPrompt, upToMessage in
                            dismissMessageActionSheet {
                                exportConversation(
                                    format: format,
                                    includeReasoning: includeReasoning,
                                    includeSystemPrompt: includeSystemPrompt,
                                    upToMessage: upToMessage
                                )
                            }
                        },
                        onSpeak: { message in
                            messageActionSheetPayload = nil
                            toggleSpeaking(message)
                        },
                        onSwitchVersion: { index, message in
                            viewModel.switchToVersion(index, of: message)
                            messageActionSheetPayload = nil
                        },
                        onDeleteVersion: { message, index in
                            dismissMessageActionSheet {
                                messageVersionToDelete = MessageVersionDeletePayload(message: message, index: index)
                            }
                        },
                        onDelete: { message in
                            dismissMessageActionSheet {
                                messageToDelete = message
                            }
                        },
                        onDeleteTurnSteps: { targetIDs in
                            dismissMessageActionSheet {
                                turnStepsToDelete = targetIDs
                            }
                        },
                        onDownloadImages: { message in
                            dismissMessageActionSheet {
                                Task {
                                    await downloadMessageImagesToPhotoLibrary(message)
                                }
                            }
                        },
                        onConvertMarkdownImages: { message in
                            dismissMessageActionSheet {
                                Task {
                                    let convertedCount = await viewModel.convertMarkdownImagesToDisplayAttachments(
                                        in: message
                                    )
                                    imageDownloadAlertMessage = convertedCount > 0
                                        ? String(
                                            format: NSLocalizedString("已转换 %d 张图片为附件。", comment: "Converted Markdown image count"),
                                            convertedCount
                                        )
                                        : NSLocalizedString("没有可转换的 Markdown 图片。", comment: "No convertible Markdown images")
                                }
                            }
                        },
                        onRetryVideoAnalysis: { message, fileName in
                            try await viewModel.retryVideoAnalysis(message, fileName: fileName)
                        },
                        onAskAI: { selectedText, message in
                            dismissMessageActionSheet {
                                Task { @MainActor in
                                    let attachment = await Task.detached(priority: .userInitiated) {
                                        MessageExcerptAttachmentSupport.makeAttachment(
                                            selectedText: selectedText,
                                            sourceMessage: message
                                        )
                                    }.value
                                    guard let attachment else { return }
                                    viewModel.addFileAttachment(attachment)
                                    composerFocused = true
                                }
                            }
                        },
                        onRewriteSelection: { target, message in
                            dismissMessageActionSheet {
                                viewModel.messageRewritePayload = ChatViewModel.MessageRewritePayload(
                                    message: message,
                                    selectionTarget: target
                                )
                            }
                        },
                        onSelectMultiple: { message in
                            dismissMessageActionSheet {
                                beginMessageSelection(with: message)
                            }
                        },
                        onJumpToMessage: { displayIndex in
                            queueMessageActionJumpAfterDismiss(displayIndex: displayIndex)
                        }
                    )
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                    .presentationBackground(Color.clear)
                    .presentationBackgroundInteraction(.enabled(upThrough: .medium))
                }
        )
    }

    @inline(never)
    private func applySessionAndPickerPresentations(to content: AnyView) -> AnyView {
        AnyView(
            content
                .sheet(isPresented: $isSelectedMessagesExportPresented) {
                    SelectedMessagesExportSheet(selectionCount: selectedMessageIDs.count) { format, includeReasoning, includeSystemPrompt in
                        DispatchQueue.main.async {
                            exportSelectedMessages(
                                format: format,
                                includeReasoning: includeReasoning,
                                includeSystemPrompt: includeSystemPrompt
                            )
                        }
                    }
                    .presentationDetents([.medium])
                    .presentationDragIndicator(.visible)
                }
                .sheet(item: $fullErrorContent) { payload in
                    FullErrorContentSheet(payload: payload)
                }
                .sheet(item: $sessionInfo) { info in
                    SessionPickerInfoSheet(payload: info)
                }
                .sheet(item: $contextCompressionSourceSession) { session in
                    ContextCompressionOptionsView(
                        session: session,
                        models: viewModel.activatedChatModels,
                        selectedModelID: viewModel.selectedModel?.id,
                        onCompress: { options, progress in
                            try await viewModel.createCompressedContinuation(
                                from: session.id,
                                options: options,
                                progress: progress
                            )
                        }
                    )
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                }
                .sheet(item: $contextCompressionReminderSourceSession) { session in
                    ContextCompressionOneTapView(
                        session: session,
                        onCompress: { progress in
                            try await viewModel.createCompressedContinuation(
                                from: session.id,
                                options: ContextCompressionOptions(
                                    compressionModelIdentifier: viewModel.selectedModel?.id
                                ),
                                progress: progress
                            )
                        }
                    )
                    .presentationDetents([.medium])
                    .presentationDragIndicator(.hidden)
                }
                .sheet(item: $exportSharePayload) { payload in
                    ActivityShareSheet(activityItems: [payload.fileURL])
                }
                .sheet(item: $activeChatPickerSheet, onDismiss: handleChatPickerSheetDismissed) { sheet in
                    chatPickerSheet(for: sheet)
                        .presentationDetents([.medium, .large], selection: $activeChatPickerDetent)
                        .presentationDragIndicator(.visible)
                }
        )
    }

    @inline(never)
    private func applyDeletionConfirmationAlerts(to content: AnyView) -> AnyView {
        AnyView(
            content
                .confirmationDialog(NSLocalizedString("创建分支选项", comment: ""), isPresented: $showBranchOptions, titleVisibility: .visible) {
                    Button(NSLocalizedString("仅复制消息历史", comment: "")) {
                        if let message = messageToBranch {
                            let newSession = viewModel.branchSessionFromMessage(upToMessage: message, copyPrompts: false)
                            viewModel.setCurrentSession(newSession)
                        }
                        messageToBranch = nil
                    }
                    Button(NSLocalizedString("复制消息历史和提示词", comment: "")) {
                        if let message = messageToBranch {
                            let newSession = viewModel.branchSessionFromMessage(upToMessage: message, copyPrompts: true)
                            viewModel.setCurrentSession(newSession)
                        }
                        messageToBranch = nil
                    }
                    Button(NSLocalizedString("取消", comment: ""), role: .cancel) {
                        messageToBranch = nil
                    }
                } message: {
                    if let message = messageToBranch, let index = viewModel.allMessagesForSession.firstIndex(where: { $0.id == message.id }) {
                        Text(String(format: NSLocalizedString("将从第 %d 条消息处创建新的分支会话。", comment: ""), index + 1))
                    }
                }
                .alert(
                    Text(
                        (messageToDelete?.imageFileNames?.isEmpty == false)
                            ? NSLocalizedString("确认删除气泡", comment: "Confirm deleting text bubble only")
                            : NSLocalizedString("确认删除消息", comment: "")
                    ),
                    isPresented: messageDeleteAlertPresented
                ) {
                    Button(NSLocalizedString("删除", comment: ""), role: .destructive) {
                        if let message = messageToDelete {
                            viewModel.deleteTextBubbleOrMessage(message)
                        }
                        messageToDelete = nil
                    }
                    Button(NSLocalizedString("取消", comment: ""), role: .cancel) {
                        messageToDelete = nil
                    }
                } message: {
                    if messageToDelete?.imageFileNames?.isEmpty == false {
                        Text(NSLocalizedString("只会删除正文气泡，图片附件将继续保留。", comment: "Delete bubble while preserving images explanation"))
                    } else {
                        Text(messageToDelete.map { viewModel.hasDisplayVersions(for: $0) } == true
                             ? NSLocalizedString("删除后将无法恢复这条消息的所有版本。", comment: "")
                             : NSLocalizedString("删除后无法恢复这条消息。", comment: ""))
                    }
                }
                .alert(
                    NSLocalizedString("确认删除所选轮次", comment: "Confirm deleting selected turn steps"),
                    isPresented: turnStepsDeleteAlertPresented
                ) {
                    Button(NSLocalizedString("删除", comment: ""), role: .destructive) {
                        if let targetIDs = turnStepsToDelete {
                            viewModel.deleteTurnSteps(withIDs: targetIDs)
                        }
                        turnStepsToDelete = nil
                    }
                    Button(NSLocalizedString("取消", comment: ""), role: .cancel) {
                        turnStepsToDelete = nil
                    }
                } message: {
                    let count = turnStepsToDelete?.count ?? 1
                    Text(
                        count > 1
                            ? String(
                                format: NSLocalizedString("将删除选中的 %d 个轮次及其工具返回结果，操作无法恢复。", comment: "Confirm deleting multiple turn steps message"),
                                count
                            )
                            : NSLocalizedString("将删除该轮次及其配对的工具返回结果，同一回复中的其他轮次不受影响。", comment: "Confirm deleting single turn step message")
                    )
                }
                .alert(NSLocalizedString("确认删除所选消息", comment: "Selected messages delete confirmation title"), isPresented: $showSelectedMessagesDeleteConfirm) {
                    Button(NSLocalizedString("删除", comment: ""), role: .destructive) {
                        deleteSelectedMessages()
                    }
                    Button(NSLocalizedString("取消", comment: ""), role: .cancel) { }
                } message: {
                    Text(
                        String(
                            format: NSLocalizedString("将删除选中的 %d 个气泡。此操作无法撤销。", comment: "Selected messages delete confirmation message"),
                            selectedMessageIDs.count
                        )
                    )
                }
                .alert(NSLocalizedString("确认删除", comment: ""), isPresented: messageVersionDeleteAlertPresented) {
                    Button(NSLocalizedString("删除", comment: ""), role: .destructive) {
                        if let payload = messageVersionToDelete {
                            viewModel.deleteVersion(at: payload.index, of: payload.message)
                        }
                        messageVersionToDelete = nil
                    }
                    Button(NSLocalizedString("取消", comment: ""), role: .cancel) {
                        messageVersionToDelete = nil
                    }
                } message: {
                    Text(NSLocalizedString("删除后将无法恢复此版本的内容。", comment: ""))
                }
                .alert(NSLocalizedString("确认删除会话", comment: ""), isPresented: sessionDeleteAlertPresented) {
                    Button(NSLocalizedString("删除", comment: ""), role: .destructive) {
                        if let session = sessionToDelete {
                            viewModel.deleteSessions([session])
                        }
                        sessionToDelete = nil
                    }
                    Button(NSLocalizedString("取消", comment: ""), role: .cancel) {
                        sessionToDelete = nil
                    }
                } message: {
                    Text(NSLocalizedString("删除后所有消息也将被移除，操作不可恢复。", comment: ""))
                }
                .alert(NSLocalizedString("发现幽灵会话", comment: ""), isPresented: $showGhostSessionAlert) {
                    Button(NSLocalizedString("删除幽灵", comment: ""), role: .destructive) {
                        if let session = ghostSession {
                            viewModel.deleteSessions([session])
                        }
                        ghostSession = nil
                    }
                    Button(NSLocalizedString("稍后处理", comment: ""), role: .cancel) {
                        ghostSession = nil
                    }
                } message: {
                    Text(NSLocalizedString("这个会话的消息文件已经丢失了，只剩下一个空壳在这里游荡。\n\n要帮它超度吗？", comment: ""))
                }
        )
    }

    @inline(never)
    private func applySystemFeedbackAlerts(to content: AnyView) -> AnyView {
        AnyView(
            content
                .alert(NSLocalizedString("导出失败", comment: ""), isPresented: exportErrorAlertPresented) {
                    Button(NSLocalizedString("确定", comment: ""), role: .cancel) {
                        exportErrorMessage = nil
                    }
                } message: {
                    Text(exportErrorMessage ?? "")
                }
                .alert(NSLocalizedString("重写失败", comment: "Message rewrite failure alert title"), isPresented: Binding(
                    get: { viewModel.messageRewriteErrorMessage != nil },
                    set: { if !$0 { viewModel.messageRewriteErrorMessage = nil } }
                )) {
                    Button(NSLocalizedString("确定", comment: ""), role: .cancel) {
                        viewModel.messageRewriteErrorMessage = nil
                    }
                } message: {
                    Text(viewModel.messageRewriteErrorMessage ?? "")
                }
                .alert(
                    Text(NSLocalizedString("提示", comment: "Notice")),
                    isPresented: imageDownloadAlertPresented
                ) {
                    Button(NSLocalizedString("确定", comment: "OK"), role: .cancel) {}
                } message: {
                    Text(imageDownloadAlertMessage ?? "")
                }
                .alert(
                    Text(NSLocalizedString("记忆嵌入失败", comment: "Memory embedding failure alert title")),
                    isPresented: $viewModel.showMemoryEmbeddingErrorAlert
                ) {
                    Button(NSLocalizedString("好的", comment: "OK"), role: .cancel) {}
                } message: {
                    Text(viewModel.memoryEmbeddingErrorMessage)
                }
        )
    }
}
