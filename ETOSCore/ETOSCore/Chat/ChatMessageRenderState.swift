// ============================================================================
// ChatMessageRenderState.swift
// ============================================================================
// ChatMessageRenderState 共享模块
// - 提供跨平台复用的核心能力
// - 支撑 iOS 与 watchOS 的业务一致性
// ============================================================================

import Combine
import Foundation

@MainActor
public final class ChatMessageRenderState: ObservableObject, Identifiable {
    public let id: UUID
    public private(set) var message: ChatMessage
    @Published public private(set) var visualMessage: ChatMessage
    public private(set) var isUserContentTruncated = false
    public private(set) var textFontSnapshot: ETTextFontSnapshot?
    @Published public private(set) var roleplayHTML: RoleplayHTMLExtraction?
    @Published public private(set) var toolResults = ChatMessageToolResults()
    private(set) var widgetPreparationTask: Task<Void, Never>?
    public private(set) var layoutRevision: UInt = 0
    public private(set) var rendererHandoffRevision: UInt = 0
    public private(set) var lastRendererHandoffAt: Date?
    /// 流式气泡一旦占用稳定宽度便不再释放，直到该消息的渲染状态被销毁。
    public private(set) var retainsStreamingAssistantWidth: Bool
    public let streamingMarkdownState: ETStreamingMarkdownRenderState
    public private(set) var mergedProcess: ChatHostMergedProcessPresentation?
    @Published private var toolCallDisplayTitles: [String: String] = [:]
    private var gatewayLabels: [String: String] = [:]
    private var gatewayTargets: [String: String] = [:]
    private var lastPreparedToolSignature: [String] = []
    private(set) var toolCallTitlePreparationTask: Task<Void, Never>?
    
    public init(message: ChatMessage, userContentPreview: ChatUserMessagePreview? = nil) {
        self.id = message.id
        self.message = message
        var initialVisualMessage = message
        // 列表快照在后台带回预览，首帧即可展示正文；导出不传预览，仍然保留全文。
        if message.role == .user, let userContentPreview {
            initialVisualMessage.content = userContentPreview.content
            self.isUserContentTruncated = userContentPreview.isTruncated
            self.textFontSnapshot = userContentPreview.fontSnapshot
        }
        self.visualMessage = initialVisualMessage
        self.roleplayHTML = nil
        self.lastRendererHandoffAt = nil
        self.retainsStreamingAssistantWidth = Self.isAssistantLoadingPlaceholder(message)
        self.streamingMarkdownState = ETStreamingMarkdownRenderState()
        prepareToolCallDisplayTitles()
        prepareToolResults(previous: nil)
    }

    deinit {
        widgetPreparationTask?.cancel()
        toolCallTitlePreparationTask?.cancel()
    }
    
    public func update(with message: ChatMessage) {
        guard self.message != message else { return }
        if self.message.isReceivingStream, !message.isReceivingStream, message.role == .assistant {
            // 真正接收流的消息结束时保留最后一帧，直到后台静态 Markdown 准备完毕。
            if streamingMarkdownState.contentSnapshot != nil {
                streamingMarkdownState.beginStaticHandoff(channel: .content)
            }
            if streamingMarkdownState.reasoningSnapshot != nil {
                streamingMarkdownState.beginStaticHandoff(channel: .reasoning)
            }
        }
        objectWillChange.send()
        let previous = self.message
        self.message = message
        prepareToolResults(previous: previous)
        layoutRevision &+= 1
    }

    /// 流式纯文本增长只更新业务真值，由独立 Markdown 状态负责局部刷新。
    public func updateWithoutPublishing(with message: ChatMessage) {
        guard self.message != message else { return }
        let previous = self.message
        self.message = message
        prepareToolResults(previous: previous)
    }

