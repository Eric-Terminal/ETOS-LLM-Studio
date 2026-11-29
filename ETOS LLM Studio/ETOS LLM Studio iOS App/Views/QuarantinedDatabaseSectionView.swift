// ============================================================================
// QuarantinedDatabaseSectionView.swift
// ============================================================================
// ETOS LLM Studio iOS App
//
// 存储管理中的隔离数据库展示模型与恢复/删除交互分区。
// ============================================================================

import SwiftUI
import ETOSCore

struct QuarantinedDatabaseEntry: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let summary: String
    let formattedSize: String
    let formattedDate: String
    let totalBytes: Int64
    let canRestore: Bool

    nonisolated init(item: QuarantinedDatabaseItem) {
        self.id = item.id
        self.title = item.kind.localizedDisplayName
        self.summary = item.localizedSummary
        self.formattedSize = StorageUtility.formatSize(item.totalBytes)
        self.formattedDate = DateFormatter.localizedString(
            from: item.quarantinedAt,
            dateStyle: .medium,
            timeStyle: .short
        )
        self.totalBytes = item.totalBytes
        if case .readable = item.health {
            self.canRestore = true
        } else {
            self.canRestore = false
        }
    }

    nonisolated static func loadSnapshot() -> (entries: [QuarantinedDatabaseEntry], totalBytes: Int64) {
        let items = Persistence.listQuarantinedDatabases()
        let entries = items.map(QuarantinedDatabaseEntry.init)
        let bytes = items.reduce(Int64(0)) { $0 + $1.totalBytes }
        return (entries, bytes)
    }
}

struct QuarantinedDatabaseSectionView: View {
    let entries: [QuarantinedDatabaseEntry]
    @Binding var isMutating: Bool
    let onRefresh: () async -> Void
    let onReport: (_ title: String, _ message: String) -> Void

    @State private var actionTarget: QuarantinedDatabaseEntry?
    @State private var restoreConfirmTarget: QuarantinedDatabaseEntry?
    @State private var deleteConfirmTarget: QuarantinedDatabaseEntry?

    var body: some View {
        if !entries.isEmpty {
            Section {
                ForEach(entries) { entry in
                    Button {
                        actionTarget = entry
                    } label: {
                        rowLabel(for: entry)
                    }
                    .disabled(isMutating)
                }
            } header: {
                Text(NSLocalizedString("隔离的数据库", comment: ""))
            } footer: {
                Text(NSLocalizedString("隔离区保留了启动恢复或替换时归档的旧数据库副本。恢复时若当前数据库非空，系统会自动将其归档保留。", comment: ""))
                    .etFont(.footnote)
                    .foregroundStyle(.secondary)
            }
            .confirmationDialog(
                actionTarget?.title ?? NSLocalizedString("隔离的数据库", comment: ""),
                isPresented: Binding(
                    get: { actionTarget != nil },
                    set: { if !$0 { actionTarget = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let target = actionTarget {
                    if target.canRestore {
                        Button(NSLocalizedString("恢复此数据库", comment: "")) {
                            actionTarget = nil
                            restoreConfirmTarget = target
                        }
                    }
                    Button(NSLocalizedString("删除隔离副本", comment: ""), role: .destructive) {
                        actionTarget = nil
                        deleteConfirmTarget = target
                    }
                }
                Button(NSLocalizedString("取消", comment: ""), role: .cancel) {
                    actionTarget = nil
                }
            } message: {
                if let target = actionTarget {
                    Text(
                        String(
                            format: NSLocalizedString("%@\n%@ · %@", comment: ""),
                            target.summary,
                            target.formattedDate,
                            target.formattedSize
                        )
                    )
                }
            }
            .alert(
                NSLocalizedString("确认恢复数据库", comment: ""),
                isPresented: Binding(
                    get: { restoreConfirmTarget != nil },
                    set: { if !$0 { restoreConfirmTarget = nil } }
                )
            ) {
                Button(NSLocalizedString("取消", comment: ""), role: .cancel) {
                    restoreConfirmTarget = nil
                }
                Button(NSLocalizedString("恢复", comment: "")) {
                    if let target = restoreConfirmTarget {
                        restoreConfirmTarget = nil
                        performRestore(target)
                    }
                }
            } message: {
                if let target = restoreConfirmTarget {
                    Text(
                        String(
                            format: NSLocalizedString("将使用该隔离副本替换当前的%@。若当前数据库包含新记录，系统会先将其归档保留在隔离区。", comment: ""),
                            target.title
                        )
                    )
                }
            }
            .alert(
                NSLocalizedString("确认删除隔离副本", comment: ""),
                isPresented: Binding(
                    get: { deleteConfirmTarget != nil },
                    set: { if !$0 { deleteConfirmTarget = nil } }
                )
            ) {
                Button(NSLocalizedString("取消", comment: ""), role: .cancel) {
                    deleteConfirmTarget = nil
                }
                Button(NSLocalizedString("删除", comment: ""), role: .destructive) {
                    if let target = deleteConfirmTarget {
                        deleteConfirmTarget = nil
                        performDelete(target)
                    }
                }
            } message: {
                if let target = deleteConfirmTarget {
                    Text(
                        String(
                            format: NSLocalizedString("将永久删除此%@隔离副本（%@）。此操作不可撤销。", comment: ""),
                            target.title,
                            target.formattedSize
                        )
                    )
                }
            }
        }
    }

    private func rowLabel(for entry: QuarantinedDatabaseEntry) -> some View {
        HStack(spacing: 12) {
            Image(systemName: entry.canRestore ? "archivebox" : "exclamationmark.triangle")
                .etFont(.system(size: 18))
                .foregroundStyle(entry.canRestore ? .blue : .orange)
                .frame(width: 32, height: 32)

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title)
                    .etFont(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)

                Text(entry.summary)
                    .etFont(.caption)
                    .foregroundStyle(.secondary)

                Text(String(format: NSLocalizedString("%@ · %@", comment: ""), entry.formattedDate, entry.formattedSize))
                    .etFont(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer()
        }
        .padding(.vertical, 4)
    }

    private func performRestore(_ target: QuarantinedDatabaseEntry) {
        guard !isMutating else { return }
        isMutating = true
        let id = target.id

        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try Persistence.restoreQuarantinedDatabase(id: id)
                }.value
                await onRefresh()
                await MainActor.run {
                    isMutating = false
                    let message: String
                    if result.archivedPreviousActiveDatabaseFileName != nil {
                        message = String(
                            format: NSLocalizedString("%@\n原活动数据库已自动归档保留在隔离区。", comment: ""),
                            result.restoredMessage
                        )
                    } else {
                        message = result.restoredMessage
                    }
                    onReport(NSLocalizedString("恢复完成", comment: ""), message)
                }
            } catch {
                await onRefresh()
                await MainActor.run {
                    isMutating = false
                    onReport(NSLocalizedString("恢复失败", comment: ""), error.localizedDescription)
                }
            }
        }
    }

    private func performDelete(_ target: QuarantinedDatabaseEntry) {
        guard !isMutating else { return }
        isMutating = true
        let id = target.id

        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try Persistence.deleteQuarantinedDatabase(id: id)
                }.value
                await onRefresh()
                await MainActor.run {
                    isMutating = false
                    onReport(
                        NSLocalizedString("删除完成", comment: ""),
                        NSLocalizedString("已删除隔离数据库副本。", comment: "")
                    )
                }
            } catch {
                await onRefresh()
                await MainActor.run {
                    isMutating = false
                    onReport(NSLocalizedString("删除失败", comment: ""), error.localizedDescription)
                }
            }
        }
    }
}
