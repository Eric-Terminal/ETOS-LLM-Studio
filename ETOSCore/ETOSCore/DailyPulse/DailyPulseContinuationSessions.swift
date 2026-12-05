import Foundation

public enum DailyPulseContinuationTarget: Hashable, Sendable {
    case new
    case existing(UUID)
}

public struct DailyPulseSessionCandidate: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let title: String
    public let isCurrent: Bool
    public let isLinked: Bool

    public var statusBadges: [String] {
        var badges: [String] = []
        if isCurrent {
            badges.append(NSLocalizedString("pulse.continuation.badge.current", value: "Current", comment: "当前打开的会话标签"))
        }
        if isLinked {
            badges.append(NSLocalizedString("pulse.continuation.badge.linked", value: "Linked", comment: "卡片已关联的会话标签"))
        }
        return badges
    }

    public var displayTitle: String {
        if isCurrent && isLinked {
            return String(format: NSLocalizedString("pulse.continuation.current_linked", value: "%@ (current, linked)", comment: "当前也是归档会话"), title)
        }
        if isCurrent {
            return String(format: NSLocalizedString("pulse.continuation.current", value: "%@ (current)", comment: "当前会话"), title)
        }
        if isLinked {
            return String(format: NSLocalizedString("pulse.continuation.linked", value: "%@ (linked)", comment: "卡片归档会话"), title)
        }
        return title
    }

    static func isEligible(_ session: ChatSession) -> Bool {
        !session.isTemporary && !session.isEmbeddedSubagent
    }

    /// 普通聊天与酒馆群聊共用输入框；列表顺序沿用会话库，仅将当前及关联会话前置。
    public static func list(sessions: [ChatSession], currentID: UUID?, linkedID: UUID?,
                            query: String = "", limit: Int = 20) -> [Self] {
        guard limit > 0 else { return [] }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var current: Self?
        var linked: Self?
        var recent: [Self] = []
        for session in sessions where isEligible(session) {
            guard term.isEmpty || session.name.localizedCaseInsensitiveContains(term) else { continue }
            let item = Self(id: session.id, title: session.name, isCurrent: session.id == currentID, isLinked: session.id == linkedID)
            if item.isCurrent { current = item }
            else if item.isLinked { linked = item }
            else if recent.count < limit { recent.append(item) }
        }
        return Array(([current, linked].compactMap { $0 } + recent).prefix(limit))
    }
}
