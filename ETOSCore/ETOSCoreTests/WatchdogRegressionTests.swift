import Combine
import Foundation
import GRDB
import Testing
@testable import ETOSCore

@Suite("看门狗与同步写回回归", .serialized)
struct WatchdogRegressionTests {
    private func withStore(_ operation: (PersistenceGRDBStore) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try operation(PersistenceGRDBStore(chatsDirectory: directory, schedulesMaintenance: false))
    }

    @Test("活跃的 WAL reader 不阻塞常规维护")
    func maintenanceWhileReaderIsHeld() throws {
        try withStore { store in
            try store.dbPool.write { db in
                try db.execute(sql: "CREATE TABLE maintenance_fixture (payload BLOB)")
                try db.execute(sql: "INSERT INTO maintenance_fixture VALUES (zeroblob(4194304))")
                try db.execute(sql: "DROP TABLE maintenance_fixture")
            }
            let started = DispatchSemaphore(value: 0)
            let release = DispatchSemaphore(value: 0)
            let finished = DispatchGroup()
            finished.enter()
            DispatchQueue.global().async {
                defer { finished.leave() }
                try? store.dbPool.read { db in
                    _ = try Int.fetchOne(db, sql: "SELECT count(*) FROM sessions")
                    started.signal()
                    _ = release.wait(timeout: .now() + 6)
                }
            }
            defer { release.signal(); finished.wait() }
            #expect(started.wait(timeout: .now() + 2) == .success)
            let completed = DispatchSemaphore(value: 0)
            finished.enter()
            DispatchQueue.global().async {
                defer { finished.leave() }
                store.runDatabaseMaintenanceIfNeeded()
                completed.signal()
            }
            #expect(completed.wait(timeout: .now() + 2) == .success)
        }
    }

    @Test("后台合并遇到新追加消息时保留本地历史和新建会话")
    func commitChecksLiveSessionAndMessages() throws {
        try withStore { store in
            let a = ChatSession(id: UUID(), name: "原会话")
            let b = ChatSession(id: UUID(), name: "计算中创建")
            let initial = ChatMessage(role: .user, content: "初始")
            let appended = ChatMessage(role: .assistant, content: "计算时追加")
            store.saveChatSessions([a])
            store.saveMessages([initial], for: a.id)
            let previous = store.loadMessages(for: a.id)
            store.saveChatSessions([b, a])
            store.saveMessages(previous + [appended], for: a.id)
            let overwriteStale = try store.commitSyncedSession(a, messages: [], replacing: a, expectedMessages: previous)
            let deleteStale = try store.deleteSyncedSession(replacing: SyncedSession(session: a, messages: previous))
            #expect(!overwriteStale)
            #expect(!deleteStale)
            #expect(store.loadMessages(for: a.id).map(\.id) == [initial.id, appended.id])
            #expect(store.loadChatSession(id: b.id) == b)
            let c = ChatSession(id: UUID(), name: "同步新会话")
            let insertedC = try store.commitSyncedSession(c, messages: [], replacing: nil, expectedMessages: [])
            #expect(insertedC)
            // UI 仍握有同步前的列表，下一次聊天保存也不能反向删除刚导入的记录。
            store.saveChatSessions([a, b], removingUnlisted: false)
            #expect(Set(store.loadChatSessions().map(\.id)) == [a.id, b.id, c.id])
        }
    }

    @Test("同名批量导入只读一次候选历史，替换签名不清掉其他拥有者")
    func sessionIndexLoadsOnceAndUpdates() {
        let sessions = (0..<20).map { _ in ChatSession(id: UUID(), name: "同名") }
        let other = ChatSession(id: UUID(), name: "另一个名字")
        let payloads = sessions.map { SyncedSession(session: $0, messages: []) }
        var reads: [UUID: Int] = [:]
        var index = SyncSessionMergeIndex(local: sessions + [other], incoming: payloads) { id in
            reads[id, default: 0] += 1
            return []
        }
        let hash = SyncEngine.computeSessionContentHash(session: sessions[0], messages: [])
        for payload in payloads {
            #expect(index.contains(hash))
            #expect(index.candidate(for: payload.session)?.id == payload.session.id)
        }
        #expect(reads.count == sessions.count)
        #expect(reads.values.allSatisfy { $0 == 1 })
        index.record(sessions[0], hash: "新签名")
        #expect(index.contains(hash))
        #expect(index.contains("新签名"))
    }

