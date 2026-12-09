// ============================================================================
// SyncModels.swift
// ============================================================================
// 跨端同步数据结构与工具方法
// - 定义同步选项、数据载荷及冲突处理辅助方法
// - 提供通用的去重判断，方便 iOS 与 watchOS 复用
// ============================================================================

import Foundation

// MARK: - 同步选项

/// 同步项选择集合，允许组合多个类别
public struct SyncOptions: OptionSet, Codable, Sendable {
    public let rawValue: Int
    
    public init(rawValue: Int) {
        self.rawValue = rawValue
    }
    
    public static let providers = SyncOptions(rawValue: 1 << 0)
    public static let sessions = SyncOptions(rawValue: 1 << 1)
    public static let backgrounds = SyncOptions(rawValue: 1 << 2)
    public static let memories = SyncOptions(rawValue: 1 << 3)
    public static let mcpServers = SyncOptions(rawValue: 1 << 4)
    public static let audioFiles = SyncOptions(rawValue: 1 << 5)  // 音频文件同步选项
    public static let imageFiles = SyncOptions(rawValue: 1 << 6)  // 图片文件同步选项
    public static let shortcutTools = SyncOptions(rawValue: 1 << 7) // 快捷指令工具同步选项
    public static let worldbooks = SyncOptions(rawValue: 1 << 8) // 世界书同步选项
    public static let feedbackTickets = SyncOptions(rawValue: 1 << 9) // 反馈工单同步选项
    public static let appStorage = SyncOptions(rawValue: 1 << 10) // AppStorage（软件设置）同步选项
    public static let dailyPulse = SyncOptions(rawValue: 1 << 11) // 每日脉冲同步选项
    public static let fontFiles = SyncOptions(rawValue: 1 << 12) // 字体文件与字体路由同步选项
    public static let skills = SyncOptions(rawValue: 1 << 13) // Agent Skills 同步选项
    public static let usageStats = SyncOptions(rawValue: 1 << 14) // 用量统计同步选项
    /// 新版自动漫游使用的完整同步范围；用户只控制通道开关，不再维护细项掩码。
    public static let fullSync: SyncOptions = [
        .providers,
        .sessions,
        .backgrounds,
        .memories,
        .mcpServers,
        .audioFiles,
        .imageFiles,
        .skills,
        .shortcutTools,
        .worldbooks,
        .feedbackTickets,
        .dailyPulse,
        .usageStats,
        .fontFiles,
        .appStorage
    ]
    @available(*, deprecated, message: "请改用 appStorage 选项。")
    public static let globalSystemPrompt = appStorage
    
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        rawValue = try container.decode(Int.self)
    }
    
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

// MARK: - 数据载荷

/// 单条会话的完整导出结构，包含元数据及消息记录
public struct SyncedSession: Codable, Sendable {
    public var session: ChatSession
    public var messages: [ChatMessage]
    
    public init(session: ChatSession, messages: [ChatMessage]) {
        self.session = session
        self.messages = messages
    }
}

/// 背景图片同步载荷
public struct SyncedBackground: Codable, Sendable {
    public var filename: String
    public var data: Data
    public var checksum: String
    public var cropRecord: BackgroundImageCropRecord?
    
    public init(filename: String, data: Data, cropRecord: BackgroundImageCropRecord? = nil) {
        self.filename = filename
        self.data = data
        self.checksum = data.sha256Hex
        self.cropRecord = cropRecord
    }
}

/// 音频文件同步载荷
public struct SyncedAudio: Codable, Sendable {
    public var filename: String
    public var data: Data
    public var checksum: String
    
    public init(filename: String, data: Data) {
        self.filename = filename
        self.data = data
        self.checksum = data.sha256Hex
    }
}

/// 图片文件同步载荷
public struct SyncedImage: Codable, Sendable {
    public var filename: String
    public var data: Data
    public var checksum: String

    public init(filename: String, data: Data) {
        self.filename = filename
        self.data = data
        self.checksum = data.sha256Hex
    }
}

/// Agent Skill 单文件同步载荷
public struct SyncedSkillFile: Codable, Hashable, Sendable {
    public var relativePath: String
    public var content: String
    public var data: Data?

    public init(relativePath: String, content: String) {
        self.relativePath = relativePath
        self.content = content
        self.data = nil
    }

