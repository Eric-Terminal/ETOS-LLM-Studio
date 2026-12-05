import AppIntents
import ETOSCore
import Foundation

struct AskETOSIntent: AppIntent {
    static var title: LocalizedStringResource = "询问 ETOS"
    static var description = IntentDescription("返回回答文本，可选择已有会话继续提问。")

    @Parameter(title: "快捷指令提示词", inputConnectionBehavior: .connectToPreviousIntentResult)
    var prompt: String
    @Parameter(title: "会话") var session: WatchETOSSessionEntity?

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
    var prompt: String?
    @Parameter(title: "会话") var session: WatchETOSSessionEntity?
    @Parameter(title: "附件", supportedTypeIdentifiers: ["public.image", "public.audio", "public.movie", "public.data"],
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

    func perform() async throws -> some IntentResult & ReturnsValue<WatchETOSSessionEntity> & ProvidesDialog {
        let result = try await SystemChatShortcuts.submit(
            prompt ?? "", sessionID: session?.id, attachments: files ?? [], modelID: model?.id,
            waitForResult: waitForResult, sendNotifications: sendNotifications, readAloud: readAloud)
        let entity = WatchETOSSessionEntity(id: result.session.id, name: result.session.name, response: result.response)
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

    func perform() async throws -> some IntentResult & ReturnsValue<[WatchETOSSessionEntity]> {
        let sessions = try await SystemChatShortcuts.sessions(matching: query ?? "")
        return .result(value: sessions.map { WatchETOSSessionEntity(id: $0.id, name: $0.name) })
    }
}

struct GetETOSChatReplyIntent: AppIntent {
    static var title: LocalizedStringResource = "读取最近回复"
    static var description = IntentDescription("返回所选会话最近一轮的文本回复。", searchKeywords: ["ETOS"])
    @Parameter(title: "会话", inputConnectionBehavior: .connectToPreviousIntentResult)
    var session: WatchETOSSessionEntity

    static var parameterSummary: some ParameterSummary { Summary("读取\(\.$session)的最近回复") }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let reply = try await SystemChatShortcuts.latestReply(sessionID: session.id)
        return .result(value: reply)
    }
}

struct OpenETOSSessionIntent: AppIntent {
    static var title: LocalizedStringResource = "打开会话"
    static var openAppWhenRun = true
    @available(watchOS 26, *)
    static var supportedModes: IntentModes { .foreground }

    @Parameter(title: "会话", inputConnectionBehavior: .connectToPreviousIntentResult)
    var session: WatchETOSSessionEntity

    static var parameterSummary: some ParameterSummary { Summary("打开\(\.$session)") }

    func perform() async throws -> some IntentResult {
        try await SystemChatShortcuts.open(sessionID: session.id)
        return .result()
    }
}
