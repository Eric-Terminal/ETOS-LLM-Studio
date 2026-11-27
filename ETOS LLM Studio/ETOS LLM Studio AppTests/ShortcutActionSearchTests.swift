import AppIntents
import Foundation
import Testing
@testable import ETOS_LLM_Studio_App

@Suite("快捷指令动作搜索")
@MainActor
struct ShortcutActionSearchTests {
    @Test("发送动作默认立即返回、允许通知，使用应用朗读偏好")
    func spokenShortcutDefaults() {
        let followUp = ContinueETOSSessionIntent()
        let newTask = StartETOSAgentTaskIntent()
        let send = SendETOSChatMessageIntent()
        #expect(!followUp.waitForResult && !newTask.waitForResult && !send.waitForResult)
        #expect(followUp.sendNotifications && newTask.sendNotifications && send.sendNotifications)
        #expect(followUp.readAloud == nil && newTask.readAloud == nil && send.readAloud == nil)
        #expect(followUp.requestID == nil && newTask.requestID == nil)
        #expect(followUp.files == nil && newTask.model == nil && send.session == nil)
    }

    @Test("发送结果可以继续用于会话动作，也能单独读取本次回复")
    func responseProperty() {
        let id = UUID()
        let result = ETOSSessionEntity(id: id, name: "天气", response: "今天晴。")
        #expect(result.id == id && result.response == "今天晴。")
        #expect(ETOSSessionEntity(id: id, name: "天气").response == nil)
    }

    @Test("输入 etos 也能匹配标题中没有应用名的动作")
    func brandKeywordMatchesActions() {
        let descriptions = [
            StartETOSAgentTaskIntent.description,
            ContinueETOSSessionIntent.description,
            GetETOSTaskStatusIntent.description,
            StopETOSTaskIntent.description,
            OpenETOSBrowserIntent.description,
            SendETOSChatMessageIntent.description,
            ListETOSSessionsIntent.description,
            GetETOSChatReplyIntent.description
        ]
        for description in descriptions {
            let keywords = description.searchKeywords.map { String(localized: $0).lowercased() }
            #expect(keywords.contains("etos"), "\(String(localized: description.descriptionText))")
        }
    }
}
