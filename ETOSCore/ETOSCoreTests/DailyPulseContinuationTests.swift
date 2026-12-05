import Combine
import Foundation
import Testing
@testable import ETOSCore

@Suite("每日脉冲继续对话")
struct DailyPulseContinuationTests {
    private func card(details: String, prompt: String = "先从哪里开始？") -> DailyPulseCard {
        DailyPulseCard(title: "准备徒步", whyRecommended: "之前讨论过这条路线", summary: "比较两条路线",
                       detailsMarkdown: details, suggestedPrompt: prompt)
    }

    @Test("标题下的段落和列表项可以单选，围栏中的伪标题和空行保持原样")
    func segmentsPreserveStructure() {
        let source = """
        ## 路线
        一个自然段
        仍在同一段。

        ### 装备
        - 水
        2) 雨衣
        ~~~text
        # 不是标题

        - 不是列表
        ~~~
        ## 预算
        每人一百元。
        """
        let content = DailyPulseContinuationContent(card: card(details: source))
        let details = content.segments.filter { $0.kind == .detail }
        #expect(details.map(\.id) == ["detail-0", "detail-1", "detail-2", "detail-3", "detail-4"])
        #expect(details.map(\.label) == ["路线", "路线 › 装备", "路线 › 装备", "路线 › 装备", "预算"])
        #expect(details.map(\.text) == ["一个自然段\n仍在同一段。", "水", "雨衣", "~~~text\n# 不是标题\n\n- 不是列表\n~~~", "每人一百元。"])
        #expect(content.segments.first?.kind == .summary)
        #expect(content.segments[1].kind == .reason)
        #expect(content.segments.last?.kind == .followUp)
    }

    @Test("下划线标题和尾部井号不会作为要点混入正文")
    func alternateHeadings() {
        let content = DailyPulseContinuationContent(card: card(details: "规划\n===\n\n## 装备 ##\n- 雨衣\n---\n\n***"))
        let details = content.segments.filter { $0.kind == .detail }
        #expect(details.map(\.text) == ["雨衣"])
        #expect(details.first?.label == "规划 › 装备")
    }

    @Test("单段详情保持整体，空白追问使用应用默认追问")
    func singleParagraphAndDefaultPrompt() {
        let source = card(details: "\n  只有一个要点。  \n", prompt: " \n")
        let content = DailyPulseContinuationContent(card: source)
        #expect(content.segments.filter { $0.kind == .detail }.map(\.text) == ["只有一个要点。"])
        #expect(content.segments.last?.text == DailyPulseManager.defaultContinuationPrompt(for: source))
        #expect(DailyPulseContinuationContent(card: card(details: " \n")).segments.allSatisfy { $0.kind != .detail })
    }

    @Test("新会话归档与已有会话草稿只带所选片段，自定义问题只写入草稿")
    func composeSubset() throws {
        let source = card(details: "## 装备\n- 雨衣\n- 水壶")
        let content = DailyPulseContinuationContent(card: source)
        let result = try #require(content.compose(selectedIDs: ["detail-1", "follow_up"], additionalPrompt: "  需要几升？\n"))
        #expect(result.archive.contains(source.title))
        #expect(result.existingSessionDraft.contains(source.title))
        for value in [result.archive, result.existingSessionDraft] {
            #expect(value.contains("装备"))
            #expect(value.contains("水壶"))
            #expect(!value.contains("雨衣"))
            #expect(!value.contains(source.summary))
            #expect(!value.contains(source.whyRecommended))
        }
        #expect(result.newSessionDraft == "先从哪里开始？\n\n需要几升？")
        #expect(result.existingSessionDraft.hasSuffix(result.newSessionDraft))
        #expect(!result.archive.contains("需要几升"))
        let withoutQuestion = try #require(content.compose(selectedIDs: ["reason"], additionalPrompt: ""))
        #expect(withoutQuestion.newSessionDraft.isEmpty)
        #expect(!withoutQuestion.existingSessionDraft.contains(source.suggestedPrompt))
        #expect(content.compose(selectedIDs: ["unknown"], additionalPrompt: "问题") == nil)
    }

    @Test("草稿追加逐字保留用户已有输入，只在需要时补段落分隔")
    func appendPreservesDraft() {
        let append = DailyPulseContinuationText.appending
        #expect(append("卡片", "  未发送 ") == "  未发送 \n\n卡片")
        #expect(append("卡片", "未发送\n") == "未发送\n\n卡片")
        #expect(append("卡片", "未发送\n\n") == "未发送\n\n卡片")
        #expect(append("卡片", "") == "卡片")
        #expect(append("", "  \n") == "  \n")
    }

