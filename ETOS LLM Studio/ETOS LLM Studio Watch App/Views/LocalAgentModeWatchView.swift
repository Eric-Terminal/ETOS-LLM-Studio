// ============================================================================
// LocalAgentModeWatchView.swift
// ============================================================================
// watchOS 的快捷按钮只负责进入此页；这里保持模式切换与必要的活动任务操作。
// ============================================================================

import ETOSCore
import SwiftUI

struct LocalAgentModeWatchView: View {
    let sessionID: UUID

    @ObservedObject private var appConfig = AppConfigStore.shared
    @State private var mode = LocalAgentMode.chat
    @State private var approvalMode = SessionToolApprovalMode.followGlobal
    @State private var activeRun: ConversationRun?
    @State private var modeSelectionRevision: UInt = 0
    @State private var approvalSelectionRevision: UInt = 0
    @State private var isModeReady = false

    var body: some View {
        List {
            Section {
                Picker(NSLocalizedString("模式", comment: "Watch local Agent mode picker"), selection: Binding(
                    get: { mode },
                    set: { value in
                        guard mode != value else { return }
                        modeSelectionRevision &+= 1
                        mode = value
                    }
                )) {
                    ForEach(LocalAgentMode.allCases) { value in
                        Text(value.displayName).tag(value)
                    }
                }
                .disabled(activeRun != nil || !isModeReady)
                .onChange(of: mode) { _, value in
                    _ = Persistence.saveLocalAgentMode(value, sessionID: sessionID)
                }
            }

            Section(
                NSLocalizedString(
                    "tool.approval.sessionOverride.label",
                    value: "Session Tool Approval",
                    comment: ""
                )
            ) {
                Picker(
                    NSLocalizedString("tool.approval.mode.label", value: "Approval Mode", comment: ""),
                    selection: Binding(
                        get: { approvalMode },
                        set: { value in
                            guard approvalMode != value else { return }
                            approvalSelectionRevision &+= 1
                            approvalMode = value
                        }
                    )
                ) {
                    ForEach(SessionToolApprovalMode.allCases) { value in
                        Text(value.displayName).tag(value)
                    }
                }
                .disabled(!isModeReady)
                .onChange(of: approvalMode) { _, value in
                    Task.detached(priority: .userInitiated) {
                        _ = Persistence.saveSessionToolApprovalMode(value, sessionID: sessionID)
                    }
                }
            }

            if let activeRun {
                Section {
                    Text(NSLocalizedString("当前 Agent Run 尚未结束；请先在任务页停止它，再切换会话模式。", comment: "Watch active Agent run mode switch guidance"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Button(NSLocalizedString("停止此 Agent", comment: "Watch stop Linux Agent run"), role: .destructive) {
                        Task {
                            await ChatService.shared.stopConversationRun(activeRun.id)
                            await reloadRunState()
                        }
                    }
                }
            }

            if appConfig.localLinuxEnabled {
                Section {
                    NavigationLink(NSLocalizedString("本地 Agent 任务", comment: "Watch local Agent jobs title")) {
                        LocalLinuxWatchJobsView(sessionID: sessionID)
                    }
                }
            }
        }
        .navigationTitle(NSLocalizedString("Chat / Agent", comment: "Watch local Agent mode title"))
        .task(id: sessionID) {
            isModeReady = false
            let selectionRevision = modeSelectionRevision
            let currentApprovalRevision = approvalSelectionRevision
            await ChatService.shared.waitForInitialPersistenceStateIfNeeded()
            let storedState = await Task.detached(priority: .userInitiated) {
                (
                    mode: Persistence.localAgentMode(sessionID: sessionID),
                    approvalMode: Persistence.sessionToolApprovalMode(sessionID: sessionID)
                )
            }.value
            if !Task.isCancelled, modeSelectionRevision == selectionRevision {
                mode = storedState.mode
            }
            if !Task.isCancelled, approvalSelectionRevision == currentApprovalRevision {
                approvalMode = storedState.approvalMode
            }
            await reloadRunState()
            isModeReady = !Task.isCancelled
            while !Task.isCancelled {
                try? await Task<Never, Never>.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { break }
                await reloadRunState()
            }
        }
    }

    private func reloadRunState() async {
        let state = await Task.detached(priority: .utility) {
            guard let run = Persistence.loadLatestConversationRun(sessionID: sessionID),
                  !run.status.isTerminal else {
                return Optional<ConversationRun>.none
            }
            return Optional(run)
        }.value
        activeRun = state
    }
}
