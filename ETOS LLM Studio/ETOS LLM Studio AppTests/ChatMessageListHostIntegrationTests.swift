import Combine
import Darwin
import ObjectiveC.runtime
import SwiftUI
import Testing
import UIKit
import ETOSCore
@testable import ETOS_LLM_Studio_App

private nonisolated final class StackAddressProbeBox: @unchecked Sendable {
    var deepestLeafStackAddress: UInt = 0
}

@MainActor
@Suite("原生消息列表宿主与发送交接", .serialized)
struct ChatMessageListHostIntegrationTests {
    private func mount(_ controller: ChatMessageListViewController) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = controller
        window.isHidden = false
        controller.view.frame = window.bounds
        controller.view.layoutIfNeeded()
        return window
    }

    private func checkViewport(_ controller: ChatMessageListViewController) throws {
        let list = controller.list
        list.layoutIfNeeded()
        let range = ChatViewportMetrics(list).limits(forContentHeight: list.contentSize.height)
        #expect(list.contentOffset.y >= range.lowerBound - 0.5)
        #expect(list.contentOffset.y <= range.upperBound + 0.5)
        #expect(abs(list.contentSize.height - controller.layout.heights.contentHeight) < 1)
        let viewport = list.bounds.inset(by: list.adjustedContentInset)
        let visible = list.visibleCells.compactMap { $0 as? ChatMessageListCell }
            .filter { $0.item?.messageID != nil && $0.alpha > 0 && $0.frame.intersects(viewport) }
        try #require(!visible.isEmpty, "不能仅剩背景或首尾占位")
        for cell in visible {
            let path = try #require(list.indexPath(for: cell))
            let attributes = try #require(controller.layout.layoutAttributesForItem(at: path))
            #expect(abs(attributes.frame.minY - cell.frame.minY) < 1)
        }
    }

    @Test("原地追加、结构插入、输入框收缩和历史扩窗都保留非空视口")
    func streamingAndPrepend() async throws {
        let controller = ChatMessageListViewController()
        let window = try mount(controller)
        defer { window.isHidden = true; window.rootViewController = nil }
        let session = UUID()
        var messages = (0..<60).map {
            ChatMessage(role: $0.isMultiple(of: 2) ? .user : .assistant, content: "历史消息 \($0)")
        }
        var reply = ChatMessage(role: .assistant, content: "正在回复")
        reply.isReceivingStream = true
        messages.append(reply)
        var options = ChatPresentationOptions()
        options.window = ChatHistoryWindow(lowerBound: 36, upperBound: messages.count)
        options.isSending = true
        let list = controller.list
        list.contentInset.bottom = 180
        var previous: ChatPresentationSnapshot?
        for step in 0..<16 {
            reply.content += step == 9 ? "\n\n## 新段落\n\n新正文" : "继续"
            messages[messages.count - 1] = reply
            let source = ChatMessageListSnapshot(messages: messages, sessionID: session, previous: previous?.source)
            let next = await ChatPresentationBuilder(source: source, options: options, previous: previous).prepare()
            let change = ChatListChange(previous: previous, next: next)
            if step == 1 {
                #expect(!change.replace && change.deletions.isEmpty && change.insertions.isEmpty)
                #expect(change.changed.contains(.markdownBlock(reply.id, blockIndex: 0)))
            }
            if step == 9 { #expect(!change.insertions.isEmpty) }
            let oldCell = list.visibleCells.first { ($0 as? ChatMessageListCell)?.item?.id == .markdownBlock(reply.id, blockIndex: 0) }
            controller.apply(change)
            if step == 1 {
                let original = try #require(oldCell)
                #expect(list.visibleCells.contains { $0 === original })
            }
            if step == 6 { list.contentInset.bottom = 32 }
            try await Task.sleep(for: .milliseconds(20))
            try checkViewport(controller)
            previous = next
        }
        let current = try #require(previous)
        controller.beginUserPan()
        list.setContentOffset(CGPoint(x: 0, y: -list.adjustedContentInset.top + 24), animated: false)
        controller.endUserPan()
        let anchor = try #require(ChatReadingAnchor.capture(
            in: current, heights: controller.layout.heights, viewport: ChatViewportMetrics(list)
        ))
        options.window = ChatHistoryWindow(lowerBound: 24, upperBound: messages.count)
        let expanded = await ChatPresentationBuilder(source: current.source, options: options, previous: current).prepare()
        controller.apply(ChatListChange(previous: current, next: expanded))
        try checkViewport(controller)
        let index = try #require(expanded.indexByItemID[anchor.anchorItemID])
        let offset = controller.layout.heights.minY(at: index) - list.contentOffset.y - list.adjustedContentInset.top
        #expect(abs(offset - anchor.topOffsetFromVisibleTop) < 1)
    }

    @Test("从旧窗口发送时由同一个发送信号请求尾窗并切回贴底")
    func sendFromHistory() throws {
        let controller = ChatMessageListViewController()
        let window = try mount(controller)
        let model = ChatViewModel(chatService: ChatService())
        let coordinator = ChatScrollCoordinator()
        controller.connect(model, coordinator: coordinator)
        defer { controller.disconnect(); window.isHidden = true; window.rootViewController = nil }
        let session = ChatSession(id: UUID(), name: "历史发送", isTemporary: true)
        model.currentSession = session
        let messages = (0..<64).map { ChatMessage(role: .user, content: "历史 \($0)") }
        let source = ChatMessageListSnapshot(messages: messages, sessionID: session.id)
        model.applyMessagesUpdate(source)
        model.historyWindow = ChatHistoryWindow(lowerBound: 0, upperBound: 25)
        model.updateDisplayedMessages()
        var options = ChatPresentationOptions()
        options.window = model.historyWindow
        let old = ChatPresentationBuilder(source: source, options: options).build()
        controller.apply(ChatListChange(previous: nil, next: old))
        controller.rememberPosition()
        #expect(old.hasLaterHistory)
        model.nativeMessageListWillSend.send()
        #expect(controller.layout.viewportController.requestsLatestWindow)
        #expect(model.isLaterHistoryFullyLoaded)
        #expect(model.historyWindow?.upperBound == messages.count)
        options.window = model.historyWindow
        let latest = ChatPresentationBuilder(source: source, options: options, previous: old).build()
        controller.apply(ChatListChange(previous: old, next: latest))
        #expect(controller.layout.viewportController.ownership == .pinnedToBottom)
        #expect(!controller.layout.viewportController.requestsLatestWindow)
        let metrics = ChatViewportMetrics(controller.list)
        #expect(abs(metrics.offsetY - metrics.limits(forContentHeight: controller.list.contentSize.height).upperBound) < 1)
        try checkViewport(controller)
    }

    @Test("流式图表封口时身份不变，只替换代码单元格")
    func sealMermaidInPlace() async throws {
        let controller = ChatMessageListViewController()
        let window = try mount(controller)
        defer { window.isHidden = true; window.rootViewController = nil }
        let session = UUID()
        let user = ChatMessage(role: .user, content: "绘制流程图")
        var graph = ChatMessage(role: .assistant, content: "~~~mermaid\ngraph TD\nA --> B\n")
        graph.isReceivingStream = true
        let source = ChatMessageListSnapshot(messages: [user, graph], sessionID: session)
        let live = await ChatPresentationBuilder(source: source).prepare()
        controller.apply(ChatListChange(previous: nil, next: live))
        let id = try #require(live.primaryItemID(for: graph.id))
        let index = try #require(live.indexByItemID[id])
        let path = IndexPath(item: index, section: 0)
        let list = controller.list
        try #require(list.cellForItem(at: path) is ChatCodeBlockCell)
        let userCell = try #require(list.visibleCells.first { ($0 as? ChatMessageListCell)?.item?.id == .userMessage(user.id) })
        graph.content += "~~~"
        let final = ChatMessageListSnapshot(messages: [user, graph], sessionID: session, previous: source)
        let sealed = await ChatPresentationBuilder(source: final, previous: live).prepare()
        let diff = ChatListChange(previous: live, next: sealed)
        #expect(sealed.primaryItemID(for: graph.id) == id)
        #expect(diff.insertions.isEmpty && diff.deletions.isEmpty && diff.changed.contains(id))
        controller.apply(diff)
        #expect(list.cellForItem(at: path) is ChatSpecialContentCell)
        #expect(list.visibleCells.contains { $0 === userCell })
        try checkViewport(controller)
    }

    @Test("原生承载视图接收浮层，显现完成后弹簧只交接一次")
    func landedFlight() async throws {
        let controller = ChatMessageListViewController()
        let window = try mount(controller)
        defer { window.isHidden = true; window.rootViewController = nil }
        let session = UUID()
        let user = ChatMessage(role: .user, content: "交接")
        let source = ChatMessageListSnapshot(messages: [user], sessionID: session)
        let snapshot = await ChatPresentationBuilder(source: source).prepare()
        controller.apply(ChatListChange(previous: nil, next: snapshot))
        let list = controller.list
        let surface = UIView(frame: window.bounds)
        window.addSubview(surface)
        let flight = ChatSendFlightController()
        flight.attach(to: surface)
        let transition = ChatSendFlightTransition()
        transition.attach(to: list)
        defer { transition.reset(); flight.cancel(); flight.detach(from: surface) }
        let id = UUID()
        let initial = SendFlightState(id: id, sessionID: session)
        let target = try #require(ChatSendFlightTransition.targetRect(
            messageID: user.id, source: .text, in: list, surface: surface
        ))
        var handoffs = 0
        var finished = false
        var timedOut = false
        transition.begin(initial, controller: flight, reportFrames: { [weak flight] frames in
            if let rect = frames[user.id] { flight?.retarget([.text: rect]) }
        }, confirm: { [weak flight] ids in
            if ids.contains(user.id) { flight?.updateDisplayedSources([.text], for: id, sessionID: session) }
        }, timeout: { timedOut = true })
        let content = UIView(frame: CGRect(origin: .zero, size: target.size))
        flight.begin(
            id: id, sessionID: session,
            captures: [.init(source: .text, content: content, frame: target.offsetBy(dx: -16, dy: 32))],
            response: 0.2, damping: 0.9, backgrounds: [:], departureBounds: surface.bounds,
            onMessagesPrepared: { [weak transition] receipt in
                var state = initial
                state.sourcesByMessageID[user.id] = .text
                state.responseGroupID = receipt.responseGroupID
                transition?.update(state)
                return true
            }, onSourcesRetired: { _ in Issue.record("有效落点不应被提前淘汰") },
            onHandoff: { [weak transition, weak flight] active, sessionID in
                handoffs += 1
                transition?.handoff(id: active) { [weak flight] in
                    flight?.completeHandoff(for: active, sessionID: sessionID)
                }
                return true
            }, onCompletion: { [weak transition] in
                transition?.reset()
                finished = true
            }
        )
        flight.accept(.init(sessionID: session, messageIDsBySource: [.text: user.id], responseGroupID: user.id), for: id)
        let deadline = ContinuousClock.now + .seconds(2)
        while !finished && !timedOut && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(16))
        }
        #expect(handoffs == 1 && finished && !timedOut)
        #expect(surface.subviews.isEmpty)
        #expect(list.visibleCells.allSatisfy { $0.alpha == 1 })
    }

    @Test("飞行按原生块坐标落地，缺失交接回调时仍在硬超时后恢复本轮消息")
    func flightTargetAndTimeout() async throws {
        let controller = ChatMessageListViewController()
        let window = try mount(controller)
        defer { window.isHidden = true; window.rootViewController = nil }
        let session = UUID()
        let user = ChatMessage(role: .user, content: "新的消息")
        var reply = ChatMessage(role: .assistant, content: "同轮响应")
        reply.responseGroupID = user.id
        let earlier = ChatMessage(role: .assistant, content: "之前的消息")
        var media = ChatMessage(role: .user, content: "")
        media.fileFileNames = ["样例.txt"]
        let source = ChatMessageListSnapshot(messages: [earlier, media, user, reply], sessionID: session)
        let snapshot = await ChatPresentationBuilder(source: source).prepare()
        controller.apply(ChatListChange(previous: nil, next: snapshot))
        let list = controller.list
        let surface = UIView(frame: window.bounds.insetBy(dx: 7, dy: 11))
        window.addSubview(surface)
        let flight = ChatSendFlightController()
        flight.attach(to: surface)
        let transition = ChatSendFlightTransition()
        transition.attach(to: list)
        defer { transition.reset(); flight.detach(from: surface) }
        let fileID = UUID()
        for (messageID, key, kind) in [
            (user.id, ChatListItem.ID.userMessage(user.id), ChatSendPresentationSource.text),
            (media.id, .mediaAttachments(media.id, placement: .leading), .file(fileID))
        ] {
            let index = try #require(snapshot.indexByItemID[key])
            let attributes = try #require(controller.layout.layoutAttributesForItem(at: IndexPath(item: index, section: 0)))
            let rect = try #require(ChatSendFlightTransition.targetRect(
                messageID: messageID, source: kind, in: list, surface: surface
            ))
            #expect(rect == list.convert(attributes.frame, to: surface))
        }
        let state = SendFlightState(
            id: UUID(), sessionID: session, sourcesByMessageID: [user.id: .text, media.id: .file(fileID)],
            responseGroupID: user.id
        )
        var timedOut = false
        var confirmed = Set<UUID>()
        var targets: [UUID: CGRect] = [:]
        transition.begin(state, controller: flight, reportFrames: { targets = $0 }, confirm: { confirmed = $0 }) {
            timedOut = true
            flight.cancel()
        }
        transition.update(state)
        #expect(confirmed == [user.id, media.id])
        #expect(Set(targets.keys) == confirmed)
        let rows = list.visibleCells.compactMap { $0 as? ChatMessageListCell }
        let target = try #require(rows.first { $0.item?.id == .userMessage(user.id) })
        let response = try #require(rows.first { $0.item?.messageID == reply.id })
        #expect(target.alpha == 0 && response.alpha == 0)
        #expect(rows.filter { $0.item?.id == .messageActionBar(user.id) }.allSatisfy { $0.alpha == 1 })
        #expect(rows.filter { $0.item?.messageID == earlier.id }.allSatisfy { $0.alpha == 1 })
        try await Task.sleep(for: .milliseconds(1350))
        #expect(timedOut)
        #expect(list.visibleCells.allSatisfy { $0.alpha == 1 })
        #expect(surface.subviews.isEmpty)
        transition.update(state)
        #expect(target.alpha == 1 && response.alpha == 1)
    }

    @Test("完整 ChatView 宿主树值体积与挂载栈深满足真机 1MB 主线程栈预算")
    func chatViewHierarchyFitsPhysicalMainThreadStackBudget() async throws {
        // 守住叶节点宿主结构体体积（仅两个引用盒指针 = 16B），禁止再次把巨型 ChatView 按值嵌入 UIViewControllerRepresentable。
        #expect(MemoryLayout<ChatListHostState>.size <= 16)
        #expect(MemoryLayout<ChatMessageListHost>.size <= 32)

        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)

        let model = ChatViewModel(chatService: ChatService())
        let session = ChatSession(id: UUID(), name: "真机栈预算回归", isTemporary: true)
        model.currentSession = session
        let messages = [
            ChatMessage(role: .user, content: "测试启动挂载栈深"),
            ChatMessage(role: .assistant, content: "确保完整 ChatView 视图树不会击穿真机主线程 1,008 KB 栈空间。")
        ]
        model.applyMessagesUpdate(ChatMessageListSnapshot(messages: messages, sessionID: session.id))
        model.updateDisplayedMessages()
        let coordinator = ChatScrollCoordinator()

        let method = try #require(
            class_getInstanceMethod(ChatMessageListViewController.self, #selector(UIViewController.viewDidLoad))
        )
        let originalIMP = method_getImplementation(method)
        let probeBox = StackAddressProbeBox()
        typealias ViewDidLoadIMP = @convention(c) (AnyObject, Selector) -> Void
        let originalCallable = unsafeBitCast(originalIMP, to: ViewDidLoadIMP.self)
        let probeBlock: @convention(block) (AnyObject) -> Void = { receiver in
            var marker: UInt8 = 0
            withUnsafePointer(to: &marker) { pointer in
                let address = UInt(bitPattern: pointer)
                if probeBox.deepestLeafStackAddress == 0 || address < probeBox.deepestLeafStackAddress {
                    probeBox.deepestLeafStackAddress = address
                }
            }
            originalCallable(receiver, #selector(UIViewController.viewDidLoad))
        }
        let swizzledIMP = imp_implementationWithBlock(probeBlock)
        method_setImplementation(method, swizzledIMP)
        defer {
            method_setImplementation(method, originalIMP)
            imp_removeBlock(swizzledIMP)
            window.isHidden = true
            window.rootViewController = nil
        }

        var entryMarker: UInt8 = 0
        let entryStackAddress = withUnsafePointer(to: &entryMarker) { UInt(bitPattern: $0) }
        let threadStackTop = UInt(bitPattern: pthread_get_stackaddr_np(pthread_self()))

        let hostingController = UIHostingController(
            rootView: NavigationStack {
                ChatView(scrollCoordinator: coordinator)
                    .environmentObject(model)
            }
        )
        window.rootViewController = hostingController
        window.isHidden = false
        hostingController.view.frame = window.bounds
        hostingController.view.layoutIfNeeded()

        // 同时验证宽屏双栏分支也不会引入深层栈帧膨胀。
        window.frame = CGRect(x: 0, y: 0, width: 1180, height: 820)
        hostingController.view.frame = window.bounds
        hostingController.view.layoutIfNeeded()

        let listController = try #require(coordinator.messageListController)
        let deepestLeafStackAddress = probeBox.deepestLeafStackAddress
        try #require(deepestLeafStackAddress > 0)
        #expect(entryStackAddress > deepestLeafStackAddress)

        let mountConsumedBytes = entryStackAddress - deepestLeafStackAddress
        let totalThreadConsumedBytes = threadStackTop - deepestLeafStackAddress
        // iOS 真机主线程栈严格为 1,008 KB (1,032,192 B)，要求完整挂载增量栈深控制在 256 KB 以内。
        #expect(mountConsumedBytes < 256 * 1024, "ChatView 挂载消耗栈空间过大: \(mountConsumedBytes) bytes")
        #expect(totalThreadConsumedBytes < 512 * 1024, "主线程总栈深逼近真机红线: \(totalThreadConsumedBytes) bytes")

        let deadline = ContinuousClock.now + .seconds(2)
        while listController.layout.snapshot == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let renderedSnapshot = try #require(listController.layout.snapshot)
        #expect(renderedSnapshot.source.renderableMessageIDs.count == 2)
    }
}
