import Foundation
import Combine

extension ChatService {
    public func removeImageAttachment(fileName: String, fromMessageID messageID: UUID, sessionID: UUID) {
        guard CloudOverwriteAccess.shared.admitMutation() else { return }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        var messages = messagesSnapshot(for: sessionID)
        guard let index = messages.firstIndex(where: { $0.id == messageID }),
              let images = messages[index].imageFileNames, images.contains(fileName) else { return }
        let original = messages[index]
        let kept = images.filter { $0 != fileName }
        messages[index].imageFileNames = kept.isEmpty ? nil : kept
        let excluded = (original.modelExcludedImageFileNames ?? []).filter { $0 != fileName }
        messages[index].modelExcludedImageFileNames = excluded.isEmpty ? nil : excluded

        var payload = messages[index]
        if ChatMessageAtomicContentSupport.isAttachmentPlaceholder(payload.content) { payload.content = "" }
        guard messageHasDisplayablePayload(payload) else {
            deleteMessage(original, targetSessionID: sessionID)
            return
        }
        invalidateAttachmentCache(for: original)
        persistAndPublishMessages(messages, for: sessionID)
        scheduleStoredAttachmentCleanup(for: [original], retainedMessages: messages)
    }

    /// 编辑器保存是一次历史修改事务；后台准备关联记录，回到主线程时拒绝覆盖期间到达的新消息。
    @MainActor
    public func updateEditedMessage(_ edited: ChatMessage, original: ChatMessage, targetSessionID: UUID? = nil) async throws {
        guard CloudOverwriteAccess.shared.admitMutation() else { throw CancellationError() }
        defer { CloudOverwriteAccess.shared.finishMutation() }
        guard let session = currentSessionSubject.value,
              targetSessionID == nil || targetSessionID == session.id,
              messagesForSessionSubject.value.first(where: { $0.id == original.id }) == original else {
            throw MessageToolCallEditingError.messageChanged
        }
        let messages = messagesForSessionSubject.value
        let updated = try await Task.detached(priority: .userInitiated) {
            let revised = try MessageToolCallEditingSupport.applying(edited, to: messages)
            return revised.flatMap { message in
                message.id == edited.id ? ChatMessageAtomicContentSupport.atomized(message) : [message]
            }
        }.value
        guard CloudOverwriteAccess.shared.allowsMutation,
              currentSessionSubject.value?.id == session.id, messagesForSessionSubject.value == messages else {
            throw MessageToolCallEditingError.messageChanged
        }
        publishMessagesIfCurrentSession(updated, for: session.id)
        persistMessages(updated, for: session.id)
        // 图片相册也使用编辑事务；只清理已经没有任何会话引用的旧附件。
        if original.imageFileNames != edited.imageFileNames {
            invalidateAttachmentCache(for: original)
            scheduleStoredAttachmentCleanup(for: [original], retainedMessages: updated)
        }
    }
}
