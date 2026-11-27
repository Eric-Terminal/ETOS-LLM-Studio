import Foundation

extension ChatService {
    public func loadRoleplayGroups() -> [RoleplayGroup] { roleplayStore.loadGroups() }

    public func saveRoleplayGroup(_ draft: RoleplayGroup, replacing original: RoleplayGroup?, avatarData: Data? = nil) throws {
        var saved = draft
        if let avatarData {
            let png = try ChatAvatarStore.prepareImage(avatarData)
            let file = "roleplay-group-\(UUID().uuidString).png"
            guard Persistence.saveImage(png, fileName: file) != nil else { throw CocoaError(.fileWriteUnknown) }
            saved.avatarFileName = file
        }
        do { try roleplayStore.saveGroup(saved, replacing: original) }
        catch {
            if avatarData != nil, let file = saved.avatarFileName { Persistence.deleteImage(fileName: file) }
            throw error
        }
        if let file = original?.avatarFileName, file != saved.avatarFileName { cleanGroupAvatar(file) }
    }

    public func deleteRoleplayGroup(_ group: RoleplayGroup) throws {
        try roleplayStore.deleteGroup(group)
        if let file = group.avatarFileName { cleanGroupAvatar(file) }
    }

    private func cleanGroupAvatar(_ file: String) {
        if (file.hasPrefix("roleplay-group-") || file.hasPrefix("chat-avatar-")), !roleplayStore.isLibraryImageReferenced(file),
           !ChatAvatarStore.shared.load().files.values.contains(file) {
            Persistence.deleteImage(fileName: file)
        }
    }

    public func bindRoleplayGroup(_ group: RoleplayGroup, sessionID: UUID) throws {
        let original = roleplayStore.binding(sessionID: sessionID)
        var draft = original ?? SessionRoleplayBinding(sessionID: sessionID, personaID: preferredRoleplayPersonaID())
        draft.groupID = group.id
        draft.characterIDs = group.characterIDs
        draft.groupSettings = group.settings
        try saveRoleplayBindingDraft(draft, replacing: original)
    }

    @discardableResult
    public func createRoleplayGroupSession(_ group: RoleplayGroup) async throws -> ChatSession {
        guard let current = roleplayStore.loadGroups().first(where: { $0.id == group.id }) else {
            throw RoleplayDraftWriteError.changedExternally
        }
        let session = createSavedSession(name: current.name, activate: false)
        do {
            try bindRoleplayGroup(current, sessionID: session.id)
            await selectSession(session)
            return session
        } catch {
            await deleteSessionsAsync([session])
            throw error
        }
    }

