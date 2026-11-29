// ============================================================================
// QuarantineAutoRecoverySupport.swift
// ============================================================================
// ETOS LLM Studio iOS App
//
// 协调空主库下的隔离数据库自动恢复提示、批量恢复遮罩及启动自动同步延迟触发。
// ============================================================================

import Combine
import ETOSCore
import Foundation
import SwiftUI

@MainActor
final class QuarantineAutoRecoveryCoordinator: ObservableObject {
    @Published var quarantineAutoRecoverySuggestion: QuarantinedDatabaseAutoRecoverySuggestion?
    @Published private(set) var isRestoringQuarantineSuggestion = false
    @Published var quarantineAutoRecoveryErrorMessage: String?
    @Published private(set) var hasCompletedInitialCheck = false

    private var deferredAutoSyncPending = false
    private var activeReadyCheckToken: UUID?

    var isBlockingPresentation: Bool {
        quarantineAutoRecoverySuggestion != nil
            || isRestoringQuarantineSuggestion
            || quarantineAutoRecoveryErrorMessage != nil
    }

    func resetForNonReadyPhase() {
        activeReadyCheckToken = nil
        hasCompletedInitialCheck = false
    }

    func handleReadyPhase(
        queuedNotices: [String],
        setLaunchRecoveryNotice: @escaping @MainActor (String) -> Void,
        performAutoSync: @escaping @MainActor () -> Void
    ) async {
        guard !Persistence.hasPendingLaunchRecoveryRequest() else { return }
        guard activeReadyCheckToken == nil else { return }
        let token = UUID()
        activeReadyCheckToken = token

        let (persistedNotice, suggestion) = await Task.detached(priority: .utility) {
            let notice = Persistence.consumeLaunchRecoveryNotice()
            let recoverySuggestion = Persistence.suggestedQuarantinedDatabaseRecovery()
            return (notice, recoverySuggestion)
        }.value

        guard activeReadyCheckToken == token else { return }

        var notices = queuedNotices
        if let persistedNotice, !persistedNotice.isEmpty, !notices.contains(persistedNotice) {
            notices.append(persistedNotice)
        }
        if !notices.isEmpty {
            setLaunchRecoveryNotice(notices.joined(separator: "\n"))
        }

        quarantineAutoRecoverySuggestion = suggestion
        hasCompletedInitialCheck = true

        if suggestion == nil {
            deferredAutoSyncPending = false
            performAutoSync()
        } else {
            // 存在待确认的历史数据恢复建议时暂缓自动同步，防止空库在用户决策前抢先同步。
            deferredAutoSyncPending = true
        }
    }

    func confirmRecovery(
        suggestion: QuarantinedDatabaseAutoRecoverySuggestion,
        reloadAfterRestore: @escaping @MainActor () -> Void,
        setLaunchRecoveryNotice: @escaping @MainActor (String) -> Void,
        performAutoSync: @escaping @MainActor () -> Void
    ) {
        guard !isRestoringQuarantineSuggestion else { return }
        let ids = suggestion.items.map(\.id)
        quarantineAutoRecoverySuggestion = nil
        isRestoringQuarantineSuggestion = true
        quarantineAutoRecoveryErrorMessage = nil

        Task { @MainActor in
            do {
                let message = try await Task.detached(priority: .userInitiated) {
                    try Persistence.restoreQuarantinedDatabases(ids: ids)
                }.value
                reloadAfterRestore()
                isRestoringQuarantineSuggestion = false
                if !message.isEmpty {
                    setLaunchRecoveryNotice(message)
                }
                consumeDeferredAutoSyncIfNeeded(performAutoSync)
            } catch {
                isRestoringQuarantineSuggestion = false
                quarantineAutoRecoveryErrorMessage = error.localizedDescription
                consumeDeferredAutoSyncIfNeeded(performAutoSync)
            }
        }
    }

