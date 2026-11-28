// ============================================================================
// GuideConversationFlowTests.swift
// ============================================================================
// 验证首次配置选项及跨确认暂停的工具批次，确保下一次请求不存在悬空工具调用。
// ============================================================================

import Foundation
import Testing
@testable import ETOSCore

extension GuideInfrastructureTests {
    @MainActor
    @Test("首次配置选项发送真实连接方式而不是插值占位文本", arguments: GuideModelSetupChoice.allCases)
    func setupChoiceSendsSelectedValue(_ choice: GuideModelSetupChoice) async throws {
        let coordinator = GuideContextCoordinator()
        coordinator.register(
            descriptor: GuidePageDescriptor(id: "setup", title: "配置"),
            snapshot: { .empty },
            buildProposal: { _, _ in throw GuideError.invalidToolArguments },
            execute: { _ in throw GuideError.invalidToolArguments }
        )
        let client = GuideBatchRecordingClient(calls: [])
        let router = GuideModelRouter(builtInClient: client)
        let previousRoute = router.route
        defer { router.route = previousRoute }
        router.useBuiltIn()
        let controller = GuideConversationController(router: router, contextCoordinator: coordinator)

        controller.sendSetupChoice(choice, displayName: "连接方式")
        try await waitForGuidePause(controller)

        let request = try #require(client.requests.first)
        let content = try #require(request.last?.content)
        #expect(content.contains("\"choice\":\"\(choice.rawValue)\""))
        #expect(!content.contains("(choice.rawValue)"))
    }

