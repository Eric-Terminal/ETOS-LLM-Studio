import AppIntents
import ETOSCore
import Foundation

struct GetETOSTaskStatusIntent: AppIntent {
    static var title: LocalizedStringResource = "获取会话状态"
    @Parameter(title: "会话") var session: ETOSSessionEntity?
    static var parameterSummary: some ParameterSummary { Summary("查看\(\.$session)的状态") }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let result = try await SystemEntryCoordinator.shared.status(sessionID: session?.id)
        return .result(value: result.localizedDescription)
    }
}

struct StopETOSTaskIntent: AppIntent {
    static var title: LocalizedStringResource = "停止 Agent 任务"
    @Parameter(title: "会话") var session: ETOSSessionEntity
    static var parameterSummary: some ParameterSummary { Summary("停止\(\.$session)的任务") }

    func perform() async throws -> some IntentResult {
        try await SystemEntryCoordinator.shared.stop(sessionID: session.id)
        return .result()
    }
}

struct SaveETOSMemoryIntent: AppIntent {
    static var title: LocalizedStringResource = "保存到 ETOS 记忆"
    @Parameter(title: "内容", inputConnectionBehavior: .connectToPreviousIntentResult) var content: String
    static var parameterSummary: some ParameterSummary { Summary("将\(\.$content)保存到记忆") }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let item = try await SystemEntryCoordinator.shared.saveMemory(content, shortcutName: NSLocalizedString("保存到 ETOS 记忆", comment: ""))
        return .result(value: item.content)
    }
}

struct SearchETOSMemoryIntent: AppIntent {
    static var title: LocalizedStringResource = "搜索 ETOS 记忆"
    @Parameter(title: "关键词") var query: String
    @Parameter(title: "数量", default: 5) var limit: Int
    static var parameterSummary: some ParameterSummary {
        Summary("搜索包含\(\.$query)的记忆") { \.$limit }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<[String]> {
        let items = try await SystemEntryCoordinator.shared.searchMemory(query, limit: limit)
        return .result(value: items.map(\.content))
    }
}
