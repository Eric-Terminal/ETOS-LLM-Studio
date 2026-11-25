import Foundation

public enum ProviderResponseFieldCategory: String, CaseIterable, Sendable {
    case content, tokenUsage, controlAndDiagnostics
}

extension MessageTokenUsage {
    static func cacheWriteTotal(fiveMinutes: Int?, oneHour: Int?) -> Int? {
        guard fiveMinutes != nil || oneHour != nil else { return nil }
        let (sum, overflow) = (fiveMinutes ?? 0).addingReportingOverflow(oneHour ?? 0)
        return overflow ? nil : sum
    }
}

public enum ProviderResponseFieldKind: String, Codable, CaseIterable, Hashable, Sendable {
    case content, reasoningContent
    case promptTokens, uncachedInputTokens, completionTokens, thinkingTokens, totalTokens
    case cacheReadTokens, cacheWriteTokens, cacheWriteFiveMinuteTokens, cacheWriteOneHourTokens
    case finishReason, errorMessage

    public var category: ProviderResponseFieldCategory {
        switch self {
        case .content, .reasoningContent: .content
        case .finishReason, .errorMessage: .controlAndDiagnostics
        default: .tokenUsage
        }
    }

    var usageKey: WritableKeyPath<MessageTokenUsage, Int?>? {
        switch self {
        case .promptTokens: \.promptTokens
        case .uncachedInputTokens: \.uncachedInputTokens
        case .completionTokens: \.completionTokens
        case .thinkingTokens: \.thinkingTokens
        case .totalTokens: \.totalTokens
        case .cacheReadTokens: \.cacheReadTokens
        case .cacheWriteTokens: \.cacheWriteTokens
        case .cacheWriteFiveMinuteTokens: \.cacheWriteFiveMinuteTokens
        case .cacheWriteOneHourTokens: \.cacheWriteOneHourTokens
        default: nil
        }
    }
}

public enum ProviderResponsePathError: Error, LocalizedError {
    case emptySegment, invalidIndex, whitespace

    public var errorDescription: String? {
        switch self {
        case .emptySegment:
            NSLocalizedString(
                "responseFields.invalidSegment",
                value: "Enter a key between each dot and at both ends of the path.",
                comment: ""
            )
        case .invalidIndex:
            NSLocalizedString(
                "responseFields.invalidIndex",
                value: "Use a nonnegative index in square brackets, for example choices[0].",
                comment: ""
            )
        case .whitespace:
            NSLocalizedString(
                "responseFields.invalidWhitespace",
                value: "Remove spaces, line breaks and control characters from the path.",
                comment: ""
            )
        }
    }
}

public struct ProviderResponseFieldMappings: Codable, Hashable, Sendable {
    private var paths: [String: [String]] = [:]
    public static let empty = Self()
    public init() {}
    public var isEmpty: Bool { paths.isEmpty }
    // 唯一的写入入口已经规范化；流式请求可以直接复用这份不可变快照。
    public var normalized: Self { self }

    public subscript(kind: ProviderResponseFieldKind) -> [String] {
        get { paths[kind.rawValue] ?? [] }
        set {
            var seen = Set<String>()
            let ordered = newValue.compactMap { try? Self.normalizePath($0) }.filter { seen.insert($0).inserted }
            paths[kind.rawValue] = ordered.isEmpty ? nil : ordered
        }
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.singleValueContainer().decode([String: [String]].self)
        for (key, value) in values {
            if let kind = ProviderResponseFieldKind(rawValue: key) {
                self[kind] = value
            }
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(paths)
    }

    public static func validationError(for path: String) -> String? {
        do {
            _ = try normalizePath(path)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    public static func normalizePath(_ path: String) throws -> String {
        guard path.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.union(.controlCharacters)) == nil else {
            throw ProviderResponsePathError.whitespace
        }
        var segments: [Substring] = []
        for segment in path.split(separator: ".", omittingEmptySubsequences: false) {
            guard !segment.isEmpty else { throw ProviderResponsePathError.emptySegment }
            let key = segment.prefix { $0 != "[" && $0 != "]" }
            guard !key.isEmpty else { throw ProviderResponsePathError.invalidIndex }
            segments.append(key)
            var suffix = segment.dropFirst(key.count)
            while !suffix.isEmpty {
                guard suffix.first == "[", let end = suffix.firstIndex(of: "]") else {
                    throw ProviderResponsePathError.invalidIndex
                }
                let digits = suffix[suffix.index(after: suffix.startIndex)..<end]
                guard !digits.isEmpty, digits.utf8.allSatisfy({ (48...57).contains($0) }),
                      let index = Int(digits) else { throw ProviderResponsePathError.invalidIndex }
                segments.append(Substring(String(index)))
                suffix = suffix[suffix.index(after: end)...]
            }
        }
        guard !segments.isEmpty else { throw ProviderResponsePathError.emptySegment }
        return segments.joined(separator: ".")
    }
}
