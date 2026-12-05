// ============================================================================
// SystemEntryAppIntents.swift
// ETOS LLM Studio iOS App
// ============================================================================

import AppIntents
import ETOSCore
import Foundation

struct ShortcutModelEntity: AppEntity {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "模型")
    static var defaultQuery = ShortcutModelQuery()
    let id: String
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct ShortcutModelQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [ShortcutModelEntity] {
        let choices = try await suggestedEntities()
        return identifiers.compactMap { id in choices.first { $0.id == id } }
    }

    func suggestedEntities() async throws -> [ShortcutModelEntity] {
        try await SystemChatShortcuts.modelChoices().map { ShortcutModelEntity(id: $0.id, name: $0.name) }
    }

    func entities(matching string: String) async throws -> [ShortcutModelEntity] {
        try await suggestedEntities().filter { $0.name.localizedCaseInsensitiveContains(string) }
    }
}

struct ETOSSessionEntity: AppEntity, Identifiable {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(
        name: LocalizedStringResource("会话", table: "Localizable")
    )
    static var defaultQuery = ETOSSessionEntityQuery()

    let id: UUID
    let name: String
    @Property(title: "回复内容") var response: String?

    init(id: UUID, name: String, response: String? = nil) {
        self.id = id
        self.name = name
        self.response = response
    }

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

    @Parameter(title: "任务", inputConnectionBehavior: .connectToPreviousIntentResult) var prompt: String?
    @Parameter(title: "标题") var taskTitle: String?
    @Parameter(title: "模型") var model: ShortcutModelEntity?
    @Parameter(title: "附件", supportedTypeIdentifiers: ["public.image", "public.audio", "public.movie", "public.data"],
               inputConnectionBehavior: .connectToPreviousIntentResult)
    var files: [IntentFile]?
    @Parameter(title: "等待结果", description: "开启后，可将回复内容传给下一步。", default: false) var waitForResult: Bool
    @Parameter(title: "发送通知", description: "任务开始和结束时通知，遵循应用的通知设置。", default: true) var sendNotifications: Bool
    @Parameter(title: "自动朗读回复") var readAloud: Bool?
    // 已保存的自动化仍可带去重键，新动作只展示用户要填写的内容。
    @Parameter(title: "请求 ID") var requestID: String?

    static var parameterSummary: some ParameterSummary {
        Summary("在 ETOS 中执行\(\.$prompt)") {
            \.$files
            \.$model
            \.$waitForResult
            \.$sendNotifications
            \.$taskTitle
        }
    }

    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<ETOSSessionEntity> {
        let result = try await SystemChatShortcuts.submit(
            prompt ?? "", sessionID: nil, mode: .agent, title: taskTitle, attachments: files ?? [], modelID: model?.id,
            waitForResult: waitForResult, sendNotifications: sendNotifications, readAloud: readAloud,
            requestID: requestID.flatMap(UUID.init(uuidString:)) ?? UUID()
        )
        let entity = ETOSSessionEntity(id: result.session.id, name: result.session.name, response: result.response)
        return .result(value: entity, dialog: IntentDialog(stringLiteral: result.dialogText))
    }
}

struct ContinueETOSSessionIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "跟进会话"
    static var description = IntentDescription("把新消息发送到指定的 ETOS 会话。", searchKeywords: ["ETOS", "继续指定会话"])

    @Parameter(title: "会话") var session: ETOSSessionEntity
    @Parameter(title: "快捷指令提示词", inputConnectionBehavior: .connectToPreviousIntentResult) var prompt: String?
    @Parameter(title: "附件", supportedTypeIdentifiers: ["public.image", "public.audio", "public.movie", "public.data"],
               inputConnectionBehavior: .connectToPreviousIntentResult)
    var files: [IntentFile]?
    @Parameter(title: "等待结果", description: "开启后，可将回复内容传给下一步。", default: false) var waitForResult: Bool
    @Parameter(title: "发送通知", description: "任务开始和结束时通知，遵循应用的通知设置。", default: true) var sendNotifications: Bool
    @Parameter(title: "自动朗读回复", description: "开启后朗读工具进度和回复，读完再执行下一步。未设置时沿用 TTS 设置。") var readAloud: Bool?
    @Parameter(title: "请求 ID") var requestID: String?

    static var parameterSummary: some ParameterSummary {
        Summary("将\(\.$prompt)发送到\(\.$session)") {
            \.$files
            \.$waitForResult
            \.$sendNotifications
            \.$readAloud
        }
    }

    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<ETOSSessionEntity> {
        let result = try await SystemChatShortcuts.submit(
            prompt ?? "", sessionID: session.id, attachments: files ?? [], waitForResult: waitForResult,
            sendNotifications: sendNotifications, readAloud: readAloud,
            requestID: requestID.flatMap(UUID.init(uuidString:)) ?? UUID())
        let entity = ETOSSessionEntity(id: result.session.id, name: result.session.name, response: result.response)
        return .result(
            value: entity,
            dialog: IntentDialog(stringLiteral: result.dialogText)
        )
    }
}

