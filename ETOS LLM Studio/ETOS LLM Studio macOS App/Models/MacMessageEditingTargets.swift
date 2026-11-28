import ETOSCore
import Foundation

struct MacMessageDeletionTarget {
    let message: ChatMessage
    let sessionID: UUID
    let kind: MessageHistoryDeletionKind
    let stepMessageIDs: Set<UUID>?

    init(
        message: ChatMessage,
        sessionID: UUID,
        kind: MessageHistoryDeletionKind,
        stepMessageIDs: Set<UUID>? = nil
    ) {
        self.message = message
        self.sessionID = sessionID
        self.kind = kind
        self.stepMessageIDs = stepMessageIDs
    }
}

struct MacMessageEditTarget: Identifiable, Sendable {
    let message: ChatMessage
    let sessionID: UUID
    var id: String { "\(sessionID)-\(message.id)" }
}
