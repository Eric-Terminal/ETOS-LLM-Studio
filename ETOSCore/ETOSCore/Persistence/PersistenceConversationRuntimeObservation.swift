// ============================================================================
// PersistenceConversationRuntimeObservation.swift
// ============================================================================
// ETOS LLM Studio
//
// 通过 GRDB Observation 唤醒会话协调器和界面。Observation 只负责降低延迟，
// 所有待办仍以数据库中的 Event/Run 状态为准。
// ============================================================================

import Foundation
import GRDB

extension PersistenceGRDBStore {
    /// 定向等待本次发送。排队和工具续跑可以替换回复占位消息，完成时读取最终的编号。
    func shortcutReplyID(for requestID: UUID) async throws -> UUID {
        struct State: Equatable, Sendable {
            let status: ConversationRunStatus
            let messageID: UUID?
        }
        let observation = ValueObservation.tracking { db -> State? in
            guard let row = try Row.fetchOne(db, sql: "SELECT status, loading_message_id FROM conversation_runs WHERE id = ?",
                                             arguments: [requestID.uuidString]),
                  let status = ConversationRunStatus(rawValue: row["status"]) else { return nil }
            return State(status: status, messageID: (row["loading_message_id"] as String?).flatMap(UUID.init(uuidString:)))
        }.removeDuplicates()
        for try await state in observation.values(in: dbPool) {
            try Task.checkCancellation()
            // 生图链路独立于会话 Run，直接按同一请求编号持久化回复消息。
            guard let state else { return requestID }
            guard state.status.isTerminal else { continue }
            if state.status == .cancelled { throw CancellationError() }
            guard state.status == .completed, let id = state.messageID else { throw ETOSSystemEntryError.noTextReply }
            return id
        }
        throw CancellationError()
    }

    func observeConversationRuntimeRevision(
        onError: @escaping @Sendable (Error) -> Void,
        onChange: @escaping @Sendable (String) -> Void
    ) -> AnyDatabaseCancellable {
        let observation = ValueObservation.tracking { db in
            try String.fetchOne(
                db,
                sql: """
                SELECT
                    CAST((SELECT COUNT(*) FROM conversation_events WHERE state = 'pending') AS TEXT)
                    || ':' || CAST(COALESCE((
                        SELECT MAX(COALESCE(processed_at, claimed_at, created_at))
                        FROM conversation_events
                    ), 0) AS TEXT)
                    || ':' || CAST(COALESCE((
                        SELECT MAX(COALESCE(finished_at, started_at, created_at))
                        FROM conversation_runs
                    ), 0) AS TEXT)
                    || ':' || CAST((
                        SELECT COUNT(*) FROM conversation_runs
                        WHERE status IN (
                            'queued', 'running', 'waitingTool', 'waitingConversation',
                            'waitingUser', 'pausedByBudget'
                        )
                    ) AS TEXT)
                """
            ) ?? "0:0:0:0"
        }
        return observation.start(
            in: dbPool,
            scheduling: .async(onQueue: .main),
            onError: onError,
            onChange: onChange
        )
    }
}

extension Persistence {
    static func observeConversationRuntime(
        onError: @escaping @Sendable (Error) -> Void,
        onChange: @escaping @Sendable (String) -> Void
    ) -> AnyDatabaseCancellable? {
        activeGRDBStore()?.observeConversationRuntimeRevision(
            onError: onError,
            onChange: onChange
        )
    }
}
