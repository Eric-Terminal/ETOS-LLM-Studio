import Foundation
import Testing
@testable import ETOSCore

@Suite("快捷指令后台朗读")
struct ShortcutReplySpeechTests {
    @Test("工具使用展示标题，按消息顺序播报，推理、原始参数和工具结果不进入语音")
    func toolAndReplyOrder() async {
        let tool = InternalToolCall(id: "1", toolName: "mcp_weather",
                                    arguments: #"{"__etos_tool_title":"查询天气","token":"不可朗读"}"#,
                                    result: "原始结果")
        var message = ChatMessage(role: .assistant, content: "今天晴。", reasoningContent: "推理过程", toolCalls: [tool])
        let format = NSLocalizedString("正在处理：%@", value: "Processing: %@", comment: "")
        let progress = ShortcutReplySpeech.Part(text: String(format: format, "查询天气"), kind: .tool)
        let reply = ShortcutReplySpeech.Part(text: "今天晴。", kind: .reply)
        message.toolCallsPlacement = .afterReasoning
        #expect(await ShortcutReplySpeech.parts(for: message) == [progress, reply])
        message.toolCallsPlacement = .afterContent
        #expect(await ShortcutReplySpeech.parts(for: message) == [reply, progress])
        message.isReceivingStream = true
        #expect(await ShortcutReplySpeech.parts(for: message).isEmpty)
        #expect(await ShortcutReplySpeech.parts(for: ChatMessage(role: .tool, content: "输出")).isEmpty)
    }

    @Test("排队或恢复原运行保留开关，复制配置的其他任务不会出声", arguments: [true, false])
    func runOwnership(enabled: Bool) throws {
        var run = ConversationRun(sessionID: UUID(), requestConfiguration: .init())
        #expect(run.shortcutReadAloud == nil)
        run.shortcutReadAloud = enabled
        let saved = try JSONEncoder().encode(run.requestConfiguration)
        let restored = try JSONDecoder().decode(ConversationRunRequestConfiguration.self, from: saved)
        #expect(ConversationRun(id: run.id, sessionID: run.sessionID, requestConfiguration: restored).shortcutReadAloud == enabled)
        #expect(ConversationRun(sessionID: run.sessionID, parentRunID: run.id, requestConfiguration: restored).shortcutReadAloud == nil)
        run.shortcutReadAloud = nil
        #expect(run.requestConfiguration.shortcutSpeech == nil)
    }

    @MainActor
    @Test("取消其中一条快捷指令，只释放属于这次运行的待播分段")
    func cancellingOneInvocation() async throws {
        let configuration = TTSConfigurationSnapshot(settings: .defaultValue, services: [], selectedServiceID: nil, revision: [:])
        let first = ShortcutReplySpeech.Invocation(configuration: configuration)
        let second = ShortcutReplySpeech.Invocation(configuration: configuration)
        let player = TTSManager(urlSession: .shared, settingsProvider: { .defaultValue }, serviceProvider: { nil })
        player.queue = [first, second, first].map { invocation in
            invocation.append(1)
            return TTSManager.QueueItem(messageID: nil, text: "一段", playbackModeOverride: nil, serviceOverride: nil,
                                        settingsOverride: nil, cachedClip: nil, shortcutInvocation: invocation)
        }
        player.cancelShortcutSpeech(first)
        #expect(player.queue.count == 1)
        #expect(player.queue.first?.shortcutInvocation === second)
        await #expect(throws: CancellationError.self) { try await first.waitForSpeech() }
        player.queue.removeFirst().shortcutInvocation?.finishChunk()
        try await second.waitForSpeech()
    }
}
