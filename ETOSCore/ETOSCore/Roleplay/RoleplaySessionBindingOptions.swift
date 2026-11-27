import Foundation

/// 手机和手表共用离线选项快照，切换角色只查询已经整理好的开场白。
public struct RoleplaySessionBindingOptions: Sendable {
    public struct Greeting: Identifiable, Sendable {
        public let index: Int
        public let number: Int
        public let text: String
        public var id: Int { index }
    }

    public var characters: [RoleplayCharacter] = []
    public var personas: [PersonaProfile] = []
    public var characterIDs: [String] = []
    public var personaIDs: [String] = []
    public var greetings: [UUID: [Greeting]] = [:]
    public var previews: [UUID: [Int: String]] = [:]
    public var binding: SessionRoleplayBinding?
    public var preferredPersonaID: UUID?
    public var presetGroupName: String?
    public var groupMemberSummary: String = ""

    public init() {}

    public static func load(sessionID: UUID?) -> Self {
        let store = RoleplayStore.shared
        var result = Self()
        result.characters = store.loadCharacters()
        result.personas = store.loadPersonas()
        result.binding = sessionID.flatMap(store.binding(sessionID:))
        result.preferredPersonaID = ChatService.shared.preferredRoleplayPersonaID()
        result.personaIDs = [""] + result.personas.map { $0.id.uuidString }
        result.characterIDs = [""] + result.characters.map { $0.id.uuidString }
        let cardsByID = Dictionary(uniqueKeysWithValues: result.characters.map { ($0.id, $0) })
        if let binding = result.binding, binding.isGroupChat {
            if let groupID = binding.groupID {
                result.presetGroupName = store.loadGroups().first(where: { $0.id == groupID })?.name
            }
            result.groupMemberSummary = RoleplayGroupText.memberSummary(ids: binding.characterIDs, cardsByID: cardsByID)
        }
        for card in result.characters {
            var rows: [Greeting] = []
            for (index, raw) in ([card.firstMessage] + card.alternateGreetings).enumerated() {
                let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { rows.append(Greeting(index: index, number: rows.count + 1, text: text)) }
            }
            result.greetings[card.id] = rows
            result.previews[card.id] = Dictionary(uniqueKeysWithValues: rows.map { ($0.index, $0.text) })
        }
        return result
    }
}

extension ChatService {
    public func updateRoleplaySelection(
        sessionID: UUID,
        characterID: UUID?,
        personaID: UUID?,
        greetingIndex: Int,
        html: Bool,
        scripts: Bool,
        seed: Bool
    ) {
        let existing = roleplayStore.binding(sessionID: sessionID)
        let preservesGroup = existing?.isGroupChat == true && existing?.characterIDs.first == characterID
        let members = preservesGroup ? existing?.characterIDs ?? [] : characterID.map { [$0] } ?? []
        let books = existing?.additionalWorldbookIDs ?? []
        guard preservesGroup || !members.isEmpty || personaID != nil || !books.isEmpty || !html || !scripts else {
            setPreferredRoleplayPersonaID(personaID)
            unbindRoleplay(sessionID: sessionID)
            return
        }
        bindRoleplay(
            sessionID: sessionID,
            characterIDs: members,
            personaID: personaID,
            additionalWorldbookIDs: books,
            selectedGreetingIndex: greetingIndex,
            htmlRenderingEnabled: html,
            helperScriptsEnabled: scripts,
            seedGreetingIfEmpty: seed
        )
    }

    public func exitRoleplayGroupMode(sessionID: UUID) {
        guard let existing = roleplayStore.binding(sessionID: sessionID), existing.isGroupChat else { return }
        let singleCharacterID = existing.characterIDs.first
        let members = singleCharacterID.map { [$0] } ?? []
        if members.isEmpty && existing.personaID == nil && existing.additionalWorldbookIDs.isEmpty
            && existing.htmlRenderingEnabled && existing.helperScriptsEnabled {
            unbindRoleplay(sessionID: sessionID)
            return
        }
        var downgraded = existing
        downgraded.groupID = nil
        downgraded.groupSettings = .init()
        downgraded.characterIDs = members
        try? saveRoleplayBindingDraft(downgraded, replacing: existing, seedGreetingIfEmpty: false)
    }
}