    @Test("当前和关联置顶，其余保留列表顺序；搜索和条数上限在资格过滤后应用")
    func eligibleCandidates() {
        let current = ChatSession(id: UUID(), name: "Walk current")
        let recent = ChatSession(id: UUID(), name: "Walk recent")
        let linked = ChatSession(id: UUID(), name: "Work linked")
        let older = ChatSession(id: UUID(), name: "WALK old")
        let temporary = ChatSession(id: UUID(), name: "Walk temp", isTemporary: true)
        let child = ChatSession(id: UUID(), name: "Walk child", containerSessionID: current.id)
        let sessions = [temporary, recent, child, older, linked, current]
        let rows = DailyPulseSessionCandidate.list(sessions: sessions, currentID: current.id, linkedID: linked.id)
        #expect(rows.map(\.id) == [current.id, linked.id, recent.id, older.id])
        #expect(rows[0].isCurrent && rows[1].isLinked)
        let search = DailyPulseSessionCandidate.list(sessions: sessions, currentID: temporary.id, linkedID: child.id, query: " walk ", limit: 2)
        #expect(search.map(\.id) == [recent.id, older.id])
        let both = DailyPulseSessionCandidate.list(sessions: sessions, currentID: linked.id, linkedID: linked.id, limit: 1)
        #expect(both.count == 1 && both[0].isCurrent && both[0].isLinked)
    }

    @MainActor
    @Test("面板默认全选且保留最后一项，向导提案只编辑本次选择")
    func guideEditsOnlyThisDraft() async throws {
        let editor = DailyPulseContinuationEditor()
        await editor.prepare(card: card(details: "雨衣"), service: ChatService())
        #expect(editor.isAllSelected)
        let page = GuidePageID(rawValue: editor.presentationID.uuidString)
        let settings = editor.guideSettings
        let snapshot = GuideDeclarativeSettingsSupport.snapshot(settings: settings)
        #expect(snapshot.fields["candidates"]?.access == .readOnly)
        #expect(snapshot.fields["draft_addition"]?.access == .readOnly)
        #expect(snapshot.fields["target"]?.value == .string("new"))
        let proposal = try GuideDeclarativeSettingsSupport.buildProposal(
            call: .init(id: "pick", toolName: GuideDeclarativeSettingsSupport.toolName,
                        arguments: #"{"selected_segments":["reason"],"additional_prompt":"这周可行吗？"}"#),
            pageID: page, pageTitle: "选择", settings: settings, snapshot: snapshot)
        #expect(editor.isAllSelected && editor.additionalPrompt.isEmpty)
        #expect(throws: GuideError.self) {
            _ = try GuideDeclarativeSettingsSupport.execute(proposal: proposal, pageID: "another-presentation",
                pageTitle: "选择", settings: settings)
        }
        _ = try GuideDeclarativeSettingsSupport.execute(proposal: proposal, pageID: page, pageTitle: "选择", settings: settings)
        #expect(editor.selectedIDs == ["reason"] && editor.additionalPrompt == "这周可行吗？")
        editor.setSelected("reason", included: false)
        #expect(editor.selectedIDs == ["reason"])
        for arguments in [#"{"selected_segments":[]}"#, #"{"selected_segments":["unknown"]}"#, #"{"target":"missing"}"#] {
            #expect(throws: GuideError.self) {
                _ = try GuideDeclarativeSettingsSupport.buildProposal(
                    call: .init(id: "invalid", toolName: GuideDeclarativeSettingsSupport.toolName, arguments: arguments),
                    pageID: page, pageTitle: "选择", settings: settings, snapshot: snapshot)
            }
        }
        editor.selectAll()
        #expect(editor.isAllSelected)
    }

    @MainActor
    @Test("目的会话已移除时保留原输入，不把草稿写入当前其他会话")
    func removedDestinationPreservesComposer() async {
        let service = ChatService()
        let original = service.currentSessionSubject.value?.id
        var draft = "尚未发送"
        let populated = await service.populateDailyPulseDraft("追加内容", sessionID: UUID(),
            isAllowed: { true }, appendDraft: { draft = DailyPulseContinuationText.appending($0, to: draft) })
        #expect(!populated && draft == "尚未发送")
        #expect(service.currentSessionSubject.value?.id == original)
    }
}
