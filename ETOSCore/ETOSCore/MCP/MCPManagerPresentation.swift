import Foundation

public extension MCPManager {
    func presentationPolicy(forServerID id: UUID) -> ToolPresentationOverridePolicy {
        servers.first { $0.id == id }?.toolPresentationPolicy ?? .inherit
    }

    func setServerPresentationPolicy(serverID: UUID, policy: ToolPresentationOverridePolicy) async throws {
        guard var server = servers.first(where: { $0.id == serverID }), server.toolPresentationPolicy != policy else { return }
        let original = server
        server.toolPresentationPolicy = policy
        try await saveServerInBackground(server, replacing: original)
    }

    func toolPresentationPolicy(serverID: UUID, toolId: String) -> ToolPresentationOverridePolicy {
        servers.first { $0.id == serverID }?.toolPresentationPolicies[toolId] ?? .inherit
    }

    func setToolPresentationPolicy(serverID: UUID, toolId: String, policy: ToolPresentationOverridePolicy) async throws {
        guard var server = servers.first(where: { $0.id == serverID }) else { return }
        let original = server
        server.toolPresentationPolicies[toolId] = policy == .inherit ? nil : policy
        try await saveServerInBackground(server, replacing: original)
    }
}
