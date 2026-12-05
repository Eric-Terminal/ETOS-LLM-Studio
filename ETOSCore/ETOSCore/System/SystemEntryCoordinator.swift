// ============================================================================
// SystemEntryCoordinator.swift
// ETOS LLM Studio
// ============================================================================

import Foundation
import Combine

public enum ETOSSystemEntryError: LocalizedError, Equatable {
    case emptyPrompt
    case sessionNotFound
    case requestInProgress
    case persistenceUnavailable
    case databaseLocked
    case noTextReply

    public var errorDescription: String? {
        switch self {
        case .emptyPrompt:
            return NSLocalizedString("请输入要处理的内容。", comment: "Empty system-entry prompt")
        case .sessionNotFound:
            return NSLocalizedString("找不到指定会话。", comment: "Missing system-entry session")
        case .requestInProgress:
            return NSLocalizedString("该请求正在处理中。", comment: "System-entry request is already claimed")
        case .persistenceUnavailable:
            return NSLocalizedString("暂时无法写入本地数据库。", comment: "System-entry persistence unavailable")
        case .databaseLocked:
            return NSLocalizedString("请先解锁数据库。", comment: "")
        case .noTextReply:
            return NSLocalizedString("没有可读取的文本回复。", value: "No text reply is available.", comment: "")
        }
    }
}

public struct ETOSSystemEntryTaskResult: Sendable {
    public let sessionID: UUID
    public let wasAlreadyHandled: Bool

    public init(sessionID: UUID, wasAlreadyHandled: Bool) {
        self.sessionID = sessionID
        self.wasAlreadyHandled = wasAlreadyHandled
    }
}

public struct ETOSSystemEntryStatus: Sendable {
    public var localizedDescription: String {
        let label: String
        switch status {
        case .queued: label = NSLocalizedString("等待中", comment: "")
        case .running: label = NSLocalizedString("运行中", comment: "")
        case .waitingForApproval: label = NSLocalizedString("等待批准", comment: "")
        case .waitingForInput: label = NSLocalizedString("等待输入", comment: "")
        case .completed: label = NSLocalizedString("已完成", comment: "")
        case .failed: label = NSLocalizedString("失败", comment: "")
        case .cancelled: label = NSLocalizedString("已取消", comment: "")
        }
        return String(format: NSLocalizedString("%@：%@", comment: ""), sessionName, label)
    }

    public let sessionID: UUID
    public let sessionName: String
    public let status: ETOSTaskSnapshotStatus
    public let updatedAt: Date

    public init(sessionID: UUID, sessionName: String, status: ETOSTaskSnapshotStatus, updatedAt: Date) {
        self.sessionID = sessionID
        self.sessionName = sessionName
        self.status = status
        self.updatedAt = updatedAt
    }
}

/// 系统入口只负责参数收束和幂等治理，消息仍通过 ChatService 的正式发送链路执行。
@MainActor
public final class SystemEntryCoordinator {
    public static let shared = SystemEntryCoordinator()

    private let chatService: ChatService
    private let memoryManager: MemoryManager

    public init(chatService: ChatService = .shared, memoryManager: MemoryManager = .shared) {
        self.chatService = chatService
        self.memoryManager = memoryManager
    }

