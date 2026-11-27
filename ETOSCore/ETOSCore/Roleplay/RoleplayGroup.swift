import Foundation

public enum RoleplayGroupActivationStrategy: Int, Codable, CaseIterable, Hashable, Sendable {
    case natural, list, manual, pooled
}

public enum RoleplayGroupGenerationMode: Int, Codable, CaseIterable, Hashable, Sendable {
    case swap, append, appendIncludeDisabled
}

public enum RoleplayGroupNamesBehavior: Int, Codable, CaseIterable, Hashable, Sendable {
    case none = -1
    case `default` = 0
    case content = 1
}

public enum RoleplayDepthPromptRole: String, Codable, CaseIterable, Hashable, Sendable {
    case system, user, assistant
}

public struct RoleplayDepthPrompt: Codable, Hashable, Sendable {
    public var prompt: String
    public var depth: Int
    public var role: RoleplayDepthPromptRole

    public init(prompt: String = "", depth: Int = 4, role: RoleplayDepthPromptRole = .system) {
        self.prompt = prompt
        self.depth = max(0, depth)
        self.role = role
    }
}

public struct RoleplayGroupSettings: Codable, Hashable, Sendable {
    public var disabledCharacterIDs: [UUID] = []
    public var talkativenessOverrides: [UUID: Double] = [:]
    public var activationStrategy: RoleplayGroupActivationStrategy = .natural
    public var generationMode: RoleplayGroupGenerationMode = .swap
    public var allowSelfResponses = false
    public var hideMutedAvatars = false
    public var autoModeDelaySeconds = 5
    public var generationModeJoinPrefix = ""
    public var generationModeJoinSuffix = ""
    public var scenarioOverride = ""
    public var messageExamplesOverride = ""
    public var newGroupChatPrompt = "[Start a new group chat. Group members: {{group}}]"
    public var groupNudgePrompt = "[Write the next reply only as {{char}}.]"
    public var namesBehavior: RoleplayGroupNamesBehavior = .default
    public var seedGreetingsOnNewChat = true

    public init() {}

    mutating func normalize(members: [UUID]) {
        let valid = Set(members)
        disabledCharacterIDs = members.filter(Set(disabledCharacterIDs).contains)
        talkativenessOverrides = talkativenessOverrides.filter { valid.contains($0.key) }.mapValues { min(1, max(0, $0)) }
        autoModeDelaySeconds = min(999, max(1, autoModeDelaySeconds))
    }
}

public struct RoleplayGroup: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var avatarFileName: String?
    public var characterIDs: [UUID]
    public var settings: RoleplayGroupSettings
    public var isFavorite: Bool
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: UUID = UUID(), name: String, avatarFileName: String? = nil,
                characterIDs: [UUID] = [], settings: RoleplayGroupSettings = .init(),
                isFavorite: Bool = false, createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id
        self.name = name
        self.avatarFileName = avatarFileName
        self.characterIDs = characterIDs
        self.settings = settings
        self.isFavorite = isFavorite
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}
