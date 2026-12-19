// ============================================================================
// WebDAVSnapshotStorageView.swift
// ============================================================================
// ETOS LLM Studio
//
// iOS 端 WebDAV 快照存储配置、远端归档浏览与恢复详情界面。
// ============================================================================

import ETOSCore
import SwiftUI

struct WebDAVSnapshotStorageView: View {
    @ObservedObject private var store = AppConfigStore.shared
    @StateObject private var model = WebDAVSnapshotStorageModel()
    @State private var isIntroPresented = false
    @State private var isBrowsingArchives = false
    @State private var browsingConfiguration: WebDAVUploadConfiguration?

    private var readiness: WebDAVConfigurationReadiness {
        WebDAVSnapshotConfigHelper.readiness(store: store)
    }

    var body: some View {
        List {
            Section {
                introCard
            }

            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(NSLocalizedString("服务器地址", comment: ""))
                        .etFont(.caption)
                        .foregroundStyle(.secondary)
                    TextField("https://dav.example.com/dav/", text: $store.syncBackupWebDAVEndpoint)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(NSLocalizedString("备份目录（可选）", comment: ""))
                        .etFont(.caption)
                        .foregroundStyle(.secondary)
                    TextField("ETOS-Backups", text: $store.syncBackupWebDAVPath)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            } header: {
                Text(NSLocalizedString("服务器与目录", comment: ""))
            } footer: {
                Text(NSLocalizedString("目录留空时直接保存在服务器地址指向的位置，缺失的子目录会自动逐级创建。", comment: ""))
            }

            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(NSLocalizedString("用户名", comment: ""))
                        .etFont(.caption)
                        .foregroundStyle(.secondary)
                    TextField(NSLocalizedString("留空则使用匿名访问", comment: ""), text: $store.syncBackupWebDAVUsername)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(NSLocalizedString("密码或应用专用密码", comment: ""))
                        .etFont(.caption)
                        .foregroundStyle(.secondary)
                    SecureField(NSLocalizedString("输入密码或应用专用密码", comment: ""), text: $store.syncBackupWebDAVPassword)
                        .textContentType(.password)
                }
            } header: {
                Text(NSLocalizedString("身份认证", comment: ""))
            } footer: {
                Text(NSLocalizedString("坚果云、Nextcloud 等服务请使用应用专用密码；匿名服务可将用户名和密码都留空。", comment: ""))
            }

            Section {
                Button {
                    model.testConnection(store: store)
                } label: {
                    if model.isTesting {
                        HStack {
                            ProgressView()
                            Text(NSLocalizedString("正在测试连接…", comment: ""))
                        }
                    } else {
                        Label(NSLocalizedString("测试连接", comment: ""), systemImage: "network")
                    }
                }
                .disabled(model.isTesting || readiness != .ready)

                switch model.connectionState {
                case .connected:
                    Label {
                        Text(NSLocalizedString("连接正常，备份目录已就绪。", comment: ""))
                            .etFont(.footnote)
                    } icon: {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                case .failed(let message):
                    Label {
                        Text(message)
                            .etFont(.footnote)
                            .foregroundStyle(.red)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                case .idle, .testing:
                    EmptyView()
                }
            } header: {
                Text(NSLocalizedString("连接测试", comment: ""))
            } footer: {
                Text(WebDAVSnapshotConfigHelper.readinessFooterText(for: readiness))
            }

            Section {
                Button {
                    if let configuration = model.buildConfiguration(store: store) {
                        browsingConfiguration = configuration
                        isBrowsingArchives = true
                    }
                } label: {
                    Label(NSLocalizedString("浏览历史归档", comment: ""), systemImage: "archivebox")
                }
                .disabled(model.isTesting || readiness != .ready)
            } header: {
                Text(NSLocalizedString("远端快照", comment: ""))
            } footer: {
                Text(NSLocalizedString("查看并管理当前 WebDAV 备份目录下的 .elsbackup 快照。", comment: ""))
            }
        }
        .navigationTitle(NSLocalizedString("WebDAV 保存设置", comment: ""))
        .navigationDestination(isPresented: $isBrowsingArchives) {
            if let browsingConfiguration {
                WebDAVRemoteSnapshotBrowserView(configuration: browsingConfiguration)
            }
        }
        .guideSettingsPageContext(
            id: "snapshot-backup-webdav-storage",
            title: NSLocalizedString("WebDAV 保存设置", comment: ""),
            documents: SnapshotBackupGuideSupport.documents,
            settings: SnapshotBackupGuideSupport.webdavStorageSettings
        )
        .onChange(of: store.syncBackupWebDAVEndpoint) { _, _ in model.reset() }
        .onChange(of: store.syncBackupWebDAVPath) { _, _ in model.reset() }
        .onChange(of: store.syncBackupWebDAVUsername) { _, _ in model.reset() }
        .onChange(of: store.syncBackupWebDAVPassword) { _, _ in model.reset() }
        .onDisappear { model.cancel() }
    }

    private var introCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(NSLocalizedString("WebDAV 保存设置", comment: ""))
                .etFont(.headline.weight(.semibold))
            Text(SnapshotBackupGuideSupport.webdavIntroSummary)
                .etFont(.subheadline)
                .foregroundStyle(.secondary)
            Button {
                isIntroPresented = true
            } label: {
                Text(NSLocalizedString("进一步了解…", comment: ""))
                    .etFont(.footnote.weight(.medium))
                    .foregroundStyle(.blue)
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .sheet(isPresented: $isIntroPresented) {
            NavigationStack {
                ScrollView {
                    Text(SnapshotBackupGuideSupport.webdavTutorialDetails)
                        .etFont(.footnote)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                }
                .navigationTitle(NSLocalizedString("WebDAV 保存设置", comment: ""))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(NSLocalizedString("完成", comment: "")) {
                            isIntroPresented = false
                        }
                    }
                }
                .guideSettingsPageContext(
                    id: "snapshot-backup-webdav-intro",
                    title: NSLocalizedString("WebDAV 保存设置", comment: ""),
                    documents: SnapshotBackupGuideSupport.documents,
                    settings: []
                )
            }
        }
    }
}

