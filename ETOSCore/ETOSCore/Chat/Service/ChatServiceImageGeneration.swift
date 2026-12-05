// ============================================================================
// ChatServiceImageGeneration.swift
// ============================================================================
// ETOS LLM Studio
//
// 负责 ChatService 的图片生成入口、图片结果解析与生成后消息落盘。
// ============================================================================

import Foundation
import Combine
import os.log

extension ChatService {
    public func generateImageAndProcessMessage(
        prompt: String,
        imageAttachments: [ImageAttachment] = [],
        runnableModel: RunnableModel? = nil,
        runtimeOverrideParameters: [String: JSONValue] = [:],
        targetSessionID: UUID? = nil,
        shortcutReadAloud: Bool? = nil,
        shortcutSubmission: ShortcutChatSubmission? = nil,
        onMessagesPrepared: ChatSendPresentationHandler? = nil
    ) async {
        guard CloudOverwriteAccess.shared.admitMutation() else { return }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        let currentSessionSnapshot = currentSessionSubject.value
        let resolvedSessionID = targetSessionID ?? currentSessionSnapshot?.id
        guard let resolvedSessionID,
              var currentSession = currentSessionSnapshot?.id == resolvedSessionID
                ? currentSessionSnapshot
                : conversationSession(withID: resolvedSessionID) else {
            let reason = NSLocalizedString("错误: 没有当前会话。", comment: "No current session error")
            addErrorMessage(reason, sessionID: resolvedSessionID)
            requestStatusSubject.send(.error)
            imageGenerationStatusSubject.send(
                .failed(
                    sessionID: resolvedSessionID,
                    loadingMessageID: nil,
                    prompt: prompt.trimmingCharacters(in: .whitespacesAndNewlines),
                    reason: reason,
                    finishedAt: Date()
                )
            )
            return
        }

        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrompt.isEmpty else {
            let reason = NSLocalizedString("错误: 生图提示词不能为空。", comment: "Image generation prompt empty")
            addErrorMessage(reason, sessionID: currentSession.id)
            requestStatusSubject.send(.error)
            imageGenerationStatusSubject.send(
                .failed(
                    sessionID: currentSession.id,
                    loadingMessageID: nil,
                    prompt: trimmedPrompt,
                    reason: reason,
                    finishedAt: Date()
                )
            )
            return
        }

        guard let runnableModel = runnableModel ?? selectedModelSubject.value else {
            let reason = NSLocalizedString("错误: 没有选中的可用模型。请在设置中激活一个模型。", comment: "No active model error")
            addErrorMessage(reason, sessionID: currentSession.id)
            requestStatusSubject.send(.error)
            imageGenerationStatusSubject.send(
                .failed(
                    sessionID: currentSession.id,
                    loadingMessageID: nil,
                    prompt: trimmedPrompt,
                    reason: reason,
                    finishedAt: Date()
                )
            )
            return
        }

        guard let adapter = adapters[runnableModel.effectiveAPIFormat] else {
            let reason = String(
                format: NSLocalizedString("错误: 找不到适用于 '%@' 格式的 API 适配器。", comment: "Missing API adapter error"),
                runnableModel.effectiveAPIFormat
            )
            addErrorMessage(reason, sessionID: currentSession.id)
            requestStatusSubject.send(.error)
            imageGenerationStatusSubject.send(
                .failed(
                    sessionID: currentSession.id,
                    loadingMessageID: nil,
                    prompt: trimmedPrompt,
                    reason: reason,
                    finishedAt: Date()
                )
            )
            return
        }

        guard runnableModel.model.usesDedicatedImageGenerationEndpoint else {
            let reason = NSLocalizedString("当前模型不可用于独立生图，请在模型设置中将模型类型设为图像。", comment: "模型不是图像类型提示")
            addErrorMessage(reason, sessionID: currentSession.id)
            requestStatusSubject.send(.error)
            imageGenerationStatusSubject.send(
                .failed(
                    sessionID: currentSession.id,
                    loadingMessageID: nil,
                    prompt: trimmedPrompt,
                    reason: reason,
                    finishedAt: Date()
                )
            )
            return
        }

        let existingMessages = messagesSnapshot(for: currentSession.id)
        let effectiveReferenceImages: [ImageAttachment]
        if imageAttachments.isEmpty, runnableModel.model.supportsVisionInput {
            effectiveReferenceImages = latestAssistantImageReference(in: existingMessages).map { [$0] } ?? []
        } else {
            effectiveReferenceImages = imageAttachments
        }
        let reusedAssistantImage = imageAttachments.isEmpty && !effectiveReferenceImages.isEmpty

        logger.info(
            "开始生图流程: session=\(currentSession.id.uuidString), provider=\(runnableModel.provider.name), model=\(runnableModel.model.displayName), promptLength=\(trimmedPrompt.count), explicitReferenceCount=\(imageAttachments.count), effectiveReferenceCount=\(effectiveReferenceImages.count), reusedAssistantImage=\(reusedAssistantImage), runtimeOverrideCount=\(runtimeOverrideParameters.count)"
        )

        var savedImages: [(fileName: String, source: ChatSendPresentationSource)] = []
        for imageAttachment in imageAttachments {
            var targetName = imageAttachment.fileName
            if targetName.isEmpty {
                targetName = "\(UUID().uuidString).jpg"
            }
            if Persistence.imageFileExists(fileName: targetName) {
                let ext = (targetName as NSString).pathExtension
                let stem = (targetName as NSString).deletingPathExtension
                let suffix = UUID().uuidString.prefix(8)
                targetName = ext.isEmpty ? "\(stem)_\(suffix)" : "\(stem)_\(suffix).\(ext)"
            }
            if Persistence.saveImage(imageAttachment.data, fileName: targetName) != nil {
                savedImages.append((fileName: targetName, source: .image(imageAttachment.id)))
                logger.info("生图参考图已保存: \(targetName)")
            } else {
                logger.error("生图参考图保存失败: \(targetName)")
            }
        }

        let requestedAt = Date()
        var userMessages = savedImages.map { savedImage in
            ChatMessage(
                role: .user,
                content: NSLocalizedString("[图片]", comment: "Image message placeholder"),
                requestedAt: requestedAt,
                imageFileNames: [savedImage.fileName]
            )
        }
        var userMessage = ChatMessage(
            role: .user,
            content: trimmedPrompt,
            requestedAt: requestedAt
        )
        let responseAttempt = ResponseAttemptMetadata(
            groupID: userMessage.id,
            attemptID: UUID(),
            attemptIndex: 0
        )
        userMessage.selectedResponseAttemptID = responseAttempt.attemptID
        userMessages.append(userMessage)
        if let onMessagesPrepared {
            var messageIDsBySource: [ChatSendPresentationSource: UUID] = [.text: userMessage.id]
            for (savedImage, message) in zip(savedImages, userMessages) {
                messageIDsBySource[savedImage.source] = message.id
            }
            await onMessagesPrepared(ChatSendPresentation(
                sessionID: currentSession.id,
                messageIDsBySource: messageIDsBySource,
                responseGroupID: userMessage.id
            ))
        }
        let loadingMessage = ChatMessage(
            id: shortcutSubmission?.id ?? UUID(),
            role: .assistant,
            content: "",
            requestedAt: requestedAt,
            responseGroupID: responseAttempt.groupID,
            responseAttemptID: responseAttempt.attemptID,
            responseAttemptIndex: responseAttempt.attemptIndex,
            selectedResponseAttemptID: responseAttempt.attemptID
        )

        do {
            for message in userMessages {
                _ = try await appendConversationMessage(message, to: currentSession.id)
            }
            _ = try await appendConversationMessage(loadingMessage, to: currentSession.id)
        } catch {
            addErrorMessage(
                NSLocalizedString("错误: 无法保存会话消息。", comment: "Unable to persist conversation messages"),
                sessionID: currentSession.id
            )
            requestStatusSubject.send(.error)
            return
        }
        let messages = messagesSnapshot(for: currentSession.id)
        await shortcutSubmission?.accepted(currentSession)
        scheduleUserMessageAchievementDetectionIfNeeded(
            content: trimmedPrompt,
            userMessageCount: messages.filter { $0.role == .user }.count,
            sentAt: userMessage.requestedAt ?? Date(),
            previousAssistantReply: latestAssistantReply(in: currentSession.id)
        )
        logger.info("生图占位消息已创建: loadingMessageID=\(loadingMessage.id.uuidString)")

        if currentSession.isTemporary && !isTemporaryChatEnabled(for: currentSession.id) {
            currentSession.name = String(trimmedPrompt.prefix(20))
            currentSession.isTemporary = false
            if currentSessionSubject.value?.id == currentSession.id {
                currentSessionSubject.send(currentSession)
            }
            var updatedSessions = chatSessionsSubject.value
            if let index = updatedSessions.firstIndex(where: { $0.id == currentSession.id }) {
                updatedSessions[index] = currentSession
            }
            chatSessionsSubject.send(updatedSessions)
            Persistence.saveChatSessions(updatedSessions, removingUnlisted: false)
            logger.info("生图请求已跳过自动标题生成: session=\(currentSession.id.uuidString)")
        } else if !currentSession.isTemporary {
            await promoteSessionToTopIfNeeded(sessionID: currentSession.id)
        } else if currentSession.name == NSLocalizedString("新的对话", comment: "Default new chat session name") {
            currentSession.name = String(trimmedPrompt.prefix(20))
            if currentSessionSubject.value?.id == currentSession.id {
                currentSessionSubject.send(currentSession)
            }
            var updatedSessions = chatSessionsSubject.value
            if let index = updatedSessions.firstIndex(where: { $0.id == currentSession.id }) {
                updatedSessions[index] = currentSession
                chatSessionsSubject.send(updatedSessions)
            }
        }

        let requestToken = UUID()
        guard setRequestContext(
            RequestExecutionContext(
                token: requestToken,
                task: nil,
                loadingMessageID: loadingMessage.id,
                imageGenerationContext: ImageGenerationContext(
                    sessionID: currentSession.id,
                    loadingMessageID: loadingMessage.id,
                    prompt: trimmedPrompt
                ),
                shortcutReadAloud: shortcutReadAloud,
                shortcutManagesNotifications: shortcutSubmission != nil,
                shortcutInvocation: shortcutReadAloud == true ? ShortcutReplySpeech.invocation : nil
            ),
            for: currentSession.id
        ) else {
            await removeMessage(withID: loadingMessage.id, in: currentSession.id)
            return
        }

        emitSessionRequestStatus(.started, sessionID: currentSession.id)
        imageGenerationStatusSubject.send(
            .started(
                sessionID: currentSession.id,
                loadingMessageID: loadingMessage.id,
                prompt: trimmedPrompt,
                startedAt: Date(),
                referenceCount: effectiveReferenceImages.count
            )
        )
        logger.info("生图请求即将发送: session=\(currentSession.id.uuidString)")

        let requestTask = Task<Void, Error> { [weak self] in
            guard let self else { return }
            var effectiveModel = runnableModel.model
            if !runtimeOverrideParameters.isEmpty {
                effectiveModel.overrideParameters = effectiveModel.overrideParameters.merging(runtimeOverrideParameters) { _, runtime in
                    runtime
                }
            }
            let effectiveRunnableModel = RunnableModel(provider: runnableModel.provider, model: effectiveModel)
            let modelReference = MessageModelReference(
                providerID: effectiveRunnableModel.provider.id,
                providerName: effectiveRunnableModel.provider.name,
                modelUUID: effectiveRunnableModel.model.id,
                modelName: effectiveRunnableModel.model.modelName,
                modelDisplayName: effectiveRunnableModel.model.displayName
            )
            let requestLogContext = RequestLogContext(
                requestID: UUID(),
                sessionID: currentSession.id,
                providerID: effectiveRunnableModel.provider.id,
                providerName: effectiveRunnableModel.provider.name,
                modelID: effectiveRunnableModel.model.modelName,
                requestSource: .imageGeneration,
                isStreaming: false,
                requestedAt: Date(),
                modelReference: modelReference,
                modelPricing: effectiveRunnableModel.model.pricing
            )
            await self.executeImageGenerationRequest(
                adapter: adapter,
                runnableModel: effectiveRunnableModel,
                prompt: trimmedPrompt,
                referenceImages: effectiveReferenceImages,
                loadingMessageID: loadingMessage.id,
                currentSessionID: currentSession.id,
                requestLogContext: requestLogContext
            )
        }
        updateRequestTask(requestTask, for: currentSession.id, token: requestToken)

        defer {
            clearRequestContextIfNeeded(for: currentSession.id, token: requestToken)
        }

        do {
            try await requestTask.value
        } catch is CancellationError {
            logger.info("生图请求已被用户取消。")
        } catch {
            if isCancellationError(error) {
                logger.info("生图请求已被用户取消 (URLError)。")
            } else {
                logger.error("生图请求执行过程中出现未预期错误: \(error.localizedDescription)")
            }
        }
    }

