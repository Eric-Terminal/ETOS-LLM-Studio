// ============================================================================
// ChatViewModelSubscriptions.swift
// ============================================================================
// ETOS LLM Studio
//
// 本文件承接 ChatViewModel 的订阅绑定、启动恢复、生命周期监听与全局状态
// 快照同步逻辑。
// ============================================================================

import Combine
import Foundation
import SwiftUI
import ETOSCore
#if canImport(UIKit)
import UIKit
#endif

extension ChatViewModel {
    func applyAppConfigSnapshotToLocalState() {
        let appConfig = AppConfigStore.shared
        enableMarkdown = appConfig.enableMarkdown
        enableAdvancedRenderer = appConfig.enableAdvancedRenderer
        enableExperimentalToolResultDisplay = appConfig.enableExperimentalToolResultDisplay
        enableAutoReasoningPreview = appConfig.enableAutoReasoningPreview
        mergeReasoningAndToolCalls = appConfig.mergeReasoningAndToolCalls
        enableBackground = appConfig.enableBackground
        backgroundBlur = appConfig.backgroundBlur
        backgroundOpacity = appConfig.backgroundOpacity
        backgroundContentMode = appConfig.backgroundContentMode
        aiTemperature = appConfig.aiTemperature
        aiTopP = appConfig.aiTopP
        aiTemperatureEnabled = appConfig.aiTemperatureEnabled
        aiTopPEnabled = appConfig.aiTopPEnabled
        systemPrompt = appConfig.systemPrompt
        maxChatHistory = appConfig.maxChatHistory
        enableStreaming = appConfig.enableStreaming
        enableResponseSpeedMetrics = appConfig.enableResponseSpeedMetrics
        enableOpenAIStreamIncludeUsage = appConfig.enableOpenAIStreamIncludeUsage
        automaticHistoryLoadingEnabled = appConfig.automaticHistoryLoadingEnabled
        lazyLoadMessageCount = appConfig.lazyLoadMessageCount
        currentBackgroundImage = appConfig.currentBackgroundImage
        syncCurrentBackgroundCrop(shouldRefresh: false)
        enableAutoRotateBackground = appConfig.enableAutoRotateBackground
        enableAutoSessionNaming = appConfig.enableAutoSessionNaming
        enableMemory = appConfig.enableMemory
        enableMemoryWrite = appConfig.enableMemoryWrite
        enableMemoryActiveRetrieval = appConfig.enableMemoryActiveRetrieval
        enableConversationMemoryAsync = appConfig.enableConversationMemoryAsync
        conversationMemoryRecentLimit = appConfig.conversationMemoryRecentLimit
        conversationMemoryRoundThreshold = appConfig.conversationMemoryRoundThreshold
        conversationMemorySummaryMinIntervalMinutes = appConfig.conversationMemorySummaryMinIntervalMinutes
        enableConversationProfileDailyUpdate = appConfig.enableConversationProfileDailyUpdate
        enableReasoningSummary = appConfig.enableReasoningSummary
        enableLiquidGlass = appConfig.enableLiquidGlass
        enableChatTopBlurFade = appConfig.enableChatTopBlurFade
        enableNoBubbleUI = appConfig.enableNoBubbleUI
        sendSpeechAsAudio = appConfig.sendSpeechAsAudio
        enableSpeechInput = appConfig.enableSpeechInput
        speechModelIdentifier = appConfig.speechModelIdentifier
        memoryEmbeddingModelIdentifier = appConfig.memoryEmbeddingModelIdentifier
        titleGenerationModelIdentifier = appConfig.titleGenerationModelIdentifier
        dailyPulseModelIdentifier = appConfig.dailyPulseModelIdentifier
        conversationSummaryModelIdentifier = appConfig.conversationSummaryModelIdentifier
        reasoningSummaryModelIdentifier = appConfig.reasoningSummaryModelIdentifier
        ocrModelIdentifier = appConfig.ocrModelIdentifier
        includeSystemTimeInPrompt = appConfig.includeSystemTimeInPrompt
        systemTimeInjectionPositionRawValue = appConfig.systemTimeInjectionPosition
        enablePeriodicTimeLandmark = appConfig.enablePeriodicTimeLandmark
        periodicTimeLandmarkIntervalMinutes = appConfig.periodicTimeLandmarkIntervalMinutes
        audioRecordingFormatRaw = appConfig.audioRecordingFormat
        enableBackgroundReplyNotification = appConfig.enableBackgroundReplyNotification
        hasRequestedBackgroundReplyNotificationPermission = appConfig.hasRequestedBackgroundReplyNotificationPermission
    }

