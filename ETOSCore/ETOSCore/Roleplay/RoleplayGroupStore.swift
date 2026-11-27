import Foundation

extension RoleplayStore {
    public func loadGroups() -> [RoleplayGroup] {
        queue.sync { loadLibraryUnlocked().groups }
    }

    public func saveGroup(_ draft: RoleplayGroup, replacing original: RoleplayGroup?) throws {
        try queue.sync {
            var library = loadLibraryUnlocked()
            guard library.groups.first(where: { $0.id == draft.id }) == original,
                  Set(draft.characterIDs).isSubset(of: Set(library.characters.map(\.id))) else {
                throw RoleplayDraftWriteError.changedExternally
            }
            var group = draft
            group.name = group.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !group.name.isEmpty else { throw RoleplayDraftWriteError.emptyName }
            var seen = Set<UUID>()
            group.characterIDs = group.characterIDs.filter { seen.insert($0).inserted }
            group.settings.normalize(members: group.characterIDs)
            group.updatedAt = Date()
            if let index = library.groups.firstIndex(where: { $0.id == draft.id }) {
                library.groups[index] = group
            } else { library.groups.append(group) }
            guard saveLibraryUnlocked(library) else { throw RoleplayDraftWriteError.persistenceFailed }
        }
        notifyChange(kind: Self.libraryChangeKind)
    }

    public func deleteGroup(_ original: RoleplayGroup) throws {
        try queue.sync {
            var library = loadLibraryUnlocked()
            guard let index = library.groups.firstIndex(of: original) else { throw RoleplayDraftWriteError.changedExternally }
            library.groups.remove(at: index)
            // 会话拥有独立成员与设置快照，删除模板只解除来源关联。
            for i in library.bindings.indices where library.bindings[i].groupID == original.id {
                library.bindings[i].groupID = nil
            }
            guard saveLibraryUnlocked(library) else { throw RoleplayDraftWriteError.persistenceFailed }
        }
        notifyChange(kind: Self.libraryChangeKind)
    }

    /// 分叉时只复制发生 ID 变化的消息快照，包括每次滑动的 MVU 状态及消息专属 HTML。
    func copyMessageVariables(_ copies: [UUID: UUID], sessionID: UUID) {
        guard !copies.isEmpty else { return }
        let changed = queue.sync {
            var sessions = loadVariablesUnlocked()
            guard var snapshot = sessions[sessionID] else { return false }
            var additions: [String: [String: JSONValue]] = [:]
            for (key, value) in snapshot.messageVersions {
                guard let separator = key.firstIndex(of: ":"), let id = UUID(uuidString: String(key[..<separator])),
                      let destination = copies[id] else { continue }
                additions[destination.uuidString + String(key[separator...])] = value
            }
            guard !additions.isEmpty else { return false }
            snapshot.messageVersions.merge(additions) { _, copied in copied }
            sessions[sessionID] = snapshot
            return saveVariablesUnlocked(sessions)
        }
        if changed { notifyChange(kind: Self.variablesChangeKind) }
    }

    func isLibraryImageReferenced(_ file: String) -> Bool {
        queue.sync {
            let library = loadLibraryUnlocked()
            return library.groups.contains { $0.avatarFileName == file }
                || library.personas.contains { $0.avatarFileName == file }
                || library.characters.contains { character in
                    character.avatarFileName == file || character.assets?.contains { $0.localFileName == file } == true
                }
        }
    }
}
