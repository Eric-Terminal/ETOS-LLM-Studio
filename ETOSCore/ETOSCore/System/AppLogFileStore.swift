// ============================================================================
// AppLogFileStore.swift
// ============================================================================
// ETOS LLM Studio
//
// 应用日志文件持久化与索引。
// ============================================================================

import Foundation
import os.log

actor AppLogFileStore {
    /// 目录仅需时间和通道。跳过请求与响应的大段转义字符串，打开单次运行时再解码正文。
    private struct EventHeader: Decodable {
        let timestamp: Date
        let channel: AppLogChannel
        let presentation: AppLogPresentation?
    }

    private enum SortOrder {
        case ascending
        case descending
    }

    private let logger = Logger(subsystem: "com.ETOS.LLM.Studio", category: "AppLogFileStore")
    private let fileManager: FileManager
    private let baseDirectory: URL
    private let retentionDays: Int
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private var dayFormatter: DateFormatter
    private var calendar: Calendar
    nonisolated let sessionDayKey: String
    private let sessionFileName: String
    private var didMigrateLegacyFiles = false
    private var sessionSummary: AppLogRunFile?
    private var lastRetentionPurgeDay: String?

    init(
        fileManager: FileManager = .default,
        baseDirectory: URL = StorageUtility.documentsDirectory.appendingPathComponent("AppLogs", isDirectory: true),
        retentionDays: Int = 15,
        calendar: Calendar = Calendar(identifier: .gregorian)
    ) {
        self.fileManager = fileManager
        self.baseDirectory = baseDirectory
        self.retentionDays = max(1, retentionDays)
        self.calendar = calendar

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder

        let dayFormatter = DateFormatter()
        dayFormatter.locale = Locale(identifier: "en_US_POSIX")
        dayFormatter.timeZone = calendar.timeZone
        dayFormatter.dateFormat = "yyyy-MM-dd"
        self.dayFormatter = dayFormatter

        let runFormatter = DateFormatter()
        runFormatter.locale = Locale(identifier: "en_US_POSIX")
        runFormatter.timeZone = calendar.timeZone
        runFormatter.dateFormat = "HH-mm-ss-SSS"
        let launchDate = Date()
        self.sessionDayKey = dayFormatter.string(from: launchDate)
        self.sessionFileName = "run-\(runFormatter.string(from: launchDate))-\(UUID().uuidString.lowercased()).jsonl"
    }

    func loadDayFolders(now: Date = Date()) -> [AppLogDayFolder] {
        do {
            try ensureBaseDirectory()
            try purgeExpiredFilesIfNeeded(now: now)

            let dayDirectories = try sortedDayDirectories(order: .descending)
            var folders: [AppLogDayFolder] = []

            for dayDirectory in dayDirectories {
                let day = dayDirectory.lastPathComponent
                let runFiles = try sortedRunFiles(in: dayDirectory, order: .descending)

                var runs: [AppLogRunFile] = []
                for runFileURL in runFiles {
                    guard !Task.isCancelled else { return [] }
                    runs.append(try makeRunSummary(fileURL: runFileURL, day: day))
                }

                let sortedRuns = runs.sorted { lhs, rhs in
                    if lhs.createdAt == rhs.createdAt {
                        return lhs.fileName > rhs.fileName
                    }
                    return lhs.createdAt > rhs.createdAt
                }
                if !sortedRuns.isEmpty {
                    folders.append(AppLogDayFolder(day: day, runs: sortedRuns))
                }
            }

            sessionSummary = folders
                .flatMap(\.runs)
                .first(where: { $0.relativePath == sessionRelativePath })
            return folders
        } catch is CancellationError {
            return []
        } catch {
            logger.error("加载日志目录索引失败: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    func loadEvents(for runFile: AppLogRunFile) -> [AppLogEvent] {
        do {
            try ensureBaseDirectory()
            try purgeExpiredFilesIfNeeded(now: Date())
            guard let fileURL = resolveFileURL(relativePath: runFile.relativePath) else {
                logger.error("日志路径非法，拒绝读取: \(runFile.relativePath, privacy: .public)")
                return []
            }
            guard fileManager.fileExists(atPath: fileURL.path) else { return [] }
            return try readEvents(from: fileURL)
        } catch is CancellationError {
            return []
        } catch {
            logger.error("读取日志文件失败: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    func deleteDayFolder(day: String) {
        do {
            try ensureBaseDirectory()
            guard dateFromDayFolderName(day) != nil else { return }
            let dayDirectory = baseDirectory.appendingPathComponent(day, isDirectory: true)
            guard fileManager.fileExists(atPath: dayDirectory.path) else { return }
            try fileManager.removeItem(at: dayDirectory)
            if day == sessionDayKey {
                sessionSummary = nil
            }
        } catch {
            logger.error("删除日志日期目录失败: \(error.localizedDescription, privacy: .public)")
        }
    }

    func deleteRunFile(relativePath: String) {
        do {
            try ensureBaseDirectory()
            guard let fileURL = resolveFileURL(relativePath: relativePath) else {
                logger.error("日志路径非法，拒绝删除: \(relativePath, privacy: .public)")
                return
            }
            guard fileURL.pathExtension == "jsonl" else { return }
            guard fileManager.fileExists(atPath: fileURL.path) else { return }

            try fileManager.removeItem(at: fileURL)
            try purgeEmptyDayDirectories()
            if relativePath == sessionRelativePath {
                sessionSummary = nil
            }
        } catch {
            logger.error("删除日志文件失败: \(error.localizedDescription, privacy: .public)")
        }
    }

    @discardableResult
    func append(_ event: AppLogEvent) -> AppLogRunFile? {
        do {
            try ensureBaseDirectory()
            try purgeExpiredFilesIfNeeded(now: event.timestamp)
            let fileURL = sessionLogFileURL()
            try ensureDirectory(fileURL.deletingLastPathComponent())
            let fileAlreadyExisted = fileManager.fileExists(atPath: fileURL.path)
            let appendedBytes = try append(event, to: fileURL)
            let summary = try updatedSessionSummary(
                appending: event,
                appendedBytes: appendedBytes,
                fileURL: fileURL,
                fileAlreadyExisted: fileAlreadyExisted
            )
            sessionSummary = summary
            return summary
        } catch {
            logger.error("追加日志失败: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    func clear(channel: AppLogChannel) {
        do {
            try ensureBaseDirectory()
            let files = try sortedLogFiles()
            for fileURL in files {
                let events = try readEvents(from: fileURL)
                let filtered = events.compactMap { $0.removingVisibility(in: channel) }
                try rewrite(events: filtered, to: fileURL)
            }
            try purgeEmptyDayDirectories()
            sessionSummary = nil
        } catch {
            logger.error("清理日志失败: \(error.localizedDescription, privacy: .public)")
        }
    }

    func clearAll() {
        do {
            if fileManager.fileExists(atPath: baseDirectory.path) {
                try fileManager.removeItem(at: baseDirectory)
            }
            didMigrateLegacyFiles = false
            sessionSummary = nil
            lastRetentionPurgeDay = nil
            try ensureBaseDirectory()
        } catch {
            logger.error("清空日志失败: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func ensureBaseDirectory() throws {
        if !fileManager.fileExists(atPath: baseDirectory.path) {
            try fileManager.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        }

        if !didMigrateLegacyFiles {
            try migrateLegacyFlatFilesIfNeeded()
            didMigrateLegacyFiles = true
        }
    }

    private func migrateLegacyFlatFilesIfNeeded() throws {
        let urls = try fileManager.contentsOfDirectory(
            at: baseDirectory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )

        for url in urls {
            let resourceValues = try? url.resourceValues(forKeys: [.isRegularFileKey])
            guard resourceValues?.isRegularFile == true else { continue }
            guard let dayDate = legacyDateFromFileName(url.lastPathComponent) else { continue }

            let day = dayFormatter.string(from: dayDate)
            let dayDirectory = baseDirectory.appendingPathComponent(day, isDirectory: true)
            try ensureDirectory(dayDirectory)

            let destination = makeLegacyDestinationURL(dayDirectory: dayDirectory, day: day)
            try fileManager.moveItem(at: url, to: destination)
        }
    }

    private func makeLegacyDestinationURL(dayDirectory: URL, day: String) -> URL {
        var candidate = dayDirectory.appendingPathComponent("legacy-\(day).jsonl", isDirectory: false)
        var index = 1
        while fileManager.fileExists(atPath: candidate.path) {
            candidate = dayDirectory.appendingPathComponent("legacy-\(day)-\(index).jsonl", isDirectory: false)
            index += 1
        }
        return candidate
    }

    private func ensureDirectory(_ directoryURL: URL) throws {
        if !fileManager.fileExists(atPath: directoryURL.path) {
            try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        }
    }

    private func append(_ event: AppLogEvent, to fileURL: URL) throws -> Int64 {
        let encoded = try encoder.encode(event)
        var line = Data()
        line.append(encoded)
        line.append(0x0A)

        if fileManager.fileExists(atPath: fileURL.path) {
            let handle = try FileHandle(forWritingTo: fileURL)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
        } else {
            try line.write(to: fileURL, options: .atomic)
        }
        return Int64(line.count)
    }

    private func updatedSessionSummary(
        appending event: AppLogEvent,
        appendedBytes: Int64,
        fileURL: URL,
        fileAlreadyExisted: Bool
    ) throws -> AppLogRunFile {
        if !fileAlreadyExisted {
            return AppLogRunFile(
                relativePath: sessionRelativePath,
                day: sessionDayKey,
                fileName: sessionFileName,
                createdAt: event.timestamp,
                updatedAt: event.timestamp,
                firstEventAt: event.timestamp,
                lastEventAt: event.timestamp,
                totalEventCount: 1,
                developerEventCount: event.isVisible(in: .developer) ? 1 : 0,
                userEventCount: event.isVisible(in: .user) ? 1 : 0,
                fileSizeBytes: appendedBytes
            )
        }

        guard let previous = sessionSummary else {
            return try makeRunSummary(fileURL: fileURL, day: sessionDayKey)
        }

        return AppLogRunFile(
            relativePath: previous.relativePath,
            day: previous.day,
            fileName: previous.fileName,
            createdAt: previous.createdAt,
            updatedAt: event.timestamp,
            firstEventAt: previous.firstEventAt ?? event.timestamp,
            lastEventAt: event.timestamp,
            totalEventCount: previous.totalEventCount + 1,
            developerEventCount: previous.developerEventCount + (event.isVisible(in: .developer) ? 1 : 0),
            userEventCount: previous.userEventCount + (event.isVisible(in: .user) ? 1 : 0),
            fileSizeBytes: previous.fileSizeBytes + appendedBytes
        )
    }

    private func makeRunSummary(fileURL: URL, day: String) throws -> AppLogRunFile {
        var firstEventAt: Date?
        var lastEventAt: Date?
        var totalCount = 0
        var developerCount = 0
        var userCount = 0
        try forEachRecord(EventHeader.self, from: fileURL) { header in
            if firstEventAt == nil { firstEventAt = header.timestamp }
            lastEventAt = header.timestamp
            totalCount += 1
            if header.channel == .developer || header.presentation == .requestTransaction { developerCount += 1 }
            if header.channel == .user || header.presentation == .requestTransaction { userCount += 1 }
        }
        let values = try? fileURL.resourceValues(
            forKeys: [.creationDateKey, .contentModificationDateKey, .fileSizeKey]
        )
        let dayDate = dateFromDayFolderName(day) ?? Date.distantPast
        let createdAt = values?.creationDate ?? firstEventAt ?? dayDate
        let updatedAt = values?.contentModificationDate ?? lastEventAt ?? createdAt

        return AppLogRunFile(
            relativePath: "\(day)/\(fileURL.lastPathComponent)",
            day: day,
            fileName: fileURL.lastPathComponent,
            createdAt: createdAt,
            updatedAt: updatedAt,
            firstEventAt: firstEventAt,
            lastEventAt: lastEventAt,
            totalEventCount: totalCount,
            developerEventCount: developerCount,
            userEventCount: userCount,
            fileSizeBytes: Int64(values?.fileSize ?? 0)
        )
    }

    private func readEvents(from fileURL: URL) throws -> [AppLogEvent] {
        var events: [AppLogEvent] = []
        try forEachRecord(AppLogEvent.self, from: fileURL) { events.append($0) }
        return events
    }

    private func forEachRecord<Record: Decodable>(
        _ type: Record.Type, from fileURL: URL, _ consume: (Record) -> Void
    ) throws {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        func decodeLine(_ line: Data) {
            guard !line.isEmpty else { return }
            do {
                consume(try decoder.decode(type, from: line))
            } catch {
                logger.warning("忽略无法解析的日志行: \(error.localizedDescription, privacy: .public)")
            }
        }

        // JSONL 的换行边界是字节 0x0A。按块查找，跨块的 UTF-8 字符和超长单行都等到行尾再解码。
        var line = Data()
        while let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            var start = chunk.startIndex
            while let end = chunk[start...].firstIndex(of: 0x0A) {
                line.append(contentsOf: chunk[start..<end])
                decodeLine(line)
                line.removeAll(keepingCapacity: true)
                start = chunk.index(after: end)
            }
            line.append(contentsOf: chunk[start...])
        }
        decodeLine(line)
    }

    private func rewrite(events: [AppLogEvent], to fileURL: URL) throws {
        if events.isEmpty {
            if fileManager.fileExists(atPath: fileURL.path) {
                try fileManager.removeItem(at: fileURL)
            }
            return
        }

        let encodedLines: [String] = try events.map { event in
            let data = try encoder.encode(event)
            return String(decoding: data, as: UTF8.self)
        }

        let content = encodedLines.joined(separator: "\n") + "\n"
        try content.write(to: fileURL, atomically: true, encoding: .utf8)
    }

    private func purgeExpiredFiles(now: Date) throws {
        let cutoffStart = oldestRetainedDay(now: now)
        let dayDirectories = try sortedDayDirectories(order: .ascending)

        for dayDirectory in dayDirectories {
            guard let dayDate = dateFromDayFolderName(dayDirectory.lastPathComponent) else { continue }
            let dayStart = calendar.startOfDay(for: dayDate)
            if dayStart < cutoffStart {
                try fileManager.removeItem(at: dayDirectory)
            }
        }

        try purgeEmptyDayDirectories()
    }

    private func purgeExpiredFilesIfNeeded(now: Date) throws {
        let day = dayFormatter.string(from: now)
        guard lastRetentionPurgeDay != day else { return }
        try purgeExpiredFiles(now: now)
        lastRetentionPurgeDay = day
    }

    private func purgeEmptyDayDirectories() throws {
        let dayDirectories = try sortedDayDirectories(order: .ascending)
        for dayDirectory in dayDirectories {
            let entries = try fileManager.contentsOfDirectory(
                at: dayDirectory,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )
            if entries.isEmpty {
                try fileManager.removeItem(at: dayDirectory)
            }
        }
    }

    private func oldestRetainedDay(now: Date) -> Date {
        let startToday = calendar.startOfDay(for: now)
        let daysToSubtract = retentionDays - 1
        return calendar.date(byAdding: .day, value: -daysToSubtract, to: startToday) ?? startToday
    }

    private func sortedLogFiles() throws -> [URL] {
        let dayDirectories = try sortedDayDirectories(order: .ascending)
        var files: [URL] = []
        for dayDirectory in dayDirectories {
            files.append(contentsOf: try sortedRunFiles(in: dayDirectory, order: .ascending))
        }
        return files
    }

    private func sortedDayDirectories(order: SortOrder = .ascending) throws -> [URL] {
        guard fileManager.fileExists(atPath: baseDirectory.path) else { return [] }

        let urls = try fileManager.contentsOfDirectory(
            at: baseDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )

        var directories = urls.filter { url in
            guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey]), values.isDirectory == true else {
                return false
            }
            return dateFromDayFolderName(url.lastPathComponent) != nil
        }
        directories.sort { lhs, rhs in
            lhs.lastPathComponent < rhs.lastPathComponent
        }

        if order == .descending {
            directories.reverse()
        }
        return directories
    }

    private func sortedRunFiles(in dayDirectory: URL, order: SortOrder = .ascending) throws -> [URL] {
        guard fileManager.fileExists(atPath: dayDirectory.path) else { return [] }

        let urls = try fileManager.contentsOfDirectory(
            at: dayDirectory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )

        var files = urls.filter { url in
            guard url.pathExtension == "jsonl" else { return false }
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey])
            return values?.isRegularFile == true
        }
        files.sort { lhs, rhs in
            lhs.lastPathComponent < rhs.lastPathComponent
        }

        if order == .descending {
            files.reverse()
        }
        return files
    }

    private func sessionLogFileURL() -> URL {
        baseDirectory
            .appendingPathComponent(sessionDayKey, isDirectory: true)
            .appendingPathComponent(sessionFileName, isDirectory: false)
    }

    nonisolated var sessionRelativePath: String {
        "\(sessionDayKey)/\(sessionFileName)"
    }

    private func resolveFileURL(relativePath: String) -> URL? {
        guard !relativePath.isEmpty else { return nil }
        guard !relativePath.hasPrefix("/") else { return nil }
        let resolved = baseDirectory.appendingPathComponent(relativePath, isDirectory: false)
        guard isInsideBaseDirectory(resolved) else { return nil }
        return resolved
    }

    private func isInsideBaseDirectory(_ url: URL) -> Bool {
        let basePath = baseDirectory.standardizedFileURL.path
        let targetPath = url.standardizedFileURL.path
        return targetPath == basePath || targetPath.hasPrefix(basePath + "/")
    }

    private func dateFromDayFolderName(_ folderName: String) -> Date? {
        dayFormatter.date(from: folderName)
    }

    private func legacyDateFromFileName(_ fileName: String) -> Date? {
        guard fileName.hasPrefix("app-log-") else { return nil }
        guard fileName.hasSuffix(".jsonl") else { return nil }

        let dayPart = fileName
            .replacingOccurrences(of: "app-log-", with: "")
            .replacingOccurrences(of: ".jsonl", with: "")

        return dayFormatter.date(from: dayPart)
    }
}
