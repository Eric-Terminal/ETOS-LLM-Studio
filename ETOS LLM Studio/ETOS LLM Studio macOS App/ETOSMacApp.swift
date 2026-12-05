// ============================================================================
// ETOSMacApp.swift
// ============================================================================
// 独立的原生 macOS 入口；窗口共享核心服务，防止重复初始化数据库与请求路由。
// ============================================================================

import AppKit
import ETOSCore
import SwiftUI

@main
struct ETOSMacApp: App {
    @NSApplicationDelegateAdaptor(MacApplicationDelegate.self) private var applicationDelegate
    @StateObject private var workspace = MacWorkspaceModel()
    @ObservedObject private var cloud = CloudSyncManager.shared

    var body: some Scene {
        Window(NSLocalizedString("ETOS LLM Studio", comment: ""), id: "workspace") {
            MacLaunchView(applicationDelegate: applicationDelegate)
                .environmentObject(workspace)
                .frame(minWidth: 760, minHeight: 520)
                .disabled(applicationDelegate.isTerminating)
        }
        .defaultSize(width: 1120, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button(NSLocalizedString("新建对话", comment: "")) { workspace.newSession() }
                    .keyboardShortcut("n", modifiers: .command)
                    .disabled(applicationDelegate.isTerminating || workspace.phase != .ready || workspace.isRestoringData || cloud.isReplacingWithCloudData)
            }
            CommandGroup(after: .pasteboard) {
                Button(NSLocalizedString("停止生成", comment: "")) { workspace.stop() }
                    .keyboardShortcut(".", modifiers: .command)
                    .disabled(applicationDelegate.isTerminating || !workspace.isGenerating)
            }
        }
        Settings {
            if workspace.phase == .ready {
                MacSettingsView()
                    .environmentObject(workspace)
                    .disabled(applicationDelegate.isTerminating)
            } else if workspace.phase == .locked {
                Text(NSLocalizedString("请先解锁数据库。", comment: ""))
                    .foregroundStyle(.secondary)
                    .padding()
            } else {
                Text(NSLocalizedString("请先完成数据库准备。", comment: ""))
                    .foregroundStyle(.secondary)
                    .padding()
            }
        }
    }
}

private struct MacLaunchView: View {
    let applicationDelegate: MacApplicationDelegate
    @EnvironmentObject private var workspace: MacWorkspaceModel
    @ObservedObject private var appLock = AppLockManager.shared
    @Environment(\.openWindow) private var openWindow
    @State private var showRebuildConfirmation = false

