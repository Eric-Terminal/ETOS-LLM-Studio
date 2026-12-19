import AppKit
import ETOSCore
import SwiftUI
import UniformTypeIdentifiers

struct MacBackupRestoreView: View {
    @EnvironmentObject private var workspace: MacWorkspaceModel
    @ObservedObject private var configuration = AppConfigStore.shared
    @ObservedObject private var uploads = SnapshotUploadManager.shared
    @State private var kind: SnapshotBuilder.BackupKind = .full
    @State private var encrypted = false
    @State private var strongDerivation = false
    @State private var password = ""
    @State private var confirmation = ""
    @State private var isImporting = false
    @State private var incoming: MacSnapshotFile?
    @State private var exportedURL: URL?
    @State private var error: String?

    private var isExporting: Bool { workspace.isExportingSnapshot }
    private var isBusy: Bool { isExporting || uploads.isUploading || workspace.isRestoringData }
    private var webdavReadiness: WebDAVConfigurationReadiness {
        WebDAVSnapshotConfigHelper.readiness(store: configuration)
    }
    private var webdavSummaryText: String {
        WebDAVSnapshotConfigHelper.summaryText(for: WebDAVSnapshotConfigHelper.summary(store: configuration))
    }
    private var webdavSectionFooter: String {
        guard configuration.syncBackupWebDAVEnabled else {
            return NSLocalizedString("关闭后不会显示 WebDAV 配置与上传入口。", comment: "")
        }
        if webdavReadiness != .ready {
            return NSLocalizedString("请先在 WebDAV 保存设置中完成服务器配置。", comment: "")
        }
        return NSLocalizedString("打开后可配置 WebDAV 服务器，并将快照上传到自己的云盘或 NAS。", comment: "")
    }

    var body: some View {
        Form {
            Section {
                MacSettingsIntroCard(
                    id: "snapshots", title: NSLocalizedString("快照备份", comment: ""),
                    details: NSLocalizedString("数据库快照只包含聊天、配置与记忆数据库；完整快照还包含壁纸、附件、字体与记忆向量索引文件。", comment: "")
                        + "\n\n" + SnapshotBackupGuideSupport.webdavIntroDetails,
                    documentID: "snapshot-backup"
                )
            }
            Section {
                Picker(NSLocalizedString("快照类型", comment: ""), selection: $kind) {
                    Text(NSLocalizedString("数据库快照", comment: "")).tag(SnapshotBuilder.BackupKind.database)
                    Text(NSLocalizedString("完整快照", comment: "")).tag(SnapshotBuilder.BackupKind.full)
                }
                Toggle(NSLocalizedString("设置密码", comment: ""), isOn: $encrypted)
                if encrypted {
                    Toggle(NSLocalizedString("高强度派生", comment: ""), isOn: $strongDerivation)
                    SecureField(NSLocalizedString("密码", comment: ""), text: $password)
                    SecureField(NSLocalizedString("确认密码", comment: ""), text: $confirmation)
                }
                Button(NSLocalizedString("保存到文件…", comment: "")) { chooseExportDestination() }
                if let exportedURL {
                    Button(NSLocalizedString("在 Finder 中显示", comment: "")) {
                        NSWorkspace.shared.activateFileViewerSelecting([exportedURL])
                    }
                }
            } header: { Text(NSLocalizedString("手动快照", comment: "")) }
            .disabled(isBusy)
            Section {
                Toggle(NSLocalizedString("启用 S3/R2 保存", comment: ""), isOn: $configuration.syncBackupS3Enabled)
                    .disabled(isBusy)
                if configuration.syncBackupS3Enabled {
                    NavigationLink(NSLocalizedString("S3/R2 保存设置", comment: "")) { MacSnapshotStorageView() }
                    Button(NSLocalizedString("上传到 S3/R2", comment: "")) { upload(to: .s3) }
                        .disabled(isBusy)
                }
                if uploads.activeDestinationKind == .s3 { uploadStatus }
            } header: { Text(NSLocalizedString("S3 兼容对象存储", comment: "")) }
            Section {
                Toggle(NSLocalizedString("启用 WebDAV 保存", comment: ""), isOn: $configuration.syncBackupWebDAVEnabled)
                    .disabled(isBusy)
                if configuration.syncBackupWebDAVEnabled {
                    NavigationLink {
                        MacWebDAVSnapshotStorageView()
                    } label: {
                        LabeledContent {
                            Text(webdavSummaryText)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        } label: {
                            Label(
                                NSLocalizedString("WebDAV 保存设置", comment: ""),
                                systemImage: "externaldrive.connected.to.line.below"
                            )
                        }
                    }
                    .disabled(isBusy)
                    Button(NSLocalizedString("上传到 WebDAV", comment: "")) { upload(to: .webdav) }
                        .disabled(isBusy || webdavReadiness != .ready)
                }
                if uploads.activeDestinationKind == .webdav { uploadStatus }
            } header: {
                Text(NSLocalizedString("WebDAV", comment: ""))
            } footer: {
                Text(webdavSectionFooter)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Section {
                Button(NSLocalizedString("从快照恢复", comment: ""), role: .destructive) { isImporting = true }
                    .disabled(isBusy)
            } footer: {
                Text(NSLocalizedString("恢复前请确认快照来源可信。", comment: ""))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if isExporting { ProgressView(NSLocalizedString("正在创建快照…", comment: "")) }
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
        }
        .formStyle(.grouped)
        .navigationTitle(NSLocalizedString("快照备份", comment: ""))
        .guideSettingsPageContext(
            id: "mac-snapshot-backup", title: NSLocalizedString("快照备份", comment: ""),
            documents: SnapshotBackupGuideSupport.documents,
            settings: isBusy ? [
                .readOnly("exporting", label: NSLocalizedString("正在创建快照…", comment: ""), value: { .bool(isExporting) }),
                .readOnly("uploading", label: NSLocalizedString("上传进度", comment: ""), value: { .bool(uploads.isUploading) }),
                .readOnly("restoring", label: NSLocalizedString("正在恢复快照…", comment: ""), value: { .bool(workspace.isRestoringData) })
            ] : SnapshotBackupGuideSupport.draftSettings(kind: $kind, encrypted: $encrypted, strongDerivation: $strongDerivation, password: $password, confirmation: $confirmation)
        )
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.data]) { result in
            switch result {
            case .success(let url): incoming = MacSnapshotFile(url: url)
            case .failure(let error): self.error = error.localizedDescription
            }
        }
        .sheet(item: $incoming) { file in MacSnapshotRestoreSheet(file: file) { incoming = nil } }
    }

