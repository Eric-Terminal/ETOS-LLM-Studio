import Foundation

enum ToolPresentationRoute: Equatable, Sendable {
    case mcp(serverID: UUID, toolID: String)
    case shortcut(UUID)
}

struct ToolPresentationSource: Sendable {
    let name: String
    let policy: ToolPresentationOverridePolicy
    var route: ToolPresentationRoute? = nil
}

struct DeferredToolEntry: Sendable {
    let tool: InternalToolDefinition
    let source: String
}

struct RequestToolPresentation: Sendable {
    let settings: ToolPresentationSettings
    let sources: [String: ToolPresentationSource]
    let presentedTools: [InternalToolDefinition]
    let gatewayEntries: [DeferredToolEntry]
    let directory: String?

    init(tools: [InternalToolDefinition], sources: [String: ToolPresentationSource],
         settings: ToolPresentationSettings, supportsNative: Bool) {
        self.settings = settings
        self.sources = sources
        let count = tools.reduce(0) { $0 + (sources[$1.name] == nil ? 0 : 1) }
        var eager: [InternalToolDefinition] = []
        var deferred: [DeferredToolEntry] = []
        for tool in tools {
            if (MCPManager.isMCPToolName(tool.name) || ShortcutToolManager.isShortcutToolName(tool.name)), sources[tool.name] == nil {
                // 旧请求的路由可能已被移除，续写不能将失效工具重新当作常驻工具公开。
                continue
            }
            if let source = sources[tool.name],
               ToolCatalogSupport.presentationState(toolPolicy: source.policy, candidateCount: count, settings: settings).isDeferred {
                deferred.append(DeferredToolEntry(tool: tool, source: source.name))
            } else {
                eager.append(tool.presented(parameters: ToolSchemaCompactor.compact(tool.parameters, enabled: settings.compactionEnabled,
                                                                                    maxBytes: settings.maxBytes), deferred: false))
            }
        }
        deferred.sort { ($0.source, $0.tool.name) < ($1.source, $1.tool.name) }
        if deferred.isEmpty {
            presentedTools = eager
            gatewayEntries = []
            directory = nil
        } else if supportsNative && settings.transport == .providerNative {
            presentedTools = eager + [Self.nativeSearch] + deferred.map {
                $0.tool.presented(
                    parameters: ToolSchemaCompactor.compact(
                        $0.tool.parameters,
                        enabled: settings.compactionEnabled,
                        maxBytes: settings.maxBytes
                    ),
                    deferred: true
                )
            }
            gatewayEntries = []
            directory = nil
        } else {
            presentedTools = eager + [Self.inspect, Self.call]
            gatewayEntries = deferred
            directory = Self.directory(for: deferred)
        }
    }

    static func supportsNative(_ model: RunnableModel) -> Bool {
        guard !LocalModelProviderBridge.isLocalRunnableModel(model) else { return false }
        switch model.effectiveAPIFormat {
        case "openai-responses", "anthropic", "gemini-interactions": return true
        case "openai-compatible":
            if case .responses = OpenAIAdapter().resolvedConversationAPI(for: model.effectiveOverrideParameters.mapValues { $0.toAny() }) {
                return true
            }
            return false
        default: return false
        }
    }

    func appendDirectory(to messages: inout [ChatMessage]) {
        guard let directory else { return }
        if let first = messages.indices.first, messages[first].role == .system {
            messages[first].content += "\n\n" + directory
        } else {
            messages.insert(ChatMessage(role: .system, content: directory), at: 0)
        }
    }

    static var inspect: InternalToolDefinition {
        InternalToolDefinition(
            name: "inspect_tools",
            description: NSLocalizedString("Search available tools by keyword or exact names. Inspect a tool's parameters before invoking it with call_tool.", comment: "网关工具说明"),
            parameters: .dictionary(["type": .string("object"), "properties": .dictionary([
                "names": .dictionary(["type": .string("array"), "items": .dictionary(["type": .string("string")])]),
                "query": .dictionary(["type": .string("string")]),
                "limit": .dictionary(["type": .string("integer"), "minimum": .int(1), "maximum": .int(20), "default": .int(8)])
            ])])
        )
    }

    static var call: InternalToolDefinition {
        InternalToolDefinition(
            name: "call_tool", description: NSLocalizedString("Run an on-demand tool using its exact name and the arguments from its inspected schema.", comment: "网关工具说明"),
            parameters: .dictionary(["type": .string("object"), "properties": .dictionary([
                "tool_name": .dictionary(["type": .string("string")]), "arguments": ToolSchemaCompactor.openObject
            ]), "required": .array([.string("tool_name"), .string("arguments")])])
        )
    }

    private static let nativeSearch = InternalToolDefinition(name: "tool_search", description: "", parameters: .dictionary([:]), kind: .nativeToolSearch)

    private static func directory(for entries: [DeferredToolEntry]) -> String {
        let header = NSLocalizedString("On-demand tools. Use inspect_tools to find a tool and read its parameters, then use call_tool to run it.", comment: "按需工具目录提示")
        let budget = 6000
        if entries.count <= 48 {
            let rows = entries.map { entry in
                let first = entry.tool.description.prefix { !$0.isNewline }.prefix(120)
                return String(format: NSLocalizedString("- %@ (%@): %@", comment: "工具目录条目"), entry.tool.name, entry.source, String(first))
            }
            let full = ([header] + rows).joined(separator: "\n")
            if full.utf8.count <= budget { return full }
        }
        let groups = Dictionary(grouping: entries, by: \.source)
        var result = header
        let omitted = NSLocalizedString("More sources are available through inspect_tools.", comment: "工具目录省略提示")
        for name in groups.keys.sorted() {
            guard let group = groups[name] else { continue }
            let examples = group.prefix(2).map { String($0.tool.name.prefix(80)) }.joined(separator: ", ")
            let row = String(format: NSLocalizedString("\n- %@ (%ld): %@", comment: "工具目录来源"), String(name.prefix(80)), group.count, examples)
            if result.utf8.count + row.utf8.count + omitted.utf8.count + 1 > budget {
                result += "\n" + omitted
                break
            }
            result += row
        }
        return result
    }
}
