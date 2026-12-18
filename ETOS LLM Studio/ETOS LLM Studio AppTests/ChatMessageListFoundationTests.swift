import Foundation
import UIKit
import Testing
import ETOSCore
@testable import ETOS_LLM_Studio_App

struct ChatMessageListFoundationTests {
    private struct Generator {
        var state: UInt64 = 0x4979_8482_efc1_dac0

        mutating func next(_ limit: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 24) % UInt64(limit))
        }
    }

    @Test("线性建树和随机高度、间距修正与逐项累加等价，包含零高度及闭区间端点")
    func fenwickMatchesLinearScan() {
        var random = Generator()
        var heights: [CGFloat] = []
        var gaps: [CGFloat] = []
        var tree = ChatMessageHeightIndex()
        #expect(tree.indexRange(intersecting: -1...1).isEmpty)
        // 四分之一点可用二进制精确表示，断言不需要用容差掩盖边界错误。
        for round in 0..<4 {
            for _ in 0..<384 {
                heights.append(CGFloat(random.next(800)) / 4)
                gaps.append(CGFloat(random.next(32)) / 4)
            }
            tree.rebuild(heights: heights, spacings: gaps, topPadding: 13, bottomPadding: 21)
            for step in 0..<320 {
                let index = random.next(heights.count)
                let newHeight = CGFloat(random.next(1_200)) / 4
                let gap = CGFloat(random.next(52)) / 4
                let heightDelta = tree.updateHeight(at: index, to: newHeight)
                let spacingDelta = tree.updateSpacing(at: index, to: gap)
                #expect(heightDelta == newHeight - heights[index])
                #expect(spacingDelta == gap - gaps[index])
                heights[index] = newHeight
                gaps[index] = gap
                var y: CGFloat = 13
                var frames: [ClosedRange<CGFloat>] = []
                for i in heights.indices {
                    let frame = y...(y + heights[i])
                    frames.append(frame)
                    if step % 64 == 0 || i == index {
                        #expect(tree.minY(at: i) == frame.lowerBound)
                        #expect(tree.frameYRange(at: i) == frame)
                    }
                    y += heights[i] + gaps[i]
                }
                #expect(tree.contentHeight == y + 21)
                let start = CGFloat(random.next(Int(y) + 200)) - 100
                let end = start + CGFloat(random.next(800))
                let edge = frames[index].upperBound
                let queries = [start...end, edge...edge, (edge + gap / 2)...(edge + gap / 2), y...(y + 21)]
                for query in queries {
                    let expected = frames.indices.filter { frames[$0].overlaps(query) }
                    let actual = tree.indexRange(intersecting: query)
                    #expect(Array(actual) == expected)
                }
            }
            #expect(tree.count == (round + 1) * 384)
        }
        tree.rebuild(heights: [20, 0, 0, 20], spacings: [0, 0, 0, 4])
        #expect(tree.indexRange(intersecting: 20...20) == 0..<4)
        #expect(tree.indexRange(intersecting: 41...43).isEmpty)
    }

    @Test("同一五元组与宽度桶内实测高度优先，过期修订和旋转后的宽度均不命中")
    func cachePriority() throws {
        let id = UUID()
        let message = ChatMessage(id: id, role: .assistant, content: "正文")
        let session = UUID()
        let before = presentation([message], session: session)
        let i = try #require(before.bubbleGroupSpans[id]?.lowerBound)
        let revision = before.items[i].revision
        let key = ChatMessageHeightCache.Key(revision, width: 300, scale: 3)
        var cache = ChatMessageHeightCache()
        cache.store(58, for: key, source: .estimated)
        cache.store(65, for: key, source: .precomputed)
        cache.store(9, for: key, source: .estimated)
        #expect(cache[key]?.height == 65)
        cache.store(71, for: key, source: .measured)
        cache.store(69, for: key, source: .precomputed)
        cache.store(30, for: key, source: .estimated)
        #expect(cache[key]?.height == 71)
        #expect(cache[.init(revision, width: 299, scale: 3)] == nil)
        var edited = message
        edited.content += "追加"
        #expect(!presentation([edited], session: session).accepts(revision))
        #expect(!presentation([message], session: UUID()).accepts(revision))
        var options = ChatPresentationOptions()
        options.environment.revision = 1
        #expect(!presentation([message], session: session, options: options).accepts(revision))
    }

    @Test("两万字的二十块气泡始终裁在屏高加九十六点内，渐变始终使用完整消息坐标")
    func viewportClamping() throws {
        let text = Array(repeating: String(repeating: "文", count: 1_000), count: 20).joined(separator: "\n\n")
        let message = ChatMessage(role: .assistant, content: text)
        let snapshot = presentation([message])
        let span = try #require(snapshot.bubbleGroupSpans[message.id])
        #expect(span.count == 20)
        var heights = ChatMessageHeightIndex()
        heights.rebuild(heights: Array(repeating: 400, count: span.count), topPadding: 240)
        let full = CGRect(x: 18, y: heights.minY(at: 0), width: 320, height: heights.contentHeight - 240)
        #expect(full.height == 8_000)
        for offset in stride(from: -600, through: 8_300, by: 4) {
            let viewport = CGRect(x: 0, y: CGFloat(offset), width: 390, height: 800)
            let expected = full.intersection(viewport.insetBy(dx: 0, dy: -48))
            let clip = ChatBubbleClip(fullGroupFrame: full, viewport: viewport)
            if expected.isNull || expected.isEmpty {
                #expect(clip == nil)
                continue
            }
            let value = try #require(clip)
            #expect(value.frame == expected)
            #expect(value.frame.height <= 896)
            #expect(value.showsTopCorners == (expected.minY == full.minY))
            #expect(value.showsBottomCorners == (expected.maxY == full.maxY))
            #expect(value.gradientStartRatio == (expected.minY - 240) / 8_000)
            #expect(value.gradientEndRatio == (expected.maxY - 240) / 8_000)
            #expect(value.gradientStartRatio >= 0 && value.gradientEndRatio <= 1)
            #expect(value.gradientStartRatio < value.gradientEndRatio)
        }
    }

    @Test("流式长行按扩展字素切分，追加与封口均只改变活跃尾片", arguments: [false, true])
    func streamingTail(code: Bool) throws {
        let session = UUID()
        let family = "👨‍👩‍👧‍👦"
        let body = String(repeating: family, count: 4_350)
        var message = ChatMessage(role: .assistant, content: (code ? "~~~~swift\n" : "") + body)
        message.isReceivingStream = true
        var options = ChatPresentationOptions()
        options.isSending = true
        let old = presentation([message], session: session, options: options)
        let range = try #require(old.bubbleGroupSpans[message.id])
        #expect(range.count == 3)
        message.content += "尾部"
        let next = ChatMessageListSnapshot(messages: [message], sessionID: session, previous: old.source)
        let new = ChatPresentationBuilder(source: next, options: options, previous: old).build()
        let fresh = ChatPresentationBuilder(source: next, options: options).build()
        #expect(new.items.map(\.revision) == fresh.items.map(\.revision))
        var recovered = ""
        for i in range {
            let previous = old.items[i]
            let current = new.items[i]
            #expect(previous.id == current.id)
            #expect((previous.contentRevision == current.contentRevision) == (i != range.upperBound - 1))
            let fragment: ChatTextFragment
            switch current.kind {
            case .markdownBlock(let value), .codeBlock(let value): fragment = value
            default:
                Issue.record("正文被错误地改成了其他类型")
                return
            }
            #expect(fragment.isLive == (i == range.upperBound - 1))
            #expect(fragment.text.count <= ChatMarkdownBlockSplitter.maximumCharacters)
            if code { #expect(fragment.syntax == .code(language: "swift")) }
            recovered += fragment.text
        }
        #expect(recovered == body + "尾部")
        if code {
            message.content += "\n~~~~swift"
            let closed = presentation([message], session: session, options: options)
            for i in range.dropLast() { #expect(closed.items[i].revision == new.items[i].revision) }
            let last = closed.items[range.upperBound - 1]
            if case .codeBlock(let value) = last.kind {
                #expect(value.closesFence && !value.isLive)
            } else {
                Issue.record("代码块封口后丢失")
            }
        }
    }

    @Test("标题、引用、列表、表格、代码和未闭合图表按顶层结构拆分")
    func markdownStructure() throws {
        let source = "# 标题\n\n> 引用\n> 第二行\n\n1. 甲\n2. 乙\n\n|甲|乙|\n|:--|--:|\n|1|2|\n\n~~~swift\n# 代码\n~~~\n~~~mmd\ngraph TD"
        let parts = ChatMarkdownBlockSplitter.split(source, streaming: true)
        let expected: [ChatTextFragment.Syntax] = [.heading, .quote, .list, .table, .code(language: "swift"), .mermaid]
        #expect(parts.map(\.syntax) == expected)
        #expect(parts.filter(\.isLive).count == 1)
        #expect(parts.last?.text == "graph TD")
        let lines = String(repeating: "let x = 2\n", count: 200)
        let code = ChatMarkdownBlockSplitter.split("~~~\n" + lines + "~~~")
        #expect(code.count == 5)
        #expect(code.map(\.text).joined() == lines)
        #expect(code.allSatisfy { $0.lineCount <= ChatMarkdownBlockSplitter.maximumLines })
        #expect(code.last?.closesFence == true)
    }

    @Test("四十组工具步骤与内联结果只保留一个宿主，折叠和限高预览均不创建步骤项")
    func mergedTools() throws {
        var input: [ChatMessage] = []
        for i in 0..<40 {
            let call = InternalToolCall(id: "t\(i)", toolName: "search", arguments: "{}", result: "完成")
            input.append(ChatMessage(role: .assistant, content: "", reasoningContent: "思考 \(i)", toolCalls: [call]))
            input.append(ChatMessage(role: .tool, content: "完成", toolCalls: [call]))
        }
        let host = ChatMessage(role: .assistant, content: "最终结论")
        let source = ChatMessageListSnapshot(messages: input + [host], sessionID: UUID(), mergeReasoningAndToolCalls: true)
        let group = try #require(source.mergedProcessSnapshot.hostPresentations[host.id]?.leadingGroup)
        var builder = ChatPresentationBuilder(source: source)
        builder.options.mergesProcesses = true
        let collapsed = builder.build()
        let range = try #require(collapsed.bubbleGroupSpans[host.id])
        #expect(range.count == 2)
        #expect(collapsed.items[range.lowerBound].segment == .first)
        #expect(collapsed.items[range.upperBound - 1].segment == .last)
        for step in input {
            #expect(collapsed.itemIndicesByMessageID[step.id] == nil)
            #expect(collapsed.primaryItemID(for: step.id) == collapsed.primaryItemID(for: host.id))
        }
        builder.options.processDisclosure[group.id] = .preview
        let preview = builder.build()
        #expect(preview.items.map(\.id) == collapsed.items.map(\.id))
        builder.options.processDisclosure[group.id] = .expanded
        let expanded = builder.build()
        let steps = expanded.items.filter {
            if case .mergedProcessStep = $0.kind { return true }
            return false
        }
        #expect(steps.count == group.steps.count)
        #expect(steps.count == 80)
        #expect(steps.allSatisfy { $0.bubbleGroupID == host.id && $0.segment == .middle })
        #expect(expanded.items.count == expanded.indexByItemID.count)
        builder.options.processDisclosure[group.id] = .collapsed
        #expect(builder.build().items.map(\.revision) == collapsed.items.map(\.revision))
        builder.options.window = ChatHistoryWindow(lowerBound: 0, upperBound: 25)
        let staleWindow = builder.build()
        #expect(staleWindow.bubbleGroupSpans[host.id]?.count == 2)
    }

    @Test("折叠的工具审批按来源会话隔离，展开后入口跟随对应步骤")
    func pendingApproval() throws {
        let session = UUID()
        let call = InternalToolCall(id: "pending", toolName: "search", arguments: "{}")
        let message = ChatMessage(role: .assistant, content: "", toolCalls: [call])
        let source = ChatMessageListSnapshot(messages: [message], sessionID: session, mergeReasoningAndToolCalls: true)
        let group = try #require(source.mergedProcessSnapshot.hostPresentations[message.id]?.leadingGroup)
        var builder = ChatPresentationBuilder(source: source)
        for id in [session, UUID()] {
            let request = ToolPermissionRequest(
                toolName: call.toolName, displayName: nil, arguments: "{}", sourceSessionID: id, toolCallID: call.id
            )
            builder.options.approval = request
            builder.options.processDisclosure[group.id] = .collapsed
            let collapsed = builder.build()
            let first = try #require(collapsed.bubbleGroupSpans[message.id]?.lowerBound)
            if case .mergedProcessHeader(let header) = collapsed.items[first].kind {
                #expect(header.pendingCall?.approvalID == (id == session ? request.id : nil))
            } else {
                Issue.record("折叠后缺少工具过程头")
            }
            builder.options.processDisclosure[group.id] = .expanded
            let expanded = builder.build()
            if case .mergedProcessStep(_, _, .tool(let value)) = expanded.items[first + 1].kind {
                #expect(value.approvalID == (id == session ? request.id : nil))
            } else {
                Issue.record("展开后缺少待审批工具步骤")
            }
        }
    }

    @Test("头像槽、消息方向、附件和操作栏边界遵循原气泡层级")
    func geometryAndMedia() throws {
        let user = ChatMessage(role: .user, content: "很长的文本", imageFileNames: ["a"], fileFileNames: ["b"])
        let answer = ChatMessage(role: .assistant, content: "回答", imageFileNames: ["c"])
        let source = ChatMessageListSnapshot(messages: [user, answer], sessionID: UUID(), previewCharacterLimit: 3)
        var options = ChatPresentationOptions()
        options.environment.showsUserAvatar = true
        options.environment.enableNoBubbleUI = true
        options.environment.actionBar.userItems = [.copyMessage]
        options.preferredBubbleWidths[user.id] = 110
        options.searchHitIDs = [user.id]
        let snapshot = ChatPresentationBuilder(source: source, options: options).build()
        let u = try #require(snapshot.bubbleGroupSpans[user.id]?.lowerBound)
        let a = try #require(snapshot.bubbleGroupSpans[answer.id]?.lowerBound)
        let userItem = snapshot.items[u]
        if case .userMessage(let fragment, let truncated, let full) = userItem.kind {
            #expect(fragment.text.hasPrefix("很长的"))
            #expect(truncated && full)
        } else {
            Issue.record("缺少用户预览")
        }
        #expect(snapshot.rows[user.id]?.interaction.isSearchHit == true)
        #expect(snapshot.items[u - 1].id == .mediaAttachments(user.id, placement: .leading))
        #expect(snapshot.items[u + 1].id == .messageActionBar(user.id))
        #expect(snapshot.items[a + 1].id == .mediaAttachments(answer.id, placement: .trailing))
        for i in [u - 1, u + 1, a + 1] { #expect(snapshot.items[i].bubbleGroupID == nil) }
        let geometry = ChatItemGeometry(item: userItem, snapshot: snapshot, detailWidth: 400)
        let expectedMaxX: CGFloat = 400 - 8 - 6 - 32 - 6
        #expect(geometry.width == 110)
        #expect(geometry.x + geometry.width == expectedMaxX)
        let bare = ChatItemGeometry(item: snapshot.items[a], snapshot: snapshot, detailWidth: 400)
        #expect(bare.width == 368)
        #expect(bare.horizontalInset == 2)
        #expect(snapshot.rows[answer.id]?.fill == ChatBubbleFill.none)
    }

    @Test("被吸收锚点优先解析宿主，删除后命中最近存活见证者并保留它原来的屏幕位置")
    @MainActor
    func anchorFallbacks() throws {
        let session = UUID()
        let step = ChatMessage(role: .assistant, content: "", reasoningContent: "思考")
        let host = ChatMessage(role: .assistant, content: "结论")
        let tail = (0..<10).map { ChatMessage(role: .user, content: "后续 \($0)") }
        let messages = [step, host] + tail
        let original = presentation(messages, session: session)
        let old = uniformHeights(original)
        let controller = ChatViewportController()
        let metrics = ChatViewportMetrics(offsetY: 110, viewportHeight: 250)
        controller.recordReadingPosition(in: original, heights: old, viewport: metrics)
        let merged = ChatPresentationBuilder(source: ChatMessageListSnapshot(
            messages: messages, sessionID: session, mergeReasoningAndToolCalls: true
        )).build()
        let transaction = ChatListTransaction(reason: .snapshot, viewport: metrics)
        let mapped = controller.resolve(transaction, in: merged, heights: uniformHeights(merged))
        #expect(mapped.match == .host)
        #expect(mapped.itemID == merged.primaryItemID(for: host.id))
        #expect(mapped.targetOffsetY == 110)
        let removed = presentation([host] + tail, session: session)
        let witness = controller.resolve(transaction, in: removed, heights: uniformHeights(removed))
        #expect(witness.match == .witness)
        #expect(witness.itemID == removed.primaryItemID(for: host.id))
        #expect(witness.targetOffsetY == 10)
        let replacement = presentation(Array(tail.suffix(4)), session: session)
        let target = ChatNavigationTarget(messageID: tail[7].id, alignment: .top)
        let explicit = controller.resolve(
            ChatListTransaction(reason: .snapshot, viewport: metrics, fallbackTarget: target),
            in: replacement, heights: uniformHeights(replacement)
        )
        #expect(explicit.match == .navigation)
        let bottom = controller.resolve(transaction, in: replacement, heights: uniformHeights(replacement))
        #expect(bottom.match == .bottom)
        #expect(bottom.targetOffsetY == 350)
    }

    @Test("贴底跨过短内容阈值只补溢出，阅读位置随锚点上方高度与顶部安全区同帧修正")
    @MainActor
    func growthAndInsets() throws {
        let messages = (0..<12).map { ChatMessage(role: .user, content: "\($0)") }
        let snapshot = presentation(messages)
        let controller = ChatViewportController()
        var tree = uniformHeights(snapshot)
        let viewport = ChatViewportMetrics(offsetY: 0, viewportHeight: 1_500)
        tree.updateHeight(at: 1, to: 230)
        let glued = controller.resolve(.init(reason: .selfSizing, viewport: viewport), in: snapshot, heights: tree)
        #expect(glued.targetOffsetY == 30)
        let reading = ChatViewportMetrics(offsetY: 530, viewportHeight: 420)
        controller.recordReadingPosition(in: snapshot, heights: tree, viewport: reading)
        tree.updateHeight(at: 1, to: 330)
        let adjusted = controller.resolve(.init(reason: .selfSizing, viewport: reading), in: snapshot, heights: tree)
        #expect(adjusted.match == .original)
        #expect(adjusted.targetOffsetY == 630)
        for bottom: CGFloat in [0, 60, 375, 45, 700, 0] {
            let insets = UIEdgeInsets(top: 42, left: 0, bottom: bottom, right: 0)
            let next = ChatViewportMetrics(offsetY: 630, viewportHeight: 420, adjustedContentInset: insets)
            let result = controller.resolve(.init(reason: .insets, viewport: next), in: snapshot, heights: tree)
            #expect(result.targetOffsetY == 588)
            #expect(next.limits(forContentHeight: tree.contentHeight).contains(result.targetOffsetY))
        }
        controller.pinToBottom()
        for bottom: CGFloat in [420, 44, 280, 0] {
            let insets = UIEdgeInsets(top: 20, left: 0, bottom: bottom, right: 0)
            let next = ChatViewportMetrics(offsetY: 0, viewportHeight: 800, adjustedContentInset: insets)
            let result = controller.resolve(.init(reason: .insets, viewport: next), in: snapshot, heights: tree)
            #expect(result.targetOffsetY == tree.contentHeight - 800 + bottom)
        }
    }

    @Test("高度骤降三千点、三种跳转对齐和旧历史发送时偏移始终合法")
    @MainActor
    func shrinkNavigationAndSend() throws {
        let session = UUID()
        let messages = (0..<24).map { ChatMessage(role: .user, content: "第 \($0) 条") }
        var options = ChatPresentationOptions()
        options.window = ChatHistoryWindow(lowerBound: 0, upperBound: 12)
        let snapshot = presentation(messages, session: session, options: options)
        let controller = ChatViewportController()
        var tree = uniformHeights(snapshot)
        tree.updateHeight(at: 1, to: 3_100)
        let metrics = ChatViewportMetrics(
            offsetY: 3_500, viewportHeight: 800, adjustedContentInset: UIEdgeInsets(top: 50, left: 0, bottom: 20, right: 0)
        )
        controller.recordReadingPosition(in: snapshot, heights: tree, viewport: metrics)
        let before = tree.contentHeight
        tree.updateHeight(at: 1, to: 100)
        #expect(before - tree.contentHeight == 3_000)
        let transaction = ChatListTransaction(reason: .selfSizing, viewport: metrics)
        let result = controller.resolve(transaction, in: snapshot, heights: tree)
        #expect(result.targetOffsetY == 500)
        let limits = metrics.limits(forContentHeight: tree.contentHeight)
        #expect(limits == -50...620)
        let alignments: [ChatNavigationTarget.Alignment] = [.top, .center, .bottom]
        for alignment in alignments {
            for message in messages.prefix(12) {
                controller.navigate(to: ChatNavigationTarget(messageID: message.id, alignment: alignment))
                let resolved = controller.resolve(transaction, in: snapshot, heights: tree)
                #expect(resolved.match == .navigation)
                #expect(limits.contains(resolved.targetOffsetY))
            }
        }
        let reset = controller.didSendMessage(in: snapshot)
        #expect(reset && controller.requestsLatestWindow)
        #expect(controller.ownership == .pinnedToBottom)
        let latest = presentation(messages, session: session)
        let latestResult = controller.resolve(transaction, in: latest, heights: uniformHeights(latest))
        #expect(!controller.requestsLatestWindow)
        #expect(latestResult.targetOffsetY == 1_820)
        let empty = presentation([], session: session)
        let short = controller.resolve(transaction, in: empty, heights: uniformHeights(empty))
        #expect(short.targetOffsetY == -50)
    }

    @Test("空合并组不会为纯图片多造正文，音频播放条仍在气泡内")
    func attachmentBoundaries() throws {
        let image = ChatMessage(role: .assistant, content: "[Image]", imageFileNames: ["image"])
        let audio = ChatMessage(role: .user, content: "[Audio]", audioFileName: "audio")
        let snapshot = ChatPresentationBuilder(source: ChatMessageListSnapshot(
            messages: [image, audio], sessionID: UUID(), mergeReasoningAndToolCalls: true
        )).build()
        #expect(snapshot.bubbleGroupSpans[image.id] == nil)
        #expect(snapshot.primaryItemID(for: image.id) == .mediaAttachments(image.id, placement: .leading))
        let i = try #require(snapshot.bubbleGroupSpans[audio.id]?.lowerBound)
        #expect(snapshot.items[i].id == .mediaAttachments(audio.id, placement: .audio))
        #expect(snapshot.items[i].segment == .single)
    }

    @MainActor
    private final class Items: NSObject, UICollectionViewDataSource {
        var count: Int

        init(_ snapshot: ChatPresentationSnapshot, view: UICollectionView) {
            count = snapshot.items.count
            super.init()
            view.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "item")
            view.dataSource = self
        }

        func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
            count
        }

        func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
            collectionView.dequeueReusableCell(withReuseIdentifier: "item", for: indexPath)
        }
    }

    /// 将列表挂到真实窗口，先让 UIKit 缓存可见属性，再观察局部失效后的 Cell 几何。
    @MainActor
    private func withMountedList(
        _ snapshot: ChatPresentationSnapshot,
        perform: @MainActor (UICollectionView, ChatMessageListLayout) throws -> Void
    ) throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        let layout = ChatMessageListLayout(decorationViewClass: UICollectionReusableView.self)
        let view = UICollectionView(frame: CGRect(x: 0, y: 0, width: 360, height: 320), collectionViewLayout: layout)
        view.contentInsetAdjustmentBehavior = .never
        let items = Items(snapshot, view: view)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            withExtendedLifetime(items) {}
        }
        host.view.addSubview(view)
        layout.apply(snapshot)
        window.isHidden = false
        window.layoutIfNeeded()
        view.contentOffset = .zero
        view.layoutIfNeeded()
        layout.viewportController.recordReadingPosition(
            in: snapshot, heights: layout.heights, viewport: ChatViewportMetrics(view)
        )
        try perform(view, layout)
    }

    @Test("首条消息增高五十点后，真实内容高度和相邻可见 Cell 同步更新", arguments: [false, true])
    @MainActor
    func visibleCellFollowsGrowth(reconfigure: Bool) throws {
        let session = UUID()
        var messages = (0..<16).map { ChatMessage(role: .user, content: "a\($0)") }
        var options = ChatPresentationOptions()
        options.environment.lineHeight = 25
        options.preferredBubbleWidths[messages[0].id] = 160
        let snapshot = presentation(messages, session: session, options: options)
        let first = try #require(snapshot.bubbleGroupSpans[messages[0].id]?.lowerBound)
        let second = try #require(snapshot.bubbleGroupSpans[messages[1].id]?.lowerBound)
        let path = IndexPath(item: first, section: 0)
        let neighbor = IndexPath(item: second, section: 0)
        try withMountedList(snapshot) { view, layout in
            let oldHeight = view.contentSize.height
            let oldFirst = try #require(view.cellForItem(at: path)?.frame)
            let oldNeighbor = try #require(view.cellForItem(at: neighbor)?.frame)
            #expect(second == first + 1)
            #expect(view.bounds.intersects(oldNeighbor))
            if reconfigure {
                // 保持同一段落和宽度，新增两行恰好提高 50 点。
                messages[0].content = "a0\nb\nc"
                let next = presentation(messages, session: session, options: options)
                #expect(next.items.map(\.id) == snapshot.items.map(\.id))
                layout.reconfigure(next, changedIDs: [snapshot.items[first].id])
            } else {
                let original = try #require(view.layoutAttributesForItem(at: path) as? ChatMessageCellAttributes)
                let preferred = try #require(original.copy() as? ChatMessageCellAttributes)
                preferred.size.height += 50
                let context = layout.invalidationContext(
                    forPreferredLayoutAttributes: preferred, withOriginalAttributes: original
                )
                let expected = Set((first..<snapshot.items.count).map { IndexPath(item: $0, section: 0) })
                let kind = ChatBubbleGroupDecorationAttributes.elementKind
                #expect(!context.invalidateEverything)
                #expect(context.contentSizeAdjustment == CGSize(width: 0, height: 50))
                #expect(Set(context.invalidatedItemIndexPaths ?? []) == expected)
                #expect(context.invalidatedDecorationIndexPaths?[kind]?.contains(neighbor) == true)
                layout.invalidateLayout(with: context)
            }
            view.layoutIfNeeded()
            let newFirst = try #require(view.cellForItem(at: path)?.frame)
            let newNeighbor = try #require(view.cellForItem(at: neighbor)?.frame)
            #expect(view.contentSize.height == oldHeight + 50)
            #expect(newFirst.height == oldFirst.height + 50)
            #expect(newNeighbor.minY == oldNeighbor.minY + 50)
            #expect(newNeighbor.minY >= newFirst.maxY)
            #expect(view.bounds.intersects(newNeighbor))
        }
    }

    @Test("同批增减抵消仍刷新中间可见项目，覆盖纯间距和乱序实测高度", arguments: [false, true])
    @MainActor
    func offsettingChangesMoveIntermediateCells(spacingOnly: Bool) throws {
        let messages = (0..<14).map { ChatMessage(role: .user, content: "a\($0)") }
        let snapshot = presentation(messages)
        let first = try #require(snapshot.bubbleGroupSpans[messages[0].id]?.lowerBound)
        let third = try #require(snapshot.bubbleGroupSpans[messages[2].id]?.lowerBound)
        let middle = IndexPath(item: first + 1, section: 0)
        let after = IndexPath(item: third + 1, section: 0)
        try withMountedList(snapshot) { view, layout in
            let height = view.contentSize.height
            let middleY = try #require(view.cellForItem(at: middle)?.frame.minY)
            let afterY = try #require(view.cellForItem(at: after)?.frame.minY)
            if spacingOnly {
                var items = snapshot.items
                for i in [third, first] {
                    let old = items[i]
                    let id = try #require(old.messageID)
                    let spacing = old.spacingAfter + (i == first ? 4 : -4)
                    try #require(spacing >= 0)
                    items[i] = ChatListItem(
                        id: old.id, kind: old.kind, sessionID: snapshot.sessionID, messageID: id,
                        environment: snapshot.environment.revision, segment: old.segment, spacingAfter: spacing,
                        interaction: snapshot.rows[id]?.interaction
                    )
                    #expect(items[i].revision == old.revision)
                }
                let next = ChatPresentationSnapshot(
                    source: snapshot.source, options: .init(), items: items, rows: snapshot.rows,
                    hasLaterHistory: snapshot.hasLaterHistory
                )
                layout.reconfigure(next, changedIDs: [items[first].id, items[third].id])
            } else {
                var updates: [ChatHeightUpdate] = []
                for i in [third, first] {
                    let path = IndexPath(item: i, section: 0)
                    let attributes = try #require(view.layoutAttributesForItem(at: path) as? ChatMessageCellAttributes)
                    let key = try #require(attributes.heightKey)
                    let raw = attributes.size.height - attributes.contentInsets.top - attributes.contentInsets.bottom
                    updates.append(ChatHeightUpdate(key: key, height: raw + (i == first ? 4 : -4), source: .measured))
                }
                layout.updateHeights(updates)
            }
            view.layoutIfNeeded()
            let movedY = try #require(view.cellForItem(at: middle)?.frame.minY)
            let unchangedY = try #require(view.cellForItem(at: after)?.frame.minY)
            #expect(view.contentSize.height == height)
            #expect(movedY == middleY + 4)
            #expect(unchangedY == afterY)
        }
    }

    @Test("实际布局的纵向失效只命中一条跨屏装饰，复制属性保留完整坐标和外观")
    @MainActor
    func decorationInvalidation() throws {
        let text = Array(repeating: String(repeating: "长", count: 1_000), count: 20).joined(separator: "\n\n")
        let message = ChatMessage(role: .assistant, content: text)
        var options = ChatPresentationOptions()
        options.environment.enableLiquidGlass = true
        let snapshot = presentation([message], options: options)
        let layout = ChatMessageListLayout(decorationViewClass: UICollectionReusableView.self)
        let view = UICollectionView(frame: CGRect(x: 0, y: 0, width: 390, height: 800), collectionViewLayout: layout)
        let items = Items(snapshot, view: view)
        defer { withExtendedLifetime((view, items)) {} }
        layout.apply(snapshot)
        view.layoutIfNeeded()
        let span = try #require(snapshot.bubbleGroupSpans[message.id])
        var updates: [ChatHeightUpdate] = []
        for i in span {
            let path = IndexPath(item: i, section: 0)
            let attributes = try #require(layout.layoutAttributesForItem(at: path) as? ChatMessageCellAttributes)
            let key = try #require(attributes.heightKey)
            let height = 400 - attributes.contentInsets.top - attributes.contentInsets.bottom
            updates.append(ChatHeightUpdate(key: key, height: height, source: .measured))
        }
        layout.updateHeights(updates)
        view.layoutIfNeeded()
        view.contentOffset = CGPoint(x: 0, y: 2_000)
        let path = IndexPath(item: span.lowerBound, section: 0)
        let kind = ChatBubbleGroupDecorationAttributes.elementKind
        let original = try #require(layout.layoutAttributesForDecorationView(
            ofKind: kind, at: path
        ) as? ChatBubbleGroupDecorationAttributes)
        let copied = try #require(original.copy() as? ChatBubbleGroupDecorationAttributes)
        #expect(original.isEqual(copied))
        #expect(copied.style?.fill == .liquidGlass)
        let expectedGroupHeight = CGFloat(span.count) * 400 + CGFloat(span.count - 1) * 6
        #expect(copied.fullGroupFrame.height == expectedGroupHeight)
        #expect(copied.frame.height <= 896)
        let newBounds = view.bounds.offsetBy(dx: 0, dy: 100)
        #expect(layout.shouldInvalidateLayout(forBoundsChange: newBounds))
        let context = layout.invalidationContext(forBoundsChange: newBounds)
        #expect(!context.invalidateEverything)
        #expect(context.invalidatedItemIndexPaths?.isEmpty != false)
        #expect(context.invalidatedDecorationIndexPaths?[kind] == [path])
        #expect(!layout.shouldInvalidateLayout(forBoundsChange: view.bounds))
    }

    @Test("跨屏气泡滚出扩展视口后按路径返回隐藏属性，矩形查询排除该装饰，回滚恢复显示")
    @MainActor
    func offscreenDecorationLookup() throws {
        let body = Array(repeating: "段落", count: 20).joined(separator: "\n\n")
        let message = ChatMessage(role: .assistant, content: body)
        let tail = (0..<18).map { ChatMessage(role: .user, content: "后续 \($0)") }
        let snapshot = presentation([message] + tail)
        let span = try #require(snapshot.bubbleGroupSpans[message.id])
        let path = IndexPath(item: span.lowerBound, section: 0)
        let kind = ChatBubbleGroupDecorationAttributes.elementKind
        try withMountedList(snapshot) { view, layout in
            // 从组内第二块开始平移时，首块的 Cell 不动，但路径位于首块的装饰需要更新。
            let interior = IndexPath(item: span.lowerBound + 1, section: 0)
            let block = try #require(view.layoutAttributesForItem(at: interior) as? ChatMessageCellAttributes)
            let preferred = try #require(block.copy() as? ChatMessageCellAttributes)
            preferred.size.height += 10
            let resize = layout.invalidationContext(
                forPreferredLayoutAttributes: preferred, withOriginalAttributes: block
            )
            #expect(resize.invalidatedItemIndexPaths?.contains(path) == false)
            #expect(resize.invalidatedDecorationIndexPaths?[kind]?.contains(path) == true)
            layout.invalidateLayout(with: resize)
            view.layoutIfNeeded()

            let original = try #require(layout.layoutAttributesForDecorationView(
                ofKind: kind, at: path
            ) as? ChatBubbleGroupDecorationAttributes)
            #expect(!original.isHidden)
            #expect(original.gradientEndRatio < 1)
            let full = original.fullGroupFrame
            var destination = view.bounds
            destination.origin.y = full.maxY + 80
            try #require(destination.maxY <= view.contentSize.height)
            #expect(layout.shouldInvalidateLayout(forBoundsChange: destination))
            let context = layout.invalidationContext(forBoundsChange: destination)
            #expect(context.invalidatedDecorationIndexPaths?[kind]?.contains(path) == true)
            #expect(context.invalidatedItemIndexPaths?.isEmpty != false)
            #expect(context.contentSizeAdjustment == .zero)
            view.contentOffset = destination.origin
            layout.invalidateLayout(with: context)
            view.layoutIfNeeded()

            let hidden = try #require(layout.layoutAttributesForDecorationView(
                ofKind: kind, at: path
            ) as? ChatBubbleGroupDecorationAttributes)
            #expect(hidden.isHidden && hidden.alpha == 0)
            #expect(hidden.clip == nil)
            #expect(hidden.fullGroupFrame == full)
            #expect(hidden.frame == CGRect(x: full.minX, y: full.minY, width: full.width, height: 1))
            let copy = try #require(hidden.copy() as? ChatBubbleGroupDecorationAttributes)
            #expect(copy.isEqual(hidden) && copy.fullGroupFrame == full)
            // 特意查询包含隐藏占位框的旧矩形，排除靠相交过滤恰好跳过它的情况。
            let queried = layout.layoutAttributesForElements(in: full) ?? []
            #expect(!queried.contains { $0.representedElementKind == kind && $0.indexPath == path })
            #expect(layout.layoutAttributesForDecorationView(ofKind: kind, at: interior) == nil)

            view.contentOffset = .zero
            view.layoutIfNeeded()
            let visible = try #require(layout.layoutAttributesForDecorationView(
                ofKind: kind, at: path
            ) as? ChatBubbleGroupDecorationAttributes)
            #expect(!visible.isHidden && visible.alpha == 1)
            #expect(visible.frame == original.frame)
            let elements = layout.layoutAttributesForElements(in: view.bounds) ?? []
            #expect(elements.contains { $0.representedElementKind == kind && $0.indexPath == path })
        }
    }

    @Test("实测高度同帧补偿阅读位置，快照切换后旧测量不能回写新内容")
    @MainActor
    func preferredAttributesAndStaleMeasurements() throws {
        let session = UUID()
        var messages = (0..<28).map { ChatMessage(role: .user, content: "\($0)") }
        let snapshot = presentation(messages, session: session)
        let layout = ChatMessageListLayout(decorationViewClass: UICollectionReusableView.self)
        let view = UICollectionView(frame: CGRect(x: 0, y: 0, width: 400, height: 320), collectionViewLayout: layout)
        let items = Items(snapshot, view: view)
        defer { withExtendedLifetime((view, items)) {} }
        layout.apply(snapshot)
        view.layoutIfNeeded()
        view.contentOffset = CGPoint(x: 0, y: 230)
        layout.viewportController.recordReadingPosition(in: snapshot, heights: layout.heights, viewport: ChatViewportMetrics(view))
        let index = try #require(snapshot.bubbleGroupSpans[messages[0].id]?.lowerBound)
        let path = IndexPath(item: index, section: 0)
        let original = try #require(layout.layoutAttributesForItem(at: path) as? ChatMessageCellAttributes)
        let preferred = try #require(original.copy() as? ChatMessageCellAttributes)
        preferred.size.height += 50
        let context = layout.invalidationContext(
            forPreferredLayoutAttributes: preferred, withOriginalAttributes: original
        )
        #expect(context.contentOffsetAdjustment.y == 50)
        #expect(context.contentSizeAdjustment.height == 50)
        #expect(layout.heights.height(at: index) == preferred.size.height)
        layout.invalidateLayout(with: context)
        view.layoutIfNeeded()
        messages[0].content = "修订后的首条消息"
        let next = presentation(messages, session: session)
        let key = try #require(original.heightKey)
        layout.reconfigure(next, changedIDs: [key.revision.itemID])
        let after = layout.heights.height(at: index)
        layout.updateHeights([ChatHeightUpdate(key: key, height: 3_000, source: .measured)])
        #expect(layout.heights.height(at: index) == after)
    }

    @Test("快速跨步滑动命中一步进出视口的短气泡，顶部历史扩窗后无重复或失配装饰图层")
    @MainActor
    func fastScrollStepAndBatchPrependDecorations() throws {
        let session = UUID()
        let messages = (0..<24).map {
            ChatMessage(role: $0.isMultiple(of: 2) ? .user : .assistant, content: "消息 \($0)")
        }
        var options = ChatPresentationOptions()
        options.environment.enableLiquidGlass = true
        options.window = ChatHistoryWindow(lowerBound: 8, upperBound: messages.count)
        let initial = presentation(messages, session: session, options: options)

        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        let layout = ChatMessageListLayout(decorationViewClass: ChatBubbleGroupDecorationView.self)
        let view = UICollectionView(frame: CGRect(x: 0, y: 0, width: 390, height: 360), collectionViewLayout: layout)
        view.contentInsetAdjustmentBehavior = .never
        let dataSource = Items(initial, view: view)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            withExtendedLifetime(dataSource) {}
        }
        host.view.addSubview(view)
        layout.apply(initial)
        window.isHidden = false
        window.layoutIfNeeded()
        view.contentOffset = .zero
        view.layoutIfNeeded()

        // 找到一条当前完全在 old.maxY + 48 外、但一步滚动 260pt 后将完全落在 new 扩展视口内（不被上下边截断）的短气泡。
        let oldBounds = view.bounds
        let oldExpandedMaxY = oldBounds.maxY + 48
        let steppedBounds = oldBounds.offsetBy(dx: 0, dy: 260)
        let newExpandedMinY = steppedBounds.minY - 48
        let newExpandedMaxY = steppedBounds.maxY + 48
        let kind = ChatBubbleGroupDecorationAttributes.elementKind

        var steppedInPath: IndexPath?
        for message in messages[8..<messages.count] {
            guard let span = initial.bubbleGroupSpans[message.id] else { continue }
            let minY = layout.heights.minY(at: span.lowerBound)
            let maxY = layout.heights.frameYRange(at: span.upperBound - 1).upperBound
            if minY > oldExpandedMaxY && minY > newExpandedMinY && maxY < newExpandedMaxY {
                steppedInPath = IndexPath(item: span.lowerBound, section: 0)
                break
            }
        }
        let expectedPath = try #require(steppedInPath)
        #expect(layout.shouldInvalidateLayout(forBoundsChange: steppedBounds))
        let stepContext = layout.invalidationContext(forBoundsChange: steppedBounds)
        #expect(stepContext.invalidatedDecorationIndexPaths?[kind]?.contains(expectedPath) == true)

        // 模拟点击“加载更早的消息”顶部批量插入，验证旧下标装饰被干净回收且可见装饰不重叠。
        options.window = ChatHistoryWindow(lowerBound: 0, upperBound: messages.count)
        let expanded = ChatPresentationBuilder(
            source: initial.source, options: options, previous: initial
        ).build()
        let change = ChatListChange(previous: initial, next: expanded)
        try #require(!change.insertions.isEmpty && change.deletions.isEmpty && !change.replace)

        UIView.performWithoutAnimation {
            view.performBatchUpdates {
                dataSource.count = expanded.items.count
                layout.installForBatch(expanded)
                view.insertItems(at: change.insertions)
            }
            view.contentOffset = CGPoint(x: 0, y: 240)
            layout.refreshBatchDecorations()
            view.layoutIfNeeded()
        }

        let visibleDecorations = view.subviews
            .compactMap { $0 as? ChatBubbleGroupDecorationView }
            .filter { !$0.isHidden && $0.alpha > 0.01 && $0.frame.height > 1 && $0.frame.intersects(view.bounds) }
        try #require(!visibleDecorations.isEmpty)
        let groupIDs = visibleDecorations.compactMap(\.representedGroupID)
        #expect(groupIDs.count == visibleDecorations.count)
        #expect(Set(groupIDs).count == groupIDs.count, "同一气泡组不能残留双层装饰视图叠加")
        for i in visibleDecorations.indices {
            if #available(iOS 26.0, *) {
                #expect(visibleDecorations[i].glass?.frame == visibleDecorations[i].bounds)
            }
            for j in visibleDecorations.indices where j > i {
                let overlap = visibleDecorations[i].frame.intersection(visibleDecorations[j].frame)
                #expect(overlap.isNull || overlap.height < 0.5, "相邻气泡装饰视图不应发生叠层染色")
            }
        }
    }

    private func presentation(
        _ messages: [ChatMessage], session: UUID = UUID(), options: ChatPresentationOptions = .init()
    ) -> ChatPresentationSnapshot {
        ChatPresentationBuilder(
            source: ChatMessageListSnapshot(messages: messages, sessionID: session), options: options
        ).build()
    }

    private func uniformHeights(_ snapshot: ChatPresentationSnapshot) -> ChatMessageHeightIndex {
        var heights = ChatMessageHeightIndex()
        heights.rebuild(heights: Array(repeating: 100, count: snapshot.items.count))
        return heights
    }
}
