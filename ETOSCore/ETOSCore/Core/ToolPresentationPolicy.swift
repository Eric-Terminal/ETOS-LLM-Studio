import Foundation

public enum ToolPresentationMode: String, Codable, Hashable, CaseIterable, Sendable {
    case automatic, eager, deferred

    public var displayName: String {
        switch self {
        case .automatic: NSLocalizedString("Automatic", comment: "工具呈递模式")
        case .eager: NSLocalizedString("Always present", comment: "工具呈递模式")
        case .deferred: NSLocalizedString("On demand", comment: "工具呈递模式")
        }
    }

    public var description: String {
        switch self {
        case .automatic: NSLocalizedString("Load tools on demand when the number of eligible tools exceeds the threshold.", comment: "自动呈递")
        case .eager: NSLocalizedString("Include eligible tools in every request.", comment: "常驻呈递")
        case .deferred: NSLocalizedString("Let the model discover eligible tools as needed.", comment: "按需呈递")
        }
    }
}

public enum ToolDeferredDeliveryTransport: String, Codable, Hashable, CaseIterable, Sendable {
    case gateway
    case providerNative = "provider_native"

    public var displayName: String {
        switch self {
        case .gateway: NSLocalizedString("Universal gateway", comment: "工具传输协议")
        case .providerNative: NSLocalizedString("Provider native", comment: "工具传输协议")
        }
    }

    public var description: String {
        switch self {
        case .gateway: NSLocalizedString("List available tools in the system prompt and use inspect_tools and call_tool to access them.", comment: "网关协议")
        case .providerNative: NSLocalizedString("Use hosted tool search with Responses, Anthropic Messages and Gemini Interactions. Other protocols use the gateway.", comment: "原生协议")
        }
    }
}

public enum ToolPresentationOverridePolicy: String, Codable, Hashable, CaseIterable, Sendable {
    case inherit, eager, deferred

    public var displayName: String {
        switch self {
        case .inherit: NSLocalizedString("Inherit", comment: "工具呈递覆盖")
        case .eager: ToolPresentationMode.eager.displayName
        case .deferred: ToolPresentationMode.deferred.displayName
        }
    }

    public var description: String {
        switch self {
        case .inherit: NSLocalizedString("Use the server setting, then the global setting.", comment: "工具呈递继承")
        case .eager: ToolPresentationMode.eager.description
        case .deferred: ToolPresentationMode.deferred.description
        }
    }
}

public struct ToolPresentationSettings: Equatable, Sendable {
    public let mode: ToolPresentationMode
    public let autoThreshold: Int
    public let transport: ToolDeferredDeliveryTransport
    public let compactionEnabled: Bool
    public let maxBytes: Int

    public init(mode: ToolPresentationMode = .automatic, autoThreshold: Int = 8,
                transport: ToolDeferredDeliveryTransport = .gateway, compactionEnabled: Bool = true,
                maxBytes: Int = 5000) {
        self.mode = mode
        self.autoThreshold = min(64, max(1, autoThreshold))
        self.transport = transport
        self.compactionEnabled = compactionEnabled
        self.maxBytes = min(65536, max(1024, maxBytes))
    }

    @MainActor public init(store: AppConfigStore) {
        self.init(mode: store.toolPresentationMode, autoThreshold: store.toolPresentationAutoThreshold,
                  transport: store.toolDeferredDeliveryTransport, compactionEnabled: store.toolSchemaCompactionEnabled,
                  maxBytes: store.toolSchemaCompactionMaxBytes)
    }
}