struct GetETOSTaskStatusIntent: AppIntent {
    static var title: LocalizedStringResource = "获取会话状态"
    static var description = IntentDescription("查看指定会话或最近任务的运行状态。", searchKeywords: ["ETOS"])

    @Parameter(title: "会话") var session: ETOSSessionEntity?

    static var parameterSummary: some ParameterSummary { Summary("查看\(\.$session)的状态") }

    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let result = try await SystemEntryCoordinator.shared.status(sessionID: session?.id)
        let message = result.localizedDescription
        return .result(value: message, dialog: IntentDialog(stringLiteral: message))
    }
}

struct StopETOSTaskIntent: AppIntent {
    static var title: LocalizedStringResource = "停止 Agent 任务"
    static var description = IntentDescription("停止指定会话中正在运行的请求。", searchKeywords: ["ETOS"])

    @Parameter(title: "会话") var session: ETOSSessionEntity

    static var parameterSummary: some ParameterSummary { Summary("停止\(\.$session)的任务") }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await SystemEntryCoordinator.shared.stop(sessionID: session.id)
        return .result(dialog: IntentDialog(stringLiteral: NSLocalizedString("已请求停止任务。", comment: "Stop task intent result")))
    }
}

struct SaveETOSMemoryIntent: AppIntent {
    static var title: LocalizedStringResource = "保存到 ETOS 记忆"
    static var description = IntentDescription("把文本写入 ETOS 长期记忆，并保留快捷指令来源记录。")

    @Parameter(title: "内容", inputConnectionBehavior: .connectToPreviousIntentResult) var content: String

    static var parameterSummary: some ParameterSummary { Summary("将\(\.$content)保存到记忆") }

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

    static var parameterSummary: some ParameterSummary {
        Summary("搜索包含\(\.$query)的记忆") { \.$limit }
    }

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
    static var title: LocalizedStringResource = "打开会话"
    static var openAppWhenRun = true
    @available(iOS 26, *)
    static var supportedModes: IntentModes { .foreground }

    @Parameter(title: "会话", inputConnectionBehavior: .connectToPreviousIntentResult) var session: ETOSSessionEntity

    static var parameterSummary: some ParameterSummary { Summary("打开\(\.$session)") }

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

    static var parameterSummary: some ParameterSummary { Summary("打开\(\.$memory)") }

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
            intent: SendETOSChatMessageIntent(),
            phrases: ["用 \(.applicationName) 发送消息"],
            shortTitle: "发送提示",
            systemImageName: "message.fill"
        )
        AppShortcut(
            intent: ContinueETOSSessionIntent(),
            phrases: ["用 \(.applicationName) 继续会话"],
            shortTitle: "跟进会话",
            systemImageName: "arrowshape.turn.up.left.fill"
        )
        AppShortcut(
            intent: ListETOSSessionsIntent(),
            phrases: ["列出 \(.applicationName) 会话"],
            shortTitle: "列出会话",
            systemImageName: "list.bullet"
        )
        AppShortcut(
            intent: OpenETOSSessionIntent(),
            phrases: ["打开 \(.applicationName) 会话"],
            shortTitle: "打开会话",
            systemImageName: "bubble.left.and.bubble.right"
        )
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
            shortTitle: "获取会话状态",
            systemImageName: "waveform.path.ecg"
        )
    }
}