    public init(relativePath: String, data: Data) {
        self.relativePath = relativePath
        if let text = String(data: data, encoding: .utf8) {
            self.content = text
            self.data = nil
        } else {
            self.content = ""
            self.data = data
        }
    }

    public var fileData: Data {
        data ?? Data(content.utf8)
    }

    enum CodingKeys: String, CodingKey {
        case relativePath
        case content
        case data
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        relativePath = try container.decode(String.self, forKey: .relativePath)
        content = try container.decodeIfPresent(String.self, forKey: .content) ?? ""
        data = try container.decodeIfPresent(Data.self, forKey: .data)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(relativePath, forKey: .relativePath)
        try container.encode(content, forKey: .content)
        try container.encodeIfPresent(data, forKey: .data)
    }
}

/// Agent Skill 同步载荷
public struct SyncedSkillBundle: Codable, Hashable, Sendable {
    public var name: String
    public var files: [SyncedSkillFile]
    public var checksum: String

    enum CodingKeys: String, CodingKey {
        case name
        case files
        case checksum
    }

    public init(name: String, files: [SyncedSkillFile]) {
        self.name = name
        self.files = files
        self.checksum = Self.computeChecksum(files: files)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        files = try container.decodeIfPresent([SyncedSkillFile].self, forKey: .files) ?? []
        checksum = try container.decodeIfPresent(String.self, forKey: .checksum) ?? Self.computeChecksum(files: files)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(files, forKey: .files)
        try container.encode(checksum, forKey: .checksum)
    }

    private static func computeChecksum(files: [SyncedSkillFile]) -> String {
        let normalized = files.sorted { lhs, rhs in
            lhs.relativePath.localizedCaseInsensitiveCompare(rhs.relativePath) == .orderedAscending
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = (try? encoder.encode(normalized)) ?? Data()
        return data.sha256Hex
    }
}

/// 字体文件同步载荷
public struct SyncedFontFile: Codable, Sendable {
    public var assetID: UUID
    public var displayName: String
    public var postScriptName: String
    public var filename: String
    public var data: Data
    public var checksum: String
    public var isEnabled: Bool

    enum CodingKeys: String, CodingKey {
        case assetID, displayName, postScriptName, filename, data, checksum, isEnabled
    }

    public init(
        assetID: UUID = UUID(),
        displayName: String,
        postScriptName: String,
        filename: String,
        data: Data,
        isEnabled: Bool = true
    ) {
        self.assetID = assetID
        self.displayName = displayName
        self.postScriptName = postScriptName
        self.filename = filename
        self.data = data
        self.checksum = data.sha256Hex
        self.isEnabled = isEnabled
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        assetID = try container.decode(UUID.self, forKey: .assetID)
        displayName = try container.decode(String.self, forKey: .displayName)
        postScriptName = try container.decode(String.self, forKey: .postScriptName)
        filename = try container.decode(String.self, forKey: .filename)
        data = try container.decode(Data.self, forKey: .data)
        checksum = try container.decodeIfPresent(String.self, forKey: .checksum) ?? data.sha256Hex
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(assetID, forKey: .assetID)
        try container.encode(displayName, forKey: .displayName)
        try container.encode(postScriptName, forKey: .postScriptName)
        try container.encode(filename, forKey: .filename)
        try container.encode(data, forKey: .data)
        try container.encode(checksum, forKey: .checksum)
        try container.encode(isEnabled, forKey: .isEnabled)
    }
}

/// 同步包，依据选项包含不同的数据集合
public struct SyncPackage: Codable, Sendable {
    public var options: SyncOptions
    public var sourcePlatform: String?
    public var providers: [Provider]
    public var sessionTags: [SessionTag]
    public var sessions: [SyncedSession]
    public var backgrounds: [SyncedBackground]
    public var memories: [MemoryItem]
    public var conversationUserProfile: ConversationUserProfile?
    public var mcpServers: [MCPServerConfiguration]
    public var audioFiles: [SyncedAudio]
    public var imageFiles: [SyncedImage]
    public var skills: [SyncedSkillBundle]
    public var shortcutTools: [ShortcutToolDefinition]
    public var worldbooks: [Worldbook]
    public var feedbackTickets: [FeedbackTicket]
    public var dailyPulseRuns: [DailyPulseRun]
    public var dailyPulseFeedbackHistory: [DailyPulseFeedbackEvent]
    public var dailyPulsePendingCuration: DailyPulseCurationNote?
    public var dailyPulseExternalSignals: [DailyPulseExternalSignal]
    public var dailyPulseTasks: [DailyPulseTask]
    public var usageStatsDayBundles: [UsageStatsDayBundle]
    public var fontFiles: [SyncedFontFile]
    public var fontRouteConfigurationData: Data?
    /// 完整 AppStorage 快照（二进制 Plist），用于同步软件设置
    public var appStorageSnapshot: Data?
    /// 兼容旧版本：仅携带 systemPrompt 时回退使用
    public var globalSystemPrompt: String?
    
