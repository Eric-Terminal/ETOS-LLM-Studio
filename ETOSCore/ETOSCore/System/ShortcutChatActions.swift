import AppIntents
import Foundation
import UniformTypeIdentifiers

/// 只有消息和运行记录都已写入后才通知快捷指令进入下一步。
public final class ShortcutChatSubmission: Sendable {
    let id: UUID
    let modelID: String?
    private let sendsNotifications: Bool
    private let onAccepted: @Sendable (ETOSSessionSummary) -> Void
    @MainActor private(set) var startNotification: Task<Void, Never>?

    init(id: UUID, modelID: String?, sendsNotifications: Bool = false,
         onAccepted: @escaping @Sendable (ETOSSessionSummary) -> Void) {
        self.id = id
        self.modelID = modelID
        self.sendsNotifications = sendsNotifications
        self.onAccepted = onAccepted
    }

    @MainActor
    func accepted(_ session: ChatSession) {
        ShortcutReplySpeech.didAccept(requestID: id)
        let target = ETOSSessionSummary(id: session.id, name: session.name)
        onAccepted(target)
        if sendsNotifications {
            // 通知授权或通知中心的延迟不能阻塞本次模型请求。
            startNotification = Task { [id] in
                _ = await AppLocalNotificationCenter.shared.postShortcutTaskNotification(session: target, requestID: id)
            }
        }
    }
}

public struct ShortcutChatResult: Sendable {
    public let session: ETOSSessionSummary
    public let response: String?

    public var dialogText: String {
        response.map { String($0.prefix(500)) } ?? NSLocalizedString("消息已发送。", comment: "")
    }
}

enum ShortcutChatCompletionPoint: Sendable {
    case acceptance, reply, speech

    init(waitForResult: Bool, readAloud: Bool?) {
        if readAloud == true { self = .speech }
        else { self = waitForResult ? .reply : .acceptance }
    }
}

struct ShortcutChatInput: Sendable {
    let prompt: String
    private(set) var audio: AudioAttachment?
    private(set) var images: [ImageAttachment] = []
    private(set) var files: [FileAttachment] = []

    init(_ prompt: String, attachments: [IntentFile]) throws {
        self.prompt = prompt
        for attachment in attachments {
            let name = attachment.filename
            let nameType = UTType(filenameExtension: (name as NSString).pathExtension)
            let type: UTType?
            switch attachment.type {
            case nil, .data, .item, .content: type = nameType ?? attachment.type
            default: type = attachment.type
            }
            let mime = type?.preferredMIMEType ?? nameType?.preferredMIMEType ?? "application/octet-stream"
            if type?.conforms(to: .image) == true {
                images.append(ImageAttachment(data: attachment.data, mimeType: mime, fileName: name))
                continue
            }
            let file = FileAttachment(data: attachment.data, mimeType: mime, fileName: name)
            if let recording = AudioAttachment(importing: file, contentType: type) {
                if audio == nil {
                    audio = recording
                } else {
                    // 额外录音沿用文件来源身份，发送准备时各自生成一条语音消息。
                    files.append(FileAttachment(data: recording.data, mimeType: recording.mimeType, fileName: name))
                }
            } else if type?.conforms(to: .audio) == true,
                      !VideoAttachmentSupport.isVideo(file) {
                throw NSError(domain: "Shortcuts", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: String(format: NSLocalizedString(
                        "无法识别录音“%@”的格式。", value: "The format of the recording “%@” could not be identified.",
                        comment: "快捷指令传入没有可识别格式的录音"), name)
                ])
            } else {
                files.append(file)
            }
        }
    }

    @MainActor
    func send(using coordinator: SystemEntryCoordinator, sessionID: UUID?, mode: LocalAgentMode,
              title: String?, readAloud: Bool, submission: ShortcutChatSubmission) async throws -> ETOSSystemEntryTaskResult {
        if let sessionID {
            return try await coordinator.continueTask(
                sessionID: sessionID, prompt: prompt, requestID: submission.id, shortcutReadAloud: readAloud,
                shortcutSubmission: submission, fileAttachments: files, imageAttachments: images, audioAttachment: audio)
        }
        return try await coordinator.startTask(
            prompt: prompt, mode: mode, title: title, requestID: submission.id, activate: false,
            shortcutReadAloud: readAloud, shortcutSubmission: submission, fileAttachments: files,
            imageAttachments: images, audioAttachment: audio)
    }
}

extension SystemChatShortcuts {
    @concurrent
    public static func modelChoices() async throws -> [(id: String, name: String)] {
        try await prepareAccess()
        let service = ChatService.shared
        await service.waitForInitialPersistenceStateIfNeeded()
        return service.activatedConversationModels.map { choice in
            let name = choice.model.displayName.isEmpty ? choice.model.modelName : choice.model.displayName
            return (choice.id, "\(name) · \(choice.provider.name)")
        }
    }

