import Combine
import Foundation
import os.log

extension ChatService {
    func preprocessVideoAttachments(
        messages: [ChatMessage],
        imageAttachments: [UUID: [ImageAttachment]],
        fileAttachments: [UUID: [FileAttachment]],
        targetModel: RunnableModel,
        sessionID: UUID
    ) async -> VideoAttachmentPreprocessingResult {
        guard !fileAttachments.isEmpty else {
            return VideoAttachmentPreprocessingResult(
                messages: messages,
                imageAttachments: imageAttachments,
                nativeVideoAttachments: [:],
                documentAttachments: [:],
                errorMessage: nil
            )
        }

        var videoAttachments: [UUID: [FileAttachment]] = [:]
        var documentAttachments: [UUID: [FileAttachment]] = [:]
        for (messageID, attachments) in fileAttachments {
            for attachment in attachments {
                if VideoAttachmentSupport.isVideo(attachment) {
                    videoAttachments[messageID, default: []].append(attachment)
                } else {
                    documentAttachments[messageID, default: []].append(attachment)
                }
            }
        }

        guard !videoAttachments.isEmpty else {
            return VideoAttachmentPreprocessingResult(
                messages: messages,
                imageAttachments: imageAttachments,
                nativeVideoAttachments: [:],
                documentAttachments: documentAttachments,
                errorMessage: nil
            )
        }

        let usesNativeVideo = VideoAttachmentSupport.usesNativeInput(for: targetModel)
        if usesNativeVideo {
            logger.info("当前 Gemini 模型已启用视频输入，将发送原始视频附件。")
            return VideoAttachmentPreprocessingResult(
                messages: messages,
                imageAttachments: imageAttachments,
                nativeVideoAttachments: videoAttachments,
                documentAttachments: documentAttachments,
                errorMessage: nil
            )
        }

        let usesVideoAnalysis = await MainActor.run {
            AppConfigStore.shared.enableVideoAnalysisForNonNativeModels
        }
        if usesVideoAnalysis {
            guard let analysisModel = resolveSelectedVideoAnalysisModel() else {
                return VideoAttachmentPreprocessingResult(
                    messages: messages,
                    imageAttachments: imageAttachments,
                    nativeVideoAttachments: [:],
                    documentAttachments: documentAttachments,
                    errorMessage: VideoAnalysisError.modelNotConfigured.localizedDescription
                )
            }

            var updatedMessages = messages
            let orderedMessageIDs = updatedMessages.map(\.id)
            let sortedPairs = videoAttachments.sorted { lhs, rhs in
                let lhsIndex = orderedMessageIDs.firstIndex(of: lhs.key) ?? Int.max
                let rhsIndex = orderedMessageIDs.firstIndex(of: rhs.key) ?? Int.max
                return lhsIndex < rhsIndex
            }

            for (messageID, attachments) in sortedPairs {
                guard let messageIndex = updatedMessages.firstIndex(where: { $0.id == messageID }) else {
                    continue
                }
                var analysisResults: [VideoAnalysisResult] = []
                for attachment in attachments {
                    do {
                        let result: VideoAnalysisResult
                        if let cached = updatedMessages[messageIndex].videoAnalysisResult(
                            for: attachment.fileName
                        ) {
                            result = cached
                            logger.info("复用已保存的视频解析结果: \(attachment.fileName)")
                        } else {
                            result = try await analyzeVideoAttachment(
                                attachment,
                                using: analysisModel,
                                sessionID: sessionID
                            )
                            updatedMessages[messageIndex].replaceVideoAnalysisResult(result)
                            await persistVideoAnalysisResult(
                                result,
                                messageID: messageID,
                                sessionID: sessionID
                            )
                        }
                        analysisResults.append(result)
                    } catch {
                        let errorMessage = String(
                            format: NSLocalizedString("视频“%@”解析失败：%@", comment: "Video analysis failed"),
                            attachment.fileName,
                            error.localizedDescription
                        )
                        return VideoAttachmentPreprocessingResult(
                            messages: messages,
                            imageAttachments: imageAttachments,
                            nativeVideoAttachments: [:],
                            documentAttachments: documentAttachments,
                            errorMessage: errorMessage
                        )
                    }
                }

                guard !analysisResults.isEmpty else { continue }
                let appendix = makeVideoAnalysisAppendixText(analysisResults)
                if updatedMessages[messageIndex].content
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .isEmpty {
                    updatedMessages[messageIndex].content = appendix
                } else {
                    updatedMessages[messageIndex].content += "\n\n\(appendix)"
                }
            }

            logger.info("非原生视频已转换为持久化的视频解析上下文。")
            return VideoAttachmentPreprocessingResult(
                messages: updatedMessages,
                imageAttachments: imageAttachments,
                nativeVideoAttachments: [:],
                documentAttachments: documentAttachments,
                errorMessage: nil
            )
        }

        let configuration = await MainActor.run {
            let appConfig = AppConfigStore.shared
            return VideoFrameExtractionConfiguration(
                mode: VideoFrameExtractionMode.normalized(appConfig.videoFrameExtractionMode),
                fixedFPS: appConfig.videoFrameExtractionFPS,
                maximumFrameCount: appConfig.videoFrameMaximumCount
            )
        }
        let extractor = VideoFrameExtractor()
        var updatedMessages = messages
        var updatedImageAttachments = imageAttachments
        let orderedMessageIDs = updatedMessages.map(\.id)
        let sortedPairs = videoAttachments.sorted { lhs, rhs in
            let lhsIndex = orderedMessageIDs.firstIndex(of: lhs.key) ?? Int.max
            let rhsIndex = orderedMessageIDs.firstIndex(of: rhs.key) ?? Int.max
            return lhsIndex < rhsIndex
        }

        for (messageID, attachments) in sortedPairs {
            guard let messageIndex = updatedMessages.firstIndex(where: { $0.id == messageID }) else {
                continue
            }
            for attachment in attachments {
                do {
                    let result = try await extractor.extractFrames(
                        from: attachment,
                        configuration: configuration
                    )
                    updatedImageAttachments[messageID, default: []].append(
                        contentsOf: result.frames.map(\.attachment)
                    )
                    let appendix = makeVideoFrameAppendixText(
                        fileName: attachment.fileName,
                        result: result,
                        mode: configuration.mode
                    )
                    if updatedMessages[messageIndex].content
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .isEmpty {
                        updatedMessages[messageIndex].content = appendix
                    } else {
                        updatedMessages[messageIndex].content += "\n\n\(appendix)"
                    }
                    logger.info(
                        "视频抽帧完成: \(attachment.fileName)，生成 \(result.frames.count) 帧。"
                    )
                } catch {
                    let errorMessage = String(
                        format: NSLocalizedString("视频“%@”处理失败：%@", comment: "Video extraction failed"),
                        attachment.fileName,
                        error.localizedDescription
                    )
                    return VideoAttachmentPreprocessingResult(
                        messages: messages,
                        imageAttachments: imageAttachments,
                        nativeVideoAttachments: [:],
                        documentAttachments: documentAttachments,
                        errorMessage: errorMessage
                    )
                }
            }
        }

        return VideoAttachmentPreprocessingResult(
            messages: updatedMessages,
            imageAttachments: updatedImageAttachments,
            nativeVideoAttachments: [:],
            documentAttachments: documentAttachments,
            errorMessage: nil
        )
    }

