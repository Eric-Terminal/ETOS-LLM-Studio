// ============================================================================
// DatabaseStartupOverlayView.swift
// ============================================================================
// ETOS LLM Studio iOS App
//
// 启动阶段数据库暂不可用重试与损坏恢复确认全屏遮罩，避免未完成持久化准备时暴露空聊天界面。
// ============================================================================

import SwiftUI
import ETOSCore

struct DatabaseStartupOverlayView: View {
    enum Mode: Equatable {
        case unavailable(Persistence.LaunchUnavailableIssue)
        case recovery(Persistence.LaunchRecoveryRequest)
    }

    let mode: Mode
    let isCheckingPersistence: Bool
    let onRetry: () -> Void
    let onResolved: (String) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isWorking = false
    @State private var errorMessage: String?
    @State private var showRebuildConfirmation = false

    private var isBusy: Bool {
        isWorking || isCheckingPersistence
    }

    // iOS 端全局 AccentColor 为纯黑白单色（深色模式下为纯白），主按钮前景需显式反色防止白底白字不可见。
    private var prominentButtonForeground: Color {
        isBusy ? .secondary : (colorScheme == .dark ? .black : .white)
    }

    var body: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea()

            GeometryReader { geometry in
                ScrollView(.vertical) {
                    overlayContent
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: geometry.size.height)
                }
            }
        }
        .onChange(of: mode) { _, _ in
            errorMessage = nil
        }
        .alert(NSLocalizedString("确认归档并新建数据库", comment: ""), isPresented: $showRebuildConfirmation) {
            Button(NSLocalizedString("取消", comment: ""), role: .cancel) {}
            Button(NSLocalizedString("归档原文件并新建数据库", comment: ""), role: .destructive) {
                performQuarantineRebuild()
            }
        } message: {
            Text(NSLocalizedString("原数据库文件不会删除，将完整保留在存储管理的隔离区中，稍后仍可尝试恢复。", comment: ""))
        }
    }

    private var overlayContent: some View {
        VStack(spacing: 16) {
            switch mode {
            case .unavailable(let issue):
                unavailableBody(issue)
            case .recovery(let request):
                recoveryBody(request)
            }

            if let errorMessage, !errorMessage.isEmpty {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }

            if isBusy {
                ProgressView(NSLocalizedString("正在处理数据库…", comment: ""))
                    .font(.footnote)
            }
        }
        .padding()
        .frame(maxWidth: 360)
    }

    @ViewBuilder
    private func unavailableBody(_ issue: Persistence.LaunchUnavailableIssue) -> some View {
        Image(systemName: "externaldrive.badge.timemachine")
            .font(.system(size: 40, weight: .semibold))
            .foregroundStyle(.primary)

        VStack(spacing: 6) {
            Text(NSLocalizedString("数据库暂不可用", comment: ""))
                .font(.headline)

            Text(issue.message)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            if let reason = issue.failureReason, !reason.isEmpty {
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }

        Button {
            errorMessage = nil
            onRetry()
        } label: {
            Label(NSLocalizedString("重试打开", comment: ""), systemImage: "arrow.clockwise")
                .foregroundStyle(prominentButtonForeground)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .disabled(isBusy)
    }

    @ViewBuilder
    private func recoveryBody(_ request: Persistence.LaunchRecoveryRequest) -> some View {
        Image(systemName: "externaldrive.badge.exclamationmark")
            .font(.system(size: 40, weight: .semibold))
            .foregroundStyle(.orange)

        VStack(spacing: 6) {
            Text(NSLocalizedString("数据库需要恢复", comment: ""))
                .font(.headline)

            Text(request.message)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            if let summary = request.failureSummary, !summary.isEmpty {
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }

        VStack(spacing: 10) {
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
                        .foregroundStyle(prominentButtonForeground)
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
                        .foregroundStyle(prominentButtonForeground)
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
