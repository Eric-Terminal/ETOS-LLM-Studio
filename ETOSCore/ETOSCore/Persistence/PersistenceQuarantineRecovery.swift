import Foundation
import GRDB

public typealias QuarantinedDatabaseKind = Persistence.QuarantinedDatabaseKind
public typealias QuarantinedDatabaseHealth = Persistence.QuarantinedDatabaseHealth
public typealias QuarantinedDatabaseItem = Persistence.QuarantinedDatabaseItem
public typealias QuarantinedDatabaseRestoreResult = Persistence.QuarantinedDatabaseRestoreResult

extension Persistence {
    public enum QuarantinedDatabaseHealth: Equatable, Sendable {
        case readable(sessionCount: Int, messageCount: Int, providerCount: Int, modelCount: Int, memoryCount: Int)
        case lockedOrEncrypted
        case unreadable(reason: String)
    }

    public struct QuarantinedDatabaseItem: Identifiable, Equatable, Sendable {
        public let id: String
        public let kind: QuarantinedDatabaseKind
        public let fileName: String
        public let quarantinedAt: Date
        public let totalBytes: Int64
        public let hasWriteAheadLog: Bool
        public let health: QuarantinedDatabaseHealth

        public var localizedSummary: String {
            switch health {
            case let .readable(sessions, messages, providers, models, memories):
                switch kind {
                case .chat: String(format: NSLocalizedString("%lld 个对话 · %lld 条消息", comment: ""), Int64(sessions), Int64(messages))
                case .config: String(format: NSLocalizedString("%lld 个提供商 · %lld 个模型", comment: ""), Int64(providers), Int64(models))
                case .memory: String(format: NSLocalizedString("%lld 条记忆", comment: ""), Int64(memories))
                }
            case .lockedOrEncrypted: NSLocalizedString("数据库已锁定或需要其他主密码。", comment: "")
            case .unreadable(let reason): reason
            }
        }
    }

    public struct QuarantinedDatabaseRestoreResult: Equatable, Sendable {
        public let kind: QuarantinedDatabaseKind
        public let restoredMessage: String
        public let archivedPreviousActiveDatabaseFileName: String?
    }

    struct QuarantineEntry {
        let kind: QuarantinedDatabaseKind
        let url: URL
        let modified: Date
        let bytes: Int64
        let hasWAL: Bool
        var id: String { kind.rawValue + "/" + url.lastPathComponent }

        func item(health: QuarantinedDatabaseHealth) -> QuarantinedDatabaseItem {
            QuarantinedDatabaseItem(id: id, kind: kind, fileName: url.lastPathComponent,
                                    quarantinedAt: Persistence.quarantineDate(for: self), totalBytes: bytes,
                                    hasWriteAheadLog: hasWAL, health: health)
        }
    }

    static func quarantineDirectory(for kind: QuarantinedDatabaseKind) throws -> URL {
        let parent = databaseURL(for: kind).deletingLastPathComponent().lastPathComponent
        return try LocalDebugFileAccess(root: documentsDirectory).url(for: parent + "/DatabaseQuarantine")
    }

    static func parseQuarantineID(_ id: String) throws -> (kind: QuarantinedDatabaseKind, name: String) {
        let parts = id.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let kind = QuarantinedDatabaseKind(rawValue: String(parts[0])) else {
            throw DatabaseRecoveryError.invalidArchive
        }
        let name = String(parts[1])
        guard name.hasSuffix(".sqlite"), !name.hasPrefix("."), !name.contains("\\"),
              !name.contains(".."), !name.contains("\0") else { throw DatabaseRecoveryError.invalidArchive }
        return (kind, name)
    }

