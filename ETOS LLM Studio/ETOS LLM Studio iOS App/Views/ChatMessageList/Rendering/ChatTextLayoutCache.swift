import UIKit
import ETOSCore

/// 宿主在外观、字号或显示器改变时下发一份新规格。流式与静态共用同一规格。
nonisolated struct ChatTextFormat: Hashable, Sendable {
    var profile: ChatAppearanceProfile = .defaultProfile
    var outgoing = false
    var error = false
    var dark = false
    var markdown = true
    var math = true
    var fontScale: Double = 1
    var lineSpacingEm = FontLibrary.defaultIOSLineSpacingEm
    var sizeCategory = UIContentSizeCategory.large.rawValue
    var displayScale: CGFloat = 2
    var searchQuery: String?
    var codeHighlightLimit = 12_000
    var fontToken = FontLibrary.adapterCacheToken()

    var styles: ChatAppearanceTextStyleColors {
        if outgoing { return dark ? profile.userDarkTextStyles : profile.userLightTextStyles }
        return dark ? profile.assistantDarkTextStyles : profile.assistantLightTextStyles
    }

    var textSlot: ChatAppearanceColorSlot {
        if outgoing { return dark ? profile.userDarkText : profile.userLightText }
        return dark ? profile.assistantDarkText : profile.assistantLightText
    }

    var traits: UITraitCollection {
        UITraitCollection {
            $0.userInterfaceStyle = dark ? .dark : .light
            $0.preferredContentSizeCategory = UIContentSizeCategory(rawValue: sizeCategory)
        }
    }
}

nonisolated struct ChatTextLayoutRequest: Hashable, Sendable {
    let key: ChatMessageHeightCache.Key
    let text: String
    let syntax: ChatTextFragment.Syntax
    let width: CGFloat
    let format: ChatTextFormat
    var isLive = false
    var reasoning = false

    /// 较大的代码块和思考块优先合并输出。封口修订永远立即进入队列。
    var interval: TimeInterval {
        guard isLive else { return 0 }
        let bytes = text.utf8.count
        if bytes >= 3_200 { return 0.32 }
        if case .code = syntax, bytes >= 1_200 { return 0.28 }
        if reasoning && bytes >= 1_200 { return 0.28 }
        if bytes >= 640 { return 0.16 }
        return 0.08
    }
}

nonisolated enum ChatTextHit: Equatable, Sendable {
    case link(URL)
    case code(String)
}

nonisolated struct ChatTextRegion: Sendable {
    enum Kind: Sendable {
        case quote, search, table(header: Bool), code(String), link(URL), image(URL)
    }
    let kind: Kind
    let rect: CGRect
}

/// 只交接一次已完成测量的栈，后台发布后不再访问。相同缓存条目的多个视图绝不共享可变排版对象。
private nonisolated final class ChatPreparedGlyphs: @unchecked Sendable {
    private let lock = NSLock()
    private var prepared: ChatTextKitStack?

    init(_ stack: ChatTextKitStack) { prepared = stack }

    func take() -> ChatTextKitStack? {
        lock.lock()
        defer { lock.unlock() }
        let result = prepared
        prepared = nil
        return result
    }
}

/// 对外只发布冻结的属性串、字形几何及不可变附件。
nonisolated final class ChatTextLayout: @unchecked Sendable {
    nonisolated struct Part {
        let string: NSAttributedString
        let frame: CGRect
        private let glyphs: ChatPreparedGlyphs?

        init(string: NSAttributedString, frame: CGRect, measured: ChatTextKitStack?) {
            self.string = string
            self.frame = frame
            glyphs = measured.map(ChatPreparedGlyphs.init)
        }

        @MainActor
        func drawingStack() -> ChatTextKitStack {
            glyphs?.take() ?? ChatTextKitStack(string, width: frame.width)
        }
    }

    let request: ChatTextLayoutRequest
    let parts: [Part]
    let regions: [ChatTextRegion]
    let height: CGFloat
    let naturalWidth: CGFloat
    let readableText: String
    let links: [URL]

    init(
        request: ChatTextLayoutRequest,
        parts: [Part],
        regions: [ChatTextRegion],
        height: CGFloat,
        naturalWidth: CGFloat? = nil
    ) {
        self.request = request
        self.parts = parts
        self.regions = regions
        let scale = max(1, request.format.displayScale)
        self.height = max(1, ceil(height * scale) / scale)
        let rawWidth = naturalWidth ?? parts.map(\.frame.maxX).max() ?? request.width
        self.naturalWidth = min(request.width, max(1, ceil(rawWidth * scale) / scale))
        readableText = parts.map { part in
            let text = NSMutableString(string: part.string.string)
            part.string.enumerateAttribute(
                .chatAlternative, in: NSRange(location: 0, length: part.string.length), options: .reverse
            ) { value, range, _ in
                if let alternative = value as? String { text.replaceCharacters(in: range, with: alternative) }
            }
            return text as String
        }.joined(separator: "\n")
        var seen = Set<URL>()
        links = regions.compactMap { region in
            guard case .link(let url) = region.kind, seen.insert(url).inserted else { return nil }
            return url
        }
    }

    func heightUpdate(extra: CGFloat = 0, extraWidth: CGFloat = 0) -> ChatHeightUpdate {
        ChatHeightUpdate(
            key: request.key,
            height: height + extra,
            source: .precomputed,
            contentWidth: naturalWidth + extraWidth
        )
    }

    func hit(at point: CGPoint) -> ChatTextHit? {
        for region in regions where region.rect.contains(point) {
            switch region.kind {
            case .link(let url): return .link(url)
            case .code(let text): return .code(text)
            default: continue
            }
        }
        return nil
    }
}

