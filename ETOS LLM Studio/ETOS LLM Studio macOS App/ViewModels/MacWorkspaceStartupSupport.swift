// ============================================================================
// MacWorkspaceStartupSupport.swift
// ============================================================================
// 桌面端启动期数据库重试、启动备份恢复、隔离重建与恢复通知消费逻辑。
// ============================================================================

import ETOSCore
import Foundation

extension MacWorkspaceModel {
    func prepareStartupPersistence(retrying: Bool) async -> Phase? {
        let requiresUnlock = await Task.detached {
            DatabaseEncryptionManager.shared.requiresManualUnlock
        }.value
        if requiresUnlock {
            recoveryRequest = nil
            return .locked
        }
        let (requiresUnlockAfterBootstrap, recovery, unavailable) = await Task.detached(priority: .userInitiated) {
            if retrying {
                _ = Persistence.retryPendingLaunchDatabaseCheck()
            } else {
                Persistence.bootstrapGRDBStoreOnLaunch()
            }
            return (
                DatabaseEncryptionManager.shared.requiresManualUnlock,
                Persistence.currentLaunchRecoveryRequest(),
                Persistence.currentLaunchUnavailableIssue()
            )
        }.value
        if requiresUnlockAfterBootstrap {
            recoveryRequest = nil
            return .locked
        }
        if let recovery {
            recoveryRequest = recovery
            return .recovery
        }
        if let unavailable {
            recoveryRequest = nil
            return .unavailable(unavailable)
        }
        recoveryRequest = nil
        return nil
    }

    func retryDatabaseStartup() async {
        guard !isStarting, !isPerformingStartupRecovery, phase != .ready else { return }
        errorMessage = nil
        await performStart(retryingDatabaseCheck: true)
    }

    func restoreStartupBackup() async {
        guard !isStarting, !isPerformingStartupRecovery, phase != .ready else { return }
        isPerformingStartupRecovery = true
        errorMessage = nil
        do {
            let message = try await Task.detached(priority: .userInitiated) {
                try Persistence.restorePendingLaunchBackupRequest()
            }.value
            if !message.isEmpty, !queuedLaunchRecoveryNotices.contains(message) {
                queuedLaunchRecoveryNotices.append(message)
            }
            isPerformingStartupRecovery = false
            await performStart(retryingDatabaseCheck: true)
        } catch {
            isPerformingStartupRecovery = false
            errorMessage = error.localizedDescription
        }
    }

    func quarantineAndRebuildDatabases() async {
        guard !isStarting, !isPerformingStartupRecovery, phase != .ready else { return }
        isPerformingStartupRecovery = true
        errorMessage = nil
        do {
            let message = try await Task.detached(priority: .userInitiated) {
                try Persistence.quarantineAndRebuildPendingLaunchDatabases()
            }.value
            if !message.isEmpty, !queuedLaunchRecoveryNotices.contains(message) {
                queuedLaunchRecoveryNotices.append(message)
            }
            isPerformingStartupRecovery = false
            await performStart(retryingDatabaseCheck: true)
        } catch {
            isPerformingStartupRecovery = false
            errorMessage = error.localizedDescription
        }
    }

    func consumeLaunchNoticeIfNeeded() async {
        let persistedNotice = await Task.detached(priority: .utility) {
            Persistence.consumeLaunchRecoveryNotice()
        }.value
        var notices = queuedLaunchRecoveryNotices
        queuedLaunchRecoveryNotices.removeAll()
        if let persistedNotice, !persistedNotice.isEmpty, !notices.contains(persistedNotice) {
            notices.append(persistedNotice)
        }
        if !notices.isEmpty {
            launchNoticeMessage = notices.joined(separator: "\n")
        }
    }
}