    func shouldRouteMessageToImageGeneration(using runnableModel: RunnableModel) -> Bool {
        runnableModel.model.usesDedicatedImageGenerationEndpoint
    }

    /// 传统 Images API 没有会话字段；未显式附图时复用当前可见分支最近一张助手图片，
    /// 让下一条用户指令自然切换为 edits 请求。
    func latestAssistantImageReference(in messages: [ChatMessage]) -> ImageAttachment? {
        let visibleMessages = ChatResponseAttemptSupport.visibleMessages(from: messages)
        for message in visibleMessages.reversed() where message.role == .assistant {
            for fileName in message.modelVisibleImageFileNames.reversed() {
                if let attachment = loadImageAttachmentFromStorage(fileName: fileName) {
                    logger.info("连续改图复用最近助手图片: \(fileName)")
                    return attachment
                }
            }
        }
        return nil
    }

    func executeImageGenerationRequest(
        adapter: APIAdapter,
        runnableModel: RunnableModel,
        prompt: String,
        referenceImages: [ImageAttachment],
        loadingMessageID: UUID,
        currentSessionID: UUID,
        requestLogContext: RequestLogContext
    ) async {
        logger.info(
            "构建生图请求: session=\(currentSessionID.uuidString), model=\(runnableModel.model.modelName), referenceCount=\(referenceImages.count)"
        )
        await prepareThinkingSweepAppearance(
            for: runnableModel, messageID: loadingMessageID, sessionID: currentSessionID
        )
        if let configurationError = providerConfigurationValidationErrorMessage(
            for: runnableModel.provider,
            action: NSLocalizedString("发送生图请求", comment: "Send image generation request action")
        ) {
            persistRequestLog(
                context: requestLogContext,
                status: .failed,
                tokenUsage: nil,
                finishedAt: Date(),
                errorKind: "invalid_provider_configuration"
            )
            addErrorMessage(configurationError, sessionID: currentSessionID)
            emitSessionRequestStatus(.error, sessionID: currentSessionID)
            imageGenerationStatusSubject.send(
                .failed(
                    sessionID: currentSessionID,
                    loadingMessageID: loadingMessageID,
                    prompt: prompt,
                    reason: configurationError,
                    finishedAt: Date()
                )
            )
            return
        }

        guard let request = adapter.buildImageGenerationRequest(
            for: runnableModel,
            prompt: prompt,
            referenceImages: referenceImages
        ) else {
            logger.error("生图请求构建失败: session=\(currentSessionID.uuidString)")
            let reason = NSLocalizedString("错误: 无法构建生图请求。", comment: "Failed to build image generation request")
            persistRequestLog(
                context: requestLogContext,
                status: .failed,
                tokenUsage: nil,
                finishedAt: Date(),
                errorKind: "build_request_failed"
            )
            addErrorMessage(reason, sessionID: currentSessionID)
            emitSessionRequestStatus(.error, sessionID: currentSessionID)
            imageGenerationStatusSubject.send(
                .failed(
                    sessionID: currentSessionID,
                    loadingMessageID: loadingMessageID,
                    prompt: prompt,
                    reason: reason,
                    finishedAt: Date()
                )
            )
            return
        }

        logger.info("生图请求构建成功: method=\(request.httpMethod ?? "POST"), url=\(request.url?.absoluteString ?? "unknown")")
        RequestTransactionLogRegistry.bindRequest(
            request,
            requestID: requestLogContext.requestID,
            requestedAt: requestLogContext.requestedAt,
            providerName: requestLogContext.providerName,
            modelID: requestLogContext.modelID,
            isStreaming: requestLogContext.isStreaming
        )

        do {
            logger.info("生图请求发送中: session=\(currentSessionID.uuidString)")
            let data = try await fetchData(for: request, provider: runnableModel.provider)
            logResponseBodySnapshot(
                context: requestLogContext,
                request: request,
                bodyData: data
            )
            logger.info("生图响应已返回: session=\(currentSessionID.uuidString), bytes=\(data.count)")
            let imageResults = try adapter.parseImageGenerationResponse(data: data)
            logger.info("生图响应解析完成: session=\(currentSessionID.uuidString), results=\(imageResults.count)")

            var generatedImageFileNames: [String] = []
            var revisedPrompts: [String] = []

            for (index, result) in imageResults.enumerated() {
                if let revised = result.revisedPrompt?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !revised.isEmpty {
                    revisedPrompts.append(revised)
                    logger.info("生图结果[\(index)] 包含 revised prompt: length=\(revised.count)")
                }

                guard let payload = try await resolveGeneratedImagePayload(from: result, provider: runnableModel.provider) else {
                    logger.warning("生图结果[\(index)] 未解析到有效图片数据，已跳过。")
                    continue
                }

                logger.info("生图结果[\(index)] 图片负载就绪: mime=\(payload.mimeType), bytes=\(payload.data.count)")

                let ext = imageFileExtension(for: payload.mimeType)
                let fileName = "\(UUID().uuidString).\(ext)"
                if Persistence.saveImage(payload.data, fileName: fileName) != nil {
                    generatedImageFileNames.append(fileName)
                    logger.info("生图结果[\(index)] 已保存图片: \(fileName)")
                } else {
                    logger.error("生图结果[\(index)] 保存图片失败: \(fileName)")
                }
            }

            guard !generatedImageFileNames.isEmpty else {
                logger.error("生图响应中没有可保存图片: session=\(currentSessionID.uuidString)")
                let reason = NSLocalizedString("生图响应中没有可保存的图片。", comment: "No generated image could be saved")
                persistRequestLog(
                    context: requestLogContext,
                    status: .failed,
                    tokenUsage: nil,
                    finishedAt: Date(),
                    errorKind: "image_generation_no_image"
                )
                addErrorMessage(reason, sessionID: currentSessionID)
                emitSessionRequestStatus(.error, sessionID: currentSessionID)
                imageGenerationStatusSubject.send(
                    .failed(
                        sessionID: currentSessionID,
                        loadingMessageID: loadingMessageID,
                        prompt: prompt,
                        reason: reason,
                        finishedAt: Date()
                    )
                )
                return
            }

            let revisedPrompt = revisedPrompts.first(where: { !$0.isEmpty })
            let content = revisedPrompt ?? NSLocalizedString("[图片]", comment: "Image message placeholder")

            if let loadingMessage = messagesSnapshot(for: currentSessionID).first(where: { $0.id == loadingMessageID }) {
                let completedMessage = ChatMessage(
                    id: loadingMessage.id,
                    role: .assistant,
                    content: content,
                    requestedAt: loadingMessage.requestedAt,
                    providerResponseMetadata: loadingMessage.providerResponseMetadata,
                    imageFileNames: generatedImageFileNames,
                    responseGroupID: loadingMessage.responseGroupID,
                    responseAttemptID: loadingMessage.responseAttemptID,
                    responseAttemptIndex: loadingMessage.responseAttemptIndex,
                    selectedResponseAttemptID: loadingMessage.selectedResponseAttemptID
                )
                let atomizedMessages = ChatMessageAtomicContentSupport.atomized(completedMessage)
                var updatedMessages = messagesSnapshot(for: currentSessionID)
                if let loadingIndex = updatedMessages.firstIndex(where: { $0.id == loadingMessageID }) {
                    updatedMessages.replaceSubrange(loadingIndex...loadingIndex, with: atomizedMessages)
                    persistAndPublishMessages(updatedMessages, for: currentSessionID)
                    await readShortcutResponseIfNeeded(completedMessage, messageID: loadingMessageID, sessionID: currentSessionID)
                    logger.info(
                        "生图消息已落盘: session=\(currentSessionID.uuidString), loadingMessageID=\(loadingMessageID.uuidString), imageCount=\(generatedImageFileNames.count)"
                    )
                }
            } else {
                logger.warning("未找到生图占位消息，无法替换: loadingMessageID=\(loadingMessageID.uuidString)")
            }

            emitSessionRequestStatus(.finished, sessionID: currentSessionID)
            persistRequestLog(
                context: requestLogContext,
                status: .success,
                tokenUsage: nil,
                finishedAt: Date()
            )
            imageGenerationStatusSubject.send(
                .succeeded(
                    sessionID: currentSessionID,
                    loadingMessageID: loadingMessageID,
                    prompt: prompt,
                    imageFileNames: generatedImageFileNames,
                    finishedAt: Date()
                )
            )
            logger.info("生图流程完成: session=\(currentSessionID.uuidString), imageCount=\(generatedImageFileNames.count)")
        } catch is CancellationError {
            logger.info("生图请求在处理中被取消。")
            persistRequestLog(
                context: requestLogContext,
                status: .cancelled,
                tokenUsage: nil,
                finishedAt: Date(),
                errorKind: "cancelled"
            )
        } catch NetworkError.badStatusCode(let code, let bodyData) {
            let snippet = responseBodySnippet(from: bodyData, provider: runnableModel.provider)
            logger.error("生图请求失败(HTTP \(code)): \(snippet)")
            logResponseBodySnapshot(
                context: requestLogContext,
                request: request,
                bodyData: bodyData,
                httpStatusCode: code
            )
            persistRequestLog(
                context: requestLogContext,
                status: .failed,
                tokenUsage: nil,
                finishedAt: Date(),
                httpStatusCode: code,
                errorKind: "bad_status_code"
            )
            addErrorMessage(snippet, sessionID: currentSessionID, httpStatusCode: code)
            emitSessionRequestStatus(.error, sessionID: currentSessionID)
            imageGenerationStatusSubject.send(
                .failed(
                    sessionID: currentSessionID,
                    loadingMessageID: loadingMessageID,
                    prompt: prompt,
                    reason: snippet,
                    finishedAt: Date()
                )
            )
        } catch {
            if isCancellationError(error) {
                logger.info("生图请求在处理中被取消 (URLError)。")
                persistRequestLog(
                    context: requestLogContext,
                    status: .cancelled,
                    tokenUsage: nil,
                    finishedAt: Date(),
                    errorKind: "cancelled"
                )
            } else {
                logger.error("生图请求失败: \(error.localizedDescription)")
                let reason = String(
                    format: NSLocalizedString("生图请求失败: %@", comment: "Image generation request failed with reason"),
                    error.localizedDescription
                )
                persistRequestLog(
                    context: requestLogContext,
                    status: .failed,
                    tokenUsage: nil,
                    finishedAt: Date(),
                    errorKind: "request_failed"
                )
                addErrorMessage(reason, sessionID: currentSessionID)
                emitSessionRequestStatus(.error, sessionID: currentSessionID)
                imageGenerationStatusSubject.send(
                    .failed(
                        sessionID: currentSessionID,
                        loadingMessageID: loadingMessageID,
                        prompt: prompt,
                        reason: reason,
                        finishedAt: Date()
                    )
                )
            }
        }
    }

