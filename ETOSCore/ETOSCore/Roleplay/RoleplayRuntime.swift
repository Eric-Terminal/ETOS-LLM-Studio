// ============================================================================
// RoleplayRuntime.swift
// ============================================================================
// ETOS LLM Studio
//
// 将会话绑定解析成提示词、宏上下文、世界书、正则和 MVU 运行状态。
// ============================================================================

import Foundation

struct ResolvedRoleplaySession: Sendable {
    var binding: SessionRoleplayBinding
    var characters: [RoleplayCharacter]
    var persona: PersonaProfile?
    var variables: RoleplayVariableSnapshot
    var macroContext: RoleplayMacroContext
    var historySpeakers: [UUID: RoleplayCharacter] = [:]

    var regexRules: [RoleplayRegexRule] {
        macroContext.character?.regexRules ?? []
    }

    var worldbookIDs: [UUID] {
        var seen = Set<UUID>()
        return (promptCharacters.compactMap(\.embeddedWorldbookID) + binding.additionalWorldbookIDs)
            .filter { seen.insert($0).inserted }
    }
}

enum RoleplayRuntime {
    private static let mvuStatusPlaceholder = "<StatusPlaceHolderImpl/>"

    static func resolve(
        sessionID: UUID,
        messages: [ChatMessage],
        store: RoleplayStore,
        migrateLegacyValues: Bool = true,
        activeCharacterID: UUID? = nil
    ) -> ResolvedRoleplaySession? {
        guard let binding = store.binding(sessionID: sessionID), !binding.characterIDs.isEmpty else { return nil }
        let relevant = Set(messages.compactMap(\.roleplayCharacterID)).union(binding.characterIDs).union(activeCharacterID.map { [$0] } ?? [])
        let cards = Dictionary(store.loadCharacters().filter { relevant.contains($0.id) }.map { ($0.id, $0) },
                               uniquingKeysWith: { first, _ in first })
        let characters = binding.characterIDs.compactMap { cards[$0] }
        guard !characters.isEmpty else { return nil }
        let variables = store.variableSnapshot(sessionID: sessionID, migrateLegacyValues: migrateLegacyValues)
        let messageContext = latestVariableMessage(in: messages, variables: variables)
        let lastMessage = messages.last(where: { $0.role == .user || $0.role == .assistant })?.content ?? ""
        let lastUserMessage = messages.last(where: { $0.role == .user })?.content ?? ""
        let lastCharacterMessage = messages.last(where: { $0.role == .assistant })?.content ?? ""
        let persona = binding.personaID.flatMap(store.persona(id:))
        // 已删除或移出群组的历史发言人不能继承另一张卡的正则、头像和脚本。
        let active = activeCharacterID.map { cards[$0] } ?? characters.first
        var macroContext = RoleplayMacroContext(
            character: active,
            persona: persona,
            variables: variables,
            messageID: messageContext?.id,
            messageVersionIndex: messageContext?.getCurrentVersionIndex() ?? 0,
            lastMessage: lastMessage,
            lastUserMessage: lastUserMessage,
            lastCharacterMessage: lastCharacterMessage,
            userAvatarPath: persona?.avatarFileName ?? "",
            characterAvatarPath: active?.avatarFileName ?? "",
            currentSwipeID: messageContext.map { $0.getCurrentVersionIndex() },
            lastSwipeID: messageContext.map { max(0, $0.getAllVersions().count - 1) },
            messageCount: messages.count,
            chatSeed: sessionID.uuidString,
            customValues: variables.customMacros
        )
        if binding.isGroupChat {
            macroContext.groupMembers = characters
            macroContext.mutedIDs = Set(binding.groupSettings.disabledCharacterIDs)
        }
        return ResolvedRoleplaySession(
            binding: binding,
            characters: characters,
            persona: persona,
            variables: variables,
            macroContext: macroContext,
            historySpeakers: cards
        )
    }