    public func startTask(
        prompt: String,
        mode: LocalAgentMode = .agent,
        title: String? = nil,
        requestID: UUID,
        kind: ETOSSystemEntryRequestKind = .appIntent,
        activate: Bool = true,
        shortcutReadAloud: Bool? = nil,
        shortcutSubmission: ShortcutChatSubmission? = nil,
        fileAttachments: [FileAttachment] = [],
        imageAttachments: [ImageAttachment] = [],
        audioAttachment: AudioAttachment? = nil
    ) async throws -> ETOSSystemEntryTaskResult {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || audioAttachment != nil || !fileAttachments.isEmpty || !imageAttachments.isEmpty else {
            throw ETOSSystemEntryError.emptyPrompt
        }

        // 先等冷启动加载完毕，再合并新会话，避免启动快照覆盖刚发布的会话。
        await chatService.waitForInitialPersistenceStateIfNeeded()
        await AppConfigStore.shared.waitForPersistentStoreLoaded()
        let attachmentName = audioAttachment?.fileName ?? imageAttachments.first?.fileName ?? fileAttachments.first?.fileName
        let session = ChatSession(id: UUID(), name: resolvedTitle(title, prompt: trimmed, attachmentName: attachmentName),
                                  systemPrompt: AppConfigStore.shared.systemPrompt)
        let result = try await Task.detached(priority: .userInitiated) {
            try Persistence.insertSystemEntrySession(session, mode: mode, requestID: requestID, kind: kind)
        }.value
        guard !result.wasAlreadyHandled else { return result }
        var sessions = chatService.chatSessionsSubject.value
        sessions.insert(session, at: 0)
        chatService.chatSessionsSubject.send(sessions)
        if activate {
            await chatService.selectSession(session)
        }
        await send(trimmed, to: session.id, shortcutReadAloud: shortcutReadAloud, shortcutSubmission: shortcutSubmission,
                   fileAttachments: fileAttachments, imageAttachments: imageAttachments, audioAttachment: audioAttachment)
        return result
    }

    public func continueTask(
        sessionID: UUID,
        prompt: String,
        requestID: UUID,
        kind: ETOSSystemEntryRequestKind = .appIntent,
        shortcutReadAloud: Bool? = nil,
        shortcutSubmission: ShortcutChatSubmission? = nil,
        fileAttachments: [FileAttachment] = [],
        imageAttachments: [ImageAttachment] = [],
        audioAttachment: AudioAttachment? = nil
    ) async throws -> ETOSSystemEntryTaskResult {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || audioAttachment != nil || !fileAttachments.isEmpty || !imageAttachments.isEmpty else {
            throw ETOSSystemEntryError.emptyPrompt
        }
        let sessionExists = await Task.detached(priority: .userInitiated) {
            Persistence.loadChatSession(id: sessionID) != nil
        }.value
        guard sessionExists else { throw ETOSSystemEntryError.sessionNotFound }
        if let receipt = await Task.detached(priority: .userInitiated, operation: {
            Persistence.loadSystemEntryReceipt(id: requestID)
        }).value {
            guard let handledSessionID = receipt.sessionID else { throw ETOSSystemEntryError.requestInProgress }
            return ETOSSystemEntryTaskResult(sessionID: handledSessionID, wasAlreadyHandled: true)
        }
        let persisted = await Task.detached(priority: .userInitiated) {
            guard Persistence.claimSystemEntryRequest(id: requestID, kind: kind) else { return false }
            return Persistence.saveSystemEntryReceipt(
                ETOSSystemEntryReceipt(id: requestID, kind: kind, sessionID: sessionID)
            )
        }.value
        guard persisted else {
            throw ETOSSystemEntryError.persistenceUnavailable
        }
        await send(
            trimmed,
            to: sessionID,
            shortcutReadAloud: shortcutReadAloud,
            shortcutSubmission: shortcutSubmission,
            fileAttachments: fileAttachments,
            imageAttachments: imageAttachments,
            audioAttachment: audioAttachment
        )
        return ETOSSystemEntryTaskResult(sessionID: sessionID, wasAlreadyHandled: false)
    }

    public func stop(sessionID: UUID) async throws {
        try await SystemChatShortcuts.prepareAccess()
        let sessionExists = await Task.detached(priority: .userInitiated) {
            Persistence.loadChatSession(id: sessionID) != nil
        }.value
        guard sessionExists else { throw ETOSSystemEntryError.sessionNotFound }
        await chatService.cancelRequest(for: sessionID)
    }

    public func status(sessionID: UUID? = nil) async throws -> ETOSSystemEntryStatus {
        try await SystemChatShortcuts.prepareAccess()
        let storedSession = await Task.detached(priority: .userInitiated) {
            if let sessionID { return Persistence.loadChatSession(id: sessionID) }
            return Persistence.loadChatSessions().first
        }.value
        let session = sessionID == nil
            ? (chatService.currentSessionSubject.value ?? storedSession)
            : storedSession
        guard let session else { throw ETOSSystemEntryError.sessionNotFound }
        let run = await Task.detached(priority: .userInitiated) {
            Persistence.loadLatestConversationRun(sessionID: session.id)
        }.value
        return ETOSSystemEntryStatus(
            sessionID: session.id,
            sessionName: String(session.name.prefix(80)),
            status: snapshotStatus(run?.status, isRunning: chatService.runningSessionIDsSubject.value.contains(session.id)),
            updatedAt: run?.finishedAt ?? run?.startedAt ?? run?.createdAt ?? Date()
        )
    }

