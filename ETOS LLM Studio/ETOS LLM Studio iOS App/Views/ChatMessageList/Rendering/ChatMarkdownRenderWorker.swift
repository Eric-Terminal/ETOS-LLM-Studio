import Foundation
import SwiftUI
import UIKit
import CoreText
import ETOSCore

/// 缓存与文本准备在后台隔离。即使从主线程调用，也不会在那里进行 Markdown 解析或字形测量。
actor ChatMarkdownRenderWorker {
    private var cache = ChatTextLayoutCache()

    func prepare(_ request: ChatTextLayoutRequest) async throws -> ChatTextLayout {
        try Task.checkCancellation()
        if let hit = cache[request] { return hit }
        FontLibrary.preloadRuntimeCache()
        let layout = try await ChatTextTypesetter(request: request).layout()
        try Task.checkCancellation()
        if let hit = cache[request] { return hit }
        cache.insert(layout)
        return layout
    }
}

private nonisolated struct ChatTextTypesetter: Sendable {
    private static let transparentAttachmentImage: UIImage = {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1), format: format).image { _ in }
    }()

    let request: ChatTextLayoutRequest
    private var format: ChatTextFormat { request.format }
    private var width: CGFloat { max(1, request.width) }

    private func color(_ slot: ChatAppearanceColorSlot, fallback: UIColor) -> UIColor {
        let base = slot.isEnabled
            ? UIColor(ChatAppearanceColorCodec.color(from: slot.hex, fallback: Color(uiColor: fallback)))
            : fallback
        return base.resolvedColor(with: format.traits)
    }

    private var basePointSize: CGFloat {
        request.reasoning ? 15 : 17
    }

    private var foreground: UIColor {
        if request.reasoning {
            if format.textSlot.isEnabled {
                return color(format.textSlot, fallback: .label).withAlphaComponent(0.84)
            }
            let fallback: UIColor = format.outgoing || format.error
                ? UIColor.white.withAlphaComponent(0.85)
                : .secondaryLabel
            return fallback.resolvedColor(with: format.traits)
        }
        return color(format.textSlot, fallback: format.outgoing || format.error ? .white : .label)
    }

    private func font(
        _ role: FontSemanticRole, sample: String, size: CGFloat = 17, strong: Bool = false, italic: Bool = false,
        name: String? = nil
    ) -> UIFont {
        // 保留精确浮点缩放比例，确保 5% 字号调节步进线性生效且思考文字始终小于正文。
        let points = max(1, size * CGFloat(FontLibrary.normalizedFontScale(format.fontScale)))
        let postScript = name ?? FontLibrary.resolvePostScriptName(for: role, sampleText: sample)
        var base = postScript.flatMap { UIFont(name: $0, size: points) }
            ?? (role == .code ? UIFont.monospacedSystemFont(ofSize: points, weight: .regular)
                : UIFont.systemFont(ofSize: points))
        if name == nil, postScript != nil, FontLibrary.fallbackScope == .character {
            let cascade = FontLibrary.fallbackPostScriptNames(for: role).dropFirst().map {
                UIFontDescriptor(name: $0, size: points)
            }
            if !cascade.isEmpty {
                base = UIFont(descriptor: base.fontDescriptor.addingAttributes([.cascadeList: cascade]), size: points)
            }
        }
        var traits = base.fontDescriptor.symbolicTraits
        if strong { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        if traits != base.fontDescriptor.symbolicTraits, let descriptor = base.fontDescriptor.withSymbolicTraits(traits) {
            base = UIFont(descriptor: descriptor, size: points)
        }
        return UIFontMetrics(forTextStyle: .body).scaledFont(for: base, compatibleWith: format.traits)
    }

    private func paragraph(indent: CGFloat = 0) -> NSParagraphStyle {
        let value = NSMutableParagraphStyle()
        value.lineSpacing = CGFloat(FontLibrary.lineSpacingPoints(
            basePointSize: Double(basePointSize), lineSpacingEm: format.lineSpacingEm, fontScale: format.fontScale,
            isCustomFontEnabled: FontLibrary.isCustomFontEnabled, fallbackLineSpacingEm: FontLibrary.defaultIOSLineSpacingEm
        ))
        value.headIndent = indent
        value.lineBreakMode = .byWordWrapping
        // 关闭系统默认的防孤字提前推挤策略（.pushOut），让正文严格排满当前行可用宽度后再换行。
        value.lineBreakStrategy = []
        value.allowsDefaultTighteningForTruncation = false
        return value.copy() as? NSParagraphStyle ?? value
    }

    @concurrent
    func layout() async throws -> ChatTextLayout {
        if request.syntax == .table, let table = try await tableLayout() { return table }
        var text = request.text
        // 分片末尾的结构换行已由下一块的起点表达，保留它会让 TextKit 多排一行空白。
        // 原始代码仍保存在请求中，复制和预览不丢换行。
        if text.last?.isNewline == true { text.removeLast() }
        var inset: CGFloat = 0
        var size: CGFloat = basePointSize
        var strong = false
        var indent: CGFloat = 0
        switch request.syntax {
        case .quote:
            inset = min(12, width / 2)
            text = text.replacingOccurrences(of: #"(?m)^[ \t]*>[ \t]?"#, with: "", options: .regularExpression)
        case .heading:
            let line = text.drop(while: \.isWhitespace)
            let level = line.prefix(while: { $0 == "#" }).count
            let sizes: [Int: CGFloat] = request.reasoning
                ? [1: 22, 2: 19, 3: 17, 4: 16]
                : [1: 28, 2: 24, 3: 21, 4: 19]
            size = sizes[level] ?? basePointSize
            strong = true
            text = line.dropFirst(level).trimmingCharacters(in: .whitespacesAndNewlines)
        case .list:
            text = text.replacingOccurrences(of: #"(?m)^([ \t]*)[-+*][ \t]+"#, with: "$1• ", options: .regularExpression)
            indent = min(20, width / 3)
        default: break
        }
        let string: NSAttributedString
        if case .code(let language) = request.syntax {
            string = code(text, language: language)
        } else {
            string = try await inline(
                text, markdown: format.markdown && request.syntax != .plain, size: size, bold: strong,
                indent: indent, available: width - inset
            )
        }
        try Task.checkCancellation()
        let stack = ChatTextKitStack(string, width: width - inset)
        let frame = CGRect(x: inset, y: 0, width: width - inset, height: max(1, stack.height))
        let naturalWidth = min(width, inset + max(1, stack.usedWidth))
        var regions = stack.regions(origin: frame.origin)
        if request.syntax == .quote {
            regions.insert(.init(kind: .quote, rect: CGRect(x: 0, y: 2, width: 3, height: max(1, frame.height - 4))), at: 0)
        }
        return ChatTextLayout(
            request: request, parts: [.init(string: string, frame: frame, measured: request.isLive ? nil : stack)],
            regions: regions, height: frame.height, naturalWidth: naturalWidth
        )
    }

    private func code(_ source: String, language: String?) -> NSAttributedString {
        let base = color(format.styles.code, fallback: foreground)
        let text = NSMutableAttributedString(string: source, attributes: [
            .font: font(.code, sample: source, size: basePointSize * 0.9), .foregroundColor: base, .paragraphStyle: paragraph()
        ])
        let highlighter = ETCodeSyntaxHighlighter(
            baseColor: Color(uiColor: base), isOutgoing: format.outgoing || format.error,
            prefersDarkPalette: format.dark, syntaxHighlightingEnabled: format.styles.usesAutomaticCodeSyntaxHighlighting,
            maxHighlightedLength: request.isLive ? min(format.codeHighlightLimit, 4_096) : format.codeHighlightLimit
        )
        if let highlighted = highlighter.highlightedSource(source, language: language) {
            var offset = 0
            for run in highlighted.runs {
                let length = String(highlighted[run.range].characters).utf16.count
                if let tint = run.swiftUI.foregroundColor {
                    text.addAttribute(.foregroundColor, value: UIColor(tint), range: NSRange(location: offset, length: length))
                }
                offset += length
            }
        }
        return finish(text)
    }

    private func inline(
        _ source: String, markdown: Bool, size: CGFloat, bold: Bool, indent: CGFloat, available: CGFloat
    ) async throws -> NSAttributedString {
        let rules = FontLibrary.resolvedTextFontRules()
        let styles = format.styles
        var input = source
        if markdown && format.math && ETNativeMathMarkdownCodec.isAvailable {
            let segments = ETMathContentParser.parseSegments(in: source)
            input = ETNativeMathMarkdownCodec.transformedMarkdown(from: segments)
        }
        let styled: AttributedString?
        if !styles.customRules.isEmpty || !rules.isEmpty {
            styled = await ChatAppearanceTextRuleRenderer.shared.prepare(request: .init(
                source: input, usesMarkdown: markdown, styleColors: styles, fontRules: rules,
                fontPointSize: Double(size), fontScale: format.fontScale, fontFallbackScope: FontLibrary.fallbackScope
            ))
        } else {
            styled = nil
        }
        let parsed: AttributedString
        if let styled { parsed = styled }
        else if markdown, let value = try? AttributedString(markdown: input, options: .init(
            interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible
        )) { parsed = value }
        else { parsed = AttributedString(input) }

        let result = NSMutableAttributedString(string: "")
        let style = paragraph(indent: indent)
        let base = foreground
        var excluded: [Range<Int>] = []
        for run in parsed.runs {
            try Task.checkCancellation()
            let value = String(parsed[run.range].characters)
            if let formula = ETNativeMathMarkdownCodec.request(from: run.imageURL) {
                let rendered = await Self.mathImage(formula, color: base, scale: format.fontScale)
                if let rendered {
                    let attachment = NSTextAttachment()
                    attachment.image = rendered.image
                    let imageSize = rendered.image.size
                    let ratio = min(1, max(1, available) / max(1, imageSize.width))
                    attachment.bounds = CGRect(
                        x: 0, y: formula.renderKind == .inline ? -3 : 0,
                        width: imageSize.width * ratio, height: imageSize.height * ratio
                    )
                    let piece = NSMutableAttributedString(attributedString: NSAttributedString(attachment: attachment))
                    piece.addAttributes([.chatAlternative: formula.latex, .paragraphStyle: style], range: NSRange(location: 0, length: 1))
                    result.append(piece)
                } else {
                    result.append(NSAttributedString(string: formula.latex, attributes: [
                        .font: font(.body, sample: formula.latex, size: size), .foregroundColor: base, .paragraphStyle: style
                    ]))
                }
                continue
            }
            if let url = run.imageURL, MarkdownRemoteImageLoader.isSupportedImageURL(url) {
                // 固定预留空间避免网络返回重排消息；显式写入 1x1 透明图阻止 TextKit 1 绘制系统默认的白色通用文件图标。
                let image = NSTextAttachment()
                image.image = Self.transparentAttachmentImage
                image.bounds = CGRect(x: 0, y: 0, width: available, height: min(210, available * 0.65))
                let piece = NSMutableAttributedString(attributedString: NSAttributedString(attachment: image))
                let alt = value.isEmpty ? NSLocalizedString("图片预览", comment: "") : value
                var imageAttributes: [NSAttributedString.Key: Any] = [
                    .chatImage: url,
                    .chatAlternative: alt,
                    .paragraphStyle: style
                ]
                if let explicitLink = run.link, explicitLink != url {
                    imageAttributes[.link] = explicitLink
                }
                piece.addAttributes(imageAttributes, range: NSRange(location: 0, length: 1))
                result.append(piece)
                continue
            }
            let intent = run.inlinePresentationIntent
            let code = intent?.contains(.code) == true
            let strong = bold || intent?.contains(.stronglyEmphasized) == true
            let italic = intent?.contains(.emphasized) == true
            let role: FontSemanticRole = code ? .code : strong ? .strong : italic ? .emphasis : .body
            var tint = base
            if code { tint = color(styles.code, fallback: base) }
            else if strong { tint = color(styles.strong, fallback: base) }
            else if italic { tint = color(styles.emphasis, fallback: base) }
            if let override = run.swiftUI.foregroundColor { tint = UIColor(override) }
            var attributes: [NSAttributedString.Key: Any] = [
                .font: font(role, sample: value, size: size, strong: strong, italic: italic),
                .foregroundColor: tint, .paragraphStyle: style
            ]
            if code {
                attributes[.chatInlineCode] = value
                excluded.append(result.length..<(result.length + value.utf16.count))
            }
            if let link = run.link {
                attributes[.link] = link
                attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
                if !format.outgoing && !format.error && !format.textSlot.isEnabled { attributes[.foregroundColor] = UIColor.link }
            }
            if intent?.contains(.strikethrough) == true { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            result.append(NSAttributedString(string: value, attributes: attributes))
        }
        if !rules.isEmpty { applyFonts(rules, to: result, excluding: excluded, size: size) }
        return finish(result)
    }

    /// 旧图片提供器负责将 SwiftMath 调度到独立串行渲染队列。
    @MainActor
    private static func mathImage(
        _ formula: ETNativeMathMarkdownCodec.Request, color: UIColor, scale: Double
    ) async -> ETIOSRenderedMathImage? {
        await ETIOSMathImageRenderer.image(
            for: formula, textColor: ETIOSMathColorComponents(Color(uiColor: color)), fontScale: scale
        )
    }

    // SwiftUI.Font 无法无损反查 PostScript 名，使用同一匹配器在可见 UTF-16 范围应用字体链。
    private func applyFonts(
        _ rules: [ChatAppearanceResolvedTextFontRule], to result: NSMutableAttributedString,
        excluding: [Range<Int>], size: CGFloat
    ) {
        let spans = ChatAppearanceTextFontMatcher.spans(
            in: result.string, rules: rules.map(\.rule), excludedRanges: excluding
        )
        for span in spans {
            guard let rule = rules.first(where: { $0.rule.id == span.ruleID }) else { continue }
            let range = NSRange(location: span.location, length: span.length)
            let sample = (result.string as NSString).substring(with: range)
            let names = rule.postScriptNames
            guard let first = names.first else { continue }
            let selected: String
            if FontLibrary.fallbackScope == .segment {
                guard let match = names.first(where: { name in
                    let ct = CTFontCreateWithName(name as CFString, size, nil)
                    guard (CTFontCopyPostScriptName(ct) as String).caseInsensitiveCompare(name) == .orderedSame else { return false }
                    let units = sample.unicodeScalars.filter {
                        !$0.properties.isWhitespace && $0.properties.generalCategory != .control
                    }.prefix(96).map { UniChar(exactly: $0.value) ?? 0xFFFD }
                    if units.isEmpty { return true }
                    var glyphs = [CGGlyph](repeating: 0, count: units.count)
                    return CTFontGetGlyphsForCharacters(ct, units, &glyphs, units.count)
                }) else { continue }
                selected = match
            } else { selected = first }
            let base = font(.body, sample: sample, size: size, name: selected)
            let fallback = names.dropFirst().map { UIFontDescriptor(name: $0, size: base.pointSize) }
            let descriptor = base.fontDescriptor.addingAttributes([.cascadeList: fallback])
            result.addAttribute(.font, value: UIFont(descriptor: descriptor, size: base.pointSize), range: range)
        }
    }

    private func finish(_ string: NSMutableAttributedString) -> NSAttributedString {
        if let query = format.searchQuery, !query.isEmpty {
            let source = string.string as NSString
            var start = 0
            while start < source.length {
                let match = source.range(of: query, options: [.caseInsensitive, .diacriticInsensitive],
                                         range: NSRange(location: start, length: source.length - start))
                guard match.location != NSNotFound, match.length > 0 else { break }
                string.addAttribute(.chatSearch, value: true, range: match)
                start = NSMaxRange(match)
            }
        }
        return NSAttributedString(attributedString: string)
    }

    private func tableLayout() async throws -> ChatTextLayout? {
        let rows = request.text.split(whereSeparator: \.isNewline).map { line -> [String] in
            var columns: [String] = []
            var text = ""
            var escaped = false
            var inCode = false
            for character in line {
                if character == "\u{60}" && !escaped { inCode.toggle() }
                if character == "|" && !escaped && !inCode {
                    columns.append(text.trimmingCharacters(in: .whitespaces))
                    text = ""
                } else { text.append(character) }
                escaped = character == "\\" && !escaped
            }
            columns.append(text.trimmingCharacters(in: .whitespaces))
            if columns.first?.isEmpty == true { columns.removeFirst() }
            if columns.last?.isEmpty == true { columns.removeLast() }
            return columns
        }
        guard let first = rows.first, !first.isEmpty else { return nil }
        let count = rows.map(\.count).max() ?? 1
        let cellWidth = width / CGFloat(count)
        let inset = min(6, cellWidth / 4)
        let contentWidth = max(1, cellWidth - 2 * inset)
        var y: CGFloat = 0
        var parts: [ChatTextLayout.Part] = []
        var regions: [ChatTextRegion] = []
        let tableCellFontSize: CGFloat = request.reasoning ? 13.5 : 15
        for (row, columns) in rows.enumerated() {
            if row == 1, columns.allSatisfy({ $0.allSatisfy { $0 == "-" || $0 == ":" } }) { continue }
            var rowHeight: CGFloat = 24
            for (column, source) in columns.enumerated() {
                try Task.checkCancellation()
                let value = try await inline(source, markdown: true, size: tableCellFontSize, bold: row == 0, indent: 0, available: contentWidth)
                let stack = ChatTextKitStack(value, width: contentWidth)
                let frame = CGRect(x: CGFloat(column) * cellWidth + inset, y: y + 5, width: contentWidth, height: stack.height)
                parts.append(.init(string: value, frame: frame, measured: stack))
                regions += stack.regions(origin: frame.origin)
                rowHeight = max(rowHeight, stack.height + 10)
            }
            for column in 0..<count {
                let rect = CGRect(x: CGFloat(column) * cellWidth, y: y, width: cellWidth, height: rowHeight)
                regions.append(.init(kind: .table(header: row == 0), rect: rect))
            }
            y += rowHeight
        }
        return ChatTextLayout(request: request, parts: parts, regions: regions, height: y, naturalWidth: width)
    }
}
