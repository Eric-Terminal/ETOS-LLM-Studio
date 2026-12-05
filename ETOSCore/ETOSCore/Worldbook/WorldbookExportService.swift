// ============================================================================
// WorldbookExportService.swift
// ============================================================================
// WorldbookExportService 世界书模块
// - 提供世界书相关的数据处理能力
// - 支撑导入、导出与存储等流程
// ============================================================================

import Foundation

public enum WorldbookExportError: LocalizedError {
    case encodeFailed

    public var errorDescription: String? {
        switch self {
        case .encodeFailed:
            return NSLocalizedString("导出失败：无法序列化世界书数据。", comment: "Worldbook export encode failed error")
        }
    }
}

public struct WorldbookExportEnvelope: Codable, Sendable {
    public var version: Int
    public var type: String
    public var data: Worldbook

    public init(version: Int = 1, type: String = "lorebook", data: Worldbook) {
        self.version = version
        self.type = type
        self.data = data
    }
}

public struct WorldbookExportService {
    public init() {}

    public func exportWorldbook(_ worldbook: Worldbook) throws -> Data {
        // 旧库里的来源快照也在导出边界处理，用户无需重新导入或改写原书。
        var book = worldbook
        book.metadata = WorldbookInterchangeMetadata.book.compacted(book.metadata)
        for index in book.entries.indices {
            book.entries[index].metadata = WorldbookInterchangeMetadata.entry.compacted(book.entries[index].metadata)
        }
        let envelope = WorldbookExportEnvelope(data: book)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        do {
            return try encoder.encode(envelope)
        } catch {
            throw WorldbookExportError.encodeFailed
        }
    }

    public func suggestedFileName(for worldbook: Worldbook) -> String {
        let trimmed = worldbook.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? "worldbook" : trimmed
        let sanitized = sanitizeFileName(base)
        return "\(sanitized).lorebook.json"
    }

    private func sanitizeFileName(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\?%*|\"<>:")
        let collapsed = raw
            .components(separatedBy: invalid)
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return collapsed.isEmpty ? "worldbook" : collapsed
    }
}