private struct WebDAVRemoteSnapshotBrowserView: View {
    let configuration: WebDAVUploadConfiguration

    @StateObject private var model = WebDAVSnapshotArchivesModel()
    @State private var pendingDeletionRow: WebDAVArchiveRow?

    var body: some View {
        List {
            Section {
                Text(NSLocalizedString("显示当前 WebDAV 备份目录下的 .elsbackup 文件。左滑可删除远端文件，点按可查看详情并下载恢复。", comment: ""))
                    .etFont(.footnote)
                    .foregroundStyle(.secondary)
            }

            if model.isLoading && model.rows.isEmpty {
                Section {
                    HStack {
                        ProgressView()
                        Text(NSLocalizedString("正在读取远端快照…", comment: ""))
                            .etFont(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if let errorMessage = model.errorMessage {
                Section {
                    Label {
                        Text(errorMessage)
                            .etFont(.footnote)
                            .foregroundStyle(.red)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }

                    Button {
                        Task { await model.load(configuration, force: true) }
                    } label: {
                        Label(NSLocalizedString("重试", comment: ""), systemImage: "arrow.clockwise")
                    }
                    .disabled(model.isLoading)
                }
            }

            Section {
                if !model.isLoading && model.errorMessage == nil && model.rows.isEmpty {
                    ContentUnavailableView(
                        NSLocalizedString("未找到远端快照", comment: ""),
                        systemImage: "tray",
                        description: Text(NSLocalizedString("当前 WebDAV 目录下没有 .elsbackup 文件。", comment: ""))
                    )
                } else {
                    ForEach(model.rows) { row in
                        NavigationLink {
                            WebDAVRemoteSnapshotDetailView(
                                row: row,
                                configuration: configuration,
                                onDeleted: { deletedID in
                                    withAnimation {
                                        model.removeRow(id: deletedID)
                                    }
                                }
                            )
                        } label: {
                            snapshotRow(row)
                        }
                        .disabled(model.deletingRowID == row.id)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                pendingDeletionRow = row
                            } label: {
                                Label(NSLocalizedString("删除", comment: ""), systemImage: "trash")
                            }
                            .disabled(model.deletingRowID != nil)
                        }
                    }
                }
            }
        }
        .navigationTitle(NSLocalizedString("远端快照", comment: ""))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await model.load(configuration, force: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(model.isLoading)
                .accessibilityLabel(NSLocalizedString("刷新", comment: ""))
            }
        }
        .refreshable {
            await model.load(configuration, force: true)
        }
        .task {
            await model.load(configuration)
        }
        .confirmationDialog(
            NSLocalizedString("删除远端快照", comment: ""),
            isPresented: Binding(
                get: { pendingDeletionRow != nil },
                set: { if !$0 { pendingDeletionRow = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let row = pendingDeletionRow {
                Button(NSLocalizedString("删除", comment: ""), role: .destructive) {
                    pendingDeletionRow = nil
                    Task {
                        _ = await model.delete(row, configuration: configuration)
                    }
                }
            }
            Button(NSLocalizedString("取消", comment: ""), role: .cancel) {
                pendingDeletionRow = nil
            }
        } message: {
            if let row = pendingDeletionRow {
                Text(String(format: NSLocalizedString("将从 WebDAV 删除“%@”。此操作无法撤销。", comment: ""), row.snapshot.remotePath))
            }
        }
        .alert(
            NSLocalizedString("快照操作失败", comment: ""),
            isPresented: Binding(
                get: { model.deleteErrorMessage != nil },
                set: { if !$0 { model.deleteErrorMessage = nil } }
            )
        ) {
            Button(NSLocalizedString("好", comment: ""), role: .cancel) {}
        } message: {
            Text(model.deleteErrorMessage ?? NSLocalizedString("未知错误", comment: ""))
        }
        .guideSettingsPageContext(
            id: "snapshot-backup-webdav-archives",
            title: NSLocalizedString("远端快照", comment: ""),
            documents: SnapshotBackupGuideSupport.documents,
            settings: [
                .readOnly("loading", label: NSLocalizedString("正在读取远端快照…", comment: ""), value: { .bool(model.isLoading) }),
                .readOnly("count", label: NSLocalizedString("远端快照", comment: ""), value: { .int(model.rows.count) })
            ]
        )
    }

    @ViewBuilder
    private func snapshotRow(_ row: WebDAVArchiveRow) -> some View {
        HStack {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.snapshot.fileName)
                        .etFont(.body)
                        .lineLimit(2)
                        .truncationMode(.middle)
                    if !row.summary.isEmpty {
                        Text(row.summary)
                            .etFont(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } icon: {
                Image(systemName: "doc")
                    .foregroundStyle(.blue)
            }

            if model.deletingRowID == row.id {
                Spacer()
                ProgressView()
            }
        }
    }
}

private struct WebDAVRemoteSnapshotDetailView: View {
    let row: WebDAVArchiveRow
    let configuration: WebDAVUploadConfiguration
    let onDeleted: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = WebDAVSnapshotDetailModel()
    @State private var isConfirmingDeletion = false

    var body: some View {
        List {
            Section(NSLocalizedString("远端快照", comment: "")) {
                LabeledContent(NSLocalizedString("文件名", comment: "")) {
                    Text(row.snapshot.fileName)
                        .multilineTextAlignment(.trailing)
                }

                LabeledContent(NSLocalizedString("远端路径", comment: "")) {
                    Text(row.snapshot.remotePath)
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                }

                if let size = row.size {
                    LabeledContent(NSLocalizedString("大小", comment: ""), value: size)
                }

                if let modified = row.modified {
                    LabeledContent(NSLocalizedString("修改时间", comment: ""), value: modified)
                }
            }

            Section {
                Button {
                    model.download(row, configuration: configuration)
                } label: {
                    HStack {
                        Spacer()
                        if model.isDownloading {
                            ProgressView()
                            Text(NSLocalizedString("正在下载快照…", comment: ""))
                        } else {
                            Label(NSLocalizedString("下载", comment: ""), systemImage: "tray.and.arrow.down")
                        }
                        Spacer()
                    }
                }
                .disabled(model.isBusy)

                if model.isDownloading {
                    WebDAVDownloadProgressRow(progress: model.progress)

                    Button(NSLocalizedString("取消", comment: ""), role: .cancel) {
                        model.cancelDownload()
                    }
                }
            } footer: {
                Text(NSLocalizedString("下载后会先检查快照；如需密码，会在恢复前提示输入。", comment: ""))
            }

            if let errorMessage = model.errorMessage {
                Section {
                    Label {
                        Text(errorMessage)
                            .etFont(.footnote)
                            .foregroundStyle(.red)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                }
            }

            Section {
                Button(role: .destructive) {
                    isConfirmingDeletion = true
                } label: {
                    if model.isDeleting {
                        HStack {
                            ProgressView()
                            Text(NSLocalizedString("正在删除远端快照…", comment: ""))
                        }
                    } else {
                        Label(NSLocalizedString("删除远端快照", comment: ""), systemImage: "trash")
                    }
                }
                .disabled(model.isBusy)
            }
        }
        .navigationTitle(row.snapshot.fileName)
        .onDisappear {
            model.cancelDownload()
        }
        .sheet(item: $model.incoming) { file in
            NavigationStack {
                IncomingSnapshotRestoreView(fileURL: file.url) {
                    model.clearIncoming()
                }
            }
        }
        .confirmationDialog(
            NSLocalizedString("删除远端快照", comment: ""),
            isPresented: $isConfirmingDeletion,
            titleVisibility: .visible
        ) {
            Button(NSLocalizedString("删除", comment: ""), role: .destructive) {
                Task {
                    if await model.delete(row, configuration: configuration) {
                        onDeleted(row.id)
                        dismiss()
                    }
                }
            }
            Button(NSLocalizedString("取消", comment: ""), role: .cancel) {}
        } message: {
            Text(String(format: NSLocalizedString("将从 WebDAV 删除“%@”。此操作无法撤销。", comment: ""), row.snapshot.remotePath))
        }
        .guideSettingsPageContext(
            id: "snapshot-backup-webdav-archive-detail",
            title: NSLocalizedString("远端快照", comment: ""),
            documents: SnapshotBackupGuideSupport.documents,
            settings: [
                .readOnly("file_name", label: NSLocalizedString("文件名", comment: ""), value: { .string(row.snapshot.fileName) }),
                .readOnly("remote_path", label: NSLocalizedString("远端路径", comment: ""), value: { .string(row.snapshot.remotePath) }),
                .readOnly("size", label: NSLocalizedString("大小", comment: ""), value: { .string(row.size ?? "") }),
                .readOnly("modified", label: NSLocalizedString("修改时间", comment: ""), value: { .string(row.modified ?? "") }),
                .readOnly("downloading", label: NSLocalizedString("正在下载快照…", comment: ""), value: { .bool(model.isDownloading) }),
                .readOnly("deleting", label: NSLocalizedString("删除远端快照", comment: ""), value: { .bool(model.isDeleting) }),
                .readOnly("requires_manual_action", label: NSLocalizedString("下载", comment: ""), value: { .bool(true) })
            ]
        )
    }
}

private struct WebDAVDownloadProgressRow: View {
    let progress: SyncPackageDownloadProgress?

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text(NSLocalizedString("下载进度", comment: ""))
                Spacer()
                if let progress, progress.totalBytes > 0 {
                    Text(String(format: "%d%%", progress.displayPercentage))
                        .monospacedDigit()
                }
            }
            .etFont(.footnote)

            if let progress, progress.totalBytes > 0 {
                ProgressView(value: progress.fractionCompleted)
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
            }

            Text(WebDAVSnapshotProgressFormatter.downloadDetailText(for: progress))
                .etFont(.caption)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}