    var body: some View {
        Group {
            switch workspace.phase {
            case .loading:
                ProgressView(NSLocalizedString("正在加载…", comment: ""))
            case .locked:
                DatabaseUnlockOverlayView { Task { await workspace.retryDatabaseStartup() } }
            case .unavailable(let issue):
                unavailableView(issue)
            case .recovery:
                recoveryView
            case .ready:
                MacWorkspaceView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            let openWorkspace = openWindow
            applicationDelegate.attach(workspace: workspace) {
                openWorkspace(id: "workspace")
                NSApplication.shared.activate()
            }
        }
        .task { await workspace.start() }
        .batchTaskLifecycle(isReady: workspace.phase == .ready && !workspace.isRestoringData)
        .alert(NSLocalizedString("确认归档并新建数据库", comment: ""), isPresented: $showRebuildConfirmation) {
            Button(NSLocalizedString("取消", comment: ""), role: .cancel) {}
            Button(NSLocalizedString("归档原文件并新建数据库", comment: ""), role: .destructive) {
                Task { await workspace.quarantineAndRebuildDatabases() }
            }
        } message: {
            Text(NSLocalizedString("原数据库文件不会删除，将完整保留在存储管理的隔离区中，稍后仍可尝试恢复。", comment: ""))
        }
        .alert(NSLocalizedString("数据库恢复通知", comment: ""), isPresented: Binding(
            get: { workspace.launchNoticeMessage != nil },
            set: { if !$0 { workspace.launchNoticeMessage = nil } }
        )) {
            Button(NSLocalizedString("好", comment: ""), role: .cancel) { workspace.launchNoticeMessage = nil }
        } message: {
            Text(workspace.launchNoticeMessage ?? "")
        }
        .alert(NSLocalizedString("错误", comment: ""), isPresented: Binding(
            get: { workspace.errorMessage != nil },
            set: { if !$0 { workspace.errorMessage = nil } }
        )) {
            Button(NSLocalizedString("好", comment: ""), role: .cancel) { workspace.errorMessage = nil }
        } message: {
            Text(workspace.errorMessage ?? "")
        }
        .alert(
            NSLocalizedString("发现可恢复的历史数据", comment: ""),
            isPresented: Binding(
                get: {
                    workspace.phase == .ready
                        && appLock.state != .locked
                        && workspace.quarantineAutoRecoverySuggestion != nil
                        && !workspace.isRestoringData
                        && workspace.launchNoticeMessage == nil
                        && workspace.errorMessage == nil
                },
                set: { isPresented in
                    if !isPresented,
                       workspace.phase == .ready,
                       appLock.state != .locked,
                       !workspace.isRestoringData,
                       workspace.launchNoticeMessage == nil,
                       workspace.errorMessage == nil {
                        workspace.quarantineAutoRecoverySuggestion = nil
                    }
                }
            ),
            presenting: workspace.quarantineAutoRecoverySuggestion
        ) { suggestion in
            Button(NSLocalizedString("立即恢复", comment: "")) {
                workspace.startConfirmQuarantineAutoRecovery(suggestion)
            }
            Button(NSLocalizedString("暂不恢复", comment: ""), role: .cancel) {
                workspace.startDismissQuarantineAutoRecovery(suggestion)
            }
        } message: { suggestion in
            Text(suggestion.message)
        }
    }

    private func unavailableView(_ issue: Persistence.LaunchUnavailableIssue) -> some View {
        VStack(spacing: 16) {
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
                        .textSelection(.enabled)
                }
            }

            Button {
                Task { await workspace.retryDatabaseStartup() }
            } label: {
                Label(NSLocalizedString("重试打开", comment: ""), systemImage: "arrow.clockwise")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .frame(maxWidth: 260)
            .disabled(workspace.isPerformingStartupRecovery)

            if workspace.isPerformingStartupRecovery {
                ProgressView(NSLocalizedString("正在处理数据库…", comment: ""))
                    .controlSize(.small)
            }
        }
        .padding()
        .frame(maxWidth: 420)
    }

    private var recoveryView: some View {
        let request = workspace.recoveryRequest
        let hasBackup = request?.canRestoreFromStartupBackup == true
        return VStack(spacing: 16) {
            Image(systemName: "externaldrive.badge.exclamationmark")
                .font(.system(size: 40, weight: .semibold))
                .foregroundStyle(.orange)

            VStack(spacing: 6) {
                Text(NSLocalizedString("数据库需要恢复", comment: ""))
                    .font(.headline)

                Text(request?.message ?? "")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                if let summary = request?.failureSummary, !summary.isEmpty {
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .textSelection(.enabled)
                }
            }

            VStack(spacing: 10) {
                if hasBackup {
                    Button {
                        Task { await workspace.retryDatabaseStartup() }
                    } label: {
                        Label(NSLocalizedString("重试打开", comment: ""), systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(workspace.isPerformingStartupRecovery)

                    Button {
                        Task { await workspace.restoreStartupBackup() }
                    } label: {
                        Label(NSLocalizedString("从启动备份恢复", comment: ""), systemImage: "clock.arrow.circlepath")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(workspace.isPerformingStartupRecovery)
                } else {
                    Button {
                        Task { await workspace.retryDatabaseStartup() }
                    } label: {
                        Label(NSLocalizedString("重试打开", comment: ""), systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(workspace.isPerformingStartupRecovery)
                }

                if request?.requiresQuarantineRebuild == true {
                    Button(role: .destructive) {
                        showRebuildConfirmation = true
                    } label: {
                        Label(NSLocalizedString("归档原文件并新建数据库", comment: ""), systemImage: "archivebox")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(workspace.isPerformingStartupRecovery)
                }
            }
            .frame(maxWidth: 280)

            if workspace.isPerformingStartupRecovery {
                ProgressView(NSLocalizedString("正在处理数据库…", comment: ""))
                    .controlSize(.small)
            }
        }
        .padding()
        .frame(maxWidth: 420)
    }
}
