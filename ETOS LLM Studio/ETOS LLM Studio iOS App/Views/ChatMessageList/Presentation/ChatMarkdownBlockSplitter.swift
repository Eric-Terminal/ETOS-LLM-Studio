import Foundation

/// 行数、字节数和最长行宽在分块队列上统计，布局查询只读取定长数据。
nonisolated struct ChatTextFragment: Hashable, Sendable {
    enum Syntax: Hashable, Sendable {
        case plain, paragraph, heading, quote, list, table, math
        case code(language: String?)
        case mermaid
    }

    var syntax: Syntax
    let text: String
    let blockIndex: Int
    let part: Int
    let lineCount: Int
    let utf8Count: Int
    let longestLineUnits: Int
    let isLive: Bool
    let closesFence: Bool
    var isCollapsed = false

    /// 自动预览只保留最近一页，不能因高密度换行把预览扩展成多个独立列表项。
    static func preview(_ text: String, live: Bool) -> Self? {
        let tail = String(text.suffix(800))
        guard let part = ChatMarkdownBlockSplitter.split(tail, markdown: false, streaming: live).last else { return nil }
        return Self(syntax: .plain, text: part.text, blockIndex: 0, part: 0, lineCount: part.lineCount,
                    utf8Count: part.utf8Count, longestLineUnits: part.longestLineUnits, isLive: live, closesFence: false)
    }
}