    private func makeVideoFrameAppendixText(
        fileName: String,
        result: VideoFrameExtractionResult,
        mode: VideoFrameExtractionMode
    ) -> String {
        let frameLines = result.frames.map { frame in
            String(
                format: "  <frame file=\"%@\" timestamp_seconds=\"%.3f\" />",
                xmlEscapedAttribute(frame.attachment.fileName),
                frame.timestamp
            )
        }.joined(separator: "\n")
        let localizedInstruction = NSLocalizedString(
            "以下图片附件是该视频按时间顺序提取的画面。请结合时间戳分析动作、场景变化和前后关系，不要把相邻画面误认为同时发生。",
            comment: "Video extracted frames prompt"
        )
        return """
        <video_frames name="\(xmlEscapedAttribute(fileName))" duration_seconds="\(String(format: "%.3f", result.duration))" mode="\(mode.rawValue)">
        \(localizedInstruction)
        \(frameLines)
        </video_frames>
        """
    }

    func preprocessDocumentAttachments(
        messages: [ChatMessage],
        fileAttachments: [UUID: [FileAttachment]],
        audioAttachments: inout [UUID: AudioAttachment]
    ) -> FileAttachmentTextPreprocessingResult {
        guard !fileAttachments.isEmpty else {
            return FileAttachmentTextPreprocessingResult(messages: messages, fileAttachments: fileAttachments, errorMessage: nil)
        }

        var updatedMessages: [ChatMessage] = []
        for var message in messages {
            guard let attachments = fileAttachments[message.id] else {
                updatedMessages.append(message)
                continue
            }
            var extraRecordings: [ChatMessage] = []
            var fileBlocks: [(fileName: String, text: String)] = []
            for attachment in attachments {
                if let audio = AudioAttachment(importing: attachment) {
                    if audioAttachments[message.id] == nil {
                        audioAttachments[message.id] = audio
                    } else {
                        // 旧消息可能合存多段录音；请求中使用相邻消息保留每段音频及原有顺序。
                        let extra = ChatMessage(role: message.role, content: "")
                        audioAttachments[extra.id] = audio
                        extraRecordings.append(extra)
                    }
                    continue
                }
                do {
                    let text = try fileAttachmentTextExtractor.extractText(from: attachment)
                    fileBlocks.append((fileName: attachment.fileName, text: text))
                } catch {
                    logger.error("文件附件文本提取失败: \(error.localizedDescription)")
                    let reason = localizedFileExtractionErrorDescription(error)
                    let errorMessage = String(
                        format: NSLocalizedString("附件“%@”文本提取失败：%@", comment: "File attachment extraction failed"),
                        attachment.fileName,
                        reason
                    )
                    return FileAttachmentTextPreprocessingResult(messages: messages, fileAttachments: fileAttachments, errorMessage: errorMessage)
                }
            }

            if !fileBlocks.isEmpty {
                let appendixText = makeFileAttachmentAppendixText(fileBlocks)
                if message.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    message.content = appendixText
                } else {
                    message.content += "\n\n\(appendixText)"
                }
            }
            updatedMessages.append(message)
            updatedMessages.append(contentsOf: extraRecordings)
        }

