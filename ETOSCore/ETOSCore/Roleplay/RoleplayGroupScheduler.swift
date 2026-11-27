import Foundation

public enum RoleplayGroupScheduler {
    public static func speakers(binding: SessionRoleplayBinding, characters: [RoleplayCharacter],
                                history: [ChatMessage], userInput: String? = nil,
                                forcedCharacterID: UUID? = nil) -> [UUID] {
        let cards = Dictionary(characters.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        if let id = forcedCharacterID {
            return binding.characterIDs.contains(id) && cards[id] != nil ? [id] : []
        }
        let settings = binding.groupSettings
        let muted = Set(settings.disabledCharacterIDs)
        let members = binding.characterIDs.filter { !muted.contains($0) && cards[$0] != nil }
        let last = history.last { $0.role == .user || $0.role == .assistant }
        func pick(_ ids: [UUID]) -> [UUID] { ids.randomElement().map { [$0] } ?? [] }
        switch settings.activationStrategy {
        case .list: return members
        case .manual: return userInput == nil ? pick(members) : []
        case .pooled:
            let spoken = Set(history.reversed().prefix { $0.role != .user }
                .filter { $0.role == .assistant }.compactMap(\.roleplayCharacterID))
            let remaining = members.filter { !spoken.contains($0) }
            if !remaining.isEmpty { return pick(userInput == nil ? remaining : members) }
            // 池内所有成员均已发言，接到新输入也尽量与上一位发言者错开。
            return pick(members.filter { members.count == 1 || $0 != last?.roleplayCharacterID })
        case .natural:
            let banned = userInput == nil && !settings.allowSelfResponses ? last?.roleplayCharacterID : nil
            let eligible = members.filter { $0 != banned }
            let input = (userInput ?? last?.content ?? "").lowercased()
            let words = input.split { !$0.isLetter && !$0.isNumber }
            func mentioned(_ id: UUID) -> String.Index? {
                guard let name = cards[id]?.name.lowercased(), !name.isEmpty else { return nil }
                let tokens = Set(name.split { !$0.isLetter && !$0.isNumber })
                let word = words.first { tokens.contains($0) }?.startIndex
                // 无空格文字用姓名子串匹配，拉丁姓名仍以完整单词为边界。
                let unspaced = name.unicodeScalars.contains {
                    (0x3040...0x30FF).contains($0.value) || (0x3400...0x9FFF).contains($0.value)
                        || (0xAC00...0xD7AF).contains($0.value)
                }
                let exact = unspaced ? input.range(of: name)?.lowerBound : nil
                return [word, exact].compactMap { $0 }.min()
            }
            var selected = eligible.compactMap { id in mentioned(id).map { (id, $0) } }
                .sorted { $0.1 < $1.1 }.map(\.0)
            func chance(_ id: UUID) -> Double { settings.talkativenessOverrides[id] ?? cards[id]?.talkativeness ?? 0.5 }
            for id in eligible.shuffled() where !selected.contains(id) && chance(id) >= Double.random(in: 0..<1) {
                selected.append(id)
            }
            if !selected.isEmpty { return selected }
            let chatty = eligible.filter { chance($0) > 0 }
            return pick(chatty.isEmpty ? (eligible.isEmpty ? members : eligible) : chatty)
        }
    }
}