    public func saveMemory(_ content: String, shortcutName: String) async throws -> MemoryItem {
        try await SystemChatShortcuts.prepareAccess()
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ETOSSystemEntryError.emptyPrompt }
        let item = await Task.detached(priority: .userInitiated) { [memoryManager] in
            let existingIDs = Set(await memoryManager.getAllMemories().map(\.id))
            await memoryManager.addMemory(
                MemoryWriteRequest(content: trimmed, sourceShortcutName: shortcutName)
            )
            return await memoryManager.getAllMemories().first {
                !existingIDs.contains($0.id) && $0.content == trimmed
            }
        }.value
        guard let item else {
            throw ETOSSystemEntryError.persistenceUnavailable
        }
        return item
    }

    public func searchMemory(_ query: String, limit: Int = 5) async throws -> [MemoryItem] {
        try await SystemChatShortcuts.prepareAccess()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ETOSSystemEntryError.emptyPrompt }
        return await Task.detached(priority: .userInitiated) { [memoryManager] in
            await memoryManager.searchMemoriesByKeyword(
                query: trimmed,
                topK: min(max(limit, 1), 10)
            )
        }.value
    }

    private func send(
        _ content: String,
        to sessionID: UUID,
        shortcutReadAloud: Bool?,
        shortcutSubmission: ShortcutChatSubmission?,
        fileAttachments: [FileAttachment],
        imageAttachments: [ImageAttachment],
        audioAttachment: AudioAttachment?
    ) async {
        let config = AppConfigStore.shared
        await config.waitForPersistentStoreLoaded()
        await chatService.sendAndProcessMessage(
            content: content,
            aiTemperature: config.aiTemperature,
            aiTopP: config.aiTopP,
            systemPrompt: config.systemPrompt,
            maxChatHistory: config.maxChatHistory,
            enableStreaming: config.enableStreaming,
            enhancedPrompt: nil,
            enableMemory: config.enableMemory,
            enableMemoryWrite: config.enableMemoryWrite,
            enableMemoryActiveRetrieval: config.enableMemoryActiveRetrieval,
            includeSystemTime: config.includeSystemTimeInPrompt,
            systemTimeInjectionPosition: SystemTimeInjectionPosition(rawValue: config.systemTimeInjectionPosition) ?? .front,
            enablePeriodicTimeLandmark: config.enablePeriodicTimeLandmark,
            periodicTimeLandmarkIntervalMinutes: config.periodicTimeLandmarkIntervalMinutes,
            enableResponseSpeedMetrics: config.enableResponseSpeedMetrics,
            audioAttachment: audioAttachment,
            imageAttachments: imageAttachments,
            fileAttachments: fileAttachments,
            targetSessionID: sessionID,
            shortcutReadAloud: shortcutReadAloud,
            shortcutSubmission: shortcutSubmission
        )
    }

    private func resolvedTitle(_ title: String?, prompt: String, attachmentName: String?) -> String {
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return String(title.prefix(80))
        }
        if let firstLine = prompt.split(whereSeparator: \Character.isNewline).first {
            return String(firstLine.prefix(80))
        }
        if let name = attachmentName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return String((name as NSString).lastPathComponent.prefix(80))
        }
        return NSLocalizedString("新的 Agent 任务", comment: "Default external Agent task title")
    }

    private func snapshotStatus(_ status: ConversationRunStatus?, isRunning: Bool) -> ETOSTaskSnapshotStatus {
        guard let status else { return isRunning ? .running : .completed }
        switch status {
        case .queued: return .queued
        case .running, .waitingTool, .waitingConversation: return .running
        case .waitingUser, .pausedByBudget: return .waitingForInput
        case .completed: return .completed
        case .failed, .interrupted: return .failed
        case .cancelled: return .cancelled
        }
    }
}