extension NSAttributedString.Key {
    nonisolated static let chatInlineCode = NSAttributedString.Key("ETOS.chat.inlineCode")
    nonisolated static let chatAlternative = NSAttributedString.Key("ETOS.chat.alternative")
    nonisolated static let chatImage = NSAttributedString.Key("ETOS.chat.image")
    nonisolated static let chatSearch = NSAttributedString.Key("ETOS.chat.search")
}

/// 栈内不共享 NSTextStorage；测量、直绘、活动文本的排版参数集中在此处。
nonisolated final class ChatTextKitStack {
    let storage = NSTextStorage()
    let manager = NSLayoutManager()
    let container: NSTextContainer

    init(_ text: NSAttributedString, width: CGFloat) {
        container = NSTextContainer(size: CGSize(width: max(1, width), height: .greatestFiniteMagnitude))
        Self.configure(manager, container)
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        storage.setAttributedString(text)
        manager.ensureLayout(for: container)
    }

    static func configure(_ manager: NSLayoutManager, _ container: NSTextContainer) {
        manager.usesFontLeading = true
        manager.allowsNonContiguousLayout = false
        container.lineFragmentPadding = 0
        container.lineBreakMode = .byWordWrapping
        container.maximumNumberOfLines = 0
    }

    var height: CGFloat {
        max(manager.usedRect(for: container).maxY, manager.extraLineFragmentRect.maxY)
    }

    var usedWidth: CGFloat {
        var maxLineWidth: CGFloat = 0
        let glyphs = manager.glyphRange(for: container)
        manager.enumerateLineFragments(forGlyphRange: glyphs) { _, usedRect, _, _, _ in
            if usedRect.maxX > maxLineWidth { maxLineWidth = usedRect.maxX }
        }
        let glyphBoundsMaxX = glyphs.length > 0
            ? manager.boundingRect(forGlyphRange: glyphs, in: container).maxX
            : 0
        return max(maxLineWidth, manager.usedRect(for: container).width, glyphBoundsMaxX)
    }

    func regions(origin: CGPoint) -> [ChatTextRegion] {
        let all = NSRange(location: 0, length: storage.length)
        var result: [ChatTextRegion] = []
        for key in [NSAttributedString.Key.link, .chatInlineCode, .chatSearch, .chatImage] {
            storage.enumerateAttribute(key, in: all) { [self] value, range, _ in
                let kind: ChatTextRegion.Kind
                if key == .link, let url = value as? URL { kind = .link(url) }
                else if key == .chatImage, let url = value as? URL { kind = .image(url) }
                else if key == .chatInlineCode, let code = value as? String { kind = .code(code) }
                else if key == .chatSearch, value != nil { kind = .search }
                else { return }
                let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                manager.enumerateLineFragments(forGlyphRange: glyphs) { [self] _, _, _, line, _ in
                    let intersection = NSIntersectionRange(line, glyphs)
                    guard intersection.length > 0 else { return }
                    let rect = manager.boundingRect(forGlyphRange: intersection, in: container)
                    guard !rect.isEmpty else { return }
                    result.append(ChatTextRegion(kind: kind, rect: rect.offsetBy(dx: origin.x, dy: origin.y)))
                }
            }
        }
        return result
    }
}

/// 由排版 worker 独占。以实际修订、宽度、字体环境和文本为键，避免旧版本命中。
nonisolated struct ChatTextLayoutCache: Sendable {
    private var values: [ChatTextLayoutRequest: ChatTextLayout] = [:]
    private var order: [ChatTextLayoutRequest] = []
    private var cost = 0
    private let maximumCost = 2_000_000

    subscript(request: ChatTextLayoutRequest) -> ChatTextLayout? { values[request] }

    mutating func insert(_ layout: ChatTextLayout) {
        let key = layout.request
        guard values[key] == nil else { return }
        values[key] = layout
        order.append(key)
        cost += key.text.utf8.count + layout.regions.count * 64 + layout.parts.count * 512
        while order.count > 192 || cost > maximumCost {
            let oldest = order.removeFirst()
            if let evicted = values.removeValue(forKey: oldest) {
                cost -= oldest.text.utf8.count + evicted.regions.count * 64 + evicted.parts.count * 512
            }
        }
    }
}
