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

struct AskETOSIntent: AppIntent {
    static var title: LocalizedStringResource = "询问 ETOS"
    static var description = IntentDescription("返回回答文本，可选择已有会话继续提问。")

    @Parameter(title: "快捷指令提示词", inputConnectionBehavior: .connectToPreviousIntentResult)
    var prompt: String
    @Parameter(title: "会话") var session: ETOSSessionEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("向 ETOS 询问\(\.$prompt)") { \.$session }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let answer: String
        if let session {
            let result = try await SystemChatShortcuts.submit(prompt, sessionID: session.id, waitForResult: true,
                                                              sendNotifications: false, readAloud: false)
            guard let response = result.response else { throw ETOSSystemEntryError.noTextReply }
            answer = response
        } else {
            answer = try await SystemChatShortcuts.ask(prompt)
        }
        return .result(value: answer, dialog: IntentDialog(stringLiteral: answer))
    }
}

struct SendETOSChatMessageIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "发送提示"
    static var description = IntentDescription("留空会话以新建聊天，或在所选会话中继续。返回收到消息的会话。", searchKeywords: ["ETOS", "发送聊天消息"])

    @Parameter(title: "快捷指令提示词", inputConnectionBehavior: .connectToPreviousIntentResult)
    var prompt: String
    @Parameter(title: "会话") var session: ETOSSessionEntity?
    @Parameter(title: "附件", supportedTypeIdentifiers: ["public.image", "public.movie", "public.data"],
               inputConnectionBehavior: .connectToPreviousIntentResult)
    var files: [IntentFile]?
    @Parameter(title: "模型") var model: ShortcutModelEntity?
    @Parameter(title: "等待结果", description: "开启后，可将回复内容传给下一步。", default: false) var waitForResult: Bool
    @Parameter(title: "发送通知", description: "任务开始和结束时通知，遵循应用的通知设置。", default: true) var sendNotifications: Bool
    @Parameter(title: "自动朗读回复") var readAloud: Bool?

    static var parameterSummary: some ParameterSummary {
        Summary("向 ETOS 发送\(\.$prompt)") {
            \.$files
            \.$session
            \.$model
            \.$waitForResult
            \.$sendNotifications
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<ETOSSessionEntity> & ProvidesDialog {
        let result = try await SystemChatShortcuts.submit(
            prompt, sessionID: session?.id, attachments: files ?? [], modelID: model?.id,
            waitForResult: waitForResult, sendNotifications: sendNotifications, readAloud: readAloud)
        let entity = ETOSSessionEntity(id: result.session.id, name: result.session.name, response: result.response)
        return .result(value: entity, dialog: IntentDialog(stringLiteral: result.dialogText))
    }
}

struct ListETOSSessionsIntent: AppIntent {
    static var title: LocalizedStringResource = "列出会话"
    static var description = IntentDescription("按聊天列表顺序返回已保存的会话，可按名称筛选。", searchKeywords: ["ETOS"])

    @Parameter(title: "关键词") var query: String?

    static var parameterSummary: some ParameterSummary {
        Summary("列出会话") { \.$query }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<[ETOSSessionEntity]> {
        let sessions = try await SystemChatShortcuts.sessions(matching: query ?? "")
        return .result(value: sessions.map { ETOSSessionEntity(id: $0.id, name: $0.name) })
    }
}

struct GetETOSChatReplyIntent: AppIntent {
    static var title: LocalizedStringResource = "读取最近回复"
    static var description = IntentDescription("返回所选会话最近一轮的文本回复。", searchKeywords: ["ETOS"])
    @Parameter(title: "会话", inputConnectionBehavior: .connectToPreviousIntentResult)
    var session: ETOSSessionEntity

    static var parameterSummary: some ParameterSummary { Summary("读取\(\.$session)的最近回复") }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let reply = try await SystemChatShortcuts.latestReply(sessionID: session.id)
        return .result(value: reply)
    }
}

struct OpenETOSSessionIntent: AppIntent {
    static var title: LocalizedStringResource = "打开会话"
    static var supportedModes: IntentModes { .foreground }

    @Parameter(title: "会话", inputConnectionBehavior: .connectToPreviousIntentResult)
    var session: ETOSSessionEntity

    static var parameterSummary: some ParameterSummary { Summary("打开\(\.$session)") }

    func perform() async throws -> some IntentResult {
        try await SystemChatShortcuts.open(sessionID: session.id)
        return .result()
    }
}

struct ETOSSessionEntity: AppEntity {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "会话")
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

struct ContinueETOSSessionIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "跟进会话"
    static var description = IntentDescription("把新消息发送到指定的 ETOS 会话。", searchKeywords: ["ETOS", "继续指定会话"])

    @Parameter(title: "会话") var session: ETOSSessionEntity
    @Parameter(title: "快捷指令提示词", inputConnectionBehavior: .connectToPreviousIntentResult) var prompt: String
    @Parameter(title: "附件", supportedTypeIdentifiers: ["public.image", "public.movie", "public.data"],
               inputConnectionBehavior: .connectToPreviousIntentResult) var files: [IntentFile]?
    @Parameter(title: "等待结果", description: "开启后，可将回复内容传给下一步。", default: false) var waitForResult: Bool
    @Parameter(title: "发送通知", description: "任务开始和结束时通知，遵循应用的通知设置。", default: true) var sendNotifications: Bool
    @Parameter(title: "自动朗读回复", description: "开启后朗读工具进度和回复，读完再执行下一步。未设置时沿用 TTS 设置。") var readAloud: Bool?

    static var parameterSummary: some ParameterSummary {
        Summary("将\(\.$prompt)发送到\(\.$session)") {
            \.$files
            \.$waitForResult
            \.$sendNotifications
            \.$readAloud
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<ETOSSessionEntity> & ProvidesDialog {
        let result = try await SystemChatShortcuts.submit(
            prompt, sessionID: session.id, attachments: files ?? [], waitForResult: waitForResult,
            sendNotifications: sendNotifications, readAloud: readAloud)
        let entity = ETOSSessionEntity(id: result.session.id, name: result.session.name, response: result.response)
        return .result(value: entity, dialog: IntentDialog(stringLiteral: result.dialogText))
    }
}

struct StartETOSAgentTaskIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "新建 Agent 任务"
    static var description = IntentDescription("在新会话中交给 ETOS Agent 处理。", searchKeywords: ["ETOS"])
    @Parameter(title: "任务", inputConnectionBehavior: .connectToPreviousIntentResult)
    var prompt: String

    @Parameter(title: "标题") var taskTitle: String?
    @Parameter(title: "附件", supportedTypeIdentifiers: ["public.image", "public.movie", "public.data"],
               inputConnectionBehavior: .connectToPreviousIntentResult) var files: [IntentFile]?
    @Parameter(title: "模型") var model: ShortcutModelEntity?
    @Parameter(title: "等待结果", description: "开启后，可将回复内容传给下一步。", default: false) var waitForResult: Bool
    @Parameter(title: "发送通知", description: "任务开始和结束时通知，遵循应用的通知设置。", default: true) var sendNotifications: Bool
    @Parameter(title: "自动朗读回复") var readAloud: Bool?

    static var parameterSummary: some ParameterSummary {
        Summary("在 ETOS 中执行\(\.$prompt)") {
            \.$files
            \.$model
            \.$waitForResult
            \.$sendNotifications
            \.$taskTitle
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<ETOSSessionEntity> & ProvidesDialog {
        let result = try await SystemChatShortcuts.submit(
            prompt, sessionID: nil, mode: .agent, title: taskTitle, attachments: files ?? [], modelID: model?.id,
            waitForResult: waitForResult, sendNotifications: sendNotifications, readAloud: readAloud)
        let entity = ETOSSessionEntity(id: result.session.id, name: result.session.name, response: result.response)
        return .result(value: entity, dialog: IntentDialog(stringLiteral: result.dialogText))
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
            intent: GetETOSTaskStatusIntent(), phrases: ["查看 \(.applicationName) Agent 状态"],
            shortTitle: "获取会话状态", systemImageName: "waveform.path.ecg"
        )
        AppShortcut(
            intent: SaveETOSMemoryIntent(), phrases: ["保存到 \(.applicationName) 记忆"],
            shortTitle: "保存记忆", systemImageName: "brain"
        )
    }
}