/// 切分只决定外层虚拟化边界。保留行内标记供排版器解析，代码正文不重复携带围栏。
nonisolated enum ChatMarkdownBlockSplitter {
    static let maximumCharacters = 1_600
    static let maximumLines = 48

    /// 缓存键使用实际展示文本，不能只比较业务消息 ID。正则、截断和角色扮演都可能改变输入。
    struct Prepared: Sendable {
        let source: String
        let markdown: Bool
        let advanced: Bool
        let streaming: Bool
        let fragments: [ChatTextFragment]

        init(_ source: String, markdown: Bool, advanced: Bool, streaming: Bool) {
            self.source = source
            self.markdown = markdown
            self.advanced = advanced
            self.streaming = streaming
            fragments = ChatMarkdownBlockSplitter.split(
                source, markdown: markdown, advanced: advanced, streaming: streaming
            )
        }
    }

    private struct Fence: Sendable {
        let marker: Character
        let length: Int
        let language: String?

        init?(_ line: Substring) {
            let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
            guard let first = trimmed.first, first == "\u{60}" || first == "~" else { return nil }
            let size = trimmed.prefix(while: { $0 == first }).count
            guard size >= 3 else { return nil }
            marker = first
            length = size
            language = trimmed.dropFirst(size).split(whereSeparator: \.isWhitespace).first?.lowercased()
        }

        func closes(_ opening: Fence) -> Bool {
            // 与旧预处理一致，接受模型偶尔在结束处重复输出语言名。
            marker == opening.marker && length >= opening.length
                && (language == nil || language == opening.language)
        }
    }

    static func split(
        _ source: String, markdown: Bool = true, advanced: Bool = true, streaming: Bool = false
    ) -> [ChatTextFragment] {
        guard !source.isEmpty else { return [] }
        var lines: [Substring] = []
        var start = source.startIndex
        for index in source.indices where source[index].isNewline {
            let end = source.index(after: index)
            lines.append(source[start..<end])
            start = end
        }
        if start < source.endIndex { lines.append(source[start...]) }

        var result: [ChatTextFragment] = []
        var cursor = 0
        var blockIndex = 0
        while cursor < lines.count {
            if markdown && lines[cursor].allSatisfy(\.isWhitespace) {
                cursor += 1
                continue
            }
            let syntax: ChatTextFragment.Syntax
            let range: Range<Int>
            var closed = false
            if !markdown {
                syntax = .plain
                range = lines.indices
                cursor = lines.count
            } else if let fence = Fence(lines[cursor]) {
                let mermaid = fence.language == "mermaid" || fence.language == "mmd"
                syntax = advanced && mermaid ? .mermaid : .code(language: fence.language)
                cursor += 1
                let bodyStart = cursor
                while cursor < lines.count {
                    if Fence(lines[cursor])?.closes(fence) == true {
                        closed = true
                        break
                    }
                    cursor += 1
                }
                range = bodyStart..<cursor
                if closed { cursor += 1 }
            } else {
                let first = cursor
                syntax = classify(lines, at: first)
                cursor += 1
                if syntax == .table {
                    cursor += 1
                    while cursor < lines.count, lines[cursor].contains("|"), Fence(lines[cursor]) == nil {
                        cursor += 1
                    }
                } else if syntax == .math {
                    let delimiter = lines[first].trimmingCharacters(in: .whitespacesAndNewlines) == "$$" ? "$$" : "\\]"
                    while cursor < lines.count {
                        let line = lines[cursor]
                        cursor += 1
                        if line.trimmingCharacters(in: .whitespacesAndNewlines) == delimiter { break }
                    }
                } else if syntax != .heading {
                    while cursor < lines.count {
                        let line = lines[cursor]
                        guard !line.allSatisfy(\.isWhitespace) else { break }
                        if syntax == .list, line.hasPrefix("  ") || line.hasPrefix("\t") {
                            cursor += 1
                            continue
                        }
                        guard Fence(line) == nil else { break }
                        let next = classify(lines, at: cursor)
                        guard next == syntax || (next == .paragraph && (syntax == .quote || syntax == .list)) else { break }
                        cursor += 1
                    }
                }
                range = first..<cursor
            }
            appendParts(
                lines[range], syntax: syntax, index: blockIndex, closed: closed,
                live: streaming && cursor == lines.count && !closed, to: &result
            )
            blockIndex += 1
        }
        return result
    }

    private static func classify(_ lines: [Substring], at index: Int) -> ChatTextFragment.Syntax {
        let text = lines[index].drop(while: \.isWhitespace)
        let hashes = text.prefix(while: { $0 == "#" }).count
        if (1...6).contains(hashes), text.dropFirst(hashes).first?.isWhitespace != false {
            return .heading
        }
        if text.first == ">" { return .quote }
        if let first = text.first, "-+*".contains(first), text.dropFirst().first?.isWhitespace == true {
            return .list
        }
        let digits = text.prefix(while: \.isNumber)
        let suffix = text.dropFirst(digits.count)
        if !digits.isEmpty, suffix.first == "." || suffix.first == ")", suffix.dropFirst().first?.isWhitespace == true {
            return .list
        }
        if text.hasPrefix("$$") || text.hasPrefix("\\[") {
            let token = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if token == "$$" || token == "\\[" { return .math }
        }
        if text.contains("|"), index + 1 < lines.count {
            let separator = lines[index + 1]
            let cells = separator.split(separator: "|").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if separator.contains("|"), !cells.isEmpty, cells.allSatisfy({ cell in
                let body = cell.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
                return !body.isEmpty && body.allSatisfy { $0 == "-" }
            }) { return .table }
        }
        return .paragraph
    }

    /// 先按完整行装箱。只有单行本身超过上限才按扩展字素切断，绝不平衡已封口的前页。
    private static func appendParts(
        _ lines: ArraySlice<Substring>, syntax: ChatTextFragment.Syntax, index: Int,
        closed: Bool, live: Bool, to result: inout [ChatTextFragment]
    ) {
        // 图的节点和边可跨行引用，必须交给同一个渲染器。仅图表使用完整语义单元。
        if syntax == .mermaid && !live {
            let graph = lines.joined(separator: "")
            result.append(ChatTextFragment(
                syntax: syntax, text: graph, blockIndex: index, part: 0, lineCount: lines.count,
                utf8Count: graph.utf8.count, longestLineUnits: 0, isLive: live, closesFence: closed
            ))
            return
        }
        var text = ""
        var characters = 0
        var lineCount = 0
        var longest = 0
        var part = 0
        func flush(final: Bool) {
            result.append(ChatTextFragment(
                syntax: syntax, text: text, blockIndex: index, part: part,
                lineCount: max(1, lineCount), utf8Count: text.utf8.count, longestLineUnits: longest,
                isLive: final && live, closesFence: final && closed
            ))
            part += 1
            text = ""
            characters = 0
            lineCount = 0
            longest = 0
        }

        for line in lines {
            var rest = line
            let length = line.count
            if characters > 0 && (lineCount == maximumLines || characters + length > maximumCharacters) {
                flush(final: false)
            }
            while !rest.isEmpty {
                let slice = rest.prefix(maximumCharacters)
                let count = slice.count
                longest = max(longest, visualHalfEmUnits(for: slice))
                characters += count
                lineCount += 1
                text.append(contentsOf: slice)
                rest = rest[slice.endIndex...]
                if !rest.isEmpty { flush(final: false) }
            }
        }
        // 刚收到开启围栏时也要保留代码标题的身份。
        flush(final: true)
    }

    /// 估算单行视觉宽度（以 0.5em 为一个单位），跳过行尾换行符并修正中英文、宽字符与非 ASCII 字符比例。
    private static func visualHalfEmUnits(for line: Substring) -> Int {
        var centiEm = 0
        for scalar in line.unicodeScalars {
            let v = scalar.value
            if v == 0x0A || v == 0x0D { continue }
            if v == 0x09 {
                centiEm += 140
            } else if v == 0x20 {
                centiEm += 35
            } else if v < 0x80 {
                switch v {
                case 0x21, 0x27, 0x2C, 0x2E, 0x31, 0x3A, 0x3B, 0x49, 0x60, 0x69, 0x6C, 0x7C:
                    // ! ' , . 1 : ; I ` i l |
                    centiEm += 40
                case 0x25, 0x26, 0x40, 0x4D, 0x57, 0x6D, 0x77:
                    // % & @ M W m w
                    centiEm += 88
                case 0x41...0x5A:
                    // A-Z
                    centiEm += 74
                default:
                    centiEm += 64
                }
            } else if v < 0x0800 {
                // 拉丁扩展、希腊、西里尔、阿拉伯等双字节 UTF-8 字符。
                centiEm += 68
            } else {
                // 中日韩表意文字、全角标点与 Emoji，预留 6% 自定义字体字宽余量。
                centiEm += 106
            }
        }
        return (centiEm + 49) / 50
    }
}
