// ============================================================================
// MCPToolResultFormatter.swift
// ============================================================================
// 统一整理 MCP 工具结果的展示内容：
// - 提取适合折叠态展示的摘要
// - 优先抽取 MCP 标准包裹中的正文文本
// - 保留可读性更好的原始返回文本
// ============================================================================

import Foundation

public struct MCPToolResultDisplayModel: Equatable, Sendable {
    public let summaryText: String
    public let primaryContentText: String?
    public let rawDisplayText: String
    public let isStructuredMCPEnvelope: Bool
    public let shouldShowRawSection: Bool

    public init(
        summaryText: String,
        primaryContentText: String?,
        rawDisplayText: String,
        isStructuredMCPEnvelope: Bool,
        shouldShowRawSection: Bool
    ) {
        self.summaryText = summaryText
        self.primaryContentText = primaryContentText
        self.rawDisplayText = rawDisplayText
        self.isStructuredMCPEnvelope = isStructuredMCPEnvelope
        self.shouldShowRawSection = shouldShowRawSection
    }
}

/// Widget 内联展示使用的宽高比。
public struct ToolWidgetAspectRatio: Equatable, Sendable {
    public static let standard = ToolWidgetAspectRatio(rawValue: "4:3", width: 4, height: 3)

    public let rawValue: String
    public let width: Double
    public let height: Double

    public var value: Double {
        width / height
    }

    public init?(rawValue: String) {
        let components = rawValue.split(separator: ":", omittingEmptySubsequences: false)
        guard components.count == 2 else { return nil }

        let widthText = String(components[0]).trimmingCharacters(in: .whitespacesAndNewlines)
        let heightText = String(components[1]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let width = Double(widthText),
              let height = Double(heightText),
              width.isFinite,
              height.isFinite,
              width > 0,
              height > 0 else {
            return nil
        }

        let value = width / height
        guard value.isFinite, value > 0 else {
            return nil
        }

        self.init(rawValue: "\(widthText):\(heightText)", width: width, height: height)
    }

    private init(rawValue: String, width: Double, height: Double) {
        self.rawValue = rawValue
        self.width = width
        self.height = height
    }
}

/// Widget 工具的可渲染载荷。
public enum ToolWidgetPresentation: String, Codable, Sendable {
    case inline, floating
}

public enum ToolWidgetAction: String, Codable, Sendable {
    case create, edit, read
}

public struct ToolWidgetPayload: Equatable, Sendable {
    public let widgetID: String
    public let version: Int
    public let action: ToolWidgetAction
    public let presentation: ToolWidgetPresentation
    public let appliedEdits: Int?
    public let title: String?
    public let widgetCode: String
    public let loadingMessages: [String]
    public let inlineAspectRatio: ToolWidgetAspectRatio

    public init(
        title: String?,
        widgetCode: String,
        loadingMessages: [String] = [],
        inlineAspectRatio: ToolWidgetAspectRatio = .standard,
        widgetID: String = "",
        version: Int = 1,
        action: ToolWidgetAction = .create,
        presentation: ToolWidgetPresentation = .inline,
        appliedEdits: Int? = nil
    ) {
        self.title = title
        self.widgetCode = widgetCode
        self.loadingMessages = loadingMessages
        self.inlineAspectRatio = inlineAspectRatio
        self.widgetID = widgetID
        self.version = version
        self.action = action
        self.presentation = presentation
        self.appliedEdits = appliedEdits
    }

    public var resolvedTitle: String {
        if let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            return trimmed
        }
        return NSLocalizedString("可视化 Widget", comment: "网页卡片默认标题")
    }

    public var versionBadgeText: String {
        String(
            format: NSLocalizedString("widget.version.badge", value: "v%ld", comment: "网页卡片紧凑版本号角标"),
            version
        )
    }

    public var versionedTitle: String {
        String(format: NSLocalizedString("%@ · v%ld", comment: "网页卡片标题及版本"), resolvedTitle, version)
    }
}

