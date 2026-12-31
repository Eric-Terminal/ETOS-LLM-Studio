import Combine
import Foundation

public extension Notification.Name {
    static let toolWidgetFloatingRequested = Notification.Name("ETOS.toolWidgetFloatingRequested")
}

public struct ToolWidgetFloatingRequest: Identifiable, Sendable {
    public let id = UUID()
    public let sessionID: UUID
    public let sourceMessageID: UUID?
    public let payload: ToolWidgetPayload
    public var widgetID: String { payload.widgetID }
}

private actor FloatingWidgetBranch {
    private var candidates: [ChatMessage] = []
    private var payloads: [String: ToolWidgetPayload] = [:]

    func latest(in messages: [ChatMessage]) -> [String: ToolWidgetPayload] {
        let visible = ToolWidgetHistoryResolver.visibleCandidates(in: messages)
        // 聊天的流式正文会连续发布。只有影响卡片的可见快照变化时才解码源码。
        if visible != candidates {
            candidates = visible
            payloads = ToolWidgetHistoryResolver.latest(visible: visible)
        }
        return payloads
    }

    func contains(_ payload: ToolWidgetPayload) -> Bool {
        candidates.contains { message in
            if message.role == .tool { return ToolWidgetHistoryResolver.completedPayload(in: message) == payload }
            return message.toolCalls?.contains { call in
                call.toolName == AppToolKind.showWidget.toolName && call.resultDisposition == .completed
                    && ToolWidgetHistoryResolver.completedPayload(for: call, messageID: message.id) == payload
            } == true
        }
    }
}

@MainActor
public final class ToolWidgetFloatingController: ObservableObject {
    public static let shared = ToolWidgetFloatingController()

    public struct State {
        public let sessionID: UUID
        public var widgetID: String { payload.widgetID }
        public fileprivate(set) var payload: ToolWidgetPayload
        public fileprivate(set) var html: String
        public fileprivate(set) var isMinimized = false
        public fileprivate(set) var isExpanded = false
        public fileprivate(set) var miniWindowScale: Double = 1.0
        #if os(iOS) || os(macOS)
        public let webSession: ToolWidgetWebViewSession
        #endif

        @MainActor fileprivate init(sessionID: UUID, payload: ToolWidgetPayload, html: String) {
            self.sessionID = sessionID
            self.payload = payload
            self.html = html
            #if os(iOS) || os(macOS)
            webSession = ToolWidgetWebViewSession()
            #endif
        }
    }

    @Published public private(set) var states: [UUID: State] = [:]
    private var pending: [UUID: ToolWidgetFloatingRequest] = [:]
    private var manualRequests: [UUID: String] = [:]
    private var revisions: [UUID: UUID] = [:]
    private var branches: [UUID: FloatingWidgetBranch] = [:]
    private weak var observedService: ChatService?
    private var subscriptions = Set<AnyCancellable>()