    func saveGroupBinding(_ draft: SessionRoleplayBinding, replacing original: SessionRoleplayBinding?, seed: Bool) throws {
        let history = messagesSnapshot(for: draft.sessionID)
        var previousSeeds = original?.seededGreetingMessageIDs ?? []
        if previousSeeds.isEmpty, let id = original?.seededGreetingMessageID { previousSeeds = [id] }
        let changed = original?.characterIDs != draft.characterIDs || original?.groupID != draft.groupID
        let replace = changed && !previousSeeds.isEmpty && history.map(\.id) == previousSeeds && history.allSatisfy { $0.role == .assistant }
        var binding = draft
        binding.seededGreetingMessageID = nil
        binding.seededGreetingMessageIDs = previousSeeds
        var greetings: [(RoleplayCharacter, String, UUID)] = []
        let reseed = seed && draft.groupSettings.seedGreetingsOnNewChat && (history.isEmpty || replace)
        if reseed {
            greetings = draft.characterIDs.compactMap { id in
                guard let card = roleplayStore.character(id: id) else { return nil }
                let specific = card.groupOnlyGreetings.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                let ordinary = ([card.firstMessage] + card.alternateGreetings).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                guard let greeting = (specific.isEmpty ? ordinary : specific).randomElement() else { return nil }
                return (card, greeting, UUID())
            }
            binding.seededGreetingMessageIDs = greetings.map(\.2)
        }
        try roleplayStore.saveBindingDraft(binding, replacing: original)
        var variables = roleplayStore.variableSnapshot(sessionID: draft.sessionID)
        if let persona = draft.personaID.flatMap(roleplayStore.persona(id:)) {
            variables.persona.merge(persona.metadata) { saved, _ in saved }
        }
        guard reseed else {
            roleplayStore.saveVariableSnapshot(variables, sessionID: draft.sessionID)
            return
        }
        for id in previousSeeds { variables.removeMessageVariables(messageID: id) }
        var messages: [ChatMessage] = []
        let books = loadWorldbooks()
        var previousVariables = variables.character
        var initializations: [(RoleplayMVUData, Int)] = []
        for (card, raw, id) in greetings {
            guard let resolved = RoleplayRuntime.resolve(sessionID: draft.sessionID, messages: messages, store: roleplayStore,
                                                        activeCharacterID: card.id) else { continue }
            var context = resolved.macroContext
            context.variables = variables
            let initialized = RoleplayMVUInitializer.initialize(greeting: raw, worldbooks: books.filter { resolved.worldbookIDs.contains($0.id) },
                primaryWorldbookID: card.embeddedWorldbookID, existingVariables: previousVariables, macroContext: context)
            variables.replaceVariables(initialized.data.variables, scope: .chat)
            variables.replaceMessageVariables(initialized.data.variables, messageID: id, versionIndex: 0)
            initializations.append((initialized.data, messages.count))
            context.variables = variables
            let text = RoleplayMacroResolver.resolve(raw, context: context)
            variables = RoleplayMVUEngine.applyUpdates(in: text, snapshot: variables, messageID: id, versionIndex: 0).updatedSnapshot
            previousVariables = variables.messageVariables(messageID: id, versionIndex: 0)
            messages.append(ChatMessage(id: id, role: .assistant, content: text,
                                        roleplayCharacterID: card.id, roleplayCharacterNameSnapshot: card.name))
        }
        guard roleplayStore.binding(sessionID: draft.sessionID)?.seededGreetingMessageIDs == binding.seededGreetingMessageIDs else { return }
        if !isTemporaryChatEnabled(for: draft.sessionID), let database = Persistence.activeGRDBStore() {
            guard try database.replaceRoleplayGreetings(messages, replacing: history, sessionID: draft.sessionID) else { return }
            let latest = Persistence.loadMessages(for: draft.sessionID)
            storeRuntimeMessagesSnapshot(latest, for: draft.sessionID)
            publishMessagesIfCurrentSession(latest, for: draft.sessionID)
            WatchDatabaseSyncService.markDatabaseChanged(.chat)
            Persistence.postCloudSyncLocalDataDidChange()
        } else {
            guard messagesSnapshot(for: draft.sessionID) == history else { return }
            updateMessages(messages, for: draft.sessionID)
        }
        roleplayStore.saveVariableSnapshot(variables, sessionID: draft.sessionID)
        for (data, index) in initializations {
            let arguments: [Any] = [RoleplayMVUEventBridge.variables(data), index]
            RoleplayMVUEventBridge.emit(RoleplayMVUEventName.variableInitialized, arguments: arguments, sessionID: draft.sessionID)
            RoleplayMVUEventBridge.emit(RoleplayMVUEventName.legacyVariableInitialized, arguments: arguments, sessionID: draft.sessionID)
        }
    }

    public func toggleRoleplayGroupMute(sessionID: UUID, characterID: UUID) throws {
        guard let original = roleplayStore.binding(sessionID: sessionID), original.isGroupChat,
              original.characterIDs.contains(characterID) else { throw RoleplayDraftWriteError.changedExternally }
        var binding = original
        if binding.groupSettings.disabledCharacterIDs.contains(characterID) {
            binding.groupSettings.disabledCharacterIDs.removeAll { $0 == characterID }
        } else { binding.groupSettings.disabledCharacterIDs.append(characterID) }
        try roleplayStore.saveBindingDraft(binding, replacing: original)
    }
}
