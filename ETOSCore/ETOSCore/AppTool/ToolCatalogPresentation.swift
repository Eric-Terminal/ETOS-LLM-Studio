import Foundation

public enum ToolCatalogPresentationState: Equatable, Sendable {
    case eager, automaticDeferred, manualEager, manualDeferred

    public var isDeferred: Bool { self == .automaticDeferred || self == .manualDeferred }

    public var displayName: String {
        switch self {
        case .eager: NSLocalizedString("Always present", comment: "当前工具呈递状态")
        case .automaticDeferred: NSLocalizedString("On demand (automatic)", comment: "当前工具呈递状态")
        case .manualEager: NSLocalizedString("Always present (manual)", comment: "当前工具呈递状态")
        case .manualDeferred: NSLocalizedString("On demand (manual)", comment: "当前工具呈递状态")
        }
    }
}

public struct ToolCatalogPresentationOverview: Equatable, Sendable {
    public let settings: ToolPresentationSettings
    public let eagerCount: Int
    public let deferredCount: Int
}

public extension ToolCatalogSupport {
    static func presentationState(toolPolicy: ToolPresentationOverridePolicy, serverPolicy: ToolPresentationOverridePolicy = .inherit,
                                  candidateCount: Int, settings: ToolPresentationSettings) -> ToolCatalogPresentationState {
        switch toolPolicy == .inherit ? serverPolicy : toolPolicy {
        case .eager: return .manualEager
        case .deferred: return .manualDeferred
        case .inherit:
            switch settings.mode {
            case .automatic: return candidateCount > settings.autoThreshold ? .automaticDeferred : .eager
            case .eager: return .eager
            case .deferred: return .manualDeferred
            }
        }
    }

    /// 调用方只传当前可用工具；计数不包含服务器搜索或客户端网关本身。
    static func presentationOverview(settings: ToolPresentationSettings, alwaysEagerCount: Int,
                                     mcpTools: [MCPAvailableTool], shortcuts: [ShortcutToolDefinition]) -> ToolCatalogPresentationOverview {
        let count = mcpTools.count + shortcuts.count
        let policies = mcpTools.map { $0.server.resolvedPresentationPolicy(for: $0.tool.toolId) } + shortcuts.map(\.presentationPolicy)
        let deferred = policies.filter { presentationState(toolPolicy: $0, candidateCount: count, settings: settings).isDeferred }.count
        return ToolCatalogPresentationOverview(settings: settings, eagerCount: alwaysEagerCount + count - deferred, deferredCount: deferred)
    }
}
