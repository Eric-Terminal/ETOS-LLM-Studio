import Foundation
import UniformTypeIdentifiers
import os.log

/// 后台准备仅接收值，不接触 ChatService 的会话状态、发布器或 UI 回执。
struct ChatSendMessagePreparation: Sendable {
    let content: String
    let requestedAt: Date
    let messages: [ChatMessage]
    let primaryMessage: ChatMessage?
    let savedImages: [ImageAttachment]
    let messageIDsBySource: [ChatSendPresentationSource: UUID]

    static func prepare(
        content: String,
        audioAttachment: AudioAttachment?,
        imageAttachments: [ImageAttachment],
        fileAttachments: [FileAttachment],
        placeholders: (audio: String, image: String, file: String, video: String),
        authorKind: ConversationMessageAuthorKind,
        sourceSessionID: UUID?,
        sourceMessageID: UUID?,
        conversationEventID: UUID?
    ) -> Self {
        let logger = Logger(subsystem: "com.ETOS.LLM.Studio", category: "ChatSendMessagePreparation")
        let trimmedContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        let messageContent = MessageRegexRuleTransformer.apply(
            trimmedContent, rules: MessageRegexRuleStore.currentRules(), scope: .user, mode: .persist
        )
        let requestTimestamp = Date()
        var savedImages: [ImageAttachment] = []
        var savedFiles: [(fileName: String, isVideo: Bool, source: ChatSendPresentationSource)] = []
        var messages: [ChatMessage] = []
        var primaryMessage: ChatMessage?
        var messageIDsBySource: [ChatSendPresentationSource: UUID] = [:]

        func appendAudio(_ recording: AudioAttachment, source: ChatSendPresentationSource) {
            // 同一秒内可能有多段同格式录音，每条消息都须拥有独立的音频文件。
            let dateFormatter = DateFormatter()
            dateFormatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
            let timestamp = dateFormatter.string(from: requestTimestamp)
            let audioFileName = String(
                format: NSLocalizedString("语音_%@.%@", comment: "Generated audio attachment file name"),
                "\(timestamp)_\(UUID().uuidString)", recording.format
            )
            guard Persistence.saveAudio(recording.data, fileName: audioFileName) != nil else { return }
            let message = ChatMessage(
                role: .user, content: placeholders.audio, requestedAt: requestTimestamp,
                audioFileName: audioFileName, authorKind: authorKind,
                sourceSessionID: sourceSessionID, sourceMessageID: sourceMessageID,
                conversationEventID: conversationEventID
            )
            messages.append(message)
            messageIDsBySource[source] = message.id
        }

        if let audioAttachment {
            appendAudio(audioAttachment, source: .audio(audioAttachment.id))
        }
        for image in imageAttachments {
            if let name = Persistence.saveImageDeduplicatingByName(
                image.data, preferredFileName: image.fileName, mimeType: image.mimeType
            ) {
                savedImages.append(ImageAttachment(
                    id: image.id, data: image.data, mimeType: image.mimeType, fileName: name, thumbnailData: image.thumbnailData
                ))
                logger.info("图片文件已保存或复用: \(name)")
            }
        }
        for file in fileAttachments {
            if let recording = AudioAttachment(importing: file) {
                appendAudio(recording, source: .file(file.id))
                continue
            }
            var originalName = (file.fileName as NSString).lastPathComponent
            let isVideo = VideoAttachmentSupport.isVideo(file)
            // 历史文件只按名称恢复 MIME，避免带有音频后缀的视频在下一轮被提升为录音。
            if isVideo, !VideoAttachmentSupport.isVideo(fileName: originalName),
               let ext = UTType(mimeType: file.mimeType, conformingTo: .movie)?.preferredFilenameExtension,
               (originalName as NSString).pathExtension.lowercased() != ext {
                originalName += ".\(ext)"
            }
            if let targetName = Persistence.saveFileDeduplicatingByName(file.data, preferredFileName: originalName) {
                savedFiles.append((targetName, isVideo, .file(file.id)))
                logger.info("文件附件已保存或复用: \(targetName)")
            }
        }

        // 保存与消息发布的分组顺序保持一致；同名复用仍按每个来源身份分别建消息。
        for image in savedImages {
            let message = ChatMessage(
                role: .user, content: placeholders.image, requestedAt: requestTimestamp,
                imageFileNames: [image.fileName], authorKind: authorKind,
                sourceSessionID: sourceSessionID, sourceMessageID: sourceMessageID,
                conversationEventID: conversationEventID
            )
            messages.append(message)
            messageIDsBySource[.image(image.id)] = message.id
        }
        for file in savedFiles where file.isVideo {
            let message = ChatMessage(
                role: .user, content: placeholders.video, requestedAt: requestTimestamp,
                fileFileNames: [file.fileName], authorKind: authorKind,
                sourceSessionID: sourceSessionID, sourceMessageID: sourceMessageID,
                conversationEventID: conversationEventID
            )
            messages.append(message)
            messageIDsBySource[file.source] = message.id
        }
        for file in savedFiles where !file.isVideo {
            let message = ChatMessage(
                role: .user, content: placeholders.file, requestedAt: requestTimestamp,
                fileFileNames: [file.fileName], authorKind: authorKind,
                sourceSessionID: sourceSessionID, sourceMessageID: sourceMessageID,
                conversationEventID: conversationEventID
            )
            messages.append(message)
            messageIDsBySource[file.source] = message.id
        }
        if !messageContent.isEmpty {
            let message = ChatMessage(
                role: .user, content: messageContent, requestedAt: requestTimestamp,
                authorKind: authorKind, sourceSessionID: sourceSessionID,
                sourceMessageID: sourceMessageID, conversationEventID: conversationEventID
            )
            messages.append(message)
            primaryMessage = message
            messageIDsBySource[.text] = message.id
        }
        return Self(
            content: messageContent, requestedAt: requestTimestamp,
            messages: messages, primaryMessage: primaryMessage,
            savedImages: savedImages, messageIDsBySource: messageIDsBySource
        )
    }
}