    enum CodingKeys: String, CodingKey {
        case options, sourcePlatform, providers, sessionTags, sessions, backgrounds, memories, conversationUserProfile, mcpServers, audioFiles, imageFiles, skills, shortcutTools, worldbooks, feedbackTickets, dailyPulseRuns, dailyPulseFeedbackHistory, dailyPulsePendingCuration, dailyPulseExternalSignals, dailyPulseTasks, usageStatsDayBundles, fontFiles, fontRouteConfigurationData, appStorageSnapshot, globalSystemPrompt
    }
    
    public init(
        options: SyncOptions,
        sourcePlatform: String? = nil,
        providers: [Provider] = [],
        sessionTags: [SessionTag] = [],
        sessions: [SyncedSession] = [],
        backgrounds: [SyncedBackground] = [],
        memories: [MemoryItem] = [],
        conversationUserProfile: ConversationUserProfile? = nil,
        mcpServers: [MCPServerConfiguration] = [],
        audioFiles: [SyncedAudio] = [],
        imageFiles: [SyncedImage] = [],
        skills: [SyncedSkillBundle] = [],
        shortcutTools: [ShortcutToolDefinition] = [],
        worldbooks: [Worldbook] = [],
        feedbackTickets: [FeedbackTicket] = [],
        dailyPulseRuns: [DailyPulseRun] = [],
        dailyPulseFeedbackHistory: [DailyPulseFeedbackEvent] = [],
        dailyPulsePendingCuration: DailyPulseCurationNote? = nil,
        dailyPulseExternalSignals: [DailyPulseExternalSignal] = [],
        dailyPulseTasks: [DailyPulseTask] = [],
        usageStatsDayBundles: [UsageStatsDayBundle] = [],
        fontFiles: [SyncedFontFile] = [],
        fontRouteConfigurationData: Data? = nil,
        appStorageSnapshot: Data? = nil,
        globalSystemPrompt: String? = nil
    ) {
        self.options = options
        self.sourcePlatform = sourcePlatform
        self.providers = providers
        self.sessionTags = sessionTags
        self.sessions = sessions
        self.backgrounds = backgrounds
        self.memories = memories
        self.conversationUserProfile = conversationUserProfile
        self.mcpServers = mcpServers
        self.audioFiles = audioFiles
        self.imageFiles = imageFiles
        self.skills = skills
        self.shortcutTools = shortcutTools
        self.worldbooks = worldbooks
        self.feedbackTickets = feedbackTickets
        self.dailyPulseRuns = dailyPulseRuns
        self.dailyPulseFeedbackHistory = dailyPulseFeedbackHistory
        self.dailyPulsePendingCuration = dailyPulsePendingCuration
        self.dailyPulseExternalSignals = dailyPulseExternalSignals
        self.dailyPulseTasks = dailyPulseTasks
        self.usageStatsDayBundles = usageStatsDayBundles
        self.fontFiles = fontFiles
        self.fontRouteConfigurationData = fontRouteConfigurationData
        self.appStorageSnapshot = appStorageSnapshot
        self.globalSystemPrompt = globalSystemPrompt
    }
    
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        options = try container.decode(SyncOptions.self, forKey: .options)
        sourcePlatform = try container.decodeIfPresent(String.self, forKey: .sourcePlatform)
        providers = try container.decodeIfPresent([Provider].self, forKey: .providers) ?? []
        sessionTags = try container.decodeIfPresent([SessionTag].self, forKey: .sessionTags) ?? []
        sessions = try container.decodeIfPresent([SyncedSession].self, forKey: .sessions) ?? []
        backgrounds = try container.decodeIfPresent([SyncedBackground].self, forKey: .backgrounds) ?? []
        memories = try container.decodeIfPresent([MemoryItem].self, forKey: .memories) ?? []
        conversationUserProfile = try container.decodeIfPresent(ConversationUserProfile.self, forKey: .conversationUserProfile)
        mcpServers = try container.decodeIfPresent([MCPServerConfiguration].self, forKey: .mcpServers) ?? []
        audioFiles = try container.decodeIfPresent([SyncedAudio].self, forKey: .audioFiles) ?? []
        imageFiles = try container.decodeIfPresent([SyncedImage].self, forKey: .imageFiles) ?? []
        skills = try container.decodeIfPresent([SyncedSkillBundle].self, forKey: .skills) ?? []
        shortcutTools = try container.decodeIfPresent([ShortcutToolDefinition].self, forKey: .shortcutTools) ?? []
        worldbooks = try container.decodeIfPresent([Worldbook].self, forKey: .worldbooks) ?? []
        feedbackTickets = try container.decodeIfPresent([FeedbackTicket].self, forKey: .feedbackTickets) ?? []
        dailyPulseRuns = try container.decodeIfPresent([DailyPulseRun].self, forKey: .dailyPulseRuns) ?? []
        dailyPulseFeedbackHistory = try container.decodeIfPresent([DailyPulseFeedbackEvent].self, forKey: .dailyPulseFeedbackHistory) ?? []
        dailyPulsePendingCuration = try container.decodeIfPresent(DailyPulseCurationNote.self, forKey: .dailyPulsePendingCuration)
        dailyPulseExternalSignals = try container.decodeIfPresent([DailyPulseExternalSignal].self, forKey: .dailyPulseExternalSignals) ?? []
        dailyPulseTasks = try container.decodeIfPresent([DailyPulseTask].self, forKey: .dailyPulseTasks) ?? []
        usageStatsDayBundles = try container.decodeIfPresent([UsageStatsDayBundle].self, forKey: .usageStatsDayBundles) ?? []
        fontFiles = try container.decodeIfPresent([SyncedFontFile].self, forKey: .fontFiles) ?? []
        fontRouteConfigurationData = try container.decodeIfPresent(Data.self, forKey: .fontRouteConfigurationData)
        appStorageSnapshot = try container.decodeIfPresent(Data.self, forKey: .appStorageSnapshot)
        globalSystemPrompt = try container.decodeIfPresent(String.self, forKey: .globalSystemPrompt)
    }
}

