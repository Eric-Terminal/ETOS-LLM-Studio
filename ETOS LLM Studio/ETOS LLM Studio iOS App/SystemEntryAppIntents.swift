// ============================================================================
// SystemEntryAppIntents.swift
// ETOS LLM Studio iOS App
// ============================================================================

import AppIntents
import ETOSCore
import Foundation

struct ETOSSessionEntity: AppEntity, Identifiable {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(
        name: LocalizedStringResource("会话", table: "Localizable")
    )
    static var defaultQuery = ETOSSessionEntityQuery()

    let id: UUID
    let name: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }
}

struct ETOSSessionEntityQuery: EntityStringQuery {
    func entities(for identifiers: [UUID]) async throws -> [ETOSSessionEntity] {
        try await SystemChatShortcuts.sessions(identifiers: identifiers).map { ETOSSessionEntity(id: $0.id, name: $0.name) }
    }

    func suggestedEntities() async throws -> [ETOSSessionEntity] {
        try await entities(matching: "")
    }

    func entities(matching string: String) async throws -> [ETOSSessionEntity] {
        try await SystemChatShortcuts.sessions(matching: string, limit: 20).map { ETOSSessionEntity(id: $0.id, name: $0.name) }
    }
}

struct ETOSMemoryEntity: AppEntity, Identifiable {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(
        name: LocalizedStringResource("记忆", table: "Localizable")
    )
    static var defaultQuery = ETOSMemoryEntityQuery()

    let id: UUID
    let content: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(String(content.prefix(80)))")
    }
}

struct ETOSMemoryEntityQuery: EntityStringQuery {
    func entities(for identifiers: [UUID]) async throws -> [ETOSMemoryEntity] {
        let wanted = Set(identifiers)
        let memories = await Task.detached(priority: .userInitiated) {
            await MemoryManager.shared.getAllMemories()
        }.value
        return memories
            .filter { wanted.contains($0.id) }
            .prefix(20)
            .map { ETOSMemoryEntity(id: $0.id, content: $0.content) }
    }

    func suggestedEntities() async throws -> [ETOSMemoryEntity] {
        let memories = await Task.detached(priority: .userInitiated) {
            await MemoryManager.shared.getAllMemories()
        }.value
        return memories
            .filter { !$0.isArchived }
            .prefix(20)
            .map { ETOSMemoryEntity(id: $0.id, content: $0.content) }
    }

    func entities(matching string: String) async throws -> [ETOSMemoryEntity] {
        let items = try await SystemEntryCoordinator.shared.searchMemory(string, limit: 10)
        return items.map { ETOSMemoryEntity(id: $0.id, content: $0.content) }
    }
}

struct StartETOSAgentTaskIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "新建 Agent 任务"
    static var description = IntentDescription("在新会话中交给 ETOS Agent 处理。", searchKeywords: ["ETOS"])

    @Parameter(title: "任务", inputConnectionBehavior: .connectToPreviousIntentResult) var prompt: String
    @Parameter(title: "标题") var taskTitle: String?
    @Parameter(title: "自动朗读回复", default: true) var readAloud: Bool
    // 已保存的自动化仍可带去重键，新动作只展示用户要填写的内容。
    @Parameter(title: "请求 ID") var requestID: String?

    static var parameterSummary: some ParameterSummary {
        Summary("发送\(\.$prompt)") {
            \.$taskTitle
            \.$readAloud
        }
    }

    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<ETOSSessionEntity> {
        let target = try await SystemChatShortcuts.send(
            prompt, sessionID: nil, newSessionMode: .agent, title: taskTitle, readAloud: readAloud,
            requestID: requestID.flatMap(UUID.init(uuidString:)) ?? UUID()
        )
        let entity = ETOSSessionEntity(id: target.id, name: target.name)
        let message = NSLocalizedString("任务已交给 ETOS Agent。", comment: "快捷指令任务已接收")
        return .result(value: entity, dialog: IntentDialog(stringLiteral: message))
    }
}

struct ContinueETOSSessionIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "继续指定会话"
    static var description = IntentDescription("把新消息发送到指定的 ETOS 会话。", searchKeywords: ["ETOS"])

    @Parameter(title: "会话") var session: ETOSSessionEntity
    @Parameter(title: "消息", inputConnectionBehavior: .connectToPreviousIntentResult) var prompt: String
    @Parameter(title: "自动朗读回复", default: true) var readAloud: Bool
    @Parameter(title: "请求 ID") var requestID: String?

    static var parameterSummary: some ParameterSummary {
        Summary("将\(\.$prompt)发送到\(\.$session)") { \.$readAloud }
    }

    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<ETOSSessionEntity> {
        _ = try await SystemChatShortcuts.send(prompt, sessionID: session.id, readAloud: readAloud,
                                               requestID: requestID.flatMap(UUID.init(uuidString:)) ?? UUID())
        return .result(
            value: session,
            dialog: IntentDialog(stringLiteral: NSLocalizedString("消息已发送。", comment: "Continue session intent result"))
        )
    }
}

struct GetETOSTaskStatusIntent: AppIntent {
    static var title: LocalizedStringResource = "获取 Agent 状态"
    static var description = IntentDescription("查看指定会话或最近任务的运行状态。", searchKeywords: ["ETOS"])