    func refreshAfterAppConfigPersistentStoreLoad() {
        applyAppConfigSnapshotToLocalState()
        BackgroundGenerationKeepAliveManager.shared.setGenerationActive(!runningSessionIDs.isEmpty)
        BackgroundGenerationAudioKeepAliveManager.shared.setGenerationActive(!runningSessionIDs.isEmpty)
        chatService.reloadLocalModelsAndAppConfigBackedModelState()
        providers = chatService.providersSubject.value
        applyActivatedConversationModels(chatService.activatedConversationModels)
        selectedModel = chatService.selectedModelSubject.value
        MessageRegexRuleStore.shared.reload()
        refreshVisualMessagesAfterRegexRulesChange()
        syncSpeechModelSelection()
        syncEmbeddingModelSelection()
        syncTitleGenerationModelSelection()
        syncDailyPulseModelSelection()
        syncConversationSummaryModelSelection()
        syncReasoningSummaryModelSelection()
        syncOCRModelSelection()
        rotateBackgroundImageIfNeeded()
        reloadGlobalSystemPromptEntries()
        reloadConversationMemoryState()
    }

    func reloadAfterSnapshotRestore() {
        AppConfigStore.shared.reloadFromPersistentStore()
        chatService.reloadProviders()
        chatService.reloadSessionStateFromPersistenceAfterMigration()
        MemoryManager.shared.reloadFromPersistenceAfterSnapshotRestore()
        DailyPulseManager.shared.reloadPersistedRuns()
        DailyPulseDeliveryCoordinator.shared.reloadFromStorage()
        reloadGlobalSystemPromptEntries()
        reloadConversationMemoryState()
    }

    func reloadGlobalSystemPromptEntries() {
        guard !isPersistingGlobalSystemPrompts else { return }
        globalSystemPromptReloadTask?.cancel()
        globalSystemPromptReloadTask = Task { [weak self] in
            let snapshot = await Task.detached(priority: .userInitiated) {
                GlobalSystemPromptStore.load()
            }.value

            guard let self, !Task.isCancelled, !self.isPersistingGlobalSystemPrompts else { return }
            self.applyGlobalSystemPromptSnapshot(snapshot)
        }
    }

    func persistGlobalSystemPromptEntries(selectedEntryID: UUID?) {
        globalSystemPromptReloadTask?.cancel()
        isPersistingGlobalSystemPrompts = true
        let snapshot = GlobalSystemPromptStore.save(
            entries: globalSystemPromptEntries,
            selectedEntryID: selectedEntryID
        )
        applyGlobalSystemPromptSnapshot(snapshot)
        isPersistingGlobalSystemPrompts = false
    }

    func duplicateGlobalSystemPromptEntry(_ id: UUID) async -> GlobalSystemPromptEntry? {
        guard !isPersistingGlobalSystemPrompts else { return nil }
        globalSystemPromptReloadTask?.cancel()
        isPersistingGlobalSystemPrompts = true
        defer { isPersistingGlobalSystemPrompts = false }
        let result = await Task.detached(priority: .userInitiated) {
            GlobalSystemPromptStore.duplicateEntry(id: id)
        }.value
        applyGlobalSystemPromptSnapshot(result.snapshot)
        return result.entry
    }

    func applyGlobalSystemPromptSnapshot(_ snapshot: GlobalSystemPromptSnapshot) {
        if globalSystemPromptEntries != snapshot.entries {
            globalSystemPromptEntries = snapshot.entries
        }
        if selectedGlobalSystemPromptEntryID != snapshot.selectedEntryID {
            selectedGlobalSystemPromptEntryID = snapshot.selectedEntryID
        }
        if systemPrompt != snapshot.activeSystemPrompt {
            systemPrompt = snapshot.activeSystemPrompt
        }
    }

    func registerLifecycleObservers() {
#if canImport(UIKit)
        isApplicationActive = UIApplication.shared.applicationState == .active
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWillResignActive),
            name: UIApplication.willResignActiveNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDidEnterBackground),
            name: UIApplication.didEnterBackgroundNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWillEnterForeground),
            name: UIApplication.willEnterForegroundNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
