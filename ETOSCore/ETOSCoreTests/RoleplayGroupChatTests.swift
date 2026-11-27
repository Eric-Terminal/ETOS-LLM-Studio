import Combine
import Foundation
import GRDB
import SwiftUI
import Testing
@testable import ETOSCore

@Suite("酒馆群聊")
struct RoleplayGroupChatTests {
    let alice = RoleplayCharacter(name: "Alice Lane", description: "{{char}}'s book", talkativeness: 0)
    let lin = RoleplayCharacter(name: "小林", description: "{{char}}的故事", talkativeness: 0,
                                depthPrompt: .init(prompt: "{{char}}的秘密", depth: 1, role: .user))
    let lee = RoleplayCharacter(name: "Lee", talkativeness: 1)

    @Test("自然点名保留出现顺序，中英文都可命中，禁言者只接受强制点名")
    func natural() {
        let cards = [alice, lin, lee]
        var binding = SessionRoleplayBinding(sessionID: UUID(), characterIDs: cards.map(\.id))
        binding.groupSettings.disabledCharacterIDs = [lee.id]
        #expect(RoleplayGroupScheduler.speakers(binding: binding, characters: cards, history: [],
                                               userInput: "请小林和 Lane 说说。") == [lin.id, alice.id])
        let last = ChatMessage(role: .assistant, content: "请小林继续", roleplayCharacterID: lin.id)
        #expect(RoleplayGroupScheduler.speakers(binding: binding, characters: cards, history: [last]) == [alice.id])
        #expect(RoleplayGroupScheduler.speakers(binding: binding, characters: cards, history: [], forcedCharacterID: lee.id) == [lee.id])
        binding.groupSettings.talkativenessOverrides = [alice.id: 1, lin.id: 1]
        #expect(Set(RoleplayGroupScheduler.speakers(binding: binding, characters: cards, history: [])) == Set([alice.id, lin.id]))
    }

    @Test("停止轮次后即使新轮首位角色相同，旧轮也不能登记请求或推进队列")
    func roundOwnership() throws {
        let turns = RoleplayGroupTurns(), session = UUID()
        let old = try #require(turns.begin([alice.id, lin.id], session: session))
        #expect(turns.next(old, session: session) == alice.id)
        #expect(turns.states.value[session]?.waitingCharacterIDs == [lin.id])
        turns.finish(session)
        let current = try #require(turns.begin([alice.id], session: session))
        #expect(!turns.reserve(old, session: session) { true })
        turns.finish(session, token: old)
        #expect(turns.owns(current, session: session))
        #expect(turns.next(current, session: session) == alice.id)
        turns.finish(session, token: current)
        #expect(turns.states.value[session] == nil)
    }

    @Test("列表模式跳过禁言成员，手动模式只在没有用户输入时抽选")
    func listAndManual() {
        let cards = [alice, lin, lee]
        var binding = SessionRoleplayBinding(sessionID: UUID(), characterIDs: [lee.id, lin.id, alice.id])
        binding.groupSettings.disabledCharacterIDs = [lin.id]
        binding.groupSettings.activationStrategy = .list
        #expect(RoleplayGroupScheduler.speakers(binding: binding, characters: cards, history: []) == [lee.id, alice.id])
        binding.groupSettings.activationStrategy = .manual
        #expect(RoleplayGroupScheduler.speakers(binding: binding, characters: cards, history: [], userInput: "Hi").isEmpty)
        let manual = RoleplayGroupScheduler.speakers(binding: binding, characters: cards, history: [])
        #expect(manual.count == 1 && manual.first != lin.id)
        binding.groupSettings.disabledCharacterIDs = cards.map(\.id)
        #expect(RoleplayGroupScheduler.speakers(binding: binding, characters: cards, history: []).isEmpty)
    }

    @Test("轮流池在用户输入处重置；所有人发言后避开最后一位")
    func pooled() {
        let cards = [alice, lin]
        var binding = SessionRoleplayBinding(sessionID: UUID(), characterIDs: cards.map(\.id))
        binding.groupSettings.activationStrategy = .pooled
        let a = ChatMessage(role: .assistant, content: "A", roleplayCharacterID: alice.id)
        let b = ChatMessage(role: .assistant, content: "B", roleplayCharacterID: lin.id)
        let history = [b, ChatMessage(role: .user, content: "继续"), a]
        #expect(RoleplayGroupScheduler.speakers(binding: binding, characters: cards, history: history) == [lin.id])
        #expect(RoleplayGroupScheduler.speakers(binding: binding, characters: cards, history: history + [b]) == [alice.id])
        #expect(RoleplayGroupScheduler.speakers(binding: binding, characters: cards, history: history + [b], userInput: "换一位") == [alice.id])
    }

    @Test("卡片组合、开场指令、历史冠名、深度与尾部约束均以请求发言人为准")
    func groupPrompts() {
        let cards = [alice, lin, lee]
        var binding = SessionRoleplayBinding(sessionID: UUID(), characterIDs: cards.map(\.id))
        binding.groupSettings.disabledCharacterIDs = [lee.id]
        var context = RoleplayMacroContext(character: lin, persona: PersonaProfile(name: "玩家"))
        context.groupMembers = cards
        context.mutedIDs = [lee.id]
        var session = ResolvedRoleplaySession(binding: binding, characters: cards, persona: context.persona, variables: .init(), macroContext: context)
        #expect(RoleplayMacroResolver.resolve("{{char}}|{{group}}|{{group_muted}}|{{not_char}}|<CHARIFNOTGROUP>", context: context)
                == "小林|Alice Lane, 小林|Alice Lane, 小林, Lee|Alice Lane, Lee, 玩家|Alice Lane, 小林")
        #expect(session.promptCharacters.map(\.id) == [lin.id])
        #expect(!RoleplayRuntime.roleplaySystemPrompt(session).contains("Alice Lane's book"))
        session.binding.groupSettings.generationMode = .append
        session.binding.groupSettings.generationModeJoinPrefix = "<FIELDNAME>/{{char}}/"
        session.binding.groupSettings.scenarioOverride = "共享场景"
        let prompt = RoleplayRuntime.roleplaySystemPrompt(session)
        #expect(prompt.contains("Description/Alice Lane/Alice Lane's book"))
        #expect(prompt.contains("Description/小林/小林的故事"))
        #expect(prompt.contains("共享场景"))
        #expect(session.promptCharacters.map(\.id) == [alice.id, lin.id])
        session.binding.groupSettings.generationMode = .appendIncludeDisabled
        #expect(session.promptCharacters.map(\.id) == cards.map(\.id))
        let history = [ChatMessage(role: .user, content: "开始"), ChatMessage(role: .assistant, content: "你好", roleplayCharacterID: alice.id)]
        session.binding.groupSettings.namesBehavior = .content
        let named = RoleplayRuntime.transformedRequestMessages(history, resolved: session)
        #expect(named.map(\.content) == ["玩家: 开始", "Alice Lane: 你好"])
        #expect(history.last?.content == "你好")
        let prepared = RoleplayRuntime.insertingCardPrompts(in: named, session: session)
        #expect(prepared.first?.content == "[Start a new group chat. Group members: Alice Lane, 小林]")
        #expect(prepared[2].role == .user && prepared[2].content == "小林的秘密")
        #expect(RoleplayRuntime.groupNudge(session)?.content == "[Write the next reply only as 小林.]")
        #expect(RoleplayRuntime.strippingSpeakerPrefix("小林：小林：你好", name: lin.name) == "小林：你好")
        session.binding.groupSettings.namesBehavior = .none
        #expect(RoleplayRuntime.transformedRequestMessages(history, resolved: session) == history)
    }

    @Test("移出群组的角色保留自己的历史正则，普通历史和已删除角色不使用当前角色的规则")
    func historicSpeaker() {
        var former = lin, current = alice
        former.regexRules = [.init(findRegex: "/NAME/g", replaceString: "小林")]
        current.regexRules = [.init(findRegex: "/NAME/g", replaceString: "Alice")]
        let binding = SessionRoleplayBinding(sessionID: UUID(), characterIDs: [alice.id], groupID: UUID())
        var session = ResolvedRoleplaySession(binding: binding, characters: [current], persona: nil, variables: .init(),
                                              macroContext: .init(character: current), historySpeakers: [former.id: former, current.id: current])
        let source = ChatMessage(role: .assistant, content: "NAME", roleplayCharacterID: former.id)
        session.macroContext = session.context(for: session.speaker(for: source))
        #expect(RoleplayRuntime.visualContent(source.content, resolved: session) == "小林")
        #expect(session.speaker(for: ChatMessage(role: .assistant, content: "旧历史")) == nil)
        session.historySpeakers.removeValue(forKey: former.id)
        #expect(session.speaker(for: source) == nil)
    }

    @Test("V3 卡读取群聊扩展，旧角色库缺少新增字段时可恢复")
    func cardAndLibrary() throws {
        let data = Data(#"{"spec":"chara_card_v3","data":{"name":"小林","group_only_greetings":["各位好"],"extensions":{"talkativeness":"1.4","depth_prompt":{"prompt":"保密","role":"assistant","depth":3}}}}"#.utf8)
        let card = try RoleplayCardImportService().importCard(from: data, fileName: "card.json").character
        #expect(card.talkativeness == 1)
        #expect(card.groupOnlyGreetings == ["各位好"])
        #expect(card.depthPrompt == RoleplayDepthPrompt(prompt: "保密", depth: 3, role: .assistant))
        let v2 = Data(#"{"spec":"chara_card_v2","data":{"name":"Alice","talkativeness":0.2,"groupOnlyGreetings":["Hi"]}}"#.utf8)
        let imported = try RoleplayCardImportService().importCard(from: v2, fileName: "v2.json").character
        #expect(imported.talkativeness == 0.2 && imported.groupOnlyGreetings == ["Hi"])
        let encoded = try JSONEncoder().encode(RoleplayLibrarySnapshot(characters: [card], bindings: [.init(sessionID: UUID())]))
        var library = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        library.removeValue(forKey: "groups")
        var character = try #require((library["characters"] as? [[String: Any]])?.first)
        for key in ["talkativeness", "groupOnlyGreetings", "depthPrompt"] { character.removeValue(forKey: key) }
        library["characters"] = [character]
        var binding = try #require((library["bindings"] as? [[String: Any]])?.first)
        for key in ["groupSettings", "seededGreetingMessageIDs"] { binding.removeValue(forKey: key) }
        library["bindings"] = [binding]
        let old = try JSONDecoder().decode(RoleplayLibrarySnapshot.self, from: JSONSerialization.data(withJSONObject: library))
        #expect(old.groups.isEmpty)
        #expect(old.characters.first?.talkativeness == 0.5)
        #expect(old.characters.first?.depthPrompt == RoleplayDepthPrompt())
        #expect(old.bindings.first?.groupSettings == RoleplayGroupSettings())
    }

    @Test("v20 旧消息迁移为空发言人，新消息写入和原子拆分保留身份")
    func databaseMigration() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = ChatSession(id: UUID(), name: "群聊迁移")
        let legacy = ChatMessage(role: .assistant, content: "旧消息")
        let old = try PersistenceGRDBStore(chatsDirectory: dir, schedulesMaintenance: false)
        old.saveChatSessions([session])
        old.saveMessages([legacy], for: session.id)
        old.flushPendingMessageWrites()
        try old.dbPool.write { db in
            try db.execute(sql: """
                ALTER TABLE messages DROP COLUMN roleplay_character_id;
                ALTER TABLE messages DROP COLUMN roleplay_character_name_snapshot;
                DELETE FROM grdb_migrations WHERE identifier = 'v21_add_message_roleplay_speaker';
                """)
        }
        try old.dbPool.close()
        let upgraded = try PersistenceGRDBStore(chatsDirectory: dir, schedulesMaintenance: false)
        defer { try? upgraded.dbPool.close() }
        #expect(upgraded.loadMessages(for: session.id) == [legacy])
        let message = ChatMessage(role: .assistant, content: "你好", imageFileNames: ["avatar.png"],
                                  roleplayCharacterID: lin.id, roleplayCharacterNameSnapshot: lin.name)
        let components = ChatMessageAtomicContentSupport.atomized(message)
        #expect(components.count == 2)
        #expect(components.allSatisfy { $0.roleplayCharacterID == lin.id && $0.roleplayCharacterNameSnapshot == lin.name })
        upgraded.saveMessages([legacy] + components, for: session.id)
        upgraded.flushPendingMessageWrites()
        #expect(upgraded.loadMessages(for: session.id).last == components.last)
        #expect(!ChatResponseAttemptSupport.shouldMergeAdjacentAssistantTurnMessages(legacy, message))
        var other = message
        other.roleplayCharacterID = alice.id
        #expect(!ChatResponseAttemptSupport.shouldMergeAdjacentAssistantTurnMessages(other, message))
        #expect(SyncEngine.mergeChatMessage(other, message) == nil)
        let fresh = ChatSession(id: UUID(), name: "开场白")
        let seeds = [ChatMessage(role: .assistant, content: "各位好", roleplayCharacterID: lin.id)]
        #expect(try upgraded.replaceRoleplayGreetings(seeds, replacing: [], sessionID: fresh.id))
        let input = ChatMessage(role: .user, content: "收到")
        _ = try upgraded.appendConversationMessageAtomically(input, to: fresh.id)
        #expect(try !upgraded.replaceRoleplayGreetings([], replacing: seeds, sessionID: fresh.id))
        #expect(upgraded.loadMessages(for: fresh.id).map(\.id) == [seeds[0].id, input.id])
    }

    @MainActor
    @Test("角色详情只读，编辑页向导公开实际草稿字段")
    func guideContext() {
        let fields = RoleplayCharacterGroupFields.guide(.constant(lin))
        let snapshot = GuideDeclarativeSettingsSupport.snapshot(settings: fields)
        #expect(snapshot.fields["requires_save"]?.value == .bool(true))
        #expect(snapshot.fields["talkativeness"]?.access == .readWrite)
        #expect(snapshot.fields["depth_prompt"]?.value == .string("{{char}}的秘密"))
        #expect(RoleplayCharacterGroupDetail.guide(lin).access == .readOnly)
    }
}

