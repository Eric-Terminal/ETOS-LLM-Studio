// ============================================================================
// SQLiteStoreMigrationBootstrap.swift
// ============================================================================
// 启动阶段触发各 JSON 存储向 SQLite 的迁移。
// ============================================================================

import Foundation
import Combine
import os.log

public enum SQLiteStoreMigrationBootstrap {
    private static let logger = Logger(subsystem: "com.ETOS.LLM.Studio", category: "SQLiteMigration")

    public static func migrateJSONStoresIfNeeded() {
        Persistence.bootstrapGRDBStoreOnLaunch()
        guard !DatabaseEncryptionManager.shared.requiresManualUnlock,
              !Persistence.hasPendingLaunchRecoveryRequest(),
              Persistence.currentLaunchUnavailableIssue() == nil else { return }

        _ = WorldbookStore.shared.loadWorldbooks()
        _ = ShortcutToolStore.loadTools()
        _ = FeedbackStore.loadTickets()
        _ = ConfigLoader.loadProviders()
        _ = MCPServerStore.loadServers()
        _ = MemoryRawStore().loadMemories()
        _ = ConversationMemoryManager.loadUserProfile()

        logger.info("已触发启动期 JSON→SQLite 迁移检查。")
    }
}

@MainActor
public final class AppLaunchStateMachine: ObservableObject {
    public enum Phase: Equatable, Sendable {
        case idle
        case waitingForDatabaseUnlock
        case waitingForDatabaseRecovery(Persistence.LaunchRecoveryRequest)
        case persistenceUnavailable(Persistence.LaunchUnavailableIssue)
        case preparingPersistence
        case warmingServices
        case ready
    }

    @Published public private(set) var phase: Phase = .idle
    private var bootstrapTask: Task<Void, Never>?
    private let logger = Logger(subsystem: "com.ETOS.LLM.Studio", category: "LaunchState")

    public init() {}

    deinit {
        bootstrapTask?.cancel()
    }

    public func startIfNeeded() {
        start(retrying: false)
    }

    public func retryPersistenceStartup() {
        guard bootstrapTask == nil else { return }
        phase = .idle
        start(retrying: true)
    }

    private func start(retrying: Bool) {
        guard phase == .idle else { return }
        guard bootstrapTask == nil else { return }
        guard !DatabaseEncryptionManager.shared.requiresManualUnlock else {
            phase = .waitingForDatabaseUnlock
            logger.info("启动状态机等待数据库主密码。")
            return
        }
        phase = .preparingPersistence

        bootstrapTask = Task { [weak self] in
            defer { self?.bootstrapTask = nil }
            let persistenceSignpost = TelemetrySignpost.begin(.databaseBootstrap)
            await Task.detached(priority: .userInitiated) {
                if retrying {
                    _ = Persistence.retryPendingLaunchDatabaseCheck()
                } else {
                    Persistence.bootstrapGRDBStoreOnLaunch()
                }
            }.value
            TelemetrySignpost.end(persistenceSignpost)

            guard !Task.isCancelled else { return }
            if let blocked = Self.blockedPhase {
                self?.phase = blocked
                return
            }
            self?.phase = .warmingServices

            let warmupSignpost = TelemetrySignpost.begin(.serviceWarmup)
            if retrying {
                await AppConfigStore.shared.reloadFromPersistentStoreAndWait()
            }
            let providerSnapshot = await Task.detached(priority: .userInitiated) {
                let chatService = ChatService.shared
                await chatService.waitForInitialPersistenceStateIfNeeded()
                return retrying ? chatService.loadProviderConfiguration() : nil
            }.value
            TelemetrySignpost.end(warmupSignpost)

            guard !Task.isCancelled else { return }
            if let blocked = Self.blockedPhase {
                self?.phase = blocked
                return
            }
            if let providerSnapshot {
                // 启动时应用已保存的选择，避免配置重载的通知与后台任务同时改写服务。
                ChatService.shared.reloadProviders(from: providerSnapshot, persistSelection: false)
            }
            self?.phase = .ready
            self?.logger.info("启动状态机已完成持久化与服务预热。")
            Task.detached(priority: .utility) { _ = Persistence.scheduleLaunchBackupPointAfterStartupIfEnabled() }
        }
    }

    private static var blockedPhase: Phase? {
        if DatabaseEncryptionManager.shared.requiresManualUnlock { return .waitingForDatabaseUnlock }
        if let request = Persistence.currentLaunchRecoveryRequest() { return .waitingForDatabaseRecovery(request) }
        if let issue = Persistence.currentLaunchUnavailableIssue() { return .persistenceUnavailable(issue) }
        return nil
    }

    public func continueAfterDatabaseUnlock() {
        guard phase == .waitingForDatabaseUnlock else { return }
        phase = .idle
        start(retrying: true)
    }
}
