import Foundation
import SwiftUI
import Testing
import UIKit
import ETOSCore
@testable import ETOS_LLM_Studio_App

@MainActor
@Suite(.serialized)
struct ChatMessageListRenderingTests {
    @MainActor
    private final class ListDataSource: NSObject, UICollectionViewDataSource {
        let cells: ChatMessageListCells

        init(layout: ChatMessageListLayout, view: UICollectionView) {
            cells = ChatMessageListCells(layout: layout, settings: ChatCellSettings())
            super.init()
            cells.register(in: view)
            view.dataSource = self
        }

        func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
            cells.layout.snapshot?.items.count ?? 0
        }

        func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
            cells.cell(in: collectionView, at: indexPath)
        }
    }

    private func request(
        _ text: String, syntax: ChatTextFragment.Syntax = .paragraph, width: CGFloat = 248,
        format: ChatTextFormat = .init(), live: Bool = false, id: UUID = UUID()
    ) -> ChatTextLayoutRequest {
        let revision = ChatItemRevision(
            sessionID: nil, messageID: id, itemID: .markdownBlock(id, blockIndex: 0),
            contentRevision: text.hashValue, layoutEnvironmentRevision: 1
        )
        return ChatTextLayoutRequest(
            key: .init(revision, width: width, scale: format.displayScale), text: text, syntax: syntax,
            width: width, format: format, isLive: live
        )
    }

    @Test("同一排版请求复用不可变产物，宽度、字号和修订改变时重新排版")
    func cacheIdentity() async throws {
        let worker = ChatMarkdownRenderWorker()
        let id = UUID()
        let source = String(repeating: "字体高度与列宽 ", count: 24)
        let input = request(source, id: id)
        let initial = try await worker.prepare(input)
        let repeated = try await worker.prepare(input)
        #expect(initial === repeated)
        let narrow = try await worker.prepare(request(source, width: 120, id: id))
        #expect(narrow !== initial)
        #expect(narrow.height > initial.height)
        var larger = input.format
        larger.sizeCategory = UIContentSizeCategory.accessibilityLarge.rawValue
        let scaled = try await worker.prepare(request(source, format: larger, id: id))
        #expect(scaled.height > initial.height)
        let changed = try await worker.prepare(request(source + "续", id: id))
        #expect(changed !== initial)
        let update = initial.heightUpdate(extra: 32)
        #expect(update.source == .precomputed)
        #expect(update.height == initial.height + 32)
        #expect(update.key == input.key)
    }

    @Test("代码沿用原有语法调色板，超出上限时仅保留基础色")
    func syntaxColors() async throws {
        let worker = ChatMarkdownRenderWorker()
        let source = "let count = 42 // 完成"
        let layout = try await worker.prepare(request(source, syntax: .code(language: "swift")))
        let code = try #require(layout.parts.first?.string)
        let keyword = try #require(code.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor)
        let number = try #require(code.attribute(.foregroundColor, at: 12, effectiveRange: nil) as? UIColor)
        #expect(!keyword.isEqual(number))
        var limited = ChatTextFormat()
        limited.codeHighlightLimit = 3
        let fallback = try await worker.prepare(request(source, syntax: .code(language: "swift"), format: limited))
        let plain = try #require(fallback.parts.first?.string)
        let first = try #require(plain.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor)
        let last = try #require(plain.attribute(.foregroundColor, at: 12, effectiveRange: nil) as? UIColor)
        #expect(first.isEqual(last))
        #expect(plain.string == source)
    }

    @Test("自定义引号染色、行内代码、链接、搜索和引用条保留可见字形范围")
    func inlineAttributesAndHits() async throws {
        var format = ChatTextFormat()
        format.searchQuery = "目标"
        format.profile.assistantLightTextStyles.customRules = [
            ChatAppearanceTextColorRule(kind: .delimitedText, startDelimiter: "“", endDelimiter: "”", colorHex: "E11630FF")
        ]
        let source = "> “目标” **强调** \u{60}copy()\u{60} [链接](https://example.org/)"
        let layout = try await ChatMarkdownRenderWorker().prepare(request(source, syntax: .quote, format: format))
        let text = try #require(layout.parts.first?.string)
        #expect(text.string == "“目标” 强调 copy() 链接")
        let target = (text.string as NSString).range(of: "目标")
        try #require(target.location != NSNotFound)
        let tint = try #require(text.attribute(.foregroundColor, at: target.location, effectiveRange: nil) as? UIColor)
        var red: CGFloat = 0
        var green: CGFloat = 0
        let converted = tint.getRed(&red, green: &green, blue: nil, alpha: nil)
        #expect(converted)
        #expect(red > green)
        #expect(text.attribute(.chatSearch, at: target.location, effectiveRange: nil) != nil)
        let url = try #require(URL(string: "https://example.org/"))
        #expect(layout.links == [url])
        var hasQuote = false
        var hasCode = false
        var hasLink = false
        for region in layout.regions {
            let point = CGPoint(x: region.rect.midX, y: region.rect.midY)
            switch region.kind {
            case .quote: hasQuote = true
            case .code:
                hasCode = true
                #expect(layout.hit(at: point) == .code("copy()"))
            case .link:
                hasLink = true
                #expect(layout.hit(at: point) == .link(url))
            default: break
            }
        }
        #expect(hasQuote && hasCode && hasLink)
        #expect(layout.hit(at: CGPoint(x: -1, y: 5)) == nil)
    }

    @Test("表格按列独立换行，行高覆盖最深的单元格")
    func tableGeometry() async throws {
        let table = "|项目|说明|\n|---|---|\n|首行|很长很长的内容需要跨行换行|\n|次行|短|"
        let layout = try await ChatMarkdownRenderWorker().prepare(request(table, syntax: .table, width: 176))
        try #require(layout.parts.count == 6)
        #expect(layout.parts[3].frame.height > layout.parts[2].frame.height)
        #expect(layout.parts[4].frame.minY > layout.parts[3].frame.maxY)
        #expect(layout.height >= layout.parts[5].frame.maxY)
    }

    @Test("数学附件保留无障碍公式原文")
    func formulaAttachment() async throws {
        guard ETNativeMathMarkdownCodec.isAvailable else { return }
        let input = request("结果为 $x^2$ 。")
        let layout = try await ChatMarkdownRenderWorker().prepare(input)
        let text = try #require(layout.parts.first?.string)
        let index = (text.string as NSString).range(of: "\u{FFFC}").location
        try #require(index != NSNotFound)
        let attachment = try #require(text.attribute(.attachment, at: index, effectiveRange: nil) as? NSTextAttachment)
        #expect(attachment.bounds.width > 0 && attachment.bounds.width <= input.width)
        #expect(layout.readableText.contains("x^2"))
    }

    @Test("流式增量与封口后的静态视图使用同一字形布局与像素取整", arguments: [154.5, 320.0])
    func streamingHandoff(width: Double) async throws {
        let id = UUID()
        let worker = ChatMarkdownRenderWorker()
        let prefix = "前缀 **粗体** "
        let source = prefix + String(repeating: "中文 English 👩🏽‍💻 ", count: 10)
        let start = try await worker.prepare(request(prefix, width: CGFloat(width), live: true, id: id))
        let growing = try await worker.prepare(request(source, width: CGFloat(width), live: true, id: id))
        let sealed = try await worker.prepare(request(source, width: CGFloat(width), live: false, id: id))
        let frame = CGRect(x: 0, y: 0, width: CGFloat(width), height: growing.height)
        let live = ChatLiveStreamingTextView(frame: frame)
        let committed = ChatStaticMarkdownTextView(frame: frame)
        live.display(start)
        live.display(growing)
        committed.display(sealed)
        live.layoutIfNeeded()
        let body = try #require(sealed.parts.first)
        let committedStack = body.drawingStack()
        #expect(live.textView.textStorage.isEqual(to: committedStack.storage))
        #expect(live.textView.textContainerInset == .zero)
        #expect(live.textView.textContainer.lineFragmentPadding == 0)
        #expect(live.intrinsicContentSize.height == committed.intrinsicContentSize.height)
        #expect(growing.height == sealed.height)
        let manager = live.textView.layoutManager
        manager.ensureLayout(for: live.textView.textContainer)
        let liveHeight = max(manager.usedRect(for: live.textView.textContainer).height, manager.extraLineFragmentRect.maxY)
        #expect(ceil(liveHeight * 2) == sealed.height * 2)
    }

    @Test("直绘文本的屏幕无障碍坐标和链接正确，短暂摘挂保留位图，持续离窗后释放")
    func staticSurfaceLifetime() async throws {
        let layout = try await ChatMarkdownRenderWorker().prepare(request("可访问 [示例](https://example.org/)"))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        let view = ChatStaticMarkdownTextView(frame: CGRect(x: 18, y: 90, width: 248, height: layout.height))
        host.view.addSubview(view)
        view.display(layout)
        #expect(view.isAccessibilityElement)
        #expect(view.accessibilityLabel == "可访问 示例")
        #expect(view.accessibilityFrame == UIAccessibility.convertToScreenCoordinates(view.bounds, in: view))
        #expect(view.accessibilityCustomActions?.count == 1)
        let bitmap = UIGraphicsImageRenderer(size: view.bounds.size).image { _ in view.draw(view.bounds) }
        view.layer.contents = bitmap.cgImage
        view.removeFromSuperview()
        host.view.addSubview(view)
        try await Task.sleep(for: .milliseconds(40))
        #expect(view.layer.contents != nil)
        view.removeFromSuperview()
        for _ in 0..<20 where view.layer.contents != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(view.layer.contents == nil)
        host.view.addSubview(view)
        view.layer.displayIfNeeded()
        #expect(view.layer.contents != nil)
        view.reset()
        #expect(view.accessibilityLabel == nil && view.accessibilityCustomActions == nil)
    }

    @Test("裁剪层的渐变端点反投影后与完整气泡重合，只有真实边缘保留圆角")
    func decorationCoordinates() throws {
        let full = CGRect(x: 12, y: 48, width: 280, height: 8_000)
        let view = ChatBubbleGroupDecorationView(frame: .zero)
        for y: CGFloat in [0, 2_000, 7_300] {
            let viewport = CGRect(x: 0, y: y, width: 360, height: 800)
            let clip = try #require(ChatBubbleClip(fullGroupFrame: full, viewport: viewport))
            let attributes = ChatBubbleGroupDecorationAttributes(
                forDecorationViewOfKind: ChatBubbleGroupDecorationAttributes.elementKind,
                with: IndexPath(item: 0, section: 0)
            )
            attributes.clip = clip
            attributes.fullGroupFrame = full
            attributes.style = ChatBubbleDecorationStyle(
                groupID: UUID(), role: .user, outgoing: true, fill: .gradient, profile: nil,
                backgroundEnabled: false, topRadius: 18, bottomRadius: 18, separatorY: nil, separatorThickness: 0.5
            )
            attributes.frame = clip.frame
            view.frame = clip.frame
            view.apply(attributes)
            view.layoutIfNeeded()
            let first = clip.frame.minY + view.gradient.startPoint.y * clip.frame.height
            let last = clip.frame.minY + view.gradient.endPoint.y * clip.frame.height
            #expect(abs(first - full.minY) < 0.00001)
            #expect(abs(last - full.maxY) < 0.00001)
            #expect(view.layer.maskedCorners.contains(.layerMinXMinYCorner) == clip.showsTopCorners)
            #expect(view.layer.maskedCorners.contains(.layerMaxXMaxYCorner) == clip.showsBottomCorners)
            #expect(view.gradient.frame.height <= 896)
        }
    }

    @Test("活动块节流随规模增长，最终封口不再等待")
    func throttlePolicy() {
        #expect(request("短", live: true).interval == 0.08)
        #expect(request(String(repeating: "中", count: 300), live: true).interval == 0.16)
        #expect(request(String(repeating: "a", count: 1_300), syntax: .code(language: "swift"), live: true).interval == 0.28)
        #expect(request(String(repeating: "大", count: 1_200), live: true).interval == 0.32)
        #expect(request("终", live: false).interval == 0)
    }

    @Test("浏览历史挂起屏外流式排版，恢复时只回写最新修订并补足气泡内边距")
    func latestSuspendedRevisionWins() async throws {
        var message = ChatMessage(role: .assistant, content: "最后一版")
        message.isReceivingStream = true
        let source = ChatMessageListSnapshot(messages: [message], sessionID: UUID())
        let snapshot = await ChatPresentationBuilder(source: source).prepare()
        let index = try #require(snapshot.bubbleGroupSpans[message.id]?.lowerBound)
        let layout = ChatMessageListLayout(decorationViewClass: ChatBubbleGroupDecorationView.self)
        let view = UICollectionView(frame: CGRect(x: 0, y: 0, width: 390, height: 320), collectionViewLayout: layout)
        let dataSource = ListDataSource(layout: layout, view: view)
        defer { withExtendedLifetime((dataSource, view)) {} }
        let pipeline = dataSource.cells.pipeline
        pipeline.isInteracting = true
        layout.apply(snapshot)
        view.layoutIfNeeded()
        let path = IndexPath(item: index, section: 0)
        let attributes = try #require(layout.layoutAttributesForItem(at: path) as? ChatMessageCellAttributes)
        let key = try #require(attributes.heightKey)
        let insets = attributes.contentInsets
        var received: [ChatTextLayout] = []
        for text in ["首版", "第二版", message.content] {
            let input = ChatTextLayoutRequest(
                key: key, text: text, syntax: .paragraph, width: attributes.size.width - insets.left - insets.right,
                format: .init(), isLive: true
            )
            pipeline.submit(input, visible: false) { received.append($0) }
        }
        try await Task.sleep(for: .milliseconds(50))
        #expect(received.isEmpty)
        pipeline.isInteracting = false
        for _ in 0..<100 where received.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        let last = try #require(received.last)
        #expect(received.count == 1)
        #expect(last.readableText == message.content)
        #expect(layout.heights.height(at: index) == last.height + insets.top + insets.bottom)
    }

    @Test("长代码折叠只展示首片，展开后保留其余分片身份与完整复制来源")
    func foldedCode() async throws {
        let code = String(repeating: "let value = 1\n", count: 160)
        let message = ChatMessage(role: .assistant, content: "~~~swift\n" + code + "~~~")
        let source = ChatMessageListSnapshot(messages: [message], sessionID: UUID())
        var builder = ChatPresentationBuilder(source: source)
        let expanded = await builder.prepare()
        let range = try #require(expanded.bubbleGroupSpans[message.id])
        try #require(range.count > 1)
        let head = expanded.items[range.lowerBound]
        builder.options.collapsedCodeBlocks = [head.id]
        builder.previous = expanded
        let collapsed = await builder.prepare()
        #expect(collapsed.bubbleGroupSpans[message.id]?.count == 1)
        #expect(collapsed.primaryItemID(for: message.id) == head.id)
        #expect(collapsed.items[range.lowerBound].contentRevision != head.contentRevision)
        let full = collapsed.rows[message.id]?.preparedBody?.fragments.map(\.text).joined()
        #expect(full == code)
        builder.options.collapsedCodeBlocks = []
        builder.previous = collapsed
        let restored = await builder.prepare()
        #expect(restored.items.map(\.revision) == expanded.items.map(\.revision))
    }

    @Test("未闭合图表保持流式源码，结束后用同一个首项身份挂载完整图表")
    func mermaidCommit() async throws {
        let session = UUID()
        let graph = "graph TD\n" + String(repeating: "A --> B\n", count: 60)
        var message = ChatMessage(role: .assistant, content: "~~~mermaid\n" + graph)
        message.isReceivingStream = true
        let initial = ChatMessageListSnapshot(messages: [message], sessionID: session)
        let live = await ChatPresentationBuilder(source: initial).prepare()
        let span = try #require(live.bubbleGroupSpans[message.id])
        try #require(span.count > 1)
        for i in span {
            guard case .codeBlock(let fragment) = live.items[i].kind else {
                Issue.record("图表尚未闭合就创建了网页")
                return
            }
            #expect(fragment.isLive == (i == span.upperBound - 1))
        }
        message.content += "~~~"
        let next = ChatMessageListSnapshot(messages: [message], sessionID: session, previous: initial)
        let sealed = await ChatPresentationBuilder(source: next, previous: live).prepare()
        let committed = try #require(sealed.bubbleGroupSpans[message.id])
        #expect(committed.count == 1)
        #expect(sealed.items[committed.lowerBound].id == live.items[span.lowerBound].id)
        guard case .specialContentBlock(.mermaid(let fragment)) = sealed.items[committed.lowerBound].kind else {
            Issue.record("图表封口后丢失")
            return
        }
        #expect(fragment.text == graph)
    }

    @Test("离屏暂停时复用 Cell 取消旧修订，待排版占位不能成为实测高度")
    func reuseDropsPendingText() async throws {
        var message = ChatMessage(role: .assistant, content: "不要回写这条消息")
        message.isReceivingStream = true
        let snapshot = await ChatPresentationBuilder(source: .init(messages: [message], sessionID: UUID())).prepare()
        let layout = ChatMessageListLayout(decorationViewClass: ChatBubbleGroupDecorationView.self)
        layout.apply(snapshot)
        let owner = ChatMessageListCells(layout: layout, settings: ChatCellSettings())
        owner.beginInteraction()
        let index = try #require(snapshot.bubbleGroupSpans[message.id]?.lowerBound)
        let path = IndexPath(item: index, section: 0)
        let original = try #require(layout.layoutAttributesForItem(at: path) as? ChatMessageCellAttributes)
        let cell = ChatMarkdownBlockCell(frame: original.frame)
        cell.bind(snapshot.items[index], using: owner, attributes: original)
        let preferred = try #require(cell.preferredLayoutAttributesFitting(original) as? ChatMessageCellAttributes)
        #expect(preferred.heightKey == nil)
        #expect(!layout.shouldInvalidateLayout(forPreferredLayoutAttributes: preferred, withOriginalAttributes: original))
        cell.alpha = 0
        cell.prepareForReuse()
        owner.finishInteraction(pinnedToBottom: true)
        try await Task.sleep(for: .milliseconds(80))
        #expect(cell.stack.arrangedSubviews.isEmpty)
        #expect(cell.item == nil && cell.key == nil)
        #expect(cell.alpha == 1)
    }

    @Test("液体玻璃跨滚动复用同一表面，确认离窗后释放，回窗重建")
    func glassLifetime() async throws {
        guard #available(iOS 26.0, *) else { return }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        let full = CGRect(x: 10, y: 0, width: 320, height: 6_000)
        let attributes = ChatBubbleGroupDecorationAttributes(
            forDecorationViewOfKind: ChatBubbleGroupDecorationAttributes.elementKind, with: IndexPath(item: 0, section: 0)
        )
        attributes.fullGroupFrame = full
        attributes.style = ChatBubbleDecorationStyle(
            groupID: UUID(), role: .assistant, outgoing: false, fill: .liquidGlass, profile: nil,
            backgroundEnabled: true, topRadius: 18, bottomRadius: 18, separatorY: nil, separatorThickness: 0.5
        )
        let view = ChatBubbleGroupDecorationView(frame: .zero)
        host.view.addSubview(view)
        var identity: ObjectIdentifier?
        for y: CGFloat in [0, 32, 256, 500] {
            let clip = try #require(ChatBubbleClip(fullGroupFrame: full, viewport: CGRect(x: 0, y: y, width: 360, height: 500)))
            attributes.clip = clip
            attributes.frame = clip.frame
            view.frame = clip.frame
            view.apply(attributes)
            view.layoutIfNeeded()
            let surface = try #require(view.glass)
            if let identity { #expect(identity == ObjectIdentifier(surface)) }
            identity = ObjectIdentifier(surface)
            #expect(surface.frame == view.bounds)
        }
        view.removeFromSuperview()
        host.view.addSubview(view)
        try await Task.sleep(for: .milliseconds(30))
        #expect(view.glass.map { ObjectIdentifier($0) } == identity)
        view.removeFromSuperview()
        for _ in 0..<20 where view.glass != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(view.glass == nil)
        host.view.addSubview(view)
        #expect(view.glass != nil)
        #expect(view.glass?.frame == view.bounds)
    }

    @Test("助手气泡保留 0% 至 100% 自定义不透明度，且先 apply 后入窗无需二次布局即铺满玻璃表面")
    func assistantBubbleOpacityAndPreMountApplyGlassFrame() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        let bubbleFrame = CGRect(x: 16, y: 64, width: 300, height: 180)
        let clip = try #require(ChatBubbleClip(
            fullGroupFrame: bubbleFrame,
            viewport: CGRect(x: 0, y: 0, width: 390, height: 844)
        ))

        var zeroAlphaProfile = ChatAppearanceProfile.defaultProfile
        zeroAlphaProfile.assistantBubble = ChatAppearanceColorSlot(isEnabled: true, hex: "F2F2F700")

        let attributes = ChatBubbleGroupDecorationAttributes(
            forDecorationViewOfKind: ChatBubbleGroupDecorationAttributes.elementKind,
            with: IndexPath(item: 0, section: 0)
        )
        attributes.fullGroupFrame = bubbleFrame
        attributes.clip = clip
        attributes.frame = clip.frame
        attributes.style = ChatBubbleDecorationStyle(
            groupID: UUID(), role: .assistant, outgoing: false, fill: .liquidGlass,
            profile: zeroAlphaProfile, backgroundEnabled: true,
            topRadius: 18, bottomRadius: 18, separatorY: nil, separatorThickness: 0.5
        )

        // 模拟 UICollectionView 真实挂载顺序：先以最终 frame 初始化并 apply 属性（此时 window == nil），随后 addSubview 入窗且不再触发尺寸变更。
        let view = ChatBubbleGroupDecorationView(frame: bubbleFrame)
        view.apply(attributes)
        host.view.addSubview(view)

        let zeroColors = try #require(view.gradient.colors as? [CGColor])
        #expect(zeroColors.count == 2)
        for cgColor in zeroColors {
            #expect(cgColor.alpha == 0)
        }
        if #available(iOS 26.0, *) {
            let glass = try #require(view.glass)
            #expect(!glass.isHidden)
            #expect(glass.frame == view.bounds)
            #expect(glass.bounds.size == bubbleFrame.size)
        }

        var halfAlphaProfile = ChatAppearanceProfile.defaultProfile
        halfAlphaProfile.assistantBubble = ChatAppearanceColorSlot(isEnabled: true, hex: "10182080")
        let halfExpectedBaseAlpha = CGFloat(0x80) / 255.0

        attributes.style = ChatBubbleDecorationStyle(
            groupID: UUID(), role: .assistant, outgoing: false, fill: .liquidGlass,
            profile: halfAlphaProfile, backgroundEnabled: false,
            topRadius: 18, bottomRadius: 18, separatorY: nil, separatorThickness: 0.5
        )
        view.apply(attributes)
        let halfNoWallpaper = try #require((view.gradient.colors as? [CGColor])?.first)
        #expect(abs(halfNoWallpaper.alpha - halfExpectedBaseAlpha) < 0.01)

        if !UIAccessibility.isReduceTransparencyEnabled {
            attributes.style = ChatBubbleDecorationStyle(
                groupID: UUID(), role: .assistant, outgoing: false, fill: .liquidGlass,
                profile: halfAlphaProfile, backgroundEnabled: true,
                topRadius: 18, bottomRadius: 18, separatorY: nil, separatorThickness: 0.5
            )
            view.apply(attributes)
            let halfWithWallpaper = try #require((view.gradient.colors as? [CGColor])?.first)
            #expect(abs(halfWithWallpaper.alpha - halfExpectedBaseAlpha * 0.75) < 0.01)
        }
    }

    @Test("思考与工具字号在缩小或放大自定义倍率时均跟随缩放且小于正文")
    func reasoningAndToolFontsFollowCustomScaleBelowBody() async throws {
        let worker = ChatMarkdownRenderWorker()
        let traits = UITraitCollection(preferredContentSizeCategory: .large)
        for scale in [0.75, 1.0, 1.35] {
            var format = ChatTextFormat()
            format.fontScale = scale
            format.sizeCategory = UIContentSizeCategory.large.rawValue

            let bodyID = UUID()
            let bodyRevision = ChatItemRevision(
                sessionID: nil, messageID: bodyID, itemID: .markdownBlock(bodyID, blockIndex: 0),
                contentRevision: 1, layoutEnvironmentRevision: 1
            )
            let bodyRequest = ChatTextLayoutRequest(
                key: .init(bodyRevision, width: 300, scale: 2),
                text: "正文内容对比样本", syntax: .paragraph, width: 300, format: format, reasoning: false
            )
            let reasoningID = UUID()
            let reasoningRevision = ChatItemRevision(
                sessionID: nil, messageID: reasoningID, itemID: .inlineReasoning(reasoningID, part: 0),
                contentRevision: 2, layoutEnvironmentRevision: 1
            )
            let reasoningRequest = ChatTextLayoutRequest(
                key: .init(reasoningRevision, width: 300, scale: 2),
                text: "思考过程对比样本", syntax: .paragraph, width: 300, format: format, reasoning: true
            )

            let bodyLayout = try await worker.prepare(bodyRequest)
            let reasoningLayout = try await worker.prepare(reasoningRequest)
            let bodyAttr = try #require(bodyLayout.parts.first?.string)
            let reasoningAttr = try #require(reasoningLayout.parts.first?.string)
            let bodyFont = try #require(bodyAttr.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
            let reasoningFont = try #require(reasoningAttr.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)

            let headerFont = ChatCellStyle.font(.subheadline, weight: .medium, scale: scale, monospacedDigits: true, traits: traits)
            let toolResultFont = ChatCellStyle.font(.footnote, weight: .regular, scale: scale, traits: traits)

            #expect(reasoningFont.pointSize < bodyFont.pointSize)
            #expect(headerFont.pointSize < bodyFont.pointSize)
            #expect(toolResultFont.pointSize < headerFont.pointSize)
        }

        let shrunkHeader = ChatCellStyle.font(.subheadline, weight: .medium, scale: 0.75, traits: traits)
        let normalHeader = ChatCellStyle.font(.subheadline, weight: .medium, scale: 1.0, traits: traits)
        let enlargedHeader = ChatCellStyle.font(.subheadline, weight: .medium, scale: 1.35, traits: traits)
        #expect(shrunkHeader.pointSize < normalHeader.pointSize)
        #expect(normalHeader.pointSize < enlargedHeader.pointSize)
    }

    @Test("单行中长句按最大屏宽上限排版不提前折行，实测宽度回写后气泡精确包裹真实字形")
    func singleLineBubbleUsesFullAvailableWidthBeforeWrappingAndShrinksToMeasuredGlyphs() async throws {
        let sentence = "“老公帅气，天天看着跟过节一样～”"
        let userMessage = ChatMessage(role: .user, content: sentence)
        var options = ChatPresentationOptions()
        options.environment.showsUserAvatar = true
        options.environment.avatars.position = .above
        let snapshot = ChatPresentationBuilder(
            source: ChatMessageListSnapshot(messages: [userMessage], sessionID: UUID()),
            options: options
        ).build()

        let listLayout = ChatMessageListLayout(decorationViewClass: ChatBubbleGroupDecorationView.self)
        let collectionView = UICollectionView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), collectionViewLayout: listLayout)
        let dataSource = ListDataSource(layout: listLayout, view: collectionView)
        defer { withExtendedLifetime((dataSource, collectionView)) {} }
        listLayout.apply(snapshot)
        collectionView.layoutIfNeeded()

        let firstIndex = try #require(snapshot.bubbleGroupSpans[userMessage.id]?.lowerBound)
        let path = IndexPath(item: firstIndex, section: 0)
        let initialCellAttrs = try #require(listLayout.layoutAttributesForItem(at: path) as? ChatMessageCellAttributes)
        let key = try #require(initialCellAttrs.heightKey)
        #expect(initialCellAttrs.layoutContentWidth >= 320)

        let textLayout = try await ChatMarkdownRenderWorker().prepare(ChatTextLayoutRequest(
            key: key, text: sentence, syntax: .paragraph, width: initialCellAttrs.layoutContentWidth, format: .init()
        ))
        let stack = try #require(textLayout.parts.first).drawingStack()
        var lineCount = 0
        stack.manager.enumerateLineFragments(forGlyphRange: stack.manager.glyphRange(for: stack.container)) { _, _, _, _, _ in
            lineCount += 1
        }
        #expect(lineCount == 1, "16 字中文句子在 390pt 屏宽单行上限内绝不应提前折成两行")

        listLayout.updateHeights([textLayout.heightUpdate()])
        let settledCellAttrs = try #require(listLayout.layoutAttributesForItem(at: path) as? ChatMessageCellAttributes)
        let settledBubbleAttrs = try #require(listLayout.layoutAttributesForDecorationView(
            ofKind: ChatBubbleGroupDecorationAttributes.elementKind, at: path
        ) as? ChatBubbleGroupDecorationAttributes)

        let expectedBubbleWidth = textLayout.naturalWidth + settledCellAttrs.contentInsets.left + settledCellAttrs.contentInsets.right
        #expect(abs(settledCellAttrs.frame.width - expectedBubbleWidth) <= 1)
        #expect(settledBubbleAttrs.frame.width == settledCellAttrs.frame.width)
        #expect(settledBubbleAttrs.frame.minX == settledCellAttrs.frame.minX)
    }

    @Test("极短两字消息在各字号倍率下均保持单行水平气泡不竖排，且关闭防孤字提前推挤折行")
    func twoCharacterBubbleRemainsSingleHorizontalLineAcrossScales() async throws {
        let shortText = "这个"
        let userMessage = ChatMessage(role: .user, content: shortText)
        let worker = ChatMarkdownRenderWorker()

        let bodyFont = UIFont.preferredFont(forTextStyle: .body)
        for scale in [0.75, 1.0, 1.35] {
            var options = ChatPresentationOptions()
            options.environment.showsUserAvatar = true
            options.environment.avatars.position = .above
            options.environment.lineHeight = bodyFont.lineHeight * CGFloat(scale)
            options.environment.characterWidth = bodyFont.pointSize * CGFloat(scale) / 2
            let snapshot = ChatPresentationBuilder(
                source: ChatMessageListSnapshot(messages: [userMessage], sessionID: UUID()),
                options: options
            ).build()

            let listLayout = ChatMessageListLayout(decorationViewClass: ChatBubbleGroupDecorationView.self)
            let collectionView = UICollectionView(
                frame: CGRect(x: 0, y: 0, width: 390, height: 844),
                collectionViewLayout: listLayout
            )
            let dataSource = ListDataSource(layout: listLayout, view: collectionView)
            defer { withExtendedLifetime((dataSource, collectionView)) {} }
            listLayout.apply(snapshot)
            collectionView.layoutIfNeeded()

            let firstIndex = try #require(snapshot.bubbleGroupSpans[userMessage.id]?.lowerBound)
            let path = IndexPath(item: firstIndex, section: 0)
            let initialCellAttrs = try #require(listLayout.layoutAttributesForItem(at: path) as? ChatMessageCellAttributes)
            let key = try #require(initialCellAttrs.heightKey)

            var format = ChatTextFormat()
            format.outgoing = true
            format.fontScale = scale
            let textLayout = try await worker.prepare(ChatTextLayoutRequest(
                key: key,
                text: shortText,
                syntax: .paragraph,
                width: initialCellAttrs.layoutContentWidth,
                format: format
            ))
            let part = try #require(textLayout.parts.first)
            let paragraphStyle = try #require(
                part.string.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
            )
            #expect(paragraphStyle.lineBreakStrategy.isEmpty)

            let stack = part.drawingStack()
            var lineCount = 0
            stack.manager.enumerateLineFragments(forGlyphRange: stack.manager.glyphRange(for: stack.container)) { _, _, _, _, _ in
                lineCount += 1
            }
            #expect(lineCount == 1, "两字短消息在倍率 \(scale) 下必须保持单行水平排布")

            listLayout.updateHeights([textLayout.heightUpdate()])
            let settledCellAttrs = try #require(listLayout.layoutAttributesForItem(at: path) as? ChatMessageCellAttributes)
            #expect(settledCellAttrs.frame.width >= textLayout.naturalWidth + 24)
            #expect(settledCellAttrs.frame.width < 140)
        }
    }

    @Test("消息功能栏请求时间项仅展示请求时刻，不附加额外毫秒耗时标签")
    func messageActionBarRequestTimeOmitsMillisecondDurationLabel() throws {
        let startedAt = Date(timeIntervalSince1970: 1_766_145_600)
        let completedAt = startedAt.addingTimeInterval(15.991)
        var assistant = ChatMessage(role: .assistant, content: "回复内容")
        assistant.requestedAt = startedAt
        assistant.responseMetrics = MessageResponseMetrics(
            requestStartedAt: startedAt,
            responseCompletedAt: completedAt,
            totalResponseDuration: 15.991
        )

        var options = ChatPresentationOptions()
        options.environment.actionBar = MessageActionBarConfiguration(
            assistantItems: [.requestTime],
            userItems: [],
            assistantAlignment: .leading,
            userAlignment: .trailing
        )
        let snapshot = ChatPresentationBuilder(
            source: ChatMessageListSnapshot(messages: [assistant], sessionID: UUID()),
            options: options
        ).build()

        let listLayout = ChatMessageListLayout(decorationViewClass: ChatBubbleGroupDecorationView.self)
        listLayout.apply(snapshot)
        let owner = ChatMessageListCells(layout: listLayout, settings: ChatCellSettings())

        let actionIndex = try #require(snapshot.indexByItemID[.messageActionBar(assistant.id)])
        let attrs = try #require(
            listLayout.layoutAttributesForItem(at: IndexPath(item: actionIndex, section: 0)) as? ChatMessageCellAttributes
        )
        let cell = ChatMessageActionCell(frame: attrs.frame)
        cell.bind(snapshot.items[actionIndex], using: owner, attributes: attrs)

        func collectLabels(in root: UIView) -> [String] {
            var texts: [String] = []
            if let button = root as? UIButton, let title = button.configuration?.title, !title.isEmpty {
                texts.append(title)
            } else if let label = root as? UILabel, let value = label.text, !value.isEmpty {
                texts.append(value)
            }
            for child in root.subviews {
                texts.append(contentsOf: collectLabels(in: child))
            }
            return texts
        }

        let visibleTexts = collectLabels(in: cell.contentView)
        let expectedTime = startedAt.formatted(date: .omitted, time: .shortened)
        #expect(visibleTexts.contains(expectedTime))
        #expect(!visibleTexts.contains { $0.contains("ms") })
    }

    @Test("连续思考段落与相邻思考步骤仅在首部渲染单个小灯泡，工具间隔后恢复新灯泡")
    func connectedReasoningTimelineShowsSingleLeadingBulb() throws {
        let call1 = InternalToolCall(id: "tool-1", toolName: "linux_shell", arguments: "{}", result: "执行失败")
        let turn1 = ChatMessage(role: .assistant, content: "", toolCalls: [call1])
        let toolResult1 = ChatMessage(role: .tool, content: "执行失败", toolCalls: [call1])
        let turn2 = ChatMessage(
            role: .assistant,
            content: "",
            reasoningContent: "**Executing initial conversation history summary**\n\nI am now processing the complete conversation history."
        )
        let call2 = InternalToolCall(id: "tool-2", toolName: "linux_shell", arguments: "{}", result: "执行完成")
        let turn3 = ChatMessage(
            role: .assistant,
            content: "",
            reasoningContent: "**Computing precise lunar calendar date**\n\nI am executing JavaScript code to determine the lunar date.",
            toolCalls: [call2]
        )
        let toolResult2 = ChatMessage(role: .tool, content: "执行完成", toolCalls: [call2])
        let host = ChatMessage(
            role: .assistant,
            content: "正式回复结论",
            reasoningContent: "**Finalizing diary card**\n\nPolishing final response."
        )

        let sessionID = UUID()
        let source = ChatMessageListSnapshot(
            messages: [turn1, toolResult1, turn2, turn3, toolResult2, host],
            sessionID: sessionID,
            mergeReasoningAndToolCalls: true
        )
        let group = try #require(source.mergedProcessSnapshot.hostPresentations[host.id]?.leadingGroup)

        var builder = ChatPresentationBuilder(source: source)
        builder.options.mergesProcesses = true
        builder.options.processDisclosure[group.id] = .expanded
        let snapshot = builder.build()

        let stepIndices = snapshot.items.indices.filter { index in
            if case .mergedProcessStep = snapshot.items[index].kind { return true }
            return false
        }
        // 步骤顺序：tool1 (1) + turn2 思考两段 (2) + turn3 相连思考两段 (2) + tool2 (1) + host 思考两段 (2) = 8 项
        #expect(stepIndices.count == 8)

        let reasoningIconFlags: [Bool] = stepIndices.compactMap { index in
            guard case .mergedProcessStep(_, _, .reasoning(let part)) = snapshot.items[index].kind else { return nil }
            return part.showsIcon
        }
        // 前四段连续思考仅最顶部第一段显示灯泡；被 tool2 隔开后，新一轮思考首段重新显示灯泡、续段隐藏。
        #expect(reasoningIconFlags == [true, false, false, false, true, false])

        let listLayout = ChatMessageListLayout(decorationViewClass: ChatBubbleGroupDecorationView.self)
        listLayout.apply(snapshot)
        let owner = ChatMessageListCells(layout: listLayout, settings: ChatCellSettings())

        func inspectTimelineRail(at itemIndex: Int) throws -> (icons: Int, lines: Int) {
            let attrs = try #require(
                listLayout.layoutAttributesForItem(at: IndexPath(item: itemIndex, section: 0)) as? ChatMessageCellAttributes
            )
            let cell = ChatProcessStepCell(frame: attrs.frame)
            cell.bind(snapshot.items[itemIndex], using: owner, attributes: attrs)
            let rowStack = try #require(cell.stack.arrangedSubviews.first as? UIStackView)
            let rail = try #require(rowStack.arrangedSubviews.first)
            let icons = rail.subviews.filter { $0 is UIImageView }.count
            let lines = rail.subviews.filter { !($0 is UIImageView) }.count
            return (icons, lines)
        }

        // 第 1 段思考（紧跟 tool1 之后）：1 个小灯泡 + 上下两段连接线
        let leadingReasoningRail = try inspectTimelineRail(at: stepIndices[1])
        #expect(leadingReasoningRail.icons == 1)
        #expect(leadingReasoningRail.lines == 2)

        // 紧邻的后续 3 段思考（含同条思考正文段落与下一轮相连思考标题/正文）：0 个小灯泡 + 1 条连续贯通竖线
        for continuationOffset in [2, 3, 4] {
            let continuationRail = try inspectTimelineRail(at: stepIndices[continuationOffset])
            #expect(continuationRail.icons == 0)
            #expect(continuationRail.lines == 1)
        }

        // tool2 之后的新一轮思考首段：重新渲染 1 个小灯泡
        let resumedReasoningRail = try inspectTimelineRail(at: stepIndices[6])
        #expect(resumedReasoningRail.icons == 1)
        #expect(resumedReasoningRail.lines == 2)

        // 合并过程框末尾的思考续段（下方紧接正式回复 Markdown）：0 个小灯泡 + 1 条收尾竖线，且不越界视为仍有下一步
        let trailingContinuationCell = ChatProcessStepCell(frame: .zero)
        let trailingIndex = stepIndices[7]
        let trailingAttrs = try #require(
            listLayout.layoutAttributesForItem(at: IndexPath(item: trailingIndex, section: 0)) as? ChatMessageCellAttributes
        )
        trailingContinuationCell.bind(snapshot.items[trailingIndex], using: owner, attributes: trailingAttrs)
        #expect(!trailingContinuationCell.hasNextMergedProcessStep(for: snapshot.items[trailingIndex], groupID: group.id))

        // 非合并模式下，单条多段内联思考展开后同样仅首段显示小灯泡
        let standaloneSource = ChatMessageListSnapshot(messages: [turn2], sessionID: sessionID, mergeReasoningAndToolCalls: false)
        var standaloneBuilder = ChatPresentationBuilder(source: standaloneSource)
        standaloneBuilder.options.mergesProcesses = false
        standaloneBuilder.options.reasoningDisclosure[turn2.id] = .expanded
        let standaloneSnapshot = standaloneBuilder.build()
        let inlineParts: [ChatReasoningPart] = standaloneSnapshot.items.compactMap { item in
            if case .inlineReasoning(let part) = item.kind { return part }
            return nil
        }
        #expect(inlineParts.map(\.showsIcon) == [true, false])
    }

    @Test("Markdown 内联图片绑定透明占位符消除系统白色文件图标，异步下载完成后无需切换前后台即可即时收紧显示并支持点击预览")
    func inlineMarkdownImageEliminatesFolderIconAndDisplaysImmediately() async throws {
        let roseURL = try #require(URL(string: "https://example.org/white-roses-portrait.png"))
        let albumLink = try #require(URL(string: "https://example.org/album"))

        let plainImageLayout = try await ChatMarkdownRenderWorker().prepare(
            request("桌面花束：\n\n![九朵白玫瑰](\(roseURL.absoluteString))", width: 300)
        )
        let attributed = try #require(plainImageLayout.parts.first?.string)
        let attachmentIndex = (attributed.string as NSString).range(of: "\u{FFFC}").location
        try #require(attachmentIndex != NSNotFound)
        let attachment = try #require(
            attributed.attribute(.attachment, at: attachmentIndex, effectiveRange: nil) as? NSTextAttachment
        )
        // 核心断言 1：附件必须携带非 nil 透明占位图，阻止 TextKit 1 回退绘制系统 public.data 白色文件图标
        let placeholder = try #require(attachment.image)
        #expect(placeholder.size == CGSize(width: 1, height: 1))
        // 普通 ![alt](url) 不伪造外部跳转链接，避免点按图片误跳外部浏览器
        #expect(plainImageLayout.links.isEmpty)

        // 显式嵌套超链接的图片 [![alt](img)](target) 保留外层跳转链接供菜单使用
        let linkedImageLayout = try await ChatMarkdownRenderWorker().prepare(
            request("[![九朵白玫瑰](\(roseURL.absoluteString))](\(albumLink.absoluteString))", width: 300)
        )
        #expect(linkedImageLayout.links == [albumLink])

        // 构造 3:4 竖图 PNG 数据并通过注入的 MarkdownRemoteImageLoader 异步返回，验证无需“小退 App”即可上屏并收紧左右边框
        let portraitRenderer = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 400))
        let portraitPNG = portraitRenderer.pngData { ctx in
            UIColor.systemOrange.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 300, height: 400))
        }
        let loader = MarkdownRemoteImageLoader { requestedURL in
            #expect(requestedURL == roseURL)
            try await Task.sleep(for: .milliseconds(25))
            return portraitPNG
        }

        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        let surface = ChatStaticMarkdownTextView(
            frame: CGRect(x: 0, y: 0, width: 300, height: plainImageLayout.height)
        )
        surface.imageLoader = loader
        var previewedURL: URL?
        surface.onImagePreview = { url, _, _ in
            previewedURL = url
        }
        host.view.addSubview(surface)
        surface.display(plainImageLayout)

        let mounted = try #require(surface.mountedImageViews.first)
        for _ in 0..<200 where mounted.loadedImage == nil {
            try await Task.sleep(for: .milliseconds(15))
        }
        let loaded = try #require(mounted.loadedImage)
        #expect(loaded.size.height > loaded.size.width)
        // 核心断言 2：3:4 竖图加载完成后 cardView 贴合竖图宽度收紧，左右留白区域不拦截气泡点击
        #expect(mounted.cardView.frame.width < mounted.bounds.width - 60)
        #expect(mounted.point(inside: CGPoint(x: mounted.cardView.frame.midX, y: mounted.cardView.frame.midY), with: nil))
        #expect(!mounted.point(inside: CGPoint(x: mounted.bounds.maxX - 4, y: mounted.bounds.midY), with: nil))
        #expect(previewedURL == nil)
    }
}
