import Foundation

enum ToolWidgetEngine {
    struct Result: Sendable {
        let json: String
        let snapshot: ToolWidgetPayload?
    }

    private struct Arguments: Decodable {
        struct Edit: Decodable {
            let old_text: String
            let new_text: String
            let replace_all: Bool?
        }
        let action: ToolWidgetAction?
        let widget_id: String?
        let widget_code: String?
        let edits: [Edit]?
        let title: String?
        let inline_aspect_ratio: String?
        let loading_messages: [String]?
        let presentation: ToolWidgetPresentation?
        let start_line: Int?
        let end_line: Int?
    }

    static func execute(_ json: String, messages: [ChatMessage]) throws -> Result {
        guard let args = try? JSONDecoder().decode(Arguments.self, from: Data(json.utf8)) else {
            throw AppToolExecutionError.invalidArguments(NSLocalizedString("widget.arguments.invalid", value: "Invalid Widget arguments. Use action create, edit or read, presentation inline or floating, and the field types specified in the schema.", comment: "网页卡片参数校验"))
        }
        let latest = ToolWidgetHistoryResolver.latest(in: messages)
        let action = args.action ?? .create
        let id = args.widget_id?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let base = latest[id]
        if action == .edit || (action == .read && !id.isEmpty), base == nil {
            let available = latest.values.sorted { $0.widgetID < $1.widgetID }.map { widget in
                widget.title.map { "\(widget.widgetID) (\($0))" } ?? widget.widgetID
            }
            let reason = id.isEmpty
                ? NSLocalizedString("widget.edit.id", value: "Editing requires widget_id.", comment: "缺少卡片 ID")
                : String(format: NSLocalizedString("widget.id.missing", value: "Widget %@ is unavailable on this branch.", comment: "找不到卡片"), id)
            let hint = available.isEmpty ? "" : String(format: NSLocalizedString("widget.id.available", value: " Available Widgets: %@", comment: "可用卡片"), available.joined(separator: ", "))
            throw AppToolExecutionError.invalidArguments(reason + hint)
        }
        if action == .read {
            let value: JSONValue
            if let base {
                value = try read(base, start: args.start_line, end: args.end_line)
            } else {
                value = .array(latest.values.sorted { $0.widgetID < $1.widgetID }.map { .dictionary($0.summaryFields) })
            }
            return Result(json: try ToolWidgetContextProjection.encode(value), snapshot: nil)
        }

        let inherited = action == .edit ? base : nil
        let ratio: ToolWidgetAspectRatio
        if let raw = args.inline_aspect_ratio?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            guard let parsed = ToolWidgetAspectRatio(rawValue: raw) else {
                throw AppToolExecutionError.invalidArguments(NSLocalizedString("widget.ratio.invalid", value: "inline_aspect_ratio must be width:height with two positive finite numbers, for example 4:3.", comment: "非法画幅"))
            }
            ratio = parsed
        } else {
            ratio = inherited?.inlineAspectRatio ?? .standard
        }
        let title = (args.title ?? inherited?.title)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedTitle = title?.isEmpty == true ? nil : title
        let loading = args.loading_messages?.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            ?? inherited?.loadingMessages ?? []
        let presentation = args.presentation ?? .inline
        let code: String
        let edits = args.edits ?? []
        if let inherited {
            if edits.isEmpty, let full = args.widget_code, !full.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw AppToolExecutionError.invalidArguments(NSLocalizedString("widget.edit.rewrite", value: "Supply edits for a partial change. Use action=create for a full rewrite.", comment: "整份重写需使用 create"))
            }
            guard !edits.isEmpty || normalizedTitle != inherited.title || ratio != inherited.inlineAspectRatio
                    || loading != inherited.loadingMessages || (args.presentation != nil && presentation != inherited.presentation) else {
                throw AppToolExecutionError.invalidArguments(NSLocalizedString("widget.edit.empty", value: "Provide at least one edit or change title, inline_aspect_ratio, loading_messages or presentation.", comment: "空修改"))
            }
            code = try apply(edits, to: inherited.widgetCode)
        } else {
            guard let full = args.widget_code, !full.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AppToolExecutionError.invalidArguments(NSLocalizedString("错误：show_widget 的 widget_code 不能为空。", value: "Creating a Widget requires nonempty widget_code.", comment: "创建卡片需要源码"))
            }
            code = full
        }

        guard (base?.version ?? 0) < Int.max else {
            throw AppToolExecutionError.invalidArguments(NSLocalizedString("widget.version.limit", value: "This Widget has reached the version limit. Create a Widget with a new ID.", comment: "版本号超出范围"))
        }
        var widgetID = id
        if widgetID.isEmpty {
            repeat { widgetID = "w_" + UUID().uuidString.lowercased().prefix(8) } while latest[widgetID] != nil
        }
        let snapshot = ToolWidgetPayload(title: normalizedTitle, widgetCode: code, loadingMessages: loading,
                                         inlineAspectRatio: ratio, widgetID: widgetID, version: (base?.version ?? 0) + 1,
                                         action: action, presentation: presentation, appliedEdits: action == .edit ? edits.count : nil)
        return Result(json: try ToolWidgetContextProjection.encode(.dictionary(snapshot.resultFields)), snapshot: snapshot)
    }

    private static func apply(_ edits: [Arguments.Edit], to source: String) throws -> String {
        // 使用字面 UTF-16 匹配，保留空白、CRLF 与 Unicode 组合形式；每一项只匹配上一项的输出。
        var source = source as NSString
        for (index, edit) in edits.enumerated() {
            let step = index + 1
            guard !edit.old_text.isEmpty else {
                throw AppToolExecutionError.invalidArguments(String(format: NSLocalizedString("widget.edit.old.empty", value: "Edit %ld requires nonempty old_text.", comment: "空匹配文本"), step))
            }
            var count = 0
            var remaining = NSRange(location: 0, length: source.length)
            while remaining.length > 0 {
                let match = source.range(of: edit.old_text, options: .literal, range: remaining)
                guard match.location != NSNotFound else { break }
                count += 1
                let next = NSMaxRange(match)
                remaining = NSRange(location: next, length: source.length - next)
            }
            guard count > 0 else {
                throw AppToolExecutionError.invalidArguments(String(format: NSLocalizedString("widget.edit.no.match", value: "Edit %ld did not match. Use action=read to check the latest source.", comment: "未匹配"), step))
            }
            guard count == 1 || edit.replace_all == true else {
                throw AppToolExecutionError.invalidArguments(String(format: NSLocalizedString("widget.edit.ambiguous", value: "Edit %ld matched %ld places. Include more context or set replace_all to true.", comment: "多处匹配"), step, count))
            }
            source = source.replacingOccurrences(of: edit.old_text, with: edit.new_text, options: .literal,
                                                 range: NSRange(location: 0, length: source.length)) as NSString
        }
        return source as String
    }

    private static func read(_ snapshot: ToolWidgetPayload, start: Int?, end: Int?) throws -> JSONValue {
        let first = start ?? 1
        guard first >= 1, end.map({ $0 >= first }) ?? true else {
            throw AppToolExecutionError.invalidArguments(NSLocalizedString("widget.lines.invalid", value: "start_line must be at least 1 and end_line must be at least start_line.", comment: "非法行号"))
        }
        // 以 LF 字节为分隔符；保留 CRLF 中的 CR 和文件末尾的空行。
        let lines = snapshot.widgetCode.utf8.split(separator: 10, omittingEmptySubsequences: false)
        let total = max(1, lines.count)
        let lower = min(first, total), upper = min(end ?? total, total)
        var fields = snapshot.resultFields
        fields["action"] = .string("read")
        fields["total_lines"] = .int(total)
        fields["start_line"] = .int(lower)
        fields["end_line"] = .int(upper)
        if start != nil || end != nil, !lines.isEmpty {
            let range = lines[lower - 1].startIndex..<lines[upper - 1].endIndex
            fields["widget_code"] = .string(String(decoding: snapshot.widgetCode.utf8[range], as: UTF8.self))
        }
        return .dictionary(fields)
    }
}
