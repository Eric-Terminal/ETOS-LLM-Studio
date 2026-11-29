// ============================================================================
// WatchDatabaseStartupOverlayView.swift
// ============================================================================
// ETOS LLM Studio Watch App
//
// 表端启动阶段数据库暂不可用重试与损坏恢复确认遮罩，适配小屏幕单列滚动布局。
// ============================================================================

import SwiftUI
import ETOSCore

struct WatchDatabaseStartupOverlayView: View {
    enum Mode: Equatable {
        case unavailable(Persistence.LaunchUnavailableIssue)
        case recovery(Persistence.LaunchRecoveryRequest)
    }

    let mode: Mode
    let isCheckingPersistence: Bool
    let onRetry: () -> Void
    let onResolved: (String) -> Void

    @State private var isWorking = false
    @State private var errorMessage: String?
    @State private var showRebuildConfirmation = false

    private var isBusy: Bool {
        isWorking || isCheckingPersistence
    }

    var body: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea()

            ScrollView(.vertical) {
                VStack(spacing: 10) {
                    switch mode {
                    case .unavailable(let issue):
                        unavailableBody(issue)
                    case .recovery(let request):
                        recoveryBody(request)
                    }

                    if let errorMessage, !errorMessage.isEmpty {
                        Text(errorMessage)
                            .etFont(.caption2)
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                    }

                    if isBusy {
                        ProgressView(NSLocalizedString("正在处理数据库…", comment: ""))
                            .etFont(.caption2)
                    }
                }
                .padding()
                .frame(maxWidth: .infinity)
            }
        }
        .onChange(of: mode) { _, _ in
            errorMessage = nil
        }
        .confirmationDialog(
            NSLocalizedString("确认归档并新建数据库", comment: ""),
            isPresented: $showRebuildConfirmation,
            titleVisibility: .visible
        ) {
            Button(NSLocalizedString("归档原文件并新建数据库", comment: ""), role: .destructive) {
                performQuarantineRebuild()
            }
            Button(NSLocalizedString("取消", comment: ""), role: .cancel) {}
        } message: {
            Text(NSLocalizedString("原数据库文件不会删除，将完整保留在存储管理的隔离区中，稍后仍可尝试恢复。", comment: ""))
        }
    }

    @ViewBuilder
    private func unavailableBody(_ issue: Persistence.LaunchUnavailableIssue) -> some View {
        Image(systemName: "externaldrive.badge.timemachine")
            .etFont(.title2)
            .foregroundStyle(.primary)

        Text(NSLocalizedString("数据库暂不可用", comment: ""))
            .etFont(.headline)
            .multilineTextAlignment(.center)

        Text(issue.message)
            .etFont(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)

        if let reason = issue.failureReason, !reason.isEmpty {
            Text(reason)
                .etFont(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }

        Button {
            errorMessage = nil
            onRetry()
        } label: {
            Label(NSLocalizedString("重试打开", comment: ""), systemImage: "arrow.clockwise")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .disabled(isBusy)
    }

    @ViewBuilder
    private func recoveryBody(_ request: Persistence.LaunchRecoveryRequest) -> some View {
        Image(systemName: "externaldrive.badge.exclamationmark")
            .etFont(.title2)
            .foregroundStyle(.orange)

        Text(NSLocalizedString("数据库需要恢复", comment: ""))
            .etFont(.headline)
            .multilineTextAlignment(.center)

        Text(request.message)
            .etFont(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)

        if let summary = request.failureSummary, !summary.isEmpty {
            Text(summary)
                .etFont(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }

        if request.canRestoreFromStartupBackup {
            Button {
                errorMessage = nil
                onRetry()
            } label: {
                Label(NSLocalizedString("重试打开", comment: ""), systemImage: "arrow.clockwise")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(isBusy)

            Button {
                performBackupRestore()
            } label: {
                Label(NSLocalizedString("从启动备份恢复", comment: ""), systemImage: "clock.arrow.circlepath")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(isBusy)
        } else {
            Button {
                errorMessage = nil
                onRetry()
            } label: {
                Label(NSLocalizedString("重试打开", comment: ""), systemImage: "arrow.clockwise")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(isBusy)
        }

        if request.requiresQuarantineRebuild {
            Button(role: .destructive) {
                showRebuildConfirmation = true
            } label: {
                Label(NSLocalizedString("归档原文件并新建数据库", comment: ""), systemImage: "archivebox")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(isBusy)
        }
    }

    private func performBackupRestore() {
        guard !isBusy else { return }
        isWorking = true
        errorMessage = nil

        Task {
            do {
                let message = try await Task.detached(priority: .userInitiated) {
                    try Persistence.restorePendingLaunchBackupRequest()
                }.value
                await MainActor.run {
                    isWorking = false
                    onResolved(message)
                }
            } catch {
                await MainActor.run {
                    errorMessage = error.localizedDescription
                    isWorking = false
                }
            }
        }
    }

    private func performQuarantineRebuild() {
        guard !isBusy else { return }
        isWorking = true
        errorMessage = nil

        Task {
            do {
                let message = try await Task.detached(priority: .userInitiated) {
                    try Persistence.quarantineAndRebuildPendingLaunchDatabases()
                }.value
                await MainActor.run {
                    isWorking = false
                    onResolved(message)
                }
            } catch {
                await MainActor.run {
                    errorMessage = error.localizedDescription
                    isWorking = false
                }
            }
        }
    }
}