/// 从工具参数或工具结果中提取 Widget 载荷。
public enum ToolWidgetPayloadParser {
    public static func parse(from rawText: String, fallbackWidgetID: String? = nil) -> ToolWidgetPayload? {
        guard let dictionary = try? JSONDecoder().decode([String: JSONValue].self, from: Data(rawText.utf8)),
              dictionary["action"] != .string("read") else { return nil }
        if let payload = payload(from: dictionary, fallbackWidgetID: fallbackWidgetID) {
            return payload
        }

        if case .dictionary(let input)? = dictionary["input"],
           let payload = payload(from: input, fallbackWidgetID: fallbackWidgetID) {
            return payload
        }

        return nil
    }

    private static func payload(from dictionary: [String: JSONValue], fallbackWidgetID: String?) -> ToolWidgetPayload? {
        let action: ToolWidgetAction
        if let field = dictionary["action"] {
            guard case .string(let name) = field, let parsed = ToolWidgetAction(rawValue: name), parsed != .read else { return nil }
            action = parsed
        } else {
            action = .create
        }
        let widgetCodeKeys = ["widget_code", "widgetCode", "widget_html", "widgetHtml", "html"]
        guard let widgetCode = widgetCodeKeys.lazy.compactMap({ key -> String? in
            guard case .string(let code)? = dictionary[key],
                  action == .edit || !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return code
        }).first else {
            return nil
        }

        let title = firstNonEmptyString(for: ["title", "name"], in: dictionary)
        let loadingMessages = stringArray(for: ["loading_messages", "loadingMessages"], in: dictionary)
        let inlineAspectRatio = firstNonEmptyString(
            for: ["inline_aspect_ratio", "inlineAspectRatio", "aspect_ratio", "aspectRatio"],
            in: dictionary
        ).flatMap(ToolWidgetAspectRatio.init(rawValue:)) ?? .standard

        let version: Int
        if case .int(let number)? = dictionary["version"], number > 0 { version = number } else { version = 1 }
        let appliedEdits: Int?
        if case .int(let count)? = dictionary["applied_edits"] { appliedEdits = count } else { appliedEdits = nil }
        return ToolWidgetPayload(
            title: title,
            widgetCode: widgetCode,
            loadingMessages: loadingMessages,
            inlineAspectRatio: inlineAspectRatio,
            widgetID: firstNonEmptyString(for: ["widget_id"], in: dictionary) ?? fallbackWidgetID ?? "",
            version: version,
            action: action,
            presentation: firstNonEmptyString(for: ["presentation"], in: dictionary).flatMap(ToolWidgetPresentation.init(rawValue:)) ?? .inline,
            appliedEdits: appliedEdits
        )
    }

    private static func firstNonEmptyString(
        for keys: [String],
        in dictionary: [String: JSONValue]
    ) -> String? {
        for key in keys {
            guard case .string(let raw)? = dictionary[key] else { continue }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return nil
    }

    private static func stringArray(for keys: [String], in dictionary: [String: JSONValue]) -> [String] {
        for key in keys {
            guard let value = dictionary[key] else { continue }
            switch value {
            case .array(let items):
                let normalized = items.compactMap { item -> String? in
                    guard case .string(let raw) = item else { return nil }
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    return trimmed.isEmpty ? nil : trimmed
                }
                if !normalized.isEmpty {
                    return normalized
                }
            case .string(let raw):
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return [trimmed]
                }
            default:
                continue
            }
        }
        return []
    }
}

