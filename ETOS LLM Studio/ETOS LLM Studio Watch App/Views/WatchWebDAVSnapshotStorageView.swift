// ============================================================================
// WatchWebDAVSnapshotStorageView.swift
// ============================================================================
// ETOS LLM Studio Watch App
//
// watchOS 端 WebDAV 快照备份入口、设置页、远端归档浏览与恢复详情界面。
// ============================================================================

import ETOSCore
import SwiftUI

struct WatchWebDAVSnapshotSection: View {
    @ObservedObject private var store = AppConfigStore.shared
    let isDisabled: Bool

    private var summaryText: String {
        WebDAVSnapshotConfigHelper.summaryText(for: WebDAVSnapshotConfigHelper.summary(store: store))
    }

    var body: some View {
        Section {
            Toggle(NSLocalizedString("启用 WebDAV 保存", comment: ""), isOn: $store.syncBackupWebDAVEnabled)
                .buttonStyle(.plain)
                .disabled(isDisabled)

            if store.syncBackupWebDAVEnabled {
                NavigationLink {
                    WatchWebDAVSnapshotStorageView()
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Label(
                            NSLocalizedString("WebDAV 保存设置", comment: ""),
                            systemImage: "externaldrive.connected.to.line.below"
                        )
                        Text(summaryText)
                            .etFont(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .disabled(isDisabled)
            }
        } header: {
            Text(NSLocalizedString("WebDAV", comment: ""))
        } footer: {
            Text(store.syncBackupWebDAVEnabled
                 ? NSLocalizedString("打开后可配置 WebDAV 服务器，并将快照上传到自己的云盘或 NAS。", comment: "")
                 : NSLocalizedString("关闭后不会显示 WebDAV 配置与上传入口。", comment: ""))
                .etFont(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

struct WatchWebDAVSnapshotStorageView: View {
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
                VStack(alignment: .leading, spacing: 2) {
                    Text(NSLocalizedString("服务器地址", comment: ""))
                        .etFont(.caption2)
                        .foregroundStyle(.secondary)
                    TextField(
                        "https://dav.example.com/dav/",
                        text: $store.syncBackupWebDAVEndpoint.watchKeyboardNewlineBinding()
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(NSLocalizedString("备份目录（可选）", comment: ""))
                        .etFont(.caption2)
                        .foregroundStyle(.secondary)
                    TextField(
                        "ETOS-Backups",
                        text: $store.syncBackupWebDAVPath.watchKeyboardNewlineBinding()
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                }
            } header: {
                Text(NSLocalizedString("服务器与目录", comment: ""))
            } footer: {
                Text(NSLocalizedString("目录留空时直接保存在服务器地址指向的位置，缺失的子目录会自动逐级创建。", comment: ""))
                    .etFont(.caption2)
                    .foregroundStyle(.secondary)
            }

            Section {
                VStack(alignment: .leading, spacing: 2) {
                    Text(NSLocalizedString("用户名", comment: ""))
                        .etFont(.caption2)
                        .foregroundStyle(.secondary)
                    TextField(
                        NSLocalizedString("留空则使用匿名访问", comment: ""),
                        text: $store.syncBackupWebDAVUsername.watchKeyboardNewlineBinding()
                    )
                    .textContentType(.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(NSLocalizedString("密码或应用专用密码", comment: ""))
                        .etFont(.caption2)
                        .foregroundStyle(.secondary)
                    SecureField(
                        NSLocalizedString("输入密码或应用专用密码", comment: ""),
                        text: $store.syncBackupWebDAVPassword.watchKeyboardNewlineBinding()
                    )
                    .textContentType(.password)
                }
            } header: {
                Text(NSLocalizedString("身份认证", comment: ""))
            } footer: {
                Text(NSLocalizedString("坚果云、Nextcloud 等服务请使用应用专用密码；匿名服务可将用户名和密码都留空。", comment: ""))
                    .etFont(.caption2)
                    .foregroundStyle(.secondary)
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
                            .etFont(.caption2)
                    } icon: {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                case .failed(let message):
                    Label {
                        Text(message)
                            .etFont(.caption2)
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
                    .etFont(.caption2)
                    .foregroundStyle(.secondary)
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
                    .etFont(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle(NSLocalizedString("WebDAV 保存设置", comment: ""))
        .navigationDestination(isPresented: $isBrowsingArchives) {
            if let browsingConfiguration {
                WatchWebDAVRemoteSnapshotBrowserView(configuration: browsingConfiguration)
            }
        }
        .guideSettingsPageContext(
            id: "snapshot-backup-webdav-storage",
            title: NSLocalizedString("WebDAV 保存设置", comment: ""),
            documents: SnapshotBackupGuideSupport.documents,
            settings: SnapshotBackupGuideSupport.webdavStorageSettings
        )
        .watchGuideEntry()
        .onChange(of: store.syncBackupWebDAVEndpoint) { _, _ in model.reset() }
        .onChange(of: store.syncBackupWebDAVPath) { _, _ in model.reset() }
        .onChange(of: store.syncBackupWebDAVUsername) { _, _ in model.reset() }
        .onChange(of: store.syncBackupWebDAVPassword) { _, _ in model.reset() }
        .onDisappear { model.cancel() }
    }

    private var introCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(NSLocalizedString("WebDAV 保存设置", comment: ""))
                .etFont(.footnote.weight(.semibold))
            Text(SnapshotBackupGuideSupport.webdavIntroSummary)
                .etFont(.caption2)
                .foregroundStyle(.secondary)
            Button {
                isIntroPresented = true
            } label: {
                Text(NSLocalizedString("进一步了解…", comment: ""))
                    .etFont(.caption2.weight(.medium))
                    .foregroundStyle(.blue)
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 2)
        .sheet(isPresented: $isIntroPresented) {
            NavigationStack {
                ScrollView {
                    Text(SnapshotBackupGuideSupport.webdavTutorialDetails)
                        .etFont(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                }
                .navigationTitle(NSLocalizedString("WebDAV 保存设置", comment: ""))
                .guideSettingsPageContext(
                    id: "snapshot-backup-webdav-intro",
                    title: NSLocalizedString("WebDAV 保存设置", comment: ""),
                    documents: SnapshotBackupGuideSupport.documents,
                    settings: []
                )
                .watchGuideEntry()
            }
        }
    }
}

private struct WatchWebDAVRemoteSnapshotBrowserView: View {
    let configuration: WebDAVUploadConfiguration

    @StateObject private var model = WebDAVSnapshotArchivesModel()

    var body: some View {
        List {
            Section {
                Button {
                    Task { await model.load(configuration, force: true) }
                } label: {
                    Label(NSLocalizedString("刷新", comment: ""), systemImage: "arrow.clockwise")
                }
                .disabled(model.isLoading)
            }

            if model.isLoading && model.rows.isEmpty {
                Section {
                    HStack {
                        ProgressView()
                        Text(NSLocalizedString("正在读取远端快照…", comment: ""))
                            .etFont(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if let errorMessage = model.errorMessage {
                Section(NSLocalizedString("快照操作失败", comment: "")) {
                    Label {
                        Text(errorMessage)
                            .etFont(.caption2)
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
                    Label(NSLocalizedString("未找到远端快照", comment: ""), systemImage: "tray")
                        .etFont(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.rows) { row in
                        NavigationLink {
                            WatchWebDAVRemoteSnapshotDetailView(
                                row: row,
                                configuration: configuration,
                                onDeleted: { deletedID in
                                    withAnimation {
                                        model.removeRow(id: deletedID)
                                    }
                                }
                            )
                        } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(row.snapshot.fileName)
                                        .lineLimit(2)
                                        .truncationMode(.middle)
                                    if !row.summary.isEmpty {
                                        Text(row.summary)
                                            .etFont(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            } icon: {
                                Image(systemName: "doc")
                                    .foregroundStyle(.blue)
                            }
                        }
                    }
                }
            } footer: {
                Text(NSLocalizedString("只显示当前路径下的 .elsbackup 快照。", comment: ""))
                    .etFont(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle(NSLocalizedString("远端快照", comment: ""))
        .task {
            await model.load(configuration)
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
        .watchGuideEntry()
    }
}

private struct WatchWebDAVRemoteSnapshotDetailView: View {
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
                                .padding(.trailing, 4)
                            Text(NSLocalizedString("正在下载快照…", comment: ""))
                        } else {
                            Label(NSLocalizedString("下载", comment: ""), systemImage: "tray.and.arrow.down")
                        }
                        Spacer()
                    }
                }
                .disabled(model.isBusy)

                if model.isDownloading {
                    WatchWebDAVDownloadProgressRow(progress: model.progress)

                    Button(NSLocalizedString("取消", comment: ""), role: .cancel) {
                        model.cancelDownload()
                    }
                }
            } footer: {
                Text(NSLocalizedString("下载后会先检查快照；如需密码，会在恢复前提示输入。", comment: ""))
                    .etFont(.caption2)
                    .foregroundStyle(.secondary)
            }

            if let errorMessage = model.errorMessage {
                Section(NSLocalizedString("快照操作失败", comment: "")) {
                    Text(errorMessage)
                        .etFont(.caption2)
                        .foregroundStyle(.red)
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
                SnapshotImportRestoreView(
                    fileURL: file.url,
                    passwordBinding: { $0.watchKeyboardNewlineBinding() },
                    onDismiss: { model.clearIncoming() }
                )
                .watchGuideEntry()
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
        .watchGuideEntry()
    }
}

private struct WatchWebDAVDownloadProgressRow: View {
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
            .etFont(.caption2)

            if let progress, progress.totalBytes > 0 {
                ProgressView(value: progress.fractionCompleted)
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
            }

            Text(WebDAVSnapshotProgressFormatter.downloadDetailText(for: progress))
                .etFont(.caption2)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}