    static func roleplaySystemPrompt(_ resolved: ResolvedRoleplaySession) -> String {
        var sections: [String] = []
        if let persona = resolved.persona {
            let description = RoleplayMacroResolver.resolve(persona.description, context: resolved.macroContext)
            sections.append("<roleplay_persona name=\"\(xmlEscaped(persona.name))\">\n\(description)\n</roleplay_persona>")
        }
        if resolved.binding.isGroupChat {
            sections.append(groupCardPrompt(resolved))
            return sections.joined(separator: "\n\n")
        }
        for character in resolved.characters {
            let fields: [(String, String)] = [
                ("description", character.description),
                ("personality", character.personality),
                ("scenario", character.scenario),
                ("system_prompt", character.systemPrompt),
                ("message_examples", character.messageExamples)
            ]
            let content = fields.compactMap { tag, raw -> String? in
                let resolvedValue = RoleplayMacroResolver.resolve(raw, context: resolved.macroContext)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !resolvedValue.isEmpty else { return nil }
                return "<\(tag)>\n\(resolvedValue)\n</\(tag)>"
            }.joined(separator: "\n")
            sections.append("<roleplay_character name=\"\(xmlEscaped(character.name))\">\n\(content)\n</roleplay_character>")
        }
        return sections.joined(separator: "\n\n")
    }

    static func postHistoryPrompt(_ resolved: ResolvedRoleplaySession) -> String? {
        let content = [resolved.macroContext.character].compactMap { $0 }
            .map(\.postHistoryInstructions)
            .map { RoleplayMacroResolver.resolve($0, context: resolved.macroContext) }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
        return content.isEmpty ? nil : content
    }

    static func transformedRequestMessages(
        _ messages: [ChatMessage],
        resolved: ResolvedRoleplaySession
    ) -> [ChatMessage] {
        var resolved = resolved
        return transformedRequestMessages(messages, resolved: &resolved)
    }

