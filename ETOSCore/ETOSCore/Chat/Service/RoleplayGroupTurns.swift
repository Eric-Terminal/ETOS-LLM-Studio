import Combine
import Foundation

public struct RoleplayGroupTurnState: Equatable, Sendable {
    public var currentCharacterID: UUID?
    public var waitingCharacterIDs: [UUID] = []
    public var autoModeEnabled = false
    fileprivate var roundID: UUID?
    public var isGenerating: Bool { roundID != nil }
    public init() {}
}

/// 将队列认领和取消串行化。每次跨越网络等待后重新核对轮次令牌，旧任务不能取走新轮次的成员。
public final class RoleplayGroupTurns: @unchecked Sendable {
    public let states = CurrentValueSubject<[UUID: RoleplayGroupTurnState], Never>([:])
    private let lock = NSRecursiveLock()
    private var autoTasks: [UUID: Task<Void, Never>] = [:]

    func begin(_ ids: [UUID], session: UUID) -> UUID? {
        lock.withLock {
            guard !ids.isEmpty else { return nil }
            var all = states.value
            var state = all[session] ?? .init()
            guard !state.isGenerating else { return nil }
            let token = UUID()
            state.roundID = token
            state.waitingCharacterIDs = ids
            all[session] = state
            states.send(all)
            return token
        }
    }

    func owns(_ token: UUID, session: UUID) -> Bool {
        lock.withLock { states.value[session]?.roundID == token }
    }

    /// 同步登记请求与停止轮次共用一把锁，避免停止后旧任务覆盖新请求。
    func reserve(_ token: UUID, session: UUID, operation: () -> Bool) -> Bool {
        lock.withLock { states.value[session]?.roundID == token && operation() }
    }

    func next(_ token: UUID, session: UUID) -> UUID? {
        lock.withLock {
            var all = states.value
            guard var state = all[session], state.roundID == token, !state.waitingCharacterIDs.isEmpty else { return nil }
            let id = state.waitingCharacterIDs.removeFirst()
            state.currentCharacterID = id
            all[session] = state
            states.send(all)
            return id
        }
    }

    func finish(_ session: UUID, token: UUID? = nil) {
        lock.withLock {
            var all = states.value
            guard var state = all[session], token == nil || state.roundID == token else { return }
            state.currentCharacterID = nil
            state.waitingCharacterIDs = []
            state.roundID = nil
            all[session] = state.autoModeEnabled ? state : nil
            states.send(all)
        }
    }

    func finishAutoTask(_ session: UUID) {
        lock.withLock {
            // 在锁内核对取消标记，防止刚退出的计时器关掉同一会话的新计时器。
            if !Task.isCancelled { setAuto(session, operation: nil) }
        }
    }

    func setAuto(_ session: UUID, operation: (@Sendable () async -> Void)?) {
        lock.withLock {
            var all = states.value
            var state = all[session] ?? .init()
            guard state.autoModeEnabled != (operation != nil), operation == nil || !Task.isCancelled else { return }
            autoTasks.removeValue(forKey: session)?.cancel()
            state.autoModeEnabled = operation != nil
            all[session] = state.autoModeEnabled || state.isGenerating ? state : nil
            states.send(all)
            if let operation { autoTasks[session] = Task { await operation() } }
        }
    }
}
