import Foundation

extension SyncDeltaEngine {
    /// CloudKit 为每条记录生成一个包。每类数据只遍历一次，设置快照也只解码一次。
    static func recordPackages(from full: SyncPackage, keys: Set<String>) -> [String: SyncPackage] {
        guard !keys.isEmpty else { return [:] }
        var packages: [String: SyncPackage] = [:]
        func add(_ type: SyncRecordType, _ id: String, _ make: @autoclosure () -> SyncPackage) {
            let key = SyncRecordDescriptor.key(type: type, recordID: id)
            guard keys.contains(key) else { return }
            var package = make()
            package.sourcePlatform = full.sourcePlatform
            packages[key] = package
        }

        for value in full.providers { add(.provider, value.id.uuidString, SyncPackage(options: .providers, providers: [value])) }
        for value in full.sessions { add(.session, value.session.id.uuidString, SyncPackage(options: .sessions, sessions: [value])) }
        for value in full.sessionTags { add(.sessionTag, value.id.uuidString, SyncPackage(options: .sessions, sessionTags: [value])) }
        for value in full.backgrounds { add(.background, value.filename, SyncPackage(options: .backgrounds, backgrounds: [value])) }
        for value in full.memories { add(.memory, value.id.uuidString, SyncPackage(options: .memories, memories: [value])) }
        if let profile = full.conversationUserProfile {
            add(.memory, SyncEngine.conversationUserProfileRecordID, SyncPackage(options: .memories, conversationUserProfile: profile))
        }
        for value in full.mcpServers { add(.mcpServer, value.id.uuidString, SyncPackage(options: .mcpServers, mcpServers: [value])) }
        for value in full.audioFiles { add(.audioFile, value.filename, SyncPackage(options: .audioFiles, audioFiles: [value])) }
        for value in full.imageFiles { add(.imageFile, value.filename, SyncPackage(options: .imageFiles, imageFiles: [value])) }
        for value in full.skills { add(.skill, value.name, SyncPackage(options: .skills, skills: [value])) }
        for value in full.shortcutTools { add(.shortcutTool, value.id.uuidString, SyncPackage(options: .shortcutTools, shortcutTools: [value])) }
        for value in full.worldbooks { add(.worldbook, value.id.uuidString, SyncPackage(options: .worldbooks, worldbooks: [value])) }
        for value in full.feedbackTickets { add(.feedbackTicket, value.id, SyncPackage(options: .feedbackTickets, feedbackTickets: [value])) }
        for value in full.usageStatsDayBundles { add(.usageStatsDay, value.dayKey, SyncPackage(options: .usageStats, usageStatsDayBundles: [value])) }
        for value in full.fontFiles { add(.fontFile, value.assetID.uuidString, SyncPackage(options: .fontFiles, fontFiles: [value])) }
        if let routes = full.fontRouteConfigurationData {
            add(.fontRouteConfiguration, "global.font.route", SyncPackage(options: .fontFiles, fontRouteConfigurationData: routes))
        }
        if !full.dailyPulseRuns.isEmpty || !full.dailyPulseFeedbackHistory.isEmpty || full.dailyPulsePendingCuration != nil
            || !full.dailyPulseExternalSignals.isEmpty || !full.dailyPulseTasks.isEmpty {
            add(.dailyPulseRun, dailyPulseBundleRecordID, SyncPackage(options: .dailyPulse, dailyPulseRuns: full.dailyPulseRuns,
                dailyPulseFeedbackHistory: full.dailyPulseFeedbackHistory, dailyPulsePendingCuration: full.dailyPulsePendingCuration,
                dailyPulseExternalSignals: full.dailyPulseExternalSignals, dailyPulseTasks: full.dailyPulseTasks))
        }

        if keys.contains(where: { descriptorFromKey($0)?.type == .appStorage }),
           let data = full.appStorageSnapshot, let values = SyncEngine.decodeAppStorageSnapshot(data) {
            for (key, value) in values {
                add(.appStorage, key, SyncPackage(options: .appStorage,
                    appStorageSnapshot: SyncEngine.encodeAppStorageSnapshot([key: value]),
                    globalSystemPrompt: key == AppConfigKey.systemPrompt.rawValue ? full.globalSystemPrompt : nil))
            }
        }
        return packages
    }
}