    @concurrent
    public static func submit(
        _ prompt: String, sessionID: UUID?, mode: LocalAgentMode = .chat, title: String? = nil,
        attachments: [IntentFile] = [], modelID: String? = nil, waitForResult: Bool,
        sendNotifications: Bool, readAloud: Bool? = nil, requestID: UUID = UUID()
    ) async throws -> ShortcutChatResult {
#if os(iOS)
        // 快捷指令可以在接收消息后立即返回，后台时间须由实际处理这条消息的任务持有。
        let backgroundTask = await ApplicationBackgroundTaskLease(name: "chat.shortcut.submit")
#endif
        try await prepareAccess()
        let service = ChatService.shared
        await service.waitForInitialPersistenceStateIfNeeded()
        if let sessionID { _ = try visibleSession(id: sessionID) }
        if let modelID, !service.activatedConversationModels.contains(where: { $0.id == modelID }) {
            throw NSError(domain: "Shortcuts", code: 1, userInfo: [
                NSLocalizedDescriptionKey: NSLocalizedString("错误: 没有选中的可用模型。请在设置中激活一个模型。", comment: "")
            ])
        }
        let input = try ShortcutChatInput(prompt, attachments: attachments)
        let speaks: Bool
        if let readAloud { speaks = readAloud }
        else { speaks = try await TTSConfigurationLibrary.shared.snapshot().settings.autoPlayAfterAssistantResponse }

        let (updates, output) = AsyncThrowingStream<ShortcutChatResult, Error>.makeStream()
        let completionPoint = ShortcutChatCompletionPoint(waitForResult: waitForResult, readAloud: readAloud)
        let submission = ShortcutChatSubmission(id: requestID, modelID: modelID, sendsNotifications: sendNotifications) { target in
            if completionPoint == .acceptance { output.yield(ShortcutChatResult(session: target, response: nil)) }
        }
        let worker = Task { @MainActor in
#if os(iOS)
            defer { backgroundTask.end() }
#endif
            do {
                let result = try await ShortcutReplySpeech.withPlayback(enabled: speaks, requestID: requestID) {
                    let receipt = try await input.send(using: .shared, sessionID: sessionID, mode: mode, title: title,
                                                       readAloud: speaks, submission: submission)
                    await submission.startNotification?.value
                    let result = try await shortcutResult(receipt, requestID: requestID,
                                                          waitForResult: waitForResult, sendNotifications: sendNotifications)
                    // 沿用全局自动朗读时仍可提前交接文本。明确要求朗读的动作需保留到声音播完。
                    if completionPoint == .reply || (completionPoint == .acceptance && receipt.wasAlreadyHandled) {
                        output.yield(result)
                    }
                    return result
                }
                if completionPoint == .speech { output.yield(result) }
                output.finish()
            } catch { output.finish(throwing: error) }
        }
        return try await withTaskCancellationHandler {
            var iterator = updates.makeAsyncIterator()
            guard let result = try await iterator.next() else { throw CancellationError() }
            try Task.checkCancellation()
            try await AppLockManager.shared.requireUnlockedForShortcut()
            return result
        } onCancel: { worker.cancel() }
    }

    @concurrent
    private static func shortcutResult(
        _ receipt: ETOSSystemEntryTaskResult, requestID: UUID, waitForResult: Bool, sendNotifications: Bool
    ) async throws -> ShortcutChatResult {
        let session = try visibleSession(id: receipt.sessionID)
        let target = ETOSSessionSummary(id: session.id, name: session.name)
        if receipt.wasAlreadyHandled && !waitForResult { return ShortcutChatResult(session: target, response: nil) }
        do {
            // 会话可能连续收到两个快捷指令。只跟随本次运行，包含等待工具或排队后生成的新消息 ID。
            guard let store = Persistence.activeGRDBStore() else { throw ETOSSystemEntryError.persistenceUnavailable }
            let messageID = try await store.shortcutReplyID(for: requestID)
            try Task.checkCancellation()
            try await AppLockManager.shared.requireUnlockedForShortcut()
            let messages = ChatService.shared.messagesSnapshot(for: session.id)
            guard let reply = messages.last(where: { $0.id == messageID }), reply.role == .assistant,
                  !reply.isReceivingStream, !reply.content.isEmpty, (reply.toolCalls ?? []).isEmpty else {
                throw ETOSSystemEntryError.noTextReply
            }
            if sendNotifications && !receipt.wasAlreadyHandled && AppConfigStore.boolValue(for: .enableBackgroundReplyNotification) {
                _ = await AppLocalNotificationCenter.shared.postChatReplyFinishedNotification(
                    sessionID: session.id, sessionName: target.name, snippet: String(reply.content.prefix(120)), messageID: reply.id)
            }
            return ShortcutChatResult(session: target, response: waitForResult ? reply.content : nil)
        } catch {
            if sendNotifications && !receipt.wasAlreadyHandled && !(error is CancellationError) {
                _ = await AppLocalNotificationCenter.shared.postShortcutTaskNotification(session: target, requestID: requestID, failed: true)
            }
            throw error
        }
    }
}