        return FileAttachmentTextPreprocessingResult(messages: updatedMessages, fileAttachments: [:], errorMessage: nil)
    }

    private func localizedFileExtractionErrorDescription(_ error: Error) -> String {
        if let description = (error as? LocalizedError)?.errorDescription, !description.isEmpty {
            return description
        }
        return error.localizedDescription
    }

    private func makeFileAttachmentAppendixText(_ blocks: [(fileName: String, text: String)]) -> String {
        let joinedBlocks = blocks.map { block in
            """
            <file name="\(xmlEscapedAttribute(block.fileName))">
            \(block.text)
            </file>
            """
        }.joined(separator: "\n\n")
        return BuiltInPromptStore.render(
            .fileAttachmentAppendix,
            variables: ["attachments": joinedBlocks]
        )
    }

    func preprocessImageAttachmentsIfNeeded(
        messages: [ChatMessage],
        imageAttachments: [UUID: [ImageAttachment]],
        targetModel: RunnableModel,
        sessionID: UUID
    ) async -> ImageOCRPreprocessingResult {
        guard !imageAttachments.isEmpty else {
            return ImageOCRPreprocessingResult(messages: messages, imageAttachments: imageAttachments, errorMessage: nil)
        }
        guard !targetModel.model.supportsVisionInput else {
            return ImageOCRPreprocessingResult(messages: messages, imageAttachments: imageAttachments, errorMessage: nil)
        }

        guard let ocrModel = resolveSelectedOCRModel() else {
            let errorMessage = NSLocalizedString("当前模型不支持图片输入，请先在专用模型里选择 OCR 模型。", comment: "Missing OCR model error")
            logger.warning("当前模型不支持图片输入，且未选择 OCR 模型。")
            return ImageOCRPreprocessingResult(messages: messages, imageAttachments: imageAttachments, errorMessage: errorMessage)
        }

        var updatedMessages = messages
        let orderedMessageIDs = updatedMessages.map(\.id)
        let sortedPairs = imageAttachments.sorted { lhs, rhs in
            let lhsIndex = orderedMessageIDs.firstIndex(of: lhs.key) ?? Int.max
            let rhsIndex = orderedMessageIDs.firstIndex(of: rhs.key) ?? Int.max
            return lhsIndex < rhsIndex
        }

        for (messageID, attachments) in sortedPairs {
            guard let messageIndex = updatedMessages.firstIndex(where: { $0.id == messageID }) else { continue }
            var ocrBlocks: [(fileName: String, text: String)] = []
            for attachment in attachments {
                do {
                    let text = try await recognizeImageText(
                        attachment,
                        using: ocrModel,
                        sessionID: sessionID
                    )
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }
                    ocrBlocks.append((fileName: attachment.fileName, text: trimmed))
                } catch {
                    logger.error("图片 OCR 失败: \(error.localizedDescription)")
                    let fallback = String(
                        format: NSLocalizedString("OCR 失败：%@", comment: "OCR failed image block content"),
                        error.localizedDescription
                    )
                    ocrBlocks.append((fileName: attachment.fileName, text: fallback))
                }
            }

            guard !ocrBlocks.isEmpty else { continue }
            let ocrText = makeOCRAppendixText(ocrBlocks)
            if updatedMessages[messageIndex].content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                updatedMessages[messageIndex].content = ocrText
            } else {
                updatedMessages[messageIndex].content += "\n\n\(ocrText)"
            }
        }

        logger.info("当前模型不支持图片输入，已将图片附件转换为 OCR 文本。")
        return ImageOCRPreprocessingResult(messages: updatedMessages, imageAttachments: [:], errorMessage: nil)
    }

    private func makeOCRAppendixText(_ blocks: [(fileName: String, text: String)]) -> String {
        let joinedBlocks = blocks.map { block in
            """
            <image name="\(xmlEscapedAttribute(block.fileName))">
            \(block.text)
            </image>
            """
        }.joined(separator: "\n\n")
        return BuiltInPromptStore.render(
            .imageOCRAppendix,
            variables: ["attachments": joinedBlocks]
        )
    }

    func resolveSelectedOCRModel() -> RunnableModel? {
        let identifier = Persistence.readAppConfigText(key: AppConfigKey.ocrModelIdentifier.rawValue) ?? ""
#if canImport(Vision) && !os(watchOS)
        guard !identifier.isEmpty else {
            return Self.systemOCRRunnableModel
        }
        if identifier == Self.systemOCRRunnableModel.id {
            return Self.systemOCRRunnableModel
        }
#else
        if identifier == Self.systemOCRRunnableModel.id {
            return nil
        }
#endif
        guard !identifier.isEmpty else { return nil }
        return activatedOCRModels.first(where: { $0.id == identifier })
    }

    private func recognizeImageText(
        _ attachment: ImageAttachment,
        using ocrModel: RunnableModel,
        sessionID: UUID
    ) async throws -> String {
        if Self.isSystemOCRModel(ocrModel) {
            return try await SystemImageOCRService.recognizeText(in: attachment.data)
        }
        return try await recognizeImageTextWithRemoteModel(
            attachment,
            using: ocrModel,
            sessionID: sessionID
        )
    }

    private func recognizeImageTextWithRemoteModel(
        _ attachment: ImageAttachment,
        using ocrModel: RunnableModel,
        sessionID: UUID
    ) async throws -> String {
        guard let adapter = adapters[ocrModel.effectiveAPIFormat] else {
            throw DetachedCompletionError.unsupportedAdapter
        }
        if let configurationError = providerConfigurationValidationErrorMessage(
            for: ocrModel.provider,
            action: NSLocalizedString("执行图片 OCR", comment: "Execute image OCR action")
        ) {
            throw NetworkError.invalidProviderConfiguration(message: configurationError)
        }

        let prompt = BuiltInPromptStore.render(.remoteOCR)
        let message = ChatMessage(role: .user, content: prompt)
        let payload: [String: Any] = [
            "temperature": 0,
            "stream": false
        ]
        guard let request = adapter.buildChatRequest(
            for: ocrModel,
            commonPayload: payload,
            messages: [message],
            tools: nil,
            audioAttachments: [:],
            imageAttachments: [message.id: [attachment]],
            fileAttachments: [:]
        ) else {
            throw DetachedCompletionError.buildRequestFailed
        }

        let requestContext = RequestLogContext(
            requestID: UUID(),
            sessionID: sessionID,
            providerID: ocrModel.provider.id,
            providerName: ocrModel.provider.name,
            modelID: ocrModel.model.modelName,
            requestSource: .imageOCR,
            isStreaming: false,
            requestedAt: Date()
        )

        do {
            let data = try await fetchData(for: request, provider: ocrModel.provider)
            let responseMessage = try adapter.parseResponse(data: data, responseFieldMappings: ocrModel.provider.responseFieldMappings)
            persistRequestLog(
                context: requestContext,
                status: .success,
                tokenUsage: responseMessage.tokenUsage,
                finishedAt: Date()
            )
            return responseMessage.content.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch is CancellationError {
            persistRequestLog(
                context: requestContext,
                status: .cancelled,
                tokenUsage: nil,
                finishedAt: Date(),
                errorKind: "cancelled"
            )
            throw CancellationError()
        } catch NetworkError.badStatusCode(let code, let bodyData) {
            persistRequestLog(
                context: requestContext,
                status: .failed,
                tokenUsage: nil,
                finishedAt: Date(),
                httpStatusCode: code,
                errorKind: "bad_status_code"
            )
            throw NetworkError.badStatusCode(code: code, responseBody: bodyData)
        } catch {
            persistRequestLog(
                context: requestContext,
                status: isCancellationError(error) ? .cancelled : .failed,
                tokenUsage: nil,
                finishedAt: Date(),
                errorKind: isCancellationError(error) ? "cancelled" : "ocr_failed"
            )
            throw error
        }
    }
}