#endif
    }

    @objc func handleWillResignActive() {
        isApplicationActive = false
    }

    @objc func handleDidEnterBackground() {
        isApplicationActive = false
    }

    @objc func handleWillEnterForeground() {
        isApplicationActive = false
    }

    @objc func handleDidBecomeActive() {
        isApplicationActive = true
        BackgroundGenerationKeepAliveManager.shared.refreshStatus()
        chatService.reloadLocalModelsAndProvidersIfNeeded()
        clearCurrentSessionReplyNotifications()
    }

    private func clearCurrentSessionReplyNotifications() {
        guard let sessionID = currentSession?.id else { return }
        Task {
            await AppLocalNotificationCenter.shared.removeChatReplyNotifications(sessionID: sessionID)
        }
    }

    func shouldPresentMemoryEmbeddingErrorAlert(message: String) -> Bool {
        guard !message.isEmpty else { return false }
        guard isApplicationActive else { return false }

        let now = Date()
        if showMemoryEmbeddingErrorAlert && memoryEmbeddingErrorMessage == message {
            return false
        }
        if lastMemoryEmbeddingErrorSignature == message,
           now.timeIntervalSince(lastMemoryEmbeddingErrorDate) < memoryEmbeddingErrorAlertCooldown {
            return false
        }

        lastMemoryEmbeddingErrorSignature = message
        lastMemoryEmbeddingErrorDate = now
        return true
    }

    func presentMemoryRetryStoppedNotice() {
        let message = NSLocalizedString(
            "记忆系统嵌入已停止自动重试，请前往“记忆设置”检查嵌入模型。",
            comment: "Non-modal notice shown when automatic memory embedding retry is stopped."
        )
        memoryRetryStoppedNoticeMessage = message

        memoryRetryStoppedNoticeTask?.cancel()
        memoryRetryStoppedNoticeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self else { return }
                self.memoryRetryStoppedNoticeMessage = nil
                self.memoryRetryStoppedNoticeTask = nil
            }
        }
    }

    func observeUserMessagePreviewCharacterLimit() {
        AppConfigStore.shared.$userMessagePreviewCharacterLimit
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                // 包含暂时离开历史窗口的缓存，返回聊天时不会继续显示旧阈值的预览。
                for state in self.messageStateByID.values where state.message.role == .user {
                    self.scheduleVisualMessagePreparationIfNeeded(for: state, source: state.message)
                }
                self.messageRenderingRefreshSubject.send(())
            }
            .store(in: &cancellables)
    }

    func observeSyncedBackgroundSettings() {
        let store = AppConfigStore.shared
        store.$backgroundCropConfigurations
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncCurrentBackgroundCrop(shouldRefresh: true)
            }
            .store(in: &cancellables)

        store.$currentBackgroundImage
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] next in
                guard let self, self.currentBackgroundImage != next else { return }
                self.currentBackgroundImage = next
            }
            .store(in: &cancellables)

        store.$enableBackground
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] next in
                guard let self, self.enableBackground != next else { return }
                self.enableBackground = next
            }
            .store(in: &cancellables)

        store.$backgroundBlur
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] next in
                guard let self, self.backgroundBlur != next else { return }
                self.backgroundBlur = next
            }
            .store(in: &cancellables)

        store.$backgroundOpacity
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] next in
                guard let self, self.backgroundOpacity != next else { return }
                self.backgroundOpacity = next
            }
            .store(in: &cancellables)

        store.$backgroundContentMode
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] next in
                guard let self, self.backgroundContentMode != next else { return }
                self.backgroundContentMode = next
            }
            .store(in: &cancellables)
    }

    func setupSubscriptions() {
        observeUserMessagePreviewCharacterLimit()
        observeSyncedBackgroundSettings()
        NotificationCenter.default.publisher(for: AppConfigStore.persistentStoreDidLoadNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.refreshAfterAppConfigPersistentStoreLoad()
            }
            .store(in: &cancellables)
        if AppConfigStore.shared.didLoadPersistentStore {
            refreshAfterAppConfigPersistentStoreLoad()
        }

        NotificationCenter.default.publisher(for: .snapshotRestoreDidFinish)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.reloadAfterSnapshotRestore()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: MessageRegexRuleStore.didChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.refreshVisualMessagesAfterRegexRulesChange()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: RoleplayStore.didChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in
                guard notification.userInfo?[RoleplayStore.changeKindUserInfoKey] as? String
                        == RoleplayStore.libraryChangeKind else { return }
                self?.refreshVisualMessagesAfterRegexRulesChange()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: RoleplayDisplayedMessageBridge.didChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in
                guard let self,
                      notification.userInfo?[RoleplayBridgeNotification.sessionIDKey] as? UUID == self.currentSession?.id else { return }
                self.refreshVisualMessagesAfterRegexRulesChange()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: RoleplayBridgeNotification.requestedAction)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in
                self?.handleRoleplayBridgeAction(notification)
            }
            .store(in: &cancellables)

        chatService.chatSessionsSubject
            .receive(on: DispatchQueue.main)
            .sink { [weak self] sessions in
                self?.applyChatSessions(sessions)
            }
            .store(in: &cancellables)

        chatService.sessionFoldersSubject
            .receive(on: DispatchQueue.main)
            .sink { [weak self] folders in
                self?.applySessionFolders(folders)
            }
            .store(in: &cancellables)

        chatService.sessionTagsSubject
            .receive(on: DispatchQueue.main)
            .sink { [weak self] tags in
                self?.applySessionTags(tags)
            }
            .store(in: &cancellables)

        chatService.currentSessionSubject
            .receive(on: DispatchQueue.main)
            .sink { [weak self] session in
                guard let self else { return }
                beginHistorySession(session?.id)
                currentSession = session
                refreshSessionScopedAppToolRequests()
                imageGenerationFeedback = .idle
                refreshCurrentSessionSendingState()
#if canImport(UIKit)
                if UIApplication.shared.applicationState == .active {
                    clearCurrentSessionReplyNotifications()
                }
#endif
            }
            .store(in: &cancellables)

        chatService.messagesForSessionSubject
            .map { [chatService] messages in
                (
                    sessionID: chatService.currentSessionSubject.value?.id,
                    messages: messages,
                    forceRendering: false
                )
            }
            .merge(with: messageRenderingRefreshSubject.map { [chatService] _ in
                (
                    sessionID: chatService.currentSessionSubject.value?.id,
                    messages: chatService.messagesForSessionSubject.value,
                    forceRendering: true
                )
            })
            .receive(on: messagePreparationQueue)
            .scan(Optional<ChatMessageListSnapshot>.none) { @Sendable previous, update in
                ChatMessageListSnapshot(
                    messages: update.messages, sessionID: update.sessionID, previous: previous,
                    renderConfiguration: .load(sessionID: update.sessionID), forceRendering: update.forceRendering,
                    previewCharacterLimit: ChatUserMessagePreview.configuredCharacterLimit,
                    visualRules: MessageRegexRuleStore.currentRules(),
                    mergeReasoningAndToolCalls: ChatMergedProcessSupport.isConfiguredEnabled
                )
            }
            .compactMap { @Sendable snapshot in snapshot }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] update in
                guard let self else { return }
                guard update.sessionID == chatService.currentSessionSubject.value?.id else { return }
                applyMessagesUpdate(update)
            }
            .store(in: &cancellables)

        chatService.providersSubject
            .receive(on: DispatchQueue.main)
            .sink { [weak self] providers in
                guard let self else { return }
                self.providers = providers
                self.applyConfiguredModels(chatService.configuredRunnableModels)
                self.applyActivatedModels(chatService.activatedRunnableModels)
                self.applyActivatedConversationModels(chatService.activatedConversationModels)
                self.applyActivatedChatModels(chatService.activatedChatModels)
                self.speechModels = chatService.activatedSpeechModels
                self.syncSpeechModelSelection()
                self.syncEmbeddingModelSelection()
                self.syncTitleGenerationModelSelection()
                self.syncDailyPulseModelSelection()
                self.syncConversationSummaryModelSelection()
                self.syncReasoningSummaryModelSelection()
                self.syncOCRModelSelection()
            }
            .store(in: &cancellables)

        AppConfigStore.shared.$mergeReasoningAndToolCalls
            .dropFirst()
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] value in
                guard let self, self.mergeReasoningAndToolCalls != value else { return }
                self.mergeReasoningAndToolCalls = value
            }
            .store(in: &cancellables)

        AppConfigStore.shared.$modelPickerFolderPathsByProvider
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.applyConfiguredModels(self.configuredModels)
            }
            .store(in: &cancellables)

        chatService.selectedModelSubject
            .receive(on: DispatchQueue.main)
            .sink { [weak self] model in
                guard let self else { return }
                selectedModel = model
            }
            .store(in: &cancellables)

        chatService.runningSessionIDsSubject
            .receive(on: DispatchQueue.main)
            .sink { [weak self] runningSessionIDs in
                guard let self else { return }
                self.runningSessionIDs = runningSessionIDs
                refreshCurrentSessionSendingState()
                flushPendingToolSupplementMessagesIfPossible()
                refreshBackgroundGenerationState()
                updateAutoReasoningPreviewState()
            }
            .store(in: &cancellables)

        chatService.conversationRuntimeStatesSubject
            .receive(on: DispatchQueue.main)
            .sink { [weak self] states in
                self?.conversationRuntimeStates = states
            }
            .store(in: &cancellables)

        chatService.sessionRequestStatusSubject
            .receive(on: DispatchQueue.main)
            .sink { [weak self] event in
                guard let self else { return }
                switch event.status {
                case .started:
                    prepareBackgroundReplyNotificationContext(for: event.sessionID, messages: event.messages)
                case .finished:
                    if event.shortcutManagesNotifications {
                        pendingReplyNotificationContextBySessionID.removeValue(forKey: event.sessionID)
                        break
                    }
                    if event.sessionID == currentSession?.id {
                        notifyIfAssistantReplyFinishedInBackground(for: event.sessionID, messages: event.messages)
                        if !event.shortcutControlsSpeech { autoPlayLatestAssistantMessageIfNeeded() }
                    } else {
                        notifyIfAssistantReplyFinishedFromOffscreenSession(event.sessionID, messages: event.messages)
                    }
                case .error, .cancelled:
                    pendingReplyNotificationContextBySessionID.removeValue(forKey: event.sessionID)
                @unknown default:
                    pendingReplyNotificationContextBySessionID.removeValue(forKey: event.sessionID)
                }
                refreshBackgroundGenerationState()
            }
            .store(in: &cancellables)

        chatService.imageGenerationStatusSubject
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                self?.applyImageGenerationStatus(status)
            }
            .store(in: &cancellables)

        MemoryManager.shared.memoriesPublisher
            .receive(on: DispatchQueue.main)
            .assign(to: \.memories, on: self)
            .store(in: &cancellables)

        MemoryManager.shared.dimensionMismatchPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] (queryDim, indexDim) in
                self?.dimensionMismatchMessage = String(
                    format: NSLocalizedString("嵌入维度不匹配！\n查询维度: %d\n索引维度: %d\n\n请前往记忆库管理页面，点击“重新生成全部嵌入”按钮。", comment: ""),
                    queryDim,
                    indexDim
                )
                self?.showDimensionMismatchAlert = true
            }
            .store(in: &cancellables)

        MemoryManager.shared.embeddingProgressPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] progress in
                self?.memoryEmbeddingProgress = progress
            }
            .store(in: &cancellables)

        MemoryManager.shared.embeddingErrorPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] error in
                guard let self else { return }
                let message = String(
                    format: NSLocalizedString(
                        "记忆已保存，但向量嵌入失败：%@",
                        comment: "Message shown when memory text is stored but embedding generation failed."
                    ),
                    error.localizedDescription
                )
                self.presentMemoryRetryStoppedNotice()
                guard self.shouldPresentMemoryEmbeddingErrorAlert(message: message) else { return }
                self.memoryEmbeddingErrorMessage = message
                self.showMemoryEmbeddingErrorAlert = true
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .syncBackgroundsUpdated)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.refreshBackgroundImages()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .globalSystemPromptStoreDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.reloadGlobalSystemPromptEntries()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .appToolFillUserInputRequested)
            .sink { [weak self] notification in
                guard let self,
                      let request = AppToolInputDraftRequest.decode(from: notification.userInfo),
                      let receipt = AppToolUIRequestDeliveryReceipt.decode(from: notification.userInfo) else { return }
                receiveToolInputDraftRequest(request, receipt: receipt)
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .appToolAskUserInputRequested)
            .sink { [weak self] notification in
                guard let self,
                      let request = AppToolAskUserInputRequest.decode(from: notification.userInfo),
                      let receipt = AppToolUIRequestDeliveryReceipt.decode(from: notification.userInfo) else { return }
                receiveAskUserInputRequest(request, receipt: receipt)
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .conversationMemoryDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.reloadConversationMemoryState()
            }
            .store(in: &cancellables)

        CloudSyncManager.shared.$isReplacingWithCloudData
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        syncSpeechModelSelection()
        syncEmbeddingModelSelection()
        syncTitleGenerationModelSelection()
        syncDailyPulseModelSelection()
        syncConversationSummaryModelSelection()
        syncReasoningSummaryModelSelection()
        syncOCRModelSelection()
        reloadConversationMemoryState()
    }

    private func handleRoleplayBridgeAction(_ notification: Notification) {
        guard let sessionID = notification.userInfo?[RoleplayBridgeNotification.sessionIDKey] as? UUID,
              sessionID == currentSession?.id,
              let action = notification.userInfo?[RoleplayBridgeNotification.actionKey] as? String else { return }
        let text = notification.userInfo?[RoleplayBridgeNotification.textKey] as? String ?? ""
        switch action {
        case "set_input":
            userInput = text
        case "send_message":
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            userInput = text
            sendMessage()
        case "generate":
            if let latestAssistant = allMessagesForSession.last(where: { $0.role == .assistant }) {
                retryMessage(latestAssistant)
            }
        default:
            return
        }
    }

    func applyChatSessions(_ sessions: [ChatSession]) {
        guard chatSessions != sessions else { return }
        chatSessions = sessions
        chatSessionListVersion &+= 1
    }

    func applySessionFolders(_ folders: [SessionFolder]) {
        guard sessionFolders != folders else { return }
        sessionFolders = folders
        sessionFolderListVersion &+= 1
    }

    func applySessionTags(_ tags: [SessionTag]) {
        guard sessionTags != tags else { return }
        sessionTags = tags
        chatSessionListVersion &+= 1
    }

    func applyActivatedModels(_ models: [RunnableModel]) {
        let ids = models.map(\.id)
        let identityChanged = activatedModelIDs != ids
        activatedModels = models
        if identityChanged {
            activatedModelIDs = ids
            activatedModelListVersion &+= 1
        }
    }

    func applyConfiguredModels(_ models: [RunnableModel]) {
        configuredModels = models
        let groups = RunnableModelGrouping.groups(models: models, providerOrder: providers)
        configuredModelsByProviderID = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0.models) })
        configuredModelsByID = Dictionary(uniqueKeysWithValues: models.map { ($0.id, $0) })
        configuredModelOrganizationsByProviderID = Dictionary(
            uniqueKeysWithValues: groups.map {
                (
                    $0.id,
                    RunnableModelPickerOrganization(
                        models: $0.models,
                        groupPaths: AppConfigStore.shared.modelPickerFolderPaths(for: $0.id),
                        itemOrderIDs: AppConfigStore.shared.modelPickerItemOrderIDs(for: $0.id)
                    )
                )
            }
        )
    }

    func applyActivatedConversationModels(_ models: [RunnableModel]) {
        activatedConversationModels = models
        let groups = RunnableModelGrouping.groups(models: models, providerOrder: providers)
        activatedConversationModelGroups = groups
        activatedConversationModelsByProviderID = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0.models) })
        activatedConversationModelLayoutsByProviderID = Dictionary(
            uniqueKeysWithValues: groups.map { ($0.id, $0.pickerLayout) }
        )
    }

    func applyActivatedChatModels(_ models: [RunnableModel]) {
        activatedChatModels = models
    }

    func rotateBackgroundImageIfNeeded() {
        refreshBackgroundImages()
        guard AppConfigStore.shared.didLoadPersistentStore else { return }
        guard enableAutoRotateBackground, !backgroundImages.isEmpty else { return }
        let available = backgroundImages.filter { $0 != currentBackgroundImage }
        currentBackgroundImage = available.randomElement() ?? backgroundImages.randomElement() ?? ""
    }

    func refreshBackgroundImages() {
        let images = ConfigLoader.loadBackgroundImages()
        backgroundImages = images
        guard AppConfigStore.shared.didLoadPersistentStore else {
            refreshBlurredBackgroundImage()
            return
        }
        if !images.contains(currentBackgroundImage) {
            currentBackgroundImage = images.first ?? ""
        }
        refreshBlurredBackgroundImage()
    }
}
