import Foundation

/// 片段 ID 只在本张卡片内有效，同文的两个列表项仍可独立勾选。
public struct DailyPulseSelectableSegment: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case summary, reason, detail, followUp

        public var iconName: String {
            switch self {
            case .summary: "text.alignleft"
            case .reason: "sparkles"
            case .detail: "list.bullet.rectangle"
            case .followUp: "bubble.left.and.bubble.right"
            }
        }
    }

    public let id: String
    public let kind: Kind
    public let label: String
    public let text: String
    public let previewText: String

    init(id: String, kind: Kind, label: String, text: String) {
        self.id = id
        self.kind = kind
        self.label = label
        self.text = text
        self.previewText = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

public struct DailyPulseContinuationContent: Sendable {
    public let title: String
    public let segments: [DailyPulseSelectableSegment]

    public init(card: DailyPulseCard) {
        title = card.title
        var result: [DailyPulseSelectableSegment] = []
        func append(_ id: String, _ kind: DailyPulseSelectableSegment.Kind, _ label: String, _ raw: String) {
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            result.append(.init(id: id, kind: kind, label: label, text: text))
        }
        append("summary", .summary, NSLocalizedString("摘要", value: "Summary", comment: "脉冲片段"), card.summary)
        append("reason", .reason, NSLocalizedString("为什么推荐给你", value: "Why this was recommended", comment: "脉冲片段"), card.whyRecommended)
        let detailLabel = NSLocalizedString("详情", value: "Details", comment: "无标题的脉冲详情")
        for (index, block) in Self.detailBlocks(card.detailsMarkdown).enumerated() {
            append("detail-\(index)", .detail, block.heading ?? detailLabel, block.text)
        }
        append("follow_up", .followUp, NSLocalizedString("建议追问", value: "Suggested follow-up", comment: "脉冲片段"),
               DailyPulseManager.defaultContinuationPrompt(for: card))
        segments = result
    }

    /// 列表项和自然段继承所属标题。围栏内的空行、列表符和标题是代码，须原样保留。
    private static func detailBlocks(_ markdown: String) -> [(heading: String?, text: String)] {
        var blocks: [(heading: String?, text: String)] = []
        var headings: [(level: Int, text: String)] = []
        var lines: [String] = []
        var isListItem = false
        var fence: Substring?
        var headingWithoutBody = false
        func flush() {
            guard !lines.isEmpty else { return }
            let heading = headings.map(\.text).joined(separator: " › ")
            blocks.append((heading.isEmpty ? nil : heading, lines.joined(separator: "\n")))
            lines.removeAll(keepingCapacity: true)
            isListItem = false
            headingWithoutBody = false
        }
        func flushBareHeading() {
            if headingWithoutBody, let last = headings.last {
                blocks.append((nil, last.text))
                headingWithoutBody = false
            }
        }
        func setHeading(level: Int, text: String) {
            flush()
            if let last = headings.last, last.level >= level { flushBareHeading() }
            while let last = headings.last, last.level >= level { headings.removeLast() }
            headings.append((level, text))
            headingWithoutBody = true
        }
        for raw in markdown.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let open = fence {
                lines.append(raw)
                if line.hasPrefix(open), line.allSatisfy({ $0 == open.first }) {
                    fence = nil
                    flush()
                }
                continue
            }
            guard !line.isEmpty else { flush(); continue }
            let marker = line.prefix { $0 == line.first }
            if marker.count == line.count, marker.count >= 3, marker.first == "-" || marker.first == "=" {
                // 下划线标题的文本在上一行；段落外单独的横线只是分隔符。
                if !lines.isEmpty && !isListItem {
                    let heading = lines.joined(separator: " ")
                    lines.removeAll(keepingCapacity: true)
                    setHeading(level: marker.first == "=" ? 1 : 2, text: heading)
                } else { flush() }
                continue
            }
            if marker.count == line.count, marker.count >= 3, marker.first == "*" || marker.first == "_" {
                flush()
                continue
            }
            if (marker.first == "`" || marker.first == "~"), marker.count >= 3 {
                flush()
                fence = marker
                lines.append(raw)
            } else if marker.first == "#", marker.count <= 6, line.dropFirst(marker.count).first?.isWhitespace == true {
                var heading = line.dropFirst(marker.count).trimmingCharacters(in: .whitespaces)
                if let suffix = heading.lastIndex(where: \.isWhitespace), heading[suffix...].dropFirst().allSatisfy({ $0 == "#" }) {
                    heading = String(heading[..<suffix]).trimmingCharacters(in: .whitespaces)
                }
                setHeading(level: marker.count, text: heading)
            } else if let space = line.firstIndex(where: \.isWhitespace) {
                let token = line[..<space]
                let number = token.dropLast()
                let ordered = (token.last == "." || token.last == ")") && !number.isEmpty && number.allSatisfy(\.isNumber)
                if ["-", "*", "+"].contains(String(token)) || ordered {
                    flush()
                    isListItem = true
                    lines.append(String(line[space...].drop(while: \.isWhitespace)))
                } else {
                    lines.append(line)
                }
            } else {
                lines.append(line)
            }
        }
        flush()
        flushBareHeading()
        return blocks
    }

    public func compose(selectedIDs: Set<String>, additionalPrompt: String) -> DailyPulseContinuationText? {
        let selection = segments.filter { selectedIDs.contains($0.id) }
        guard !selection.isEmpty else { return nil }
        var sections: [String] = []
        var previousLabel: String?
        for item in selection where item.kind != .followUp {
            if item.label != previousLabel {
                sections.append("## \(item.label)")
                previousLabel = item.label
            }
            sections.append(item.text)
        }
        let followUp = selection.first { $0.kind == .followUp }
        let prompt = [followUp?.text, additionalPrompt.trimmingCharacters(in: .whitespacesAndNewlines)]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")
        var archive = ["# \(title)"] + sections
        if let followUp { archive.append("## \(followUp.label)\n\n\(followUp.text)") }
        let heading = String(format: NSLocalizedString("pulse.continuation.context", value: "Daily Pulse: %@", comment: "接入已有会话的卡片标题"), title)
        return DailyPulseContinuationText(archive: archive.joined(separator: "\n\n"), newSessionDraft: prompt,
            existingSessionDraft: ([heading] + sections + [prompt]).filter { !$0.isEmpty }.joined(separator: "\n\n"))
    }
}

public struct DailyPulseContinuationText: Sendable, Equatable {
    public let archive: String
    public let newSessionDraft: String
    public let existingSessionDraft: String

    /// 草稿属于输入框。保留用户的空格与换行，在实际切换成功后用最新值追加。
    public static func appending(_ addition: String, to draft: String) -> String {
        if addition.isEmpty { return draft }
        if draft.isEmpty { return addition }
        let separator = draft.hasSuffix("\n\n") ? "" : (draft.hasSuffix("\n") ? "\n" : "\n\n")
        return draft + separator + addition
    }
}