    static func transformedRequestMessages(
        _ messages: [ChatMessage],
        resolved: inout ResolvedRoleplaySession
    ) -> [ChatMessage] {
        var macroContext = resolved.macroContext
        let speakers = resolved.historySpeakers.isEmpty
            ? Dictionary(resolved.characters.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }) : resolved.historySpeakers
        let active = macroContext.character
        let transformedMessages = messages.enumerated().map { index, message in
            let placement: RoleplayRegexPlacement?
            switch message.role {
            case .user: placement = .userInput
            case .assistant: placement = .aiOutput
            case .system, .tool, .error: placement = nil
            }
            var transformed = message
            let unassigned = resolved.binding.isGroupChat && message.role == .assistant
            let character = message.roleplayCharacterID.map { speakers[$0] } ?? (unassigned ? nil : active)
            macroContext.character = character
            macroContext.characterAvatarPath = character?.avatarFileName ?? ""
            var content = RoleplayMacroResolver.resolve(message.content, context: &macroContext)
            if let placement {
                let depth = max(0, messages.count - index - 1)
                var regexContext = RoleplayRegexContext(
                    placement: placement,
                    isPrompt: true,
                    depth: depth,
                    macroContext: macroContext
                )
                content = RoleplayRegexTransformer.apply(
                    content,
                    rules: character?.regexRules ?? [],
                    context: &regexContext
                )
                macroContext = regexContext.macroContext
            }
            if resolved.binding.isGroupChat, resolved.binding.groupSettings.namesBehavior != .none {
                let name: String?
                switch message.role {
                case .assistant:
                    name = message.roleplayCharacterID.flatMap { speakers[$0]?.name }
                        ?? message.roleplayCharacterNameSnapshot ?? "Assistant"
                case .user where resolved.binding.groupSettings.namesBehavior == .content:
                    name = resolved.persona?.name ?? "User"
                default: name = nil
                }
                if let name, !name.isEmpty { content = "\(name): \(content)" }
            }
            transformed.content = content
            return transformed
        }
        macroContext.character = active
        macroContext.characterAvatarPath = active?.avatarFileName ?? ""
        resolved.variables = macroContext.variables
        resolved.macroContext = macroContext
        return transformedMessages
    }

    static func resolvedWorldbooks(
        _ worldbooks: [Worldbook],
        macroContext: RoleplayMacroContext
    ) -> [Worldbook] {
        worldbooks.map { worldbook in
            var updated = worldbook
            updated.entries = worldbook.entries.map { entry in
                var entry = entry
                entry.keys = entry.keys.map { RoleplayMacroResolver.resolve($0, context: macroContext) }
                entry.secondaryKeys = entry.secondaryKeys.map { RoleplayMacroResolver.resolve($0, context: macroContext) }
                entry.content = RoleplayMacroResolver.resolve(entry.content, context: macroContext)
                return entry
            }
            return updated
        }
    }

    static func visualContent(
        _ content: String,
        resolved: ResolvedRoleplaySession,
        placement: RoleplayRegexPlacement = .aiOutput,
        depth: Int? = nil
    ) -> String {
        var source = content
        if shouldAppendMVUStatusPlaceholder(
            to: content,
            resolved: resolved,
            placement: placement,
            depth: depth
        ) {
            // MagVarUpdate 会在变量解析完成后补入此占位符，状态栏正则依赖它生成后续 HTML 页面。
            source += "\n\n\(mvuStatusPlaceholder)"
        }
        var output = RoleplayRegexTransformer.apply(
            source,
            rules: resolved.regexRules,
            context: .init(
                placement: placement,
                depth: depth,
                macroContext: resolved.macroContext
            )
        )
        output = RoleplayRegexTransformer.apply(
            output,
            rules: resolved.regexRules,
            context: .init(
                placement: placement,
                isMarkdown: true,
                depth: depth,
                macroContext: resolved.macroContext
            )
        )
        return RoleplayMVUEngine.strippingUpdateBlock(from: output)
    }

    private static func shouldAppendMVUStatusPlaceholder(
        to content: String,
        resolved: ResolvedRoleplaySession,
        placement: RoleplayRegexPlacement,
        depth: Int?
    ) -> Bool {
        guard placement == .aiOutput,
              !content.contains(mvuStatusPlaceholder),
              content.range(
                of: #"</UpdateVariable(?:variable)?>"#,
                options: [.regularExpression, .caseInsensitive]
              ) != nil else { return false }
        return RoleplayRegexTransformer.hasMatchingRule(
            for: mvuStatusPlaceholder,
            rules: resolved.regexRules,
            context: .init(
                placement: placement,
                isMarkdown: true,
                depth: depth,
                macroContext: resolved.macroContext
            )
        )
    }

    @discardableResult
    static func processMVU(
        content: String,
        messageID: UUID,
        versionIndex: Int,
        sessionID: UUID,
        previousMessages: [ChatMessage],
        activeCharacterID: UUID? = nil,
        store: RoleplayStore
    ) -> RoleplayMVUResult? {
        guard store.binding(sessionID: sessionID)?.characterIDs.isEmpty == false else { return nil }
        var snapshot = store.variableSnapshot(sessionID: sessionID)
        let storedSnapshot = snapshot
        let existing = snapshot.messageVariables(messageID: messageID, versionIndex: versionIndex)
        if existing[RoleplayMVUData.statDataKey] == nil {
            var inherited = previousMessages.reversed().compactMap { message -> [String: JSONValue]? in
                let variables = snapshot.messageVariables(
                    messageID: message.id,
                    versionIndex: message.getCurrentVersionIndex()
                )
                return variables[RoleplayMVUData.statDataKey] == nil ? nil : variables
            }.first
            if inherited == nil {
                let chatVariables = snapshot.scopedVariables(.chat)
                if chatVariables[RoleplayMVUData.statDataKey] != nil {
                    inherited = chatVariables
                }
            }
            let normalized: RoleplayMVUData
            if var inherited {
                inherited.merge(existing) { _, current in current }
                normalized = RoleplayMVUData(variables: inherited)
            } else {
                var legacy = previousMessages.reversed().compactMap { message -> [String: JSONValue]? in
                    let variables = snapshot.messageVariables(
                        messageID: message.id,
                        versionIndex: message.getCurrentVersionIndex()
                    )
                    return variables.isEmpty ? nil : variables
                }.first ?? [:]
                legacy.merge(existing) { _, current in current }
                normalized = RoleplayMVUData(migratingLegacyVariables: legacy)
            }
            snapshot.replaceMessageVariables(
                normalized.variables,
                messageID: messageID,
                versionIndex: versionIndex
            )
        }
        let variablesBeforeUpdate = RoleplayMVUData(
            variables: snapshot.messageVariables(messageID: messageID, versionIndex: versionIndex)
        )
        let containsUpdateBlock = RoleplayMVUEngine.containsUpdateBlock(in: content)
        if containsUpdateBlock {
            RoleplayMVUEventBridge.emit(
                RoleplayMVUEventName.variableUpdateStarted,
                arguments: [RoleplayMVUEventBridge.variables(variablesBeforeUpdate)],
                sessionID: sessionID
            )
        }
        let commandSource: String
        if var resolved = resolve(sessionID: sessionID, messages: previousMessages, store: store, activeCharacterID: activeCharacterID) {
            resolved.macroContext.variables = snapshot
            var regexContext = RoleplayRegexContext(
                placement: .aiOutput,
                isMarkdown: true,
                depth: 0,
                macroContext: resolved.macroContext
            )
            _ = RoleplayRegexTransformer.apply(
                content,
                rules: resolved.regexRules,
                context: &regexContext
            )
            commandSource = RoleplayMacroResolver.resolve(content, context: &regexContext.macroContext)
            snapshot = regexContext.macroContext.variables
        } else {
            commandSource = content
        }
        let result = RoleplayMVUEngine.applyUpdates(
            in: content,
            commandSource: commandSource,
            snapshot: snapshot,
            messageID: messageID,
            versionIndex: versionIndex
        )
        if containsUpdateBlock {
            RoleplayMVUEventBridge.emit(
                RoleplayMVUEventName.commandParsed,
                arguments: [
                    RoleplayMVUEventBridge.variables(variablesBeforeUpdate),
                    result.parsedCommands.map(\.bridgeValue),
                    content
                ],
                sessionID: sessionID
            )
        }
        if result.didMutateVariables {
            let variablesAfterUpdate = RoleplayMVUData(
                variables: result.updatedSnapshot.messageVariables(
                    messageID: messageID,
                    versionIndex: versionIndex
                )
            )
            for change in result.changes {
                RoleplayMVUEventBridge.emit(
                    RoleplayMVUEventName.singleVariableUpdated,
                    arguments: [
                        variablesAfterUpdate.statData.mapValues { $0.toAny() },
                        change.path,
                        change.oldValue?.toAny() ?? NSNull(),
                        change.newValue?.toAny() ?? NSNull()
                    ],
                    sessionID: sessionID
                )
            }
            RoleplayMVUEventBridge.emit(
                RoleplayMVUEventName.variableUpdateEnded,
                arguments: [
                    RoleplayMVUEventBridge.variables(variablesAfterUpdate),
                    RoleplayMVUEventBridge.variables(variablesBeforeUpdate)
                ],
                sessionID: sessionID
            )
            RoleplayMVUEventBridge.emit(
                RoleplayMVUEventName.beforeMessageUpdate,
                arguments: [[
                    "variables": RoleplayMVUEventBridge.variables(variablesAfterUpdate),
                    "message_content": content
                ]],
                sessionID: sessionID
            )
        }
        if result.updatedSnapshot != storedSnapshot {
            store.saveVariableSnapshot(result.updatedSnapshot, sessionID: sessionID)
        }
        return result
    }

    private static func latestVariableMessage(
        in messages: [ChatMessage],
        variables: RoleplayVariableSnapshot
    ) -> ChatMessage? {
        messages.reversed().first {
            !variables.messageVariables(
                messageID: $0.id,
                versionIndex: $0.getCurrentVersionIndex()
            ).isEmpty
        } ?? messages.last
    }

    private static func xmlEscaped(_ input: String) -> String {
        input
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