extension ChatServiceTests {
    @MainActor
    @Test("群聊从绑定、成员开场白到串行请求与手动发送均经过正常会话入口")
    func roleplayGroupConversation() async throws {
        await cleanup()
        setupMockResponsesForChatAndTitle()
        let first = RoleplayCharacter(name: "Alice", firstMessage: "单聊", groupOnlyGreetings: ["各位好"], initialVariables: ["first": .int(1)])
        let second = RoleplayCharacter(name: "小林", firstMessage: "大家好", initialVariables: ["second": .int(2)])
        let session = createPermanentTestSession(name: "群聊")
        let persona = chatService.preferredRoleplayPersonaID()
        chatService.saveRoleplayCharacter(first)
        chatService.saveRoleplayCharacter(second)
        defer {
            chatService.unbindRoleplay(sessionID: session.id)
            chatService.deleteRoleplayCharacter(id: first.id)
            chatService.deleteRoleplayCharacter(id: second.id)
            chatService.setPreferredRoleplayPersonaID(persona)
            chatService.deleteSessions([session])
        }
        var binding = SessionRoleplayBinding(sessionID: session.id, characterIDs: [first.id, second.id], personaID: persona)
        binding.groupSettings.activationStrategy = .list
        try chatService.saveRoleplayBindingDraft(binding, replacing: nil)
        let seeded = chatService.messagesSnapshot(for: session.id)
        #expect(seeded.map(\.content) == ["各位好", "大家好"])
        #expect(seeded.compactMap(\.roleplayCharacterID) == binding.characterIDs)
        let variables = chatService.roleplayVariableSnapshot(sessionID: session.id)
        #expect(variables.character["first"] == .int(1) && variables.character["second"] == .int(2))

        func send(_ text: String) async {
            await chatService.sendAndProcessMessage(content: text, aiTemperature: 0, aiTopP: 1, systemPrompt: "",
                maxChatHistory: 0, enableStreaming: false, enhancedPrompt: nil, enableMemory: false, enableMemoryWrite: false,
                includeSystemTime: false, targetSessionID: session.id)
        }
        await send("开始")
        let saved = Persistence.loadMessages(for: session.id)
        let replies = saved.dropFirst(seeded.count + 1)
        #expect(replies.compactMap(\.roleplayCharacterID) == [first.id, second.id])
        let initialReply = try #require(replies.first)
        #expect(mockAdapter.receivedMessages?.contains { $0.content == "Alice: \(initialReply.content)" } == true)
        #expect(mockAdapter.receivedMessages?.last?.content == "[Write the next reply only as 小林.]")
        #expect(chatService.roleplayGroupTurns.states.value[session.id] == nil)

        let original = try #require(chatService.roleplayBinding(sessionID: session.id))
        binding = original
        binding.groupSettings.activationStrategy = .manual
        try chatService.saveRoleplayBindingDraft(binding, replacing: original)
        await send("只记录这条")
        let manual = Persistence.loadMessages(for: session.id)
        #expect(manual.count == saved.count + 1 && manual.last?.role == .user)
    }
}