// MARK: - 差异同步模型（V2）

/// 差异同步记录类型。
public enum SyncRecordType: String, Codable, CaseIterable, Sendable {
    case provider
    case sessionTag
    case session
    case background
    case memory
    case mcpServer
    case audioFile
    case imageFile
    case skill
    case shortcutTool
    case worldbook
    case feedbackTicket
    case dailyPulseRun
    case usageStatsDay
    case fontFile
    case fontRouteConfiguration
    case appStorage
}

/// 清单中的单条记录描述。
public struct SyncRecordDescriptor: Codable, Hashable, Sendable {
    public var type: SyncRecordType
    public var recordID: String
    public var checksum: String
    public var updatedAt: Date

    public init(
        type: SyncRecordType,
        recordID: String,
        checksum: String,
        updatedAt: Date
    ) {
        self.type = type
        self.recordID = recordID
        self.checksum = checksum
        self.updatedAt = updatedAt
    }
}

/// 同步清单（用于双方差异对比）。
public struct SyncManifest: Codable, Sendable {
    public var schemaVersion: Int
    public var generatedAt: Date
    public var optionsRawValue: Int
    public var records: [SyncRecordDescriptor]

    public init(
        schemaVersion: Int = 2,
        generatedAt: Date = Date(),
        options: SyncOptions,
        records: [SyncRecordDescriptor]
    ) {
        self.schemaVersion = schemaVersion
        self.generatedAt = generatedAt
        self.optionsRawValue = options.rawValue
        self.records = records
    }

    public var options: SyncOptions {
        SyncOptions(rawValue: optionsRawValue)
    }
}

/// 差异删除记录（墓碑）。
public struct SyncDeleteRecord: Codable, Hashable, Sendable {
    public var type: SyncRecordType
    public var recordID: String
    public var deletedAt: Date

