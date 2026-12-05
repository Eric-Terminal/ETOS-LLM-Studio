import Foundation

/// 索引仅在一个同步包内有效。跨端清单仍使用序列化内容的稳定校验和。
struct SyncSessionMergeIndex {
    private struct Identity: Hashable {
        let name: String
        let topic: String?
        let enhanced: String?
        let folder: UUID?
        let memoryIsolation: Bool
        let toolIsolation: Bool
        let promptIsolation: Bool
        let worldbooks: Set<UUID>
        let tags: Set<UUID>

        init(_ session: ChatSession) {
            name = session.baseNameWithoutSyncSuffix
            topic = session.topicPrompt
            enhanced = session.enhancedPrompt
            folder = session.folderID
            memoryIsolation = session.memoryContextIsolationEnabled
            toolIsolation = session.toolContextIsolationEnabled
            promptIsolation = session.globalSystemPromptIsolationEnabled
            worldbooks = Set(session.lorebookIDs)
            tags = Set(session.tagIDs)
        }
    }

    private var sessions: [UUID: ChatSession] = [:]
    private var idsByIdentity: [Identity: Set<UUID>] = [:]
    private var rank: [UUID: Int] = [:]
    private var preferredID: [Identity: UUID] = [:]
    private var hashByID: [UUID: String] = [:]
    private var idsByHash: [String: Set<UUID>] = [:]
    private(set) var names = Set<String>()

    init(local: [ChatSession], incoming: [SyncedSession], loadMessages: (UUID) -> [ChatMessage]) {
        // 内容签名包含基础名称。不同名的本地历史连一次读盘也不需要。
        let namesToCompare = Set(incoming.map { $0.session.baseNameWithoutSyncSuffix })
        for session in local.reversed() {
            let hash = namesToCompare.contains(session.baseNameWithoutSyncSuffix)
                ? SyncEngine.computeSessionContentHash(session: session, messages: loadMessages(session.id)) : nil
            record(session, hash: hash)
        }
    }

    func contains(_ hash: String) -> Bool { idsByHash[hash]?.isEmpty == false }

    func candidate(for session: ChatSession) -> ChatSession? {
        if let exact = sessions[session.id] { return exact }
        return preferredID[Identity(session)].flatMap { sessions[$0] }
    }

    mutating func record(_ session: ChatSession, hash: String?) {
        let identity = Identity(session)
        if let previous = sessions[session.id] {
            let oldIdentity = Identity(previous)
            if oldIdentity != identity {
                idsByIdentity[oldIdentity]?.remove(session.id)
                if preferredID[oldIdentity] == session.id {
                    preferredID[oldIdentity] = idsByIdentity[oldIdentity]?.max { rank[$0, default: 0] < rank[$1, default: 0] }
                }
            }
            if let old = hashByID[session.id] { idsByHash[old]?.remove(session.id) }
        } else {
            rank[session.id] = rank.count
        }
        sessions[session.id] = session
        idsByIdentity[identity, default: []].insert(session.id)
        if rank[session.id, default: 0] >= (preferredID[identity].flatMap { rank[$0] } ?? -1) {
            preferredID[identity] = session.id
        }
        names.insert(session.name)
        hashByID[session.id] = hash
        if let hash { idsByHash[hash, default: []].insert(session.id) }
    }
}