    @MainActor
    @Test("确认或拒绝后依序完成整批读写工具再请求模型", arguments: [true, false])
    func proposalResumesRemainingToolCalls(acceptFirst: Bool) async throws {
        let coordinator = GuideContextCoordinator()
        var executions: [String] = []
        let page = GuidePageDescriptor(id: "settings", title: "设置", tools: [
            GuidePageTool(definition: GuideToolCatalog.updateModelConfiguration, access: .proposeChange),
            GuidePageTool(definition: batchReadDefinition, access: .read)
        ])
        coordinator.register(
            descriptor: page,
            snapshot: { .empty },
            executeReadTool: { call in
                executions.append(call.id)
                return "已读取"
            },
            buildProposal: { call, _ in
                GuideActionProposal(
                    pageID: page.id, toolCallID: call.id, toolName: call.toolName,
                    summary: "修改模型", mutations: [], arguments: [:]
                )
            },
            execute: { proposal in
                executions.append(proposal.toolCallID)
                return GuideActionExecution(message: "已应用")
            }
        )
        let calls = [
            batchCall("read-1", write: false), batchCall("write-1", write: true),
            batchCall("read-2", write: false), batchCall("write-2", write: true),
            batchCall("read-3", write: false)
        ]
        let client = GuideBatchRecordingClient(calls: calls)
        let router = GuideModelRouter(builtInClient: client)
        let previousRoute = router.route
        defer { router.route = previousRoute }
        router.useBuiltIn()
        let controller = GuideConversationController(router: router, contextCoordinator: coordinator)

        controller.send("帮我配置模型")
        try await waitForGuidePause(controller)
        #expect(controller.pendingProposal?.toolCallID == "write-1")
        #expect(executions == ["read-1"])
        #expect(client.requests.count == 1)

        if acceptFirst { controller.confirmPendingProposal() } else { controller.rejectPendingProposal() }
        try await waitForGuidePause(controller)
        #expect(controller.pendingProposal?.toolCallID == "write-2")
        #expect(client.requests.count == 1)

        controller.confirmPendingProposal()
        try await waitForGuidePause(controller)
        #expect(controller.pendingProposal == nil)
        #expect(controller.lastError == nil)
        #expect(executions == (acceptFirst
            ? ["read-1", "write-1", "read-2", "write-2", "read-3"]
            : ["read-1", "read-2", "write-2", "read-3"]))
        let nextRequest = try #require(client.requests.last)
        #expect(client.requests.count == 2)
        let results = nextRequest.filter { $0.role == .tool }.flatMap { $0.toolCalls ?? [] }
        #expect(results.map(\.id) == calls.map(\.id))
        #expect(results[1].resultDisposition == (acceptFirst ? .completed : .rejected))
        let firstFeedback = try GuideToolArguments.decode(try #require(results[1].result))
        #expect(firstFeedback["status"] == .string(acceptFirst ? "executed" : "rejected"))
        #expect(firstFeedback["requires_confirmation"] == .bool(false))
        let lastFeedback = try GuideToolArguments.decode(try #require(results[3].result))
        #expect(lastFeedback["status"] == .string("executed"))
    }

    @MainActor
    @Test("撤销只有成功后才反馈设置已恢复，失败时保留撤销机会", arguments: [true, false])
    func undoReportsRestorationOnlyAfterSuccess(allowUndo: Bool) async throws {
        let coordinator = GuideContextCoordinator()
        let pageID = GuidePageID(rawValue: "undo-settings")
        var reminderEnabled = false
        var executions = 0
        coordinator.register(
            descriptor: GuidePageDescriptor(id: pageID, title: "会话", tools: [
                GuidePageTool(definition: GuideToolCatalog.updateModelConfiguration, access: .proposeChange)
            ]),
            snapshot: { .empty },
            buildProposal: { call, _ in
                GuideActionProposal(pageID: pageID, toolCallID: call.id, toolName: call.toolName,
                                    summary: "开启压缩提醒", mutations: [], arguments: [:])
            },
            execute: { proposal in
                executions += 1
                if proposal.toolName == "restore_reminder" {
                    guard allowUndo else { throw GuideError.pageChanged }
                    reminderEnabled = false
                    // 执行器可以复用正向修改文案；控制器必须明确区分撤销结果。
                    return GuideActionExecution(message: "已更新设置")
                }
                reminderEnabled = true
                let undo = GuideActionProposal(
                    pageID: pageID, toolCallID: "undo-\(proposal.toolCallID)", toolName: "restore_reminder",
                    summary: "恢复压缩提醒", mutations: [], arguments: [:]
                )
                return GuideActionExecution(message: "已更新设置", undoProposal: undo)
            }
        )
        let client = GuideBatchRecordingClient(calls: [batchCall("enable-reminder", write: true)])
        let router = GuideModelRouter(builtInClient: client)
        let previousRoute = router.route
        defer { router.route = previousRoute }
        router.useBuiltIn()
        let controller = GuideConversationController(router: router, contextCoordinator: coordinator)

        controller.send("开启压缩提醒")
        try await waitForGuidePause(controller)
        #expect(!reminderEnabled)
        #expect(executions == 0)
        controller.confirmPendingProposal()
        try await waitForGuidePause(controller)
        #expect(reminderEnabled)
        #expect(controller.canUndo)
        #expect(executions == 1)

        controller.undoLastChange()
        try await waitForGuidePause(controller)
        let successMessage = NSLocalizedString(
            "已撤销上次修改，设置已恢复。",
            value: "Last change undone. The previous settings have been restored.",
            comment: "向导撤销成功反馈"
        )
        #expect(executions == 2)
        #expect(reminderEnabled == !allowUndo)
        #expect(controller.canUndo == !allowUndo)
        #expect((controller.lastError == nil) == allowUndo)
        #expect(controller.messages.contains { $0.role == .tool && $0.content == successMessage } == allowUndo)
        #expect(client.requests.count == 2)
        if allowUndo {
            controller.send("现在提醒是什么状态？")
            try await waitForGuidePause(controller)
            let request = try #require(client.requests.last)
            let context = try #require(request.first { $0.content.contains("<guide_runtime_context") })
            #expect(context.content.contains("\"status\":\"undone\""))
            #expect(context.content.contains("\"requires_confirmation\":false"))
            controller.clear()
            controller.send("新问题")
            try await waitForGuidePause(controller)
            let clearedContext = try #require(client.requests.last?.first { $0.content.contains("<guide_runtime_context") })
            #expect(!clearedContext.content.contains("last_page_action"))
        }
    }

    @MainActor
    @Test("导航工具轮次的纯换行不显示正文，有效目标仍生成按钮并配对续聊", arguments: [true, false])
    func navigationToolReturnsStaticButtons(valid: Bool) async throws {
        let coordinator = GuideContextCoordinator()
        coordinator.register(
            descriptor: GuidePageDescriptor(id: "source", title: "设置"), snapshot: { .empty },
            buildProposal: { _, _ in throw GuideError.invalidToolArguments },
            execute: { _ in throw GuideError.invalidToolArguments }
        )
        let call = InternalToolCall(id: "navigation", toolName: GuideToolCatalog.suggestSettingsNavigation.name,
                                    arguments: valid ? #"{"destinations":["worldbook","bad","worldbook"]}"# : #"{"destinations":["bad"]}"#)
        let client = GuideBatchRecordingClient(calls: [call], toolContent: "\n\n")
        let router = GuideModelRouter(builtInClient: client)
        let previousRoute = router.route
        defer { router.route = previousRoute }
        router.useBuiltIn()
        let controller = GuideConversationController(router: router, contextCoordinator: coordinator)
        controller.send("世界书在哪里？")
        try await waitForGuidePause(controller)
        let visible = try #require(controller.messages.first { !$0.toolCalls.isEmpty })
        #expect(visible.visibleContent == nil)
        #expect(controller.messages.compactMap(\.visibleContent) == ["世界书在哪里？", "已回答"])
        #expect(visible.toolCalls.first?.result == nil)
        #expect(visible.toolCalls.first?.resultDisposition == (valid ? .completed : .failed))
        #expect(GuideNavigationSupport.suggestedDestinations(in: visible) == (valid ? [.worldbook] : []))
        #expect(controller.pendingProposal == nil)
        let request = try #require(client.requests.last)
        let toolTurn = try #require(request.last { $0.role == .assistant })
        #expect(toolTurn.content == "\n\n")
        #expect(toolTurn.toolCalls?.first?.id == call.id)
        let response = try #require(request.last { $0.role == .tool })
        #expect(response.toolCalls?.first?.id == call.id)
        if valid {
            let fields = try GuideToolArguments.decode(response.content)
            #expect(fields["destinations"] == .array([.dictionary([
                "id": .string("worldbook"), "title": .string(GuideNavigationDestination.worldbook.localizedTitle)
            ])]))
        }
    }

    @MainActor
    @Test("流式换行保持等待提示，出现正文后保留原始缩进")
    func whitespaceDeltasKeepWaitingIndicator() {
        let controller = GuideConversationController()
        let presentation = GuideMessagePresentation(controller: controller)
        controller.send("怎么配置？")
        defer { controller.cancel() }

        let stream = controller.streamingState
        let id = UUID()
        stream.begin(messageID: id)
        stream.append("\n\n", messageID: id)
        stream.append("    ", messageID: id)
        #expect(stream.visibleContent == nil)
        #expect(presentation.isWaitingForReply(controller))
        stream.append("示例", messageID: id)
        #expect(stream.visibleContent == "\n\n    示例")
        #expect(!presentation.isWaitingForReply(controller))
        stream.reset(messageID: id)
        #expect(stream.visibleContent == nil)
    }

    @MainActor
    @Test("页面变化时剩余提案不能写到新页面，失败结果仍配对返回")
    func queuedToolsStayOnTheirOriginalPage() async throws {
        let coordinator = GuideContextCoordinator()
        let tool = GuidePageTool(definition: GuideToolCatalog.updateModelConfiguration, access: .proposeChange)
        coordinator.register(
            descriptor: GuidePageDescriptor(id: "first", title: "第一个模型", tools: [tool]),
            snapshot: { .empty },
            buildProposal: { call, _ in
                GuideActionProposal(pageID: "first", toolCallID: call.id, toolName: call.toolName,
                                    summary: "修改", mutations: [], arguments: [:])
            },
            execute: { _ in Issue.record("已拒绝的提案不应执行"); throw GuideError.invalidToolArguments }
        )
        let client = GuideBatchRecordingClient(calls: [batchCall("first", write: true), batchCall("second", write: true)])
        let router = GuideModelRouter(builtInClient: client)
        let previousRoute = router.route
        defer { router.route = previousRoute }
        router.useBuiltIn()
        let controller = GuideConversationController(router: router, contextCoordinator: coordinator)
        controller.send("修改两项设置")
        try await waitForGuidePause(controller)
        coordinator.register(
            descriptor: GuidePageDescriptor(id: "second", title: "第二个模型", tools: [tool]),
            snapshot: { .empty },
            buildProposal: { _, _ in Issue.record("旧批次不能在新页面创建提案"); throw GuideError.invalidToolArguments },
            execute: { _ in Issue.record("不能修改新页面"); throw GuideError.invalidToolArguments }
        )
        controller.rejectPendingProposal()
        try await waitForGuidePause(controller)
        #expect(controller.pendingProposal == nil)
        let nextRequest = try #require(client.requests.last)
        let results = nextRequest.filter { $0.role == .tool }.flatMap { $0.toolCalls ?? [] }
        #expect(results.map(\.resultDisposition) == [.rejected, .failed])
    }

    @MainActor
    @Test("在反馈页提问才可创建本页草稿提案，重开同名页面不会继承授权", arguments: [true, false])
    func feedbackQuestionBelongsToComposeForm(reopen: Bool) async throws {
        let coordinator = GuideContextCoordinator()
        let descriptor = FeedbackDraftGuideSupport.descriptor(pageID: "feedback-compose")
        let draft = FeedbackDraft(category: .bug, title: "", detail: "用户未分享的草稿")
        let version = UUID()
        @MainActor func registerForm() -> GuideContextCoordinator.RegistrationToken {
            coordinator.register(descriptor: descriptor, snapshot: { FeedbackDraftGuideSupport.snapshot(draft, submitting: false) },
                buildProposal: { call, _ in
                    try FeedbackDraftGuideSupport.proposal(for: call, draft: draft, pageID: descriptor.id, revision: version)
                }, execute: { _ in Issue.record("只有原生确认才能写入草稿"); throw GuideError.invalidToolArguments })
        }
        let source = registerForm()
        let call = InternalToolCall(id: "draft", toolName: FeedbackDraftGuideSupport.toolName, arguments: #"{"title":"点发送没反应"}"#)
        let client = GuideBatchRecordingClient(calls: [call])
        let router = GuideModelRouter(builtInClient: client)
        let previousRoute = router.route
        defer { router.route = previousRoute }
        router.useBuiltIn()
        let controller = GuideConversationController(router: router, contextCoordinator: coordinator)
        controller.send("我点了发送没反应，帮我写一份反馈。")
        if reopen {
            coordinator.unregister(source)
            _ = registerForm()
        }
        try await waitForGuidePause(controller)
        #expect((controller.pendingProposal != nil) == !reopen)
        #expect(!client.requests.flatMap { $0 }.contains { $0.content.contains(draft.detail) })
    }

    @MainActor
    @Test("清空或跨页离开待确认批次后新问题不会继续执行旧工具", arguments: [true, false])
    func clearingDropsQueuedProposals(navigating: Bool) async throws {
        let coordinator = GuideContextCoordinator()
        coordinator.register(
            descriptor: GuidePageDescriptor(id: "settings", title: "设置", tools: [
                GuidePageTool(definition: GuideToolCatalog.updateModelConfiguration, access: .proposeChange)
            ]),
            snapshot: { .empty },
            buildProposal: { call, _ in
                GuideActionProposal(pageID: "settings", toolCallID: call.id, toolName: call.toolName,
                                    summary: "修改", mutations: [], arguments: [:])
            },
            execute: { _ in Issue.record("已清空的提案不应执行"); throw GuideError.invalidToolArguments }
        )
        let client = GuideBatchRecordingClient(calls: [batchCall("first", write: true), batchCall("second", write: true)])
        let router = GuideModelRouter(builtInClient: client)
        let previousRoute = router.route
        defer { router.route = previousRoute }
        router.useBuiltIn()
        let controller = GuideConversationController(router: router, contextCoordinator: coordinator)
        controller.send("旧问题")
        try await waitForGuidePause(controller)
        #expect(controller.pendingProposal != nil)
        if navigating {
            controller.discardPendingProposalForNavigation()
            #expect(controller.messages.first?.content == "旧问题")
            #expect(controller.messages.last?.toolCalls.map(\.resultDisposition) == [.rejected, .rejected])
            #expect(client.requests.count == 1)
        } else {
            controller.clear()
        }
        controller.confirmPendingProposal()
        controller.send("新问题")
        try await waitForGuidePause(controller)
        #expect(controller.pendingProposal == nil)
        #expect(client.requests.count == 2)
        let request = try #require(client.requests.last)
        #expect(!request.contains { $0.role == .tool || !($0.toolCalls ?? []).isEmpty })
    }
}