    @Parameter(title: "会话") var session: ETOSSessionEntity?

    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let result = try await SystemEntryCoordinator.shared.status(sessionID: session?.id)
        let status = localizedStatus(result.status)
        let message = String(
            format: NSLocalizedString("%@：%@", comment: "Agent status intent result"),
            result.sessionName,
            status
        )
        return .result(value: message, dialog: IntentDialog(stringLiteral: message))
    }

    private func localizedStatus(_ status: ETOSTaskSnapshotStatus) -> String {
        switch status {
        case .queued: return NSLocalizedString("等待中", comment: "Queued task status")
        case .running: return NSLocalizedString("运行中", comment: "Running task status")
        case .waitingForApproval: return NSLocalizedString("等待批准", comment: "Waiting approval task status")
        case .waitingForInput: return NSLocalizedString("等待输入", comment: "Waiting input task status")
        case .completed: return NSLocalizedString("已完成", comment: "Completed task status")
        case .failed: return NSLocalizedString("失败", comment: "Failed task status")
        case .cancelled: return NSLocalizedString("已取消", comment: "Cancelled task status")
        }
    }
}

struct StopETOSTaskIntent: AppIntent {
    static var title: LocalizedStringResource = "停止 Agent 任务"
    static var description = IntentDescription("停止指定会话中正在运行的请求。", searchKeywords: ["ETOS"])

    @Parameter(title: "会话") var session: ETOSSessionEntity

    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await SystemEntryCoordinator.shared.stop(sessionID: session.id)
        return .result(dialog: IntentDialog(stringLiteral: NSLocalizedString("已请求停止任务。", comment: "Stop task intent result")))
    }
}

struct SaveETOSMemoryIntent: AppIntent {
    static var title: LocalizedStringResource = "保存到 ETOS 记忆"
    static var description = IntentDescription("把文本写入 ETOS 长期记忆，并保留快捷指令来源记录。")

    @Parameter(title: "内容") var content: String

    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<ETOSMemoryEntity> {
        let item = try await SystemEntryCoordinator.shared.saveMemory(
            content,
            shortcutName: NSLocalizedString("保存到 ETOS 记忆", comment: "Memory shortcut source")
        )
        return .result(
            value: ETOSMemoryEntity(id: item.id, content: item.content),
            dialog: IntentDialog(stringLiteral: NSLocalizedString("记忆已保存。", comment: "Save memory intent result"))
        )
    }
}

struct SearchETOSMemoryIntent: AppIntent {
    static var title: LocalizedStringResource = "搜索 ETOS 记忆"
    static var description = IntentDescription("在本机长期记忆中搜索相关内容。")

    @Parameter(title: "关键词") var query: String
    @Parameter(title: "数量", default: 5) var limit: Int

    func perform() async throws -> some IntentResult & ReturnsValue<[ETOSMemoryEntity]> & ProvidesDialog {
        let items = try await SystemEntryCoordinator.shared.searchMemory(query, limit: limit)
        let entities = items.map { ETOSMemoryEntity(id: $0.id, content: $0.content) }
        let message = String(
            format: NSLocalizedString("找到 %d 条记忆。", comment: "Memory search result count"),
            entities.count
        )
        return .result(value: entities, dialog: IntentDialog(stringLiteral: message))
    }
}

struct OpenETOSSessionIntent: AppIntent {
    static var title: LocalizedStringResource = "打开 ETOS 会话"
    static var openAppWhenRun = true
    @available(iOS 26, *)
    static var supportedModes: IntentModes { .foreground }

    @Parameter(title: "会话") var session: ETOSSessionEntity

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await SystemChatShortcuts.open(sessionID: session.id)
        return .result(dialog: IntentDialog(stringLiteral: NSLocalizedString("已打开会话。", comment: "Open session intent result")))
    }
}

struct OpenETOSMemoryIntent: AppIntent {
    static var title: LocalizedStringResource = "打开 ETOS 记忆"
    static var openAppWhenRun = true

    @Parameter(title: "记忆") var memory: ETOSMemoryEntity

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let memoryID = memory.id
        let item = await Task.detached(priority: .userInitiated) {
            await MemoryManager.shared.getAllMemories().first { $0.id == memoryID }
        }.value
        NotificationCenter.default.post(name: .requestSystemEntryRoute, object: SystemEntryRoute.memory(item))
        return .result(dialog: IntentDialog(stringLiteral: NSLocalizedString("已打开记忆。", comment: "Open memory intent result")))
    }
}

struct OpenETOSBrowserIntent: AppIntent {
    static var title: LocalizedStringResource = "打开 Browser Agent"
    static var description = IntentDescription("打开浏览器", searchKeywords: ["ETOS"])
    static var openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        NotificationCenter.default.post(name: .requestSystemEntryRoute, object: SystemEntryRoute.browser)
        return .result()
    }
}

struct OpenETOSTerminalIntent: AppIntent {
    static var title: LocalizedStringResource = "打开 ETOS 终端"
    static var openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        NotificationCenter.default.post(name: .requestSystemEntryRoute, object: SystemEntryRoute.terminal)
        return .result()
    }
}

struct ETOSAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskETOSIntent(),
            phrases: ["询问 \(.applicationName)"],
            shortTitle: "询问 ETOS",
            systemImageName: "text.bubble"
        )
        AppShortcut(
            intent: StartETOSAgentTaskIntent(),
            phrases: ["用 \(.applicationName) 新建 Agent 任务"],
            shortTitle: "新建 Agent 任务",
            systemImageName: "sparkles"
        )
        AppShortcut(
            intent: SaveETOSMemoryIntent(),
            phrases: ["保存到 \(.applicationName) 记忆"],
            shortTitle: "保存记忆",
            systemImageName: "brain"
        )
        AppShortcut(
            intent: GetETOSTaskStatusIntent(),
            phrases: ["查看 \(.applicationName) Agent 状态"],
            shortTitle: "Agent 状态",
            systemImageName: "waveform.path.ecg"
        )
    }
}
