import Foundation

extension ResolvedRoleplaySession {
    var promptCharacters: [RoleplayCharacter] {
        guard binding.isGroupChat else { return characters }
        switch binding.groupSettings.generationMode {
        case .swap: return macroContext.character.map { [$0] } ?? []
        case .append: return characters.filter { $0.id == macroContext.character?.id || !macroContext.mutedIDs.contains($0.id) }
        case .appendIncludeDisabled: return characters
        }
    }

    func cardField(_ path: KeyPath<RoleplayCharacter, String>, name: String, override: String = "") -> String {
        guard binding.isGroupChat else { return macroContext.character?[keyPath: path] ?? "" }
        if !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return RoleplayMacroResolver.resolve(override, context: macroContext)
        }
        let settings = binding.groupSettings
        return promptCharacters.compactMap { card -> String? in
            let raw = card[keyPath: path].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { return nil }
            let owner = context(for: card)
            let body = RoleplayMacroResolver.resolve(raw, context: owner)
            guard settings.generationMode != .swap else { return body }
            func wrapper(_ template: String) -> String {
                RoleplayMacroResolver.resolve(template.replacingOccurrences(of: "<FIELDNAME>", with: name,
                                                                            options: .caseInsensitive), context: owner)
            }
            return wrapper(settings.generationModeJoinPrefix) + body + wrapper(settings.generationModeJoinSuffix)
        }.joined(separator: "\n")
    }

    func context(for character: RoleplayCharacter?) -> RoleplayMacroContext {
        var context = macroContext
        context.character = character
        context.characterAvatarPath = character?.avatarFileName ?? ""
        return context
    }

    func speaker(for message: ChatMessage) -> RoleplayCharacter? {
        guard let id = message.roleplayCharacterID else {
            return binding.isGroupChat && message.role == .assistant ? nil : macroContext.character
        }
        return historySpeakers[id] ?? characters.first { $0.id == id }
    }
}

extension RoleplayRuntime {
    static func resolvedWorldbooks(_ books: [Worldbook], session: ResolvedRoleplaySession) -> [Worldbook] {
        let owners = Dictionary(session.promptCharacters.compactMap { card in card.embeddedWorldbookID.map { ($0, card) } },
                                uniquingKeysWith: { first, _ in first })
        return books.flatMap { book in
            resolvedWorldbooks([book], macroContext: owners[book.id].map { session.context(for: $0) } ?? session.macroContext)
        }
    }

    static func groupNudge(_ session: ResolvedRoleplaySession) -> ChatMessage? {
        guard session.binding.isGroupChat else { return nil }
        let nudge = RoleplayMacroResolver.resolve(session.binding.groupSettings.groupNudgePrompt, context: session.macroContext)
        return nudge.isEmpty ? nil : ChatMessage(role: .system, content: nudge)
    }

    static func groupCardPrompt(_ session: ResolvedRoleplaySession) -> String {
        guard let active = session.macroContext.character else { return "" }
        let settings = session.binding.groupSettings
        let fields = [
            ("description", session.cardField(\.description, name: "Description")),
            ("personality", session.cardField(\.personality, name: "Personality")),
            ("scenario", session.cardField(\.scenario, name: "Scenario", override: settings.scenarioOverride)),
            ("message_examples", session.cardField(\.messageExamples, name: "Example Messages", override: settings.messageExamplesOverride))
        ]
        var sections = fields.compactMap { tag, value in
            value.isEmpty ? nil : "<\(tag)>\n\(value)\n</\(tag)>"
        }
        if !active.systemPrompt.isEmpty { sections.append(RoleplayMacroResolver.resolve(active.systemPrompt, context: session.macroContext)) }
        return sections.joined(separator: "\n")
    }

    /// 深度以原始历史尾部为零点，同时插入的卡片保持成员顺序。
    static func insertingCardPrompts(in history: [ChatMessage], session: ResolvedRoleplaySession,
                                     safePosition: (Int) -> Int = { $0 }) -> [ChatMessage] {
        var inserts: [Int: [ChatMessage]] = [:]
        for card in session.promptCharacters {
            let depth = card.depthPrompt
            let value = RoleplayMacroResolver.resolve(depth.prompt, context: session.context(for: card))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            let offset = history.count - min(history.count, max(0, depth.depth))
            let role: MessageRole = depth.role == .assistant ? .assistant : depth.role == .user ? .user : .system
            inserts[safePosition(offset), default: []].append(ChatMessage(role: role, content: value))
        }
        var result = [ChatMessage]()
        if session.binding.isGroupChat {
            let start = RoleplayMacroResolver.resolve(session.binding.groupSettings.newGroupChatPrompt, context: session.macroContext)
            if !start.isEmpty { result.append(ChatMessage(role: .system, content: start)) }
        }
        for index in history.indices {
            result += inserts[index] ?? []
            result.append(history[index])
        }
        result += inserts[history.count] ?? []
        return result
    }

    static func strippingSpeakerPrefix(_ text: String, name: String?) -> String {
        guard let name, !name.isEmpty else { return text }
        for punctuation in [":", "："] {
            if let range = text.range(of: name + punctuation, options: [.anchored, .caseInsensitive]) {
                return String(text[range.upperBound...].drop(while: { $0 == " " || $0 == "\t" }))
            }
        }
        return text
    }
}