private let batchReadDefinition = InternalToolDefinition(
    name: "read_setting", description: "读取设置", parameters: GuideToolCatalog.objectSchema(properties: [:])
)

private func batchCall(_ id: String, write: Bool) -> InternalToolCall {
    InternalToolCall(id: id, toolName: write ? GuideToolCatalog.updateModelConfiguration.name : batchReadDefinition.name, arguments: "{}")
}

@MainActor
private func waitForGuidePause(_ controller: GuideConversationController) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    while controller.isResponding, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(1))
    }
    try #require(!controller.isResponding)
}

private final class GuideBatchRecordingClient: GuideCompletionClient, @unchecked Sendable {
    private let lock = NSLock()
    private let calls: [InternalToolCall]
    private let toolContent: String
    private var recordedRequests: [[ChatMessage]] = []

    init(calls: [InternalToolCall], toolContent: String = "") {
        self.calls = calls
        self.toolContent = toolContent
    }

    var requests: [[ChatMessage]] { lock.withLock { recordedRequests } }

    func events(messages: [ChatMessage], tools _: [InternalToolDefinition], sessionID _: UUID) -> AsyncThrowingStream<GuideCompletionEvent, Error> {
        let isFirst = lock.withLock {
            recordedRequests.append(messages)
            return recordedRequests.count == 1
        }
        return AsyncThrowingStream { continuation in
            continuation.yield(.completed(ChatMessage(
                role: .assistant, content: isFirst && !calls.isEmpty ? toolContent : "已回答",
                toolCalls: isFirst && !calls.isEmpty ? calls : nil
            )))
            continuation.finish()
        }
    }
}