    private func resolveGeneratedImagePayload(
        from result: GeneratedImageResult,
        provider: Provider
    ) async throws -> (data: Data, mimeType: String)? {
        if let imageData = result.data, !imageData.isEmpty {
            let mimeType = (result.mimeType?.isEmpty == false ? result.mimeType! : detectImageMimeType(from: imageData))
            logger.info("生图结果使用内联图片数据: mime=\(mimeType), bytes=\(imageData.count)")
            return (imageData, mimeType)
        }

        guard let remoteURL = result.remoteURL else { return nil }
        logger.info("生图结果改为下载远端图片: \(remoteURL.absoluteString)")

        var request = URLRequest(url: remoteURL)
        request.httpMethod = "GET"
        let (data, response) = try await requestData(for: request, provider: provider)
        if let httpResponse = response as? HTTPURLResponse, !(200...299).contains(httpResponse.statusCode) {
            logger.error("下载生图结果失败: status=\(httpResponse.statusCode), url=\(remoteURL.absoluteString)")
            throw NetworkError.badStatusCode(code: httpResponse.statusCode, responseBody: data.isEmpty ? nil : data)
        }
        guard !data.isEmpty else {
            logger.warning("下载生图结果返回空数据: \(remoteURL.absoluteString)")
            return nil
        }
        let mimeType = result.mimeType ?? response.mimeType ?? detectImageMimeType(from: data)
        logger.info("下载生图结果成功: mime=\(mimeType), bytes=\(data.count)")
        return (data, mimeType)
    }
}