public enum MCPToolResultFormatter {
    /// MCP 的 `isError` 是协议级执行结果，不能依赖工具正文中的自然语言判断。
    public static func isErrorResult(_ rawResult: String) -> Bool {
        let trimmedRaw = rawResult.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmedRaw.data(using: .utf8),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data),
              case .dictionary(let dictionary) = value,
              case .bool(let isError)? = dictionary["isError"] else {
            return false
        }
        return isError
    }

    public static func displayModel(from rawResult: String, summaryLimit: Int = 90) -> MCPToolResultDisplayModel {
        let trimmedRaw = rawResult.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRaw.isEmpty else {
            return MCPToolResultDisplayModel(
                summaryText: "",
                primaryContentText: nil,
                rawDisplayText: "",
                isStructuredMCPEnvelope: false,
                shouldShowRawSection: false
            )
        }

        guard let data = trimmedRaw.data(using: .utf8) else {
            return plainTextFallbackModel(from: trimmedRaw, summaryLimit: summaryLimit)
        }

        let jsonValue: JSONValue
        do {
            jsonValue = try JSONDecoder().decode(JSONValue.self, from: data)
        } catch {
            return plainTextFallbackModel(from: trimmedRaw, summaryLimit: summaryLimit)
        }

        let isStructuredEnvelope = hasStructuredEnvelope(jsonValue)
        let primaryContent = primaryContent(from: jsonValue)
        let rawDisplayText = prettyPrintedText(from: jsonValue)
        let summaryText = primaryContent.map { truncatedSingleLine($0, limit: summaryLimit) }
            ?? structuredSummary(for: jsonValue, summaryLimit: summaryLimit)
            ?? truncatedSingleLine(trimmedRaw, limit: summaryLimit)

        let shouldShowRawSection: Bool
        if rawDisplayText.isEmpty {
            shouldShowRawSection = false
        } else if let primaryContent {
            shouldShowRawSection = normalizedComparisonText(primaryContent) != normalizedComparisonText(rawDisplayText)
        } else {
            shouldShowRawSection = true
        }

        return MCPToolResultDisplayModel(
            summaryText: summaryText,
            primaryContentText: primaryContent,
            rawDisplayText: rawDisplayText,
            isStructuredMCPEnvelope: isStructuredEnvelope,
            shouldShowRawSection: shouldShowRawSection
        )
    }

    private static func plainTextFallbackModel(from trimmedRaw: String, summaryLimit: Int) -> MCPToolResultDisplayModel {
        MCPToolResultDisplayModel(
            summaryText: truncatedSingleLine(trimmedRaw, limit: summaryLimit),
            primaryContentText: trimmedRaw,
            rawDisplayText: trimmedRaw,
            isStructuredMCPEnvelope: false,
            shouldShowRawSection: false
        )
    }

    private static func hasStructuredEnvelope(_ value: JSONValue) -> Bool {
        guard case .dictionary(let dictionary) = value,
              case .array? = dictionary["content"] else {
            return false
        }
        return true
    }

    private static func primaryContent(from value: JSONValue) -> String? {
        if let envelopeText = envelopePrimaryText(from: value) {
            return envelopeText
        }

        guard case .string(let text) = value else {
            return nil
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func envelopePrimaryText(from value: JSONValue) -> String? {
        guard case .dictionary(let dictionary) = value,
              case .array(let contentItems)? = dictionary["content"],
              let firstItem = contentItems.first,
              case .dictionary(let payload) = firstItem,
              case .string(let text)? = payload["text"] else {
            return nil
        }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func structuredSummary(for value: JSONValue, summaryLimit: Int) -> String? {
        switch value {
        case .dictionary(let dictionary):
            if case .array(let contentItems)? = dictionary["content"] {
                return String(
                    format: NSLocalizedString("返回 MCP 内容（%d 段）", comment: "MCP structured content summary"),
                    contentItems.count
                )
            }
            return String(
                format: NSLocalizedString("返回 JSON 数据（%d 个字段）", comment: "JSON object summary"),
                dictionary.count
            )
        case .array(let array):
            return String(
                format: NSLocalizedString("返回 JSON 数组（%d 项）", comment: "JSON array summary"),
                array.count
            )
        case .bool:
            return NSLocalizedString("返回 JSON 布尔值", comment: "JSON Boolean summary")
        case .int, .double:
            return NSLocalizedString("返回 JSON 数值", comment: "JSON number summary")
        case .null:
            return NSLocalizedString("返回空值", comment: "JSON null summary")
        case .string(let text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : truncatedSingleLine(trimmed, limit: summaryLimit)
        }
    }

    private static func prettyPrintedText(from value: JSONValue) -> String {
        switch value {
        case .dictionary, .array:
            let object = value.toAny()
            guard JSONSerialization.isValidJSONObject(object),
                  let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]),
                  let string = String(data: data, encoding: .utf8) else {
                return value.prettyPrintedCompact()
            }
            return string
        case .string(let text):
            return text
        case .int, .double, .bool, .null:
            return value.prettyPrintedCompact()
        }
    }

    private static func truncatedSingleLine(_ text: String, limit: Int) -> String {
        let normalized = text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        guard normalized.count > limit else {
            return normalized
        }
        return String(normalized.prefix(limit)) + "..."
    }

    private static func normalizedComparisonText(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