    private func validatePassword() -> Bool {
        guard !encrypted || (!password.isEmpty && password == confirmation) else {
            error = NSLocalizedString("请填写一致的快照密码和确认密码。", comment: "")
            return false
        }
        return true
    }

    private func chooseExportDestination() {
        guard !isBusy, validatePassword() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: SnapshotBuilder.fileExtension) ?? .data]
        panel.nameFieldStringValue = "ETOS-Backup.\(SnapshotBuilder.fileExtension)"
        panel.canCreateDirectories = true
        panel.begin { response in
            guard response == .OK, let destination = panel.url else { return }
            export(to: destination)
        }
    }

    private func export(to destination: URL) {
        guard !isBusy, workspace.beginSnapshotExport() else { return }
        error = nil
        let kind = kind
        let password = encrypted ? password : nil
        let strong = strongDerivation
        Task {
            defer { workspace.endSnapshotExport() }
            do {
                await workspace.modelTests.cancelAndWait()
                await workspace.localModels.waitForPendingWrites()
                await workspace.shortcutTools.waitForPendingWrites()
                await workspace.builtInTools.waitForPendingWrites()
                await workspace.toolApproval.waitForPendingWrites()
                await workspace.skills.waitForPendingWrites()
                await workspace.browser.waitForPendingOperations()
                await workspace.agentPrompts.waitForPendingWrites()
                await workspace.globalProxy.waitForPendingWrites()
                try await workspace.linux.waitForPendingOperations()
                await workspace.incomingDocuments.waitForPendingOperations()
                await workspace.speechInput.waitForPendingOperations()
                await workspace.tts.waitForPendingOperations()
                await workspace.backgrounds.waitForPendingOperations()
                await workspace.appearance.waitForPendingOperations()
                await workspace.fonts.waitForPendingOperations()
                await workspace.requestControls.waitForPendingWrites()
                await workspace.dailyPulse.waitForPendingOperations()
                await workspace.contextCompression.waitForPendingOperations()
                await workspace.slashCommands.waitForPendingOperations()
                await workspace.connectionSecurity.waitForPendingOperations()
                await workspace.remoteAccess.waitForPendingOperations()
                await workspace.dataImportOperations.cancelAndWaitForPreviews()
                await configuration.flushPendingWrites()
                await Persistence.flushPendingMessageWritesForSyncSnapshotAsync()
                try await Task.detached(priority: .userInitiated) {
                    let access = destination.startAccessingSecurityScopedResource()
                    defer { if access { destination.stopAccessingSecurityScopedResource() } }
                    MemoryManager.flushCurrentInstancePersistenceWritesForSnapshot()
                    let source = try SnapshotBuilder.buildSnapshot(kind: kind)
                    defer { try? FileManager.default.removeItem(at: source) }
                    if let password {
                        let data = try Data(contentsOf: source, options: .mappedIfSafe)
                        let encrypted = try strong
                            ? SnapshotEncryptor.encryptStrongPassword(data: data, password: password)
                            : SnapshotEncryptor.encryptSimplePassword(data: data, password: password)
                        try encrypted.write(to: source, options: .atomic)
                    }
                    // 同卷临时文件完成后才替换用户目标，导出失败时保留原备份。
                    let staging = destination.deletingLastPathComponent().appendingPathComponent(".etos-export-\(UUID())")
                    defer { try? FileManager.default.removeItem(at: staging) }
                    try FileManager.default.copyItem(at: source, to: staging)
                    if FileManager.default.fileExists(atPath: destination.path) {
                        _ = try FileManager.default.replaceItemAt(destination, withItemAt: staging)
                    } else { try FileManager.default.moveItem(at: staging, to: destination) }
                }.value
                exportedURL = destination
                self.password = ""
                confirmation = ""
            } catch { self.error = error.localizedDescription }
        }
    }

    @ViewBuilder private var uploadStatus: some View {
        if let progress = uploads.progress {
            VStack(alignment: .leading) {
                HStack {
                    Text(WebDAVSnapshotProgressFormatter.uploadProgressTitle(for: uploads.activeDestinationKind))
                    Spacer()
                    Text(String(format: "%d%%", progress.displayPercentage))
                        .monospacedDigit()
                }
                .font(.footnote)

                ProgressView(value: progress.fractionCompleted)

                Text(WebDAVSnapshotProgressFormatter.uploadDetailText(for: progress))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        }
        if let status = uploads.statusMessage { Text(status).font(.footnote).foregroundStyle(.secondary) }
        if let error = uploads.errorMessage { Text(error).font(.footnote).foregroundStyle(.red) }
    }

    private func upload(to target: SnapshotUploadManager.DestinationKind) {
        guard !isBusy, validatePassword() else { return }
        do {
            let destination: SnapshotUploadManager.Destination
            switch target {
            case .s3: destination = .s3(try MacSnapshotStorageView.storageConfiguration(configuration))
            case .webdav: destination = .webdav(try WebDAVUploadConfiguration(store: configuration))
            }
            error = nil
            if uploads.start(kind: kind, password: encrypted ? password : nil, useStrongDerivation: strongDerivation, destination: destination) {
                password = ""
                confirmation = ""
            }
        } catch { self.error = error.localizedDescription }
    }
}

struct MacSnapshotFile: Identifiable {
    let id = UUID()
    let url: URL
    var removesOnDismiss = false
    var restoreRequest: SnapshotRestoreRequest?
}

struct MacSnapshotRestoreSheet: View {
    @EnvironmentObject private var workspace: MacWorkspaceModel
    let file: MacSnapshotFile
    let onDismiss: () -> Void

    var body: some View {
        NavigationStack {
            SnapshotImportRestoreView(fileURL: file.url, restoreOperation: { url, password in
                // 第三方入口提供的独立副本至少保留到已确认的恢复结束。
                defer { withExtendedLifetime(file.restoreRequest) {} }
                try await workspace.restoreSnapshot(from: url, password: password)
            }, onDismiss: onDismiss)
        }
        .modifier(MacGuideInspector())
        .frame(minWidth: 560, minHeight: 460)
        .onDisappear {
            if file.removesOnDismiss {
                let url = file.url
                Task.detached { try? FileManager.default.removeItem(at: url) }
            }
        }
    }
}