    private func prepareToolResults(previous: ChatMessage?) {
        guard message.role != previous?.role || message.isReceivingStream != previous?.isReceivingStream
                || message.toolCalls != previous?.toolCalls || (message.role == .tool && message.content != previous?.content) else { return }
        widgetPreparationTask?.cancel()
        widgetPreparationTask = nil
        // 同一调用可能在回复版本切换时复用 ID。立即撤下旧结果，再异步解析新来源。
        if toolResults.hasResults { toolResults = ChatMessageToolResults() }
        guard !message.isReceivingStream, message.role == .tool || (message.role == .assistant && message.toolCalls?.isEmpty == false) else { return }
        let source = message
        widgetPreparationTask = Task.detached(priority: .userInitiated) { [weak self] in
            let result = ChatMessageToolResults(message: source)
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled, result.hasResults else { return }
                self.layoutRevision &+= 1
                self.toolResults = result
            }
        }
    }

    /// 离屏导出只绘制一次；在测量气泡高度之前等待同一份后台快照。
    public func waitForToolResults() async {
        await widgetPreparationTask?.value
    }

    public func updateVisualMessage(
        _ message: ChatMessage,
        isUserContentTruncated: Bool = false,
        fontSnapshot: ETTextFontSnapshot? = nil
    ) {
        let nextFontSnapshot = fontSnapshot ?? (visualMessage.content == message.content ? textFontSnapshot : nil)
        guard visualMessage != message || self.isUserContentTruncated != isUserContentTruncated
                || textFontSnapshot != nextFontSnapshot else { return }
        // 执行状态和结果变化不影响任务标题，避免完成一次调用后再次解析参数。
        let hasUpdatedToolArguments = !(visualMessage.toolCalls ?? []).elementsEqual(message.toolCalls ?? []) {
            $0.id == $1.id && $0.toolName == $1.toolName && $0.arguments == $1.arguments
        }
        layoutRevision &+= 1
        self.isUserContentTruncated = isUserContentTruncated
        textFontSnapshot = nextFontSnapshot
        visualMessage = message
        if hasUpdatedToolArguments {
            prepareToolCallDisplayTitles()
        }
    }

    public func updateMergedProcess(
        _ next: ChatHostMergedProcessPresentation?,
        allowsSilentTextUpdate: Bool = false
    ) {
        guard mergedProcess != next else { return }
        if allowsSilentTextUpdate && ChatMergedProcessSupport.hasSameStructure(mergedProcess, next) {
            mergedProcess = next
            return
        }
        objectWillChange.send()
        mergedProcess = next
        layoutRevision &+= 1
        prepareToolCallDisplayTitles()
    }

    public func resolvedToolCall(
        id toolCallID: String,
        messageID: UUID,
        fallback: InternalToolCall
    ) -> InternalToolCall {
        if message.id == messageID,
           let match = message.toolCalls?.first(where: { $0.id == toolCallID }) {
            return match
        }
        if let match = mergedProcess?.allMergedToolCalls.first(where: { $0.id == toolCallID }) {
            return match
        }
        return fallback
    }

    public func toolCallDisplayTitle(for toolCallID: String, isEnabled: Bool) -> String? {
        (isEnabled ? toolCallDisplayTitles[toolCallID] : nil) ?? gatewayLabels[toolCallID]
    }

    /// 供气泡按真实工具选择卡片类型，协议记录仍持有模型发送的名称。
    public func effectiveToolName(for call: InternalToolCall) -> String {
        gatewayTargets[call.id] ?? call.toolName
    }

    private func prepareToolCallDisplayTitles() {
        var seenIDs = Set<String>()
        var combinedCalls: [InternalToolCall] = []
        for call in (visualMessage.toolCalls ?? []) + (mergedProcess?.allMergedToolCalls ?? []) {
            if seenIDs.insert(call.id).inserted {
                combinedCalls.append(call)
            }
        }
        let signature = combinedCalls.map { "\($0.id)|\($0.toolName)|\($0.arguments)" }
        guard signature != lastPreparedToolSignature else { return }
        lastPreparedToolSignature = signature

        toolCallTitlePreparationTask?.cancel()
        guard !combinedCalls.isEmpty else {
            toolCallDisplayTitles = [:]
            gatewayLabels = [:]
            gatewayTargets = [:]
            return
        }

        // 参数可能包含很长的脚本；双端气泡只读取预计算标题，不在渲染时解析 JSON。
        let toolCalls = combinedCalls
        toolCallTitlePreparationTask = Task.detached(priority: .userInitiated) { [weak self] in
            var preparedTitles: [String: String] = [:]
            var preparedLabels: [String: String] = [:]
            var preparedTargets: [String: String] = [:]
            for call in toolCalls {
                guard !Task.isCancelled else { return }
                if call.toolName == "inspect_tools" {
                    preparedLabels[call.id] = DeferredToolGateway.inspectionTitle(call.arguments)
                } else if let inner = DeferredToolGateway.target(of: call) {
                    preparedTargets[call.id] = inner.toolName
                    if MCPManager.isMCPToolName(inner.toolName) {
                        preparedLabels[call.id] = await MCPManager.shared.displayLabel(for: inner.toolName) ?? inner.toolName
                        preparedTitles[call.id] = MCPToolCallTitleMetadata.parse(argumentsJSON: inner.arguments).title
                    } else if ShortcutToolManager.isShortcutToolName(inner.toolName) {
                        let manager = await ShortcutToolManager.prepareSharedInBackground()
                        preparedLabels[call.id] = await manager.displayLabel(for: inner.toolName) ?? inner.toolName
                    } else {
                        preparedLabels[call.id] = inner.toolName
                    }
                } else if MCPManager.isMCPToolName(call.toolName) {
                    preparedTitles[call.id] = MCPToolCallTitleMetadata.parse(argumentsJSON: call.arguments).title
                }
            }
            let titles = preparedTitles
            let labels = preparedLabels
            let targets = preparedTargets
            await MainActor.run { [weak self] in
                // 切换消息版本后，旧参数的解析结果不能覆盖新版本的显示状态。
                guard !Task.isCancelled, let self,
                      self.toolCallDisplayTitles != titles || self.gatewayLabels != labels || self.gatewayTargets != targets else { return }
                self.gatewayTargets = targets
                self.gatewayLabels = labels
                self.layoutRevision &+= 1
                self.toolCallDisplayTitles = titles
            }
        }
    }

    public func updateRoleplayHTML(_ extraction: RoleplayHTMLExtraction?) {
        guard roleplayHTML != extraction else { return }
        layoutRevision &+= 1
        roleplayHTML = extraction
    }

    /// UIKit Markdown 与 SwiftUI 静态视图完成交接后，强制刷新气泡的测量身份。
    /// 这里不改变消息内容，只用于让懒加载容器丢弃交接期间可能缓存的旧高度。
    public func invalidateLayoutAfterRendererHandoff() {
        objectWillChange.send()
        layoutRevision &+= 1
        rendererHandoffRevision &+= 1
        lastRendererHandoffAt = Date()
    }

    public func retainStreamingAssistantWidth() {
        retainsStreamingAssistantWidth = true
    }

    private static func isAssistantLoadingPlaceholder(_ message: ChatMessage) -> Bool {
        message.role == .assistant
            && message.responseAttemptID != nil
            && message.content.isEmpty
            && (message.reasoningContent?.isEmpty ?? true)
            && (message.toolCalls?.isEmpty ?? true)
    }
}