    public init(type: SyncRecordType, recordID: String, deletedAt: Date) {
        self.type = type
        self.recordID = recordID
        self.deletedAt = deletedAt
    }
}

/// 差异数据包，仅承载需要 upsert/delete 的变更。
public struct SyncDeltaPackage: Codable, Sendable {
    public var schemaVersion: Int
    public var generatedAt: Date
    public var sourceDeviceID: String?
    public var optionsRawValue: Int
    public var package: SyncPackage
    public var deletions: [SyncDeleteRecord]

    public init(
        schemaVersion: Int = 2,
        generatedAt: Date = Date(),
        sourceDeviceID: String? = nil,
        options: SyncOptions,
        package: SyncPackage,
        deletions: [SyncDeleteRecord] = []
    ) {
        self.schemaVersion = schemaVersion
        self.generatedAt = generatedAt
        self.sourceDeviceID = sourceDeviceID
        self.optionsRawValue = options.rawValue
        self.package = package
        self.deletions = deletions
    }

    public var options: SyncOptions {
        SyncOptions(rawValue: optionsRawValue)
    }
}

/// V2 导出信封，统一承载 manifest 与 delta。
public struct SyncEnvelopeV2: Codable {
    public var schemaVersion: Int
    public var exportedAt: Date
    public var manifest: SyncManifest
    public var delta: SyncDeltaPackage

    public init(
        schemaVersion: Int = 2,
        exportedAt: Date = Date(),
        manifest: SyncManifest,
        delta: SyncDeltaPackage
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.manifest = manifest
        self.delta = delta
    }
}

/// 同步合并摘要，便于 UI 呈现结果
public struct SyncMergeSummary: Equatable, Sendable {
    public var importedProviders: Int
    public var skippedProviders: Int
    public var importedSessions: Int
    public var skippedSessions: Int
    public var importedBackgrounds: Int
    public var skippedBackgrounds: Int
    public var importedMemories: Int
    public var skippedMemories: Int
    public var importedMCPServers: Int
    public var skippedMCPServers: Int
    public var importedAudioFiles: Int
    public var skippedAudioFiles: Int
    public var importedImageFiles: Int
    public var skippedImageFiles: Int
    public var importedSkills: Int
    public var skippedSkills: Int
    public var importedShortcutTools: Int
    public var skippedShortcutTools: Int
    public var importedWorldbooks: Int
    public var skippedWorldbooks: Int
    public var importedFeedbackTickets: Int
    public var skippedFeedbackTickets: Int
    public var importedDailyPulseRuns: Int
    public var skippedDailyPulseRuns: Int
    public var importedUsageEvents: Int
    public var skippedUsageEvents: Int
    public var importedFontFiles: Int
    public var skippedFontFiles: Int
    public var importedFontRouteConfigurations: Int
    public var skippedFontRouteConfigurations: Int
    public var importedAppStorageValues: Int
    public var skippedAppStorageValues: Int