    func dismissRecovery(
        suggestion: QuarantinedDatabaseAutoRecoverySuggestion,
        performAutoSync: @escaping @MainActor () -> Void
    ) {
        guard !isRestoringQuarantineSuggestion else { return }
        let ids = suggestion.items.map(\.id)
        quarantineAutoRecoverySuggestion = nil

        Task { @MainActor in
            await Task.detached(priority: .utility) {
                Persistence.dismissQuarantinedDatabaseAutoRecovery(ids: ids)
            }.value
            consumeDeferredAutoSyncIfNeeded(performAutoSync)
        }
    }

    private func consumeDeferredAutoSyncIfNeeded(_ performAutoSync: @MainActor () -> Void) {
        guard deferredAutoSyncPending else { return }
        deferredAutoSyncPending = false
        performAutoSync()
    }
}

struct QuarantineAutoRecoveryProgressOverlay: View {
    var body: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea()

            ProgressView(NSLocalizedString("正在恢复历史数据…", comment: ""))
                .multilineTextAlignment(.center)
                .padding()
        }
    }
}

struct QuarantineAutoRecoveryPresentationModifier: ViewModifier {
    @ObservedObject var coordinator: QuarantineAutoRecoveryCoordinator
    let isLaunchPhaseReady: Bool
    let isAppLocked: Bool
    @Binding var launchRecoveryNoticeMessage: String?
    let onReloadAfterRestore: @MainActor () -> Void
    let onPerformAutoSync: @MainActor () -> Void

    private var suggestionAlertBinding: Binding<Bool> {
        Binding(
            get: {
                isLaunchPhaseReady
                    && !isAppLocked
                    && coordinator.quarantineAutoRecoverySuggestion != nil
                    && !coordinator.isRestoringQuarantineSuggestion
                    && launchRecoveryNoticeMessage == nil
                    && coordinator.quarantineAutoRecoveryErrorMessage == nil
            },
            set: { isPresented in
                if !isPresented,
                   isLaunchPhaseReady,
                   !isAppLocked,
                   !coordinator.isRestoringQuarantineSuggestion,
                   launchRecoveryNoticeMessage == nil,
                   coordinator.quarantineAutoRecoveryErrorMessage == nil {
                    coordinator.quarantineAutoRecoverySuggestion = nil
                }
            }
        )
    }

    private var errorAlertBinding: Binding<Bool> {
        Binding(
            get: {
                !isAppLocked
                    && coordinator.quarantineAutoRecoveryErrorMessage != nil
                    && launchRecoveryNoticeMessage == nil
            },
            set: { isPresented in
                if !isPresented {
                    coordinator.quarantineAutoRecoveryErrorMessage = nil
                }
            }
        )
    }

    func body(content: Content) -> some View {
        content
            .disabled(coordinator.isRestoringQuarantineSuggestion)
            .overlay {
                if coordinator.isRestoringQuarantineSuggestion {
                    QuarantineAutoRecoveryProgressOverlay()
                        .zIndex(2_000)
                }
            }
            .alert(
                NSLocalizedString("发现可恢复的历史数据", comment: ""),
                isPresented: suggestionAlertBinding,
                presenting: coordinator.quarantineAutoRecoverySuggestion
            ) { suggestion in
                Button(NSLocalizedString("立即恢复", comment: "")) {
                    coordinator.confirmRecovery(
                        suggestion: suggestion,
                        reloadAfterRestore: onReloadAfterRestore,
                        setLaunchRecoveryNotice: { message in
                            launchRecoveryNoticeMessage = message
                        },
                        performAutoSync: onPerformAutoSync
                    )
                }
                Button(NSLocalizedString("暂不恢复", comment: ""), role: .cancel) {
                    coordinator.dismissRecovery(
                        suggestion: suggestion,
                        performAutoSync: onPerformAutoSync
                    )
                }
            } message: { suggestion in
                Text(suggestion.message)
            }
            .alert(
                NSLocalizedString("恢复失败", comment: ""),
                isPresented: errorAlertBinding
            ) {
                Button(NSLocalizedString("好的", comment: ""), role: .cancel) {
                    coordinator.quarantineAutoRecoveryErrorMessage = nil
                }
            } message: {
                Text(coordinator.quarantineAutoRecoveryErrorMessage ?? "")
            }
    }
}