    /// 桌面浮窗与前台聊天各自订阅；后台会话的结果写回时即能更新浮窗。
    public func observe(_ service: ChatService) {
        guard observedService !== service else { return }
        observedService = service
        subscriptions.removeAll()
        service.sessionMessageUpdates
            .receive(on: DispatchQueue.main)
            .sink { [weak self] event in
                self?.scheduleSync(event.messages, sessionID: event.sessionID)
            }.store(in: &subscriptions)
        service.sessionRequestStatusSubject
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak service] event in
                guard let self, let service, event.status != .started,
                      let request = self.pending[event.sessionID] else { return }
                // 取消或失败事件的 messages 固定为空，不代表用户删除了历史卡片。
                Task { [weak self] in
                    let messages = await Task.detached(priority: .utility) {
                        service.messagesSnapshot(for: event.sessionID)
                    }.value
                    guard let self, self.pending[event.sessionID]?.id == request.id else { return }
                    self.scheduleSync(messages, sessionID: event.sessionID, finished: true)
                }
            }.store(in: &subscriptions)
    }

    func requestPresentation(_ request: ToolWidgetFloatingRequest) {
        // 通知早于工具消息的持久化。只在可见分支出现对应快照后才挂起，避免越过分支展示。
        pending[request.sessionID] = request
        manualRequests[request.sessionID] = nil
        revisions[request.sessionID] = UUID()
    }

    public func open(payload: ToolWidgetPayload, sessionID: UUID) async {
        let token = UUID()
        pending[sessionID] = nil
        manualRequests[sessionID] = payload.widgetID
        revisions[sessionID] = token
        if let service = observedService {
            let messages = await Task.detached(priority: .userInitiated) {
                service.runtimeMessagesSnapshot(for: sessionID) ?? service.messagesSnapshot(for: sessionID)
            }.value
            guard revisions[sessionID] == token else { return }
            await synchronize(messages, sessionID: sessionID, finished: false)
            return
        }
        let html = await Task.detached(priority: .userInitiated) {
            ToolWidgetHTMLDocumentFactory.document(widgetCode: payload.widgetCode)
        }.value
        guard revisions[sessionID] == token else { return }
        manualRequests[sessionID] = nil
        install(payload, html: html, sessionID: sessionID, reveal: true)
    }

    public func close(sessionID: UUID) {
        pending[sessionID] = nil
        manualRequests[sessionID] = nil
        revisions[sessionID] = nil
        branches[sessionID] = nil
        discardState(sessionID)
    }

    public func setMinimized(_ minimized: Bool, sessionID: UUID) {
        guard var state = states[sessionID] else { return }
        state.isMinimized = minimized
        if minimized { state.isExpanded = false }
        states[sessionID] = state
    }

    public func setExpanded(_ expanded: Bool, sessionID: UUID) {
        guard var state = states[sessionID] else { return }
        state.isExpanded = expanded
        if expanded { state.isMinimized = false }
        states[sessionID] = state
    }

    public func setMiniWindowScale(_ scale: Double, sessionID: UUID) {
        guard scale.isFinite, var state = states[sessionID] else { return }
        let clamped = min(max(scale, 0.5), 2.5)
        guard abs(state.miniWindowScale - clamped) > 0.0005 else { return }
        state.miniWindowScale = clamped
        states[sessionID] = state
    }

    private func scheduleSync(_ messages: [ChatMessage], sessionID: UUID?, finished: Bool = false) {
        guard let sessionID, states[sessionID] != nil || pending[sessionID] != nil || manualRequests[sessionID] != nil else { return }
        let event = UUID()
        revisions[sessionID] = event
        Task { [weak self] in
            guard self?.revisions[sessionID] == event else { return }
            await self?.synchronize(messages, sessionID: sessionID, finished: finished)
        }
    }

    public func syncWithVisibleMessages(_ messages: [ChatMessage], sessionID: UUID?) async {
        guard let sessionID else { return }
        await synchronize(messages, sessionID: sessionID, finished: false)
    }

    private func synchronize(_ messages: [ChatMessage], sessionID: UUID, finished: Bool) async {
        let request = pending[sessionID]
        let manualID = manualRequests[sessionID]
        let previous = states[sessionID]?.payload
        guard previous != nil || request != nil || manualID != nil else { return }
        let token = UUID()
        revisions[sessionID] = token
        let branch = branches[sessionID] ?? FloatingWidgetBranch()
        branches[sessionID] = branch
        let update = await Task.detached(priority: .utility) {
            let latest = await branch.latest(in: messages)
            var requested = manualID.flatMap { latest[$0] }
            if let request, let visible = latest[request.widgetID] {
                if visible == request.payload { requested = visible }
                else if visible.version > request.payload.version, await branch.contains(request.payload) { requested = visible }
            }
            let target = requested ?? previous.flatMap { latest[$0.widgetID] }
            let changed = target != previous
            let html = changed ? target.map { ToolWidgetHTMLDocumentFactory.document(widgetCode: $0.widgetCode) } : nil
            return (target, html, requested != nil)
        }.value
        guard revisions[sessionID] == token else { return }
        let (target, html, reveal) = update
        manualRequests[sessionID] = nil
        if reveal || finished { pending[sessionID] = nil }
        if let target {
            if let html { install(target, html: html, sessionID: sessionID, reveal: reveal) }
            else if reveal { setMinimized(false, sessionID: sessionID) }
        } else if states[sessionID] != nil {
            discardState(sessionID)
        }
        if states[sessionID] == nil && pending[sessionID] == nil {
            revisions[sessionID] = nil
            branches[sessionID] = nil
        }
    }

    private func install(_ payload: ToolWidgetPayload, html: String, sessionID: UUID, reveal: Bool) {
        var state: State
        if var existing = states[sessionID], existing.widgetID == payload.widgetID {
            existing.payload = payload
            existing.html = html
            state = existing
        } else {
            #if os(iOS) || os(macOS)
            states[sessionID]?.webSession.close()
            #endif
            state = State(sessionID: sessionID, payload: payload, html: html)
        }
        if reveal { state.isMinimized = false }
        #if os(iOS) || os(macOS)
        state.webSession.update(payload: payload, html: html)
        #endif
        states[sessionID] = state
    }

    private func discardState(_ sessionID: UUID) {
        #if os(iOS) || os(macOS)
        states[sessionID]?.webSession.close()
        #endif
        states.removeValue(forKey: sessionID)
    }
}