    public init(
        importedProviders: Int = 0,
        skippedProviders: Int = 0,
        importedSessions: Int = 0,
        skippedSessions: Int = 0,
        importedBackgrounds: Int = 0,
        skippedBackgrounds: Int = 0,
        importedMemories: Int = 0,
        skippedMemories: Int = 0,
        importedMCPServers: Int = 0,
        skippedMCPServers: Int = 0,
        importedAudioFiles: Int = 0,
        skippedAudioFiles: Int = 0,
        importedImageFiles: Int = 0,
        skippedImageFiles: Int = 0,
        importedSkills: Int = 0,
        skippedSkills: Int = 0,
        importedShortcutTools: Int = 0,
        skippedShortcutTools: Int = 0,
        importedWorldbooks: Int = 0,
        skippedWorldbooks: Int = 0,
        importedFeedbackTickets: Int = 0,
        skippedFeedbackTickets: Int = 0,
        importedDailyPulseRuns: Int = 0,
        skippedDailyPulseRuns: Int = 0,
        importedUsageEvents: Int = 0,
        skippedUsageEvents: Int = 0,
        importedFontFiles: Int = 0,
        skippedFontFiles: Int = 0,
        importedFontRouteConfigurations: Int = 0,
        skippedFontRouteConfigurations: Int = 0,
        importedAppStorageValues: Int = 0,
        skippedAppStorageValues: Int = 0
    ) {
        self.importedProviders = importedProviders
        self.skippedProviders = skippedProviders
        self.importedSessions = importedSessions
        self.skippedSessions = skippedSessions
        self.importedBackgrounds = importedBackgrounds
        self.skippedBackgrounds = skippedBackgrounds
        self.importedMemories = importedMemories
        self.skippedMemories = skippedMemories
        self.importedMCPServers = importedMCPServers
        self.skippedMCPServers = skippedMCPServers
        self.importedAudioFiles = importedAudioFiles
        self.skippedAudioFiles = skippedAudioFiles
        self.importedImageFiles = importedImageFiles
        self.skippedImageFiles = skippedImageFiles
        self.importedSkills = importedSkills
        self.skippedSkills = skippedSkills
        self.importedShortcutTools = importedShortcutTools
        self.skippedShortcutTools = skippedShortcutTools
        self.importedWorldbooks = importedWorldbooks
        self.skippedWorldbooks = skippedWorldbooks
        self.importedFeedbackTickets = importedFeedbackTickets
        self.skippedFeedbackTickets = skippedFeedbackTickets
        self.importedDailyPulseRuns = importedDailyPulseRuns
        self.skippedDailyPulseRuns = skippedDailyPulseRuns
        self.importedUsageEvents = importedUsageEvents
        self.skippedUsageEvents = skippedUsageEvents
        self.importedFontFiles = importedFontFiles
        self.skippedFontFiles = skippedFontFiles
        self.importedFontRouteConfigurations = importedFontRouteConfigurations
        self.skippedFontRouteConfigurations = skippedFontRouteConfigurations
        self.importedAppStorageValues = importedAppStorageValues
        self.skippedAppStorageValues = skippedAppStorageValues
    }
    
    public static let empty = SyncMergeSummary(
        importedProviders: 0,
        skippedProviders: 0,
        importedSessions: 0,
        skippedSessions: 0,
        importedBackgrounds: 0,
        skippedBackgrounds: 0,
        importedMemories: 0,
        skippedMemories: 0,
        importedMCPServers: 0,
        skippedMCPServers: 0,
        importedAudioFiles: 0,
        skippedAudioFiles: 0,
        importedImageFiles: 0,
        skippedImageFiles: 0,
        importedSkills: 0,
        skippedSkills: 0,
        importedShortcutTools: 0,
        skippedShortcutTools: 0,
        importedWorldbooks: 0,
        skippedWorldbooks: 0,
        importedFeedbackTickets: 0,
        skippedFeedbackTickets: 0,
        importedDailyPulseRuns: 0,
        skippedDailyPulseRuns: 0,
        importedUsageEvents: 0,
        skippedUsageEvents: 0,
        importedFontFiles: 0,
        skippedFontFiles: 0,
        importedFontRouteConfigurations: 0,
        skippedFontRouteConfigurations: 0,
        importedAppStorageValues: 0,
        skippedAppStorageValues: 0
    )

    @available(*, deprecated, message: "请改用 importedAppStorageValues。")
    public var importedGlobalSystemPrompt: Int {
        get { importedAppStorageValues }
        set { importedAppStorageValues = newValue }
    }

    @available(*, deprecated, message: "请改用 skippedAppStorageValues。")
    public var skippedGlobalSystemPrompt: Int {
        get { skippedAppStorageValues }
        set { skippedAppStorageValues = newValue }
    }
}

// MARK: - 通知定义

public extension Notification.Name {
    /// 本机支持云漫游的数据发生变化，供 CloudSyncManager 防抖上传。
    static let cloudSyncLocalDataDidChange = Notification.Name("com.ETOS.cloudSync.localData.didChange")
    /// 背景图片发生变化时广播，便于各端刷新列表
    static let syncBackgroundsUpdated = Notification.Name("com.ETOS.sync.backgrounds.updated")
    /// 字体资产或字体路由发生变化时广播，便于各端刷新字体设置与预览
    static let syncFontsUpdated = Notification.Name("com.ETOS.sync.fonts.updated")
    /// 每日脉冲发生变化时广播，便于当前设备刷新卡片列表
    static let syncDailyPulseUpdated = Notification.Name("com.ETOS.sync.dailyPulse.updated")
    /// 用量统计发生变化时广播，便于当前设备刷新统计页面
    static let syncUsageStatsUpdated = Notification.Name("com.ETOS.sync.usageStats.updated")
}