    static func quarantineEntry(id: String) throws -> QuarantineEntry {
        let (kind, name) = try parseQuarantineID(id)
        let directory = try quarantineDirectory(for: kind)
        let url = directory.appendingPathComponent(name)
        var bytes: Int64 = 0
        var hasWAL = false
        var modified: Date?
        for suffix in ["", "-wal", "-shm"] {
            let component = URL(fileURLWithPath: url.path + suffix)
            guard let attributes = try attributesIfPresent(at: component) else {
                if suffix.isEmpty { throw DatabaseRecoveryError.invalidArchive }
                continue
            }
            // 检查链接本身，包含悬空的侧文件链接。任何一项异常都拒绝整个文件组。
            guard attributes[.type] as? FileAttributeType == .typeRegular else { throw DatabaseRecoveryError.invalidArchive }
            bytes += (attributes[.size] as? NSNumber)?.int64Value ?? 0
            if suffix.isEmpty { modified = attributes[.modificationDate] as? Date }
            if suffix == "-wal" { hasWAL = true }
        }
        return QuarantineEntry(kind: kind, url: url, modified: modified ?? .distantPast, bytes: bytes, hasWAL: hasWAL)
    }

    static func quarantineEntries(excluding ignored: Set<String> = []) -> [QuarantineEntry] {
        QuarantinedDatabaseKind.allCases.flatMap { kind -> [QuarantineEntry] in
            guard let directory = try? quarantineDirectory(for: kind),
                  let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return [] }
            return names.compactMap { name in
                guard name.hasSuffix(".sqlite") else { return nil }
                let id = kind.rawValue + "/" + name
                guard !ignored.contains(id) else { return nil }
                return try? quarantineEntry(id: id)
            }
        }
    }

    public static func totalQuarantinedDatabaseBytes() -> Int64 {
        databaseReplacementLock.withLock { quarantineEntries().reduce(0) { $0 + $1.bytes } }
    }

    public static func listQuarantinedDatabases() -> [QuarantinedDatabaseItem] {
        databaseReplacementLock.withLock {
            quarantineEntries().map { entry in
                let health: QuarantinedDatabaseHealth
                do {
                    health = try withQuarantineWorkingDirectory { directory in
                        let copy = directory.appendingPathComponent("inspect.sqlite")
                        try copySQLiteFileAndSidecarsIfExists(at: entry.url, to: copy)
                        let encrypted = try readableQuarantineEncryption(at: copy)
                        return try quarantineStatistics(at: copy, kind: entry.kind, encrypted: encrypted)
                    }
                } catch {
                    let code = (error as? DatabaseError)?.resultCode
                    let protectedFile = (error as? CocoaError)?.code == .fileReadNoPermission
                    // SQLCipher 页和受损文件头可能给出同一个 NOTADB；不把可能的密文描述为损坏。
                    if (code == .SQLITE_NOTADB && entry.bytes >= 512) || code == .SQLITE_BUSY || code == .SQLITE_LOCKED ||
                        code == .SQLITE_PERM || code == .SQLITE_AUTH || protectedFile ||
                        (error as? DatabaseEncryptionManager.DatabaseEncryptionError) == .passphraseUnavailable {
                        health = .lockedOrEncrypted
                    } else {
                        health = .unreadable(reason: NSLocalizedString("无法读取隔离数据库。", comment: ""))
                    }
                }
                return entry.item(health: health)
            }.sorted { $0.quarantinedAt == $1.quarantinedAt ? $0.id < $1.id : $0.quarantinedAt > $1.quarantinedAt }
        }
    }

    static func quarantineDate(for entry: QuarantineEntry) -> Date {
        let name = entry.url.deletingPathExtension().lastPathComponent
        let prefix = entry.kind.rawValue + "-store-"
        guard name.hasPrefix(prefix) else { return entry.modified }
        // 历史归档使用秒精度；新归档在 Z 后附 UUID，以免同秒归档发生冲突。
        let timestamp = name.dropFirst(prefix.count)
        guard let end = timestamp.firstIndex(of: "Z") else { return entry.modified }
        let stamp = timestamp[..<end].split(separator: "T")
        guard stamp.count == 2 else { return entry.modified }
        let time = stamp[1].replacingOccurrences(of: "-", with: ":")
        return parseISO8601Date("\(stamp[0])T\(time)Z") ?? entry.modified
    }

    static func withQuarantineWorkingDirectory<T>(_ operation: (URL) throws -> T) throws -> T {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ETOS-Recovery-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        return try operation(directory)
    }

    static func readableQuarantineEncryption(at url: URL) throws -> Bool {
        do {
            try checkDatabaseIntegrity(at: url, encrypted: false)
            return false
        } catch let error as DatabaseError where error.resultCode == .SQLITE_NOTADB {
            guard DatabaseEncryptionManager.shared.hasAvailablePassphrase else { throw error }
            try checkDatabaseIntegrity(at: url, encrypted: true)
            return true
        }
    }

    static func quarantineStatistics(at url: URL, kind: QuarantinedDatabaseKind, encrypted: Bool) throws -> QuarantinedDatabaseHealth {
        let configuration = encrypted ? makeEncryptedDatabaseConfiguration(readonly: true) : makePlainDatabaseConfiguration(readonly: true)
        let queue = try DatabaseQueue(path: url.path, configuration: configuration)
        defer { try? queue.close() }
        return try queue.read { db in
            func count(_ table: String, filter: String = "") throws -> Int {
                guard try db.tableExists(table) else { return 0 }
                return try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table.quotedDatabaseIdentifier) \(filter)") ?? 0
            }
            switch kind {
            case .chat:
                guard try db.tableExists("sessions") else { throw DatabaseRecoveryError.unsupportedSchema }
                let columns = Set(try db.columns(in: "sessions").map(\.name))
                var conditions: [String] = []
                if columns.contains("is_temporary") { conditions.append("is_temporary = 0") }
                if columns.contains("container_session_id") { conditions.append("container_session_id IS NULL") }
                let filter = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")
                return try .readable(sessionCount: count("sessions", filter: filter), messageCount: count("messages"),
                                     providerCount: 0, modelCount: 0, memoryCount: 0)
            case .config, .memory:
                let table = kind == .config ? "providers" : "memory_items"
                guard try db.tableExists(table) || (db.tableExists("json_blobs") && !db.tableExists(kind == .config ? "memory_items" : "providers")) else {
                    throw DatabaseRecoveryError.unsupportedSchema
                }
                let providerCount = try count("providers")
                if kind == .config, providerCount == 0, try db.tableExists("json_blobs"),
                   let legacy = try? legacyQuarantineProviders(in: db), !legacy.isEmpty {
                    return .readable(sessionCount: 0, messageCount: 0, providerCount: legacy.count,
                                     modelCount: legacy.reduce(0) { $0 + $1.models.count }, memoryCount: 0)
                }
                return try .readable(sessionCount: 0, messageCount: 0, providerCount: providerCount,
                                     modelCount: count("provider_models"), memoryCount: count("memory_items"))
            }
        }
    }

    public static func deleteQuarantinedDatabase(id: String) throws {
        try withLocalizedRecoveryErrors {
            try databaseReplacementLock.withLock {
                let entry = try quarantineEntry(id: id)
                let trash = try stageQuarantineFilesForRemoval([entry])
                for directory in trash { try FileManager.default.removeItem(at: directory) }
                persistCurrentQuarantineDismissals(removing: [id])
            }
        }
    }

    /// 所有分库的文件组均移出列表后才允许实际删除；中途失败时按相反顺序归位。
    static func stageQuarantineFilesForRemoval(_ entries: [QuarantineEntry]) throws -> [URL] {
        let manager = FileManager.default
        var directories: [URL] = []
        var moved: [(from: URL, to: URL)] = []
        do {
            for entry in entries {
                let trash = entry.url.deletingLastPathComponent().appendingPathComponent("." + UUID().uuidString)
                try manager.createDirectory(at: trash, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                directories.append(trash)
                for suffix in ["-wal", "-shm", ""] {
                    let from = URL(fileURLWithPath: entry.url.path + suffix)
                    if !suffix.isEmpty, try attributesIfPresent(at: from) == nil { continue }
                    let to = trash.appendingPathComponent(from.lastPathComponent)
                    try manager.moveItem(at: from, to: to)
                    moved.append((from, to))
                }
            }
        } catch {
            var rollbackError: Error?
            for file in moved.reversed() {
                do { try manager.moveItem(at: file.to, to: file.from) }
                catch { rollbackError = rollbackError ?? error }
            }
            if let rollbackError { throw rollbackError }
            for directory in directories { try? manager.removeItem(at: directory) }
            throw error
        }
        return directories
    }
}