    @Test("记录索引沿用原有单记录包格式与同步校验")
    func recordPackagesPreserveWireFormat() throws {
        let first = SyncedSession(session: ChatSession(id: UUID(), name: "一"), messages: [])
        let second = SyncedSession(session: ChatSession(id: UUID(), name: "二"), messages: [])
        let setting = AppConfigKey.systemPrompt.rawValue
        let snapshot = try #require(SyncEngine.encodeAppStorageSnapshot([setting: "原提示词", "other": "x"]))
        let full = SyncPackage(options: [.sessions, .appStorage], sourcePlatform: "watchOS", sessions: [first, second],
                               appStorageSnapshot: snapshot, globalSystemPrompt: "原提示词")
        let keys: Set<String> = [
            SyncRecordDescriptor.key(type: .appStorage, recordID: setting),
            SyncRecordDescriptor.key(type: .session, recordID: second.session.id.uuidString)
        ]
        let packages = SyncDeltaEngine.recordPackages(from: full, keys: keys)
        #expect(Set(packages.keys) == keys)
        for key in keys {
            let expected = SyncDeltaEngine.makeScopedPackage(from: full, includeRecordKeys: [key])
            let actual = try #require(packages[key])
            #expect(SyncDeltaEngine.stableChecksum(actual) == SyncDeltaEngine.stableChecksum(expected))
        }
    }

    @Test("进程内会话签名保留 Unicode 规范等价性")
    func canonicallyEquivalentTextMatches() {
        let session = ChatSession(id: UUID(), name: "历史")
        var message = ChatMessage(role: .user, content: "café")
        let original = SyncEngine.computeSessionContentHash(session: session, messages: [message])
        message.content = "cafe\u{301}"
        #expect(SyncEngine.computeSessionContentHash(session: session, messages: [message]) == original)
    }

    @Test("只读期间拒绝普通写入，只有匹配的覆盖所有者能解除门禁")
    func overwriteAdmission() async throws {
        let gate = CloudOverwriteAccess()
        #expect(gate.admitMutation())
        let id = try #require(gate.begin())
        #expect(!gate.admitMutation())
        #expect(gate.admitPersistenceWrite())
        gate.finishMutation()
        gate.sealWrites(id)
        #expect(!gate.admitPersistenceWrite())
        gate.finishMutation()
        await gate.waitForMutations()
        CloudOverwriteAccess.$owner.withValue(id) {
            #expect(gate.admitPersistenceWrite())
            gate.finishMutation()
        }
        CloudOverwriteAccess.$owner.withValue(id) { #expect(gate.allowsMutation) }
        gate.finish(UUID())
        #expect(!gate.allowsMutation)
        gate.finish(id)
        #expect(gate.allowsMutation)
    }

    @MainActor
    @Test("从主执行器发起合并也在后台读取和比较历史")
    func historyLoadsOffMainActor() async {
        let service = await Task.detached { ChatService(adapters: [:]) }.value
        let session = ChatSession(id: UUID(), name: "后台索引")
        let message = ChatMessage(role: .user, content: "同一段历史")
        service.chatSessionsSubject.send([session])
        let result = await SyncEngine.mergeSessions([SyncedSession(session: session, messages: [message])], chatService: service) { id in
            #expect(!Thread.isMainThread)
            #expect(id == session.id)
            return [message]
        }
        #expect(result.skipped == 1)
        #expect(result.imported == 0)
    }

    @MainActor
    @Test("安全备份抛错后恢复写权限与浏览状态")
    func overwriteFailureReleasesReadOnlyState() async {
        enum BackupError: Error { case failed }
        let manager = CloudSyncManager(safetyBackupCreator: { throw BackupError.failed })
        do {
            try await manager.withLocalOverwrite { _ in
                #expect(manager.isRestoringLocalData)
                #expect(manager.isReplacingWithCloudData)
                #expect(!CloudOverwriteAccess.shared.allowsMutation)
                try await manager.safetyBackupCreator()
            }
            Issue.record("预期安全备份抛错")
        } catch {
            #expect(error is BackupError)
        }
        #expect(!manager.isRestoringLocalData)
        #expect(!manager.isReplacingWithCloudData)
        #expect(CloudOverwriteAccess.shared.allowsMutation)
    }

    @MainActor
    @Test("旧 MCP 快照迟到时不回退当前配置")
    func mcpReloadOrdering() async {
        let manager = MCPManager.shared
        await manager.waitForInitialLoadIfNeeded()
        let first = await manager.configurationPersistenceWorker.load()
        let second = await manager.configurationPersistenceWorker.load()
        let stale = MCPManagerStoreSnapshot(servers: [], metadata: [:], signature: "旧快照",
                                            chatToolsEnabled: false, toolCallTitleEnabled: false)
        manager.applyBackgroundStoreResult(second)
        let expectedSignature = manager.configSnapshotSignature
        manager.applyBackgroundStoreResult(.init(revision: first.revision, snapshot: stale))
        #expect(manager.configSnapshotSignature == expectedSignature)
        #expect(manager.backgroundStoreRevision >= second.revision)
    }
}
