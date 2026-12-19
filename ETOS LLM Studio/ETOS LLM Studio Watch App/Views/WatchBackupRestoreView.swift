// ============================================================================
// WatchBackupRestoreView.swift
// ============================================================================
// ETOS LLM Studio Watch App
//
// watchOS 端手动数据库快照导出、上传与安全恢复入口。
// ============================================================================

import Foundation
import SwiftUI
import ETOSCore

struct WatchBackupRestoreView: View {
    @ObservedObject private var appConfig = AppConfigStore.shared
    @ObservedObject private var uploadManager = SnapshotUploadManager.shared
    @State private var snapshotFileURL: URL?
    @State private var snapshotStatusMessage: String?
    @State private var snapshotErrorMessage: String?
    @State private var isCreatingSnapshot = false
    @State private var selectedSnapshotKind: SnapshotBuilder.BackupKind = .database
    @State private var encryptSnapshot = false
    @State private var useStrongSnapshotPasswordDerivation = false
    @State private var snapshotPassword = ""
    @State private var snapshotPasswordConfirmation = ""
    @State private var snapshotRestoreDownloadURL = ""
    @State private var isRestoringSnapshot = false
    @State private var restoreDownloadProgress: SyncPackageDownloadProgress?
    @State private var restorePassword = ""
    @State private var pendingEncryptedSnapshotURL: URL?
    @State private var pendingSnapshotInspection: SnapshotRestoreService.InspectionResult?
    @State private var isSnapshotIntroPresented = false
    @State private var isSnapshotDestinationDialogPresented = false

    private var isUploadingSnapshot: Bool { uploadManager.isUploading }

    private var webdavReadiness: WebDAVConfigurationReadiness {
        WebDAVSnapshotConfigHelper.readiness(store: appConfig)
    }

    var body: some View {
        List {
            Section {
                settingsIntroCard(
                    title: NSLocalizedString("快照备份", comment: "Snapshot backup intro title"),
                    summary: NSLocalizedString("先了解快照类型、保存位置、上传方式和恢复风险，再执行下面的操作。", comment: "Snapshot backup intro summary"),
                    details: snapshotIntroDetails,
                    isExpanded: $isSnapshotIntroPresented
                )
            }

            manualSnapshotSection
            snapshotSaveSection
            s3UploadSection
            WatchWebDAVSnapshotSection(isDisabled: isSnapshotBusy)
            restoreSection
            statusSection
            errorSection
        }
        .navigationTitle(NSLocalizedString("快照备份", comment: ""))
        .guideSettingsPageContext(
            id: "snapshot-backup",
            title: NSLocalizedString("快照备份", comment: ""),
            documents: SnapshotBackupGuideSupport.documents,
            settings: SnapshotBackupGuideSupport.draftSettings(
                kind: $selectedSnapshotKind,
                encrypted: $encryptSnapshot,
                strongDerivation: $useStrongSnapshotPasswordDerivation,
                password: $snapshotPassword,
                confirmation: $snapshotPasswordConfirmation
            ) + [
                .writeOnlyString("restore_url", label: NSLocalizedString("从 URL 下载并恢复", comment: ""), isConfigured: { !snapshotRestoreDownloadURL.isEmpty }, set: { snapshotRestoreDownloadURL = $0 }),
                .writeOnlyString("restore_password", label: NSLocalizedString("密码", comment: ""), isConfigured: { !restorePassword.isEmpty }, set: { restorePassword = $0 })
            ]
        )
        .watchGuideEntry()
        .confirmationDialog(
            NSLocalizedString("选择快照保存位置", comment: ""),
            isPresented: $isSnapshotDestinationDialogPresented,
            titleVisibility: .visible
        ) {
            Button(NSLocalizedString("生成快照文件", comment: "")) {
                createSnapshotFile()
            }
            if appConfig.syncBackupS3Enabled {
                Button(NSLocalizedString("上传到 S3/R2", comment: "")) {
                    uploadSnapshotFile(to: .s3)
                }
            }
            if appConfig.syncBackupWebDAVEnabled {
                Button(WebDAVSnapshotConfigHelper.uploadActionTitle(for: webdavReadiness)) {
                    uploadSnapshotFile(to: .webdav)
                }
                .disabled(webdavReadiness != .ready)
            }
            Button(NSLocalizedString("取消", comment: ""), role: .cancel) {}
        } message: {
            Text(NSLocalizedString("选择保存位置后再创建快照。", comment: ""))
        }
        .onAppear {
            WatchSnapshotFileWriter.cleanupTemporaryImportFiles()
        }
        .onDisappear {
            cleanupSnapshotFile()
            clearPendingEncryptedSnapshot()
        }
    }

    private var manualSnapshotSection: some View {
        Section {
            Picker(NSLocalizedString("快照类型", comment: ""), selection: $selectedSnapshotKind) {
                Text(NSLocalizedString("数据库快照", comment: ""))
                    .tag(SnapshotBuilder.BackupKind.database)
                Text(NSLocalizedString("完整快照", comment: ""))
                    .tag(SnapshotBuilder.BackupKind.full)
            }
            .disabled(isSnapshotBusy)

            Toggle(NSLocalizedString("设置密码", comment: ""), isOn: $encryptSnapshot)
                .buttonStyle(.plain)
                .disabled(isSnapshotBusy)

            if encryptSnapshot {
                Toggle(NSLocalizedString("高强度派生", comment: ""), isOn: $useStrongSnapshotPasswordDerivation)
                    .buttonStyle(.plain)
                    .disabled(isSnapshotBusy)
                SecureField(NSLocalizedString("密码", comment: ""), text: $snapshotPassword.watchKeyboardNewlineBinding())
                    .textContentType(.newPassword)
                SecureField(NSLocalizedString("确认密码", comment: ""), text: $snapshotPasswordConfirmation.watchKeyboardNewlineBinding())
                    .textContentType(.newPassword)
            }
        } header: {
            Text(NSLocalizedString("手动快照", comment: ""))
        } footer: {
            Text(String(format: NSLocalizedString("当前选择：%@", comment: ""), snapshotKindTitle))
                .etFont(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var snapshotSaveSection: some View {
        Section {
            Button {
                isSnapshotDestinationDialogPresented = true
            } label: {
                HStack {
                    Spacer()
                    if isCreatingSnapshot || isUploadingSnapshot {
                        ProgressView()
                            .padding(.trailing, 4)
                    }
                    Label(NSLocalizedString("保存快照", comment: ""), systemImage: "square.and.arrow.up")
                    Spacer()
                }
            }
            .disabled(isSnapshotBusy)

            if let uploadProgress = uploadManager.progress {
                WatchSnapshotUploadProgressView(
                    progress: uploadProgress,
                    destinationKind: uploadManager.activeDestinationKind
                )
            }

            if let message = uploadManager.statusMessage {
                Text(message)
                    .etFont(.caption2)
                    .foregroundStyle(.secondary)
            }

            if let message = uploadManager.errorMessage {
                Text(message)
                    .etFont(.caption2)
                    .foregroundStyle(.red)
            }

            if let snapshotFileURL {
                if #available(watchOS 9.0, *) {
                    ShareLink(item: snapshotFileURL) {
                        HStack {
                            Spacer()
                            Label(NSLocalizedString("分享快照文件", comment: ""), systemImage: "square.and.arrow.up")
                            Spacer()
                        }
                    }
                } else {
                    Text(NSLocalizedString("当前系统暂不支持直接分享导出文件。", comment: ""))
                        .etFont(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text(NSLocalizedString("保存", comment: ""))
        } footer: {
            Text(NSLocalizedString("上传期间可切换到其他页面，完成或失败后会发送通知。", comment: "云备份页脚"))
                .etFont(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var s3UploadSection: some View {
        Section {
            Toggle(NSLocalizedString("启用 S3/R2 保存", comment: ""), isOn: $appConfig.syncBackupS3Enabled)
                .buttonStyle(.plain)
                .disabled(isSnapshotBusy)

            if appConfig.syncBackupS3Enabled {
                NavigationLink {
                    WatchS3CompatibleSnapshotStorageSettingsView()
                } label: {
                    Label(NSLocalizedString("S3/R2 保存设置", comment: ""), systemImage: "shippingbox")
                }
                .disabled(isSnapshotBusy)
            }
        } header: {
            Text(NSLocalizedString("S3 兼容对象存储", comment: ""))
        } footer: {
            Text(appConfig.syncBackupS3Enabled
                 ? NSLocalizedString("打开后可配置对象存储，并将快照上传到自己的 S3/R2 存储桶。", comment: "")
                 : NSLocalizedString("关闭后不会显示 S3/R2 配置与上传入口。", comment: ""))
                .etFont(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var restoreSection: some View {
        Section {
            TextField(
                NSLocalizedString("https://example.com/backup.elsbackup", comment: ""),
                text: $snapshotRestoreDownloadURL.watchKeyboardNewlineBinding()
            )
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()

            Button(role: .destructive) {
                downloadSnapshotForRestore()
            } label: {
                HStack {
                    Spacer()
                    if isRestoringSnapshot {
                        ProgressView()
                            .padding(.trailing, 4)
                    }
                    Label(NSLocalizedString("从 URL 下载并恢复", comment: ""), systemImage: "arrow.down.doc")
                    Spacer()
                }
            }
            .disabled(isSnapshotBusy || snapshotRestoreDownloadURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            if let restoreDownloadProgress {
                WatchSnapshotDownloadProgressView(progress: restoreDownloadProgress)
            }

            if pendingEncryptedSnapshotURL != nil {
                Text(snapshotPasswordPromptMessage)
                    .etFont(.caption2)
                    .foregroundStyle(.secondary)

                SecureField(NSLocalizedString("密码", comment: ""), text: $restorePassword.watchKeyboardNewlineBinding())
                    .textContentType(.password)

                Button(role: .destructive) {
                    restorePendingEncryptedSnapshot()
                } label: {
                    HStack {
                        Spacer()
                        Label(NSLocalizedString("恢复", comment: ""), systemImage: "arrow.counterclockwise")
                        Spacer()
                    }
                }
                .disabled(restorePassword.isEmpty || isSnapshotBusy)

                Button(NSLocalizedString("取消", comment: "")) {
                    clearPendingEncryptedSnapshot()
                }
                .disabled(isSnapshotBusy)
            }
        } header: {
            Text(NSLocalizedString("恢复", comment: ""))
        } footer: {
            Text(NSLocalizedString("恢复前请确认快照来源可信。", comment: ""))
                .etFont(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var statusSection: some View {
        if let snapshotStatusMessage, !snapshotStatusMessage.isEmpty {
            Section(NSLocalizedString("状态", comment: "")) {
                Text(snapshotStatusMessage)
                    .etFont(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var errorSection: some View {
        if let snapshotErrorMessage, !snapshotErrorMessage.isEmpty {
            Section(NSLocalizedString("快照操作失败", comment: "")) {
                Text(snapshotErrorMessage)
                    .etFont(.caption2)
                    .foregroundStyle(.red)
            }
        }
    }

    private var isSnapshotBusy: Bool {
        isCreatingSnapshot || isUploadingSnapshot || isRestoringSnapshot
    }

    private var snapshotKindFooter: String {
        switch selectedSnapshotKind {
        case .database:
            return NSLocalizedString("数据库快照只包含聊天、配置与记忆数据库，会排除壁纸、附件、字体与记忆向量索引，适合日常轻量备份。", comment: "")
        case .full:
            return NSLocalizedString("完整快照会额外包含壁纸、音频附件、图片附件、文件附件、自定义字体与记忆向量索引，体积可能明显增大。", comment: "")
        }
    }

    private var snapshotKindTitle: String {
        switch selectedSnapshotKind {
        case .database:
            return NSLocalizedString("数据库快照", comment: "")
        case .full:
            return NSLocalizedString("完整快照", comment: "")
        }
    }

    private var snapshotIntroDetails: String {
        [
            snapshotKindFooter,
            NSLocalizedString("快照已生成，可通过分享发送到其他设备。", comment: ""),
            NSLocalizedString("会先生成 .elsbackup，再使用 AWS Signature V4 上传到 S3/R2；R2 的 Region 通常填写 auto。", comment: ""),
            SnapshotBackupGuideSupport.webdavIntroDetails,
            NSLocalizedString("开始上传后可在 App 内切换页面，返回此页可查看进度和结果。完成或失败后会使用与聊天回复相同的通知渠道，请允许 App 发送通知。关闭 App 不保证上传继续。", comment: "云备份使用说明"),
            NSLocalizedString("恢复会替换当前聊天、配置与记忆数据库；完整快照还会恢复壁纸、附件、字体与记忆向量索引文件。请选择可信的 .elsbackup 文件。", comment: "")
        ].joined(separator: "\n\n")
    }

    private func settingsIntroCard(
        title: String,
        summary: String,
        details: String,
        isExpanded: Binding<Bool>
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(NSLocalizedString(title, comment: "快照备份介绍卡片标题"))
                .etFont(.footnote.weight(.semibold))
            Text(NSLocalizedString(summary, comment: "快照备份介绍卡片摘要"))
                .etFont(.caption2)
                .foregroundStyle(.secondary)
            Button {
                isExpanded.wrappedValue = true
            } label: {
                Text(NSLocalizedString("进一步了解…", comment: ""))
                    .etFont(.caption2.weight(.medium))
                    .foregroundStyle(.blue)
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 2)
        .sheet(isPresented: isExpanded) {
            NavigationStack {
                ScrollView {
                    Text(details)
                        .etFont(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                }
                .guideSettingsPageContext(
                    id: "snapshot-backup-intro",
                    title: NSLocalizedString("快照备份", comment: ""),
                    documents: SnapshotBackupGuideSupport.documents,
                    settings: []
                )
                .watchGuideEntry()
            }
        }
    }

    private func createSnapshotFile() {
        guard validateSnapshotPasswordIfNeeded() else { return }
        uploadManager.clearResult()

        isCreatingSnapshot = true
        snapshotErrorMessage = nil
        snapshotStatusMessage = nil
        let password = encryptSnapshot ? snapshotPassword : nil
        let useStrongDerivation = useStrongSnapshotPasswordDerivation
        let snapshotKind = selectedSnapshotKind

        Task.detached(priority: .userInitiated) {
            let diagnostics = SnapshotDiagnostics()
            diagnostics.record("operation.begin", details: ["kind": snapshotKind.rawValue, "destination": "file", "encrypted": String(password != nil)])
            do {
                diagnostics.record("writes.flush.begin")
                await AppConfigStore.shared.flushPendingWrites()
                await Persistence.flushPendingMessageWritesForSyncSnapshotAsync()
                MemoryManager.flushCurrentInstancePersistenceWritesForSnapshot()
                let fileURL = try SnapshotBuilder.buildSnapshot(kind: snapshotKind, diagnostics: diagnostics)
                if let password {
                    diagnostics.record("encryption.begin", fileURL: fileURL)
                    try WatchSnapshotFileWriter.encryptSnapshotInPlace(
                        fileURL,
                        password: password,
                        useStrongDerivation: useStrongDerivation
                    )
                    diagnostics.record("encryption.completed", fileURL: fileURL)
                }
                diagnostics.record("operation.completed", fileURL: fileURL)

                await MainActor.run {
                    if let existing = snapshotFileURL {
                        try? FileManager.default.removeItem(at: existing)
                    }
                    snapshotFileURL = fileURL
                    if password != nil {
                        snapshotPassword = ""
                        snapshotPasswordConfirmation = ""
                    }
                    isCreatingSnapshot = false
                    snapshotStatusMessage = NSLocalizedString("快照已生成，可通过分享发送到其他设备。", comment: "")
                }
            } catch {
                diagnostics.recordFailure(error)
                await MainActor.run {
                    isCreatingSnapshot = false
                    snapshotErrorMessage = error.localizedDescription
                }
            }
        }
    }

    private func uploadSnapshotFile(to kind: SnapshotUploadManager.DestinationKind) {
        guard validateSnapshotPasswordIfNeeded() else { return }
        let destination: SnapshotUploadManager.Destination
        switch kind {
        case .s3:
            guard let configuration = s3UploadConfiguration() else { return }
            destination = .s3(configuration)
        case .webdav:
            do { destination = .webdav(try WebDAVUploadConfiguration(store: appConfig)) }
            catch { snapshotErrorMessage = error.localizedDescription; return }
        }

        snapshotErrorMessage = nil
        snapshotStatusMessage = nil
        if uploadManager.start(
            kind: selectedSnapshotKind,
            password: encryptSnapshot ? snapshotPassword : nil,
            useStrongDerivation: useStrongSnapshotPasswordDerivation,
            destination: destination
        ) {
            snapshotPassword = ""
            snapshotPasswordConfirmation = ""
        }
    }

    private func s3UploadConfiguration() -> S3CompatibleUploadConfiguration? {
        let trimmed = appConfig.syncBackupUploadEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            snapshotErrorMessage = NSLocalizedString("请先输入对象存储 Endpoint。", comment: "")
            return nil
        }
        guard let endpoint = URL(string: trimmed),
              let scheme = endpoint.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            snapshotErrorMessage = NSLocalizedString("对象存储 Endpoint 必须是完整的 http/https URL。", comment: "")
            return nil
        }
        return S3CompatibleUploadConfiguration(
            endpoint: endpoint,
            region: appConfig.syncBackupS3Region,
            bucket: appConfig.syncBackupS3Bucket,
            keyPrefix: appConfig.syncBackupS3KeyPrefix,
            accessKeyID: appConfig.syncBackupS3AccessKeyID,
            secretAccessKey: appConfig.syncBackupS3SecretAccessKey,
            sessionToken: appConfig.syncBackupS3SessionToken
        )
    }

    private func downloadSnapshotForRestore() {
        uploadManager.clearResult()
        let trimmed = snapshotRestoreDownloadURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            snapshotErrorMessage = NSLocalizedString("快照下载 URL 无效，请输入完整的 http/https URL。", comment: "")
            return
        }

        isRestoringSnapshot = true
        restoreDownloadProgress = nil
        snapshotErrorMessage = nil
        snapshotStatusMessage = NSLocalizedString("正在下载快照…", comment: "")
        clearPendingEncryptedSnapshot()

        Task.detached(priority: .userInitiated) {
            var stagedSnapshotURL: URL?
            do {
                let stagedURL = try await WatchSnapshotFileWriter.downloadSnapshotForRestore(
                    from: url,
                    progress: { progress in
                        Task { @MainActor in
                            restoreDownloadProgress = progress
                        }
                    }
                )
                stagedSnapshotURL = stagedURL
                let inspection = try SnapshotRestoreService.inspectSnapshot(at: stagedURL)

                await MainActor.run {
                    isRestoringSnapshot = false
                    restoreDownloadProgress = nil
                    if inspection.requiresPassword {
                        pendingEncryptedSnapshotURL = stagedURL
                        pendingSnapshotInspection = inspection
                        restorePassword = ""
                        snapshotStatusMessage = NSLocalizedString("请输入快照密码后恢复。", comment: "")
                    } else {
                        restoreSnapshot(from: stagedURL, password: nil, removeWhenFinished: true)
                    }
                }
            } catch {
                if let stagedSnapshotURL {
                    try? FileManager.default.removeItem(at: stagedSnapshotURL)
                }
                await MainActor.run {
                    isRestoringSnapshot = false
                    restoreDownloadProgress = nil
                    snapshotErrorMessage = error.localizedDescription
                }
            }
        }
    }

    private func restorePendingEncryptedSnapshot() {
        guard let pendingEncryptedSnapshotURL else { return }
        let password = restorePassword
        self.pendingEncryptedSnapshotURL = nil
        pendingSnapshotInspection = nil
        restorePassword = ""
        restoreSnapshot(from: pendingEncryptedSnapshotURL, password: password, removeWhenFinished: true)
    }

    private func restoreSnapshot(
        from fileURL: URL,
        password: String?,
        removeWhenFinished: Bool
    ) {
        isRestoringSnapshot = true
        restoreDownloadProgress = nil
        snapshotErrorMessage = nil
        snapshotStatusMessage = nil

        Task.detached(priority: .userInitiated) {
            defer {
                if removeWhenFinished {
                    try? FileManager.default.removeItem(at: fileURL)
                }
            }

            do {
                try SnapshotRestoreService.restoreSnapshot(from: fileURL, password: password)
                await MainActor.run {
                    AppConfigStore.shared.reloadFromPersistentStore()
                    isRestoringSnapshot = false
                    snapshotStatusMessage = NSLocalizedString("快照已恢复。若当前界面仍显示旧数据，请返回聊天列表后重新进入。", comment: "")
                }
            } catch {
                await MainActor.run {
                    isRestoringSnapshot = false
                    snapshotErrorMessage = error.localizedDescription
                }
            }
        }
    }

    private var snapshotPasswordPromptMessage: String {
        switch pendingSnapshotInspection?.encryptionMode {
        case .simplePassword:
            return NSLocalizedString("此快照使用简单密码加密，请输入导出时设置的密码。", comment: "")
        case .pbkdf2Strong:
            return NSLocalizedString("此快照使用高强度派生加密，请输入导出时设置的密码。", comment: "")
        case .none:
            return NSLocalizedString("此快照已加密，请输入导出时设置的密码。", comment: "")
        }
    }

    private func validateSnapshotPasswordIfNeeded() -> Bool {
        guard encryptSnapshot else { return true }
        guard !snapshotPassword.isEmpty else {
            snapshotErrorMessage = NSLocalizedString("请输入快照密码。", comment: "")
            return false
        }
        guard snapshotPassword == snapshotPasswordConfirmation else {
            snapshotErrorMessage = NSLocalizedString("两次输入的快照密码不一致。", comment: "")
            return false
        }
        return true
    }

    private func cleanupSnapshotFile() {
        guard let fileURL = snapshotFileURL else { return }
        try? FileManager.default.removeItem(at: fileURL)
        snapshotFileURL = nil
    }

    private func clearPendingEncryptedSnapshot() {
        if let pendingEncryptedSnapshotURL {
            try? FileManager.default.removeItem(at: pendingEncryptedSnapshotURL)
        }
        pendingEncryptedSnapshotURL = nil
        pendingSnapshotInspection = nil
        restorePassword = ""
    }
}

private struct WatchSnapshotDownloadProgressView: View {
    let progress: SyncPackageDownloadProgress

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text(NSLocalizedString("下载进度", comment: ""))
                Spacer()
                if progress.totalBytes > 0 {
                    Text(String(format: "%d%%", progress.displayPercentage))
                        .monospacedDigit()
                }
            }
            .etFont(.caption2)

            if progress.totalBytes > 0 {
                ProgressView(value: progress.fractionCompleted)
                Text(progressText)
                    .etFont(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
                Text(NSLocalizedString("正在下载快照…", comment: ""))
                    .etFont(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var progressText: String {
        String(
            format: NSLocalizedString("已下载 %@ / %@", comment: ""),
            StorageUtility.formatTransferSize(progress.bytesReceived),
            StorageUtility.formatTransferSize(progress.totalBytes)
        )
    }
}

private struct WatchS3CompatibleSnapshotStorageSettingsView: View {
    @ObservedObject private var appConfig = AppConfigStore.shared

    var body: some View {
        List {
            Section {
                TextField(
                    NSLocalizedString("https://<account>.r2.cloudflarestorage.com", comment: ""),
                    text: $appConfig.syncBackupUploadEndpoint.watchKeyboardNewlineBinding()
                )
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

                TextField(
                    NSLocalizedString("auto 或 us-east-1", comment: ""),
                    text: $appConfig.syncBackupS3Region.watchKeyboardNewlineBinding()
                )
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

                TextField(
                    NSLocalizedString("存储桶名称", comment: ""),
                    text: $appConfig.syncBackupS3Bucket.watchKeyboardNewlineBinding()
                )
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

                TextField(
                    NSLocalizedString("备份路径前缀（可选）", comment: ""),
                    text: $appConfig.syncBackupS3KeyPrefix.watchKeyboardNewlineBinding()
                )
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

                TextField(
                    NSLocalizedString("Access Key ID", comment: ""),
                    text: $appConfig.syncBackupS3AccessKeyID.watchKeyboardNewlineBinding()
                )
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

                SecureField(
                    NSLocalizedString("Secret Access Key", comment: ""),
                    text: $appConfig.syncBackupS3SecretAccessKey.watchKeyboardNewlineBinding()
                )
                .textContentType(.password)

                SecureField(
                    NSLocalizedString("Session Token（可选）", comment: ""),
                    text: $appConfig.syncBackupS3SessionToken.watchKeyboardNewlineBinding()
                )
                .textContentType(.password)
            } header: {
                Text(NSLocalizedString("对象存储配置", comment: ""))
            } footer: {
                Text(NSLocalizedString("配置用于上传和读取远端快照。", comment: ""))
                    .etFont(.caption2)
                    .foregroundStyle(.secondary)
            }

            Section {
                NavigationLink {
                    if let configuration = s3UploadConfiguration() {
                        WatchRemoteSnapshotBrowserView(configuration: configuration)
                    } else {
                        Text(NSLocalizedString("请先完成对象存储配置。", comment: ""))
                            .etFont(.caption2)
                            .foregroundStyle(.secondary)
                    }
                } label: {
                    Label(NSLocalizedString("浏览历史归档", comment: ""), systemImage: "archivebox")
                }
                .disabled(!isS3ConfigurationComplete)
            } header: {
                Text(NSLocalizedString("远端快照", comment: ""))
            } footer: {
                Text(NSLocalizedString("读取当前 S3/R2 路径下已经上传的 .elsbackup 快照。", comment: ""))
                    .etFont(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle(NSLocalizedString("S3 兼容对象存储", comment: ""))
        .guideSettingsPageContext(
            id: "snapshot-backup-storage",
            title: NSLocalizedString("S3 兼容对象存储", comment: ""),
            documents: SnapshotBackupGuideSupport.documents,
            settings: SnapshotBackupGuideSupport.storageSettings
        )
        .watchGuideEntry()
    }

    private var isS3ConfigurationComplete: Bool {
        let endpointText = appConfig.syncBackupUploadEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let endpoint = URL(string: endpointText),
              let scheme = endpoint.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return false
        }
        return !appConfig.syncBackupS3Region.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !appConfig.syncBackupS3Bucket.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !appConfig.syncBackupS3AccessKeyID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !appConfig.syncBackupS3SecretAccessKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func s3UploadConfiguration() -> S3CompatibleUploadConfiguration? {
        let trimmed = appConfig.syncBackupUploadEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let endpoint = URL(string: trimmed),
              let scheme = endpoint.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }
        return S3CompatibleUploadConfiguration(
            endpoint: endpoint,
            region: appConfig.syncBackupS3Region,
            bucket: appConfig.syncBackupS3Bucket,
            keyPrefix: appConfig.syncBackupS3KeyPrefix,
            accessKeyID: appConfig.syncBackupS3AccessKeyID,
            secretAccessKey: appConfig.syncBackupS3SecretAccessKey,
            sessionToken: appConfig.syncBackupS3SessionToken
        )
    }
}

private struct WatchRemoteSnapshotBrowserView: View {
    let configuration: S3CompatibleUploadConfiguration

    @State private var snapshots: [S3CompatibleRemoteSnapshot] = []
    @State private var isLoading = false
    @State private var errorMessage: String?

    var body: some View {
        List {
            Section {
                Button {
                    Task {
                        await loadSnapshots()
                    }
                } label: {
                    Label(NSLocalizedString("刷新", comment: ""), systemImage: "arrow.clockwise")
                }
                .disabled(isLoading)
            }

            if isLoading {
                Section {
                    HStack {
                        ProgressView()
                        Text(NSLocalizedString("正在读取远端快照…", comment: ""))
                            .etFont(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section {
                if snapshots.isEmpty && !isLoading {
                    Label(NSLocalizedString("未找到远端快照", comment: ""), systemImage: "tray")
                        .etFont(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(snapshots) { snapshot in
                        NavigationLink {
                            WatchRemoteSnapshotDetailView(
                                snapshot: snapshot,
                                configuration: configuration
                            )
                        } label: {
                            Label(snapshot.fileName, systemImage: "doc")
                                .lineLimit(2)
                        }
                    }
                }
            } footer: {
                Text(NSLocalizedString("只显示当前路径下的 .elsbackup 快照。", comment: ""))
                    .etFont(.caption2)
                    .foregroundStyle(.secondary)
            }

            if let errorMessage, !errorMessage.isEmpty {
                Section(NSLocalizedString("快照操作失败", comment: "")) {
                    Text(errorMessage)
                        .etFont(.caption2)
                        .foregroundStyle(.red)
                }
            }
        }
        .navigationTitle(NSLocalizedString("历史归档", comment: ""))
        .guideSettingsPageContext(
            id: "snapshot-backup-archives",
            title: NSLocalizedString("远端快照", comment: ""),
            documents: SnapshotBackupGuideSupport.documents,
            settings: [
                .readOnly("loading", label: NSLocalizedString("正在读取远端快照…", comment: ""), value: { .bool(isLoading) }),
                .readOnly("count", label: NSLocalizedString("远端快照", comment: ""), value: { .int(snapshots.count) })
            ]
        )
        .watchGuideEntry()
        .task {
            guard snapshots.isEmpty else { return }
            await loadSnapshots()
        }
    }

    @MainActor
    private func loadSnapshots() async {
        isLoading = true
        errorMessage = nil
        do {
            snapshots = try await SyncPackageUploadService.listRemoteSnapshots(s3: configuration)
            isLoading = false
        } catch {
            isLoading = false
            errorMessage = error.localizedDescription
        }
    }
}

private struct WatchRemoteSnapshotDetailView: View {
    let snapshot: S3CompatibleRemoteSnapshot
    let configuration: S3CompatibleUploadConfiguration

    @State private var isDownloading = false
    @State private var isRestoring = false
    @State private var downloadProgress: SyncPackageDownloadProgress?
    @State private var errorMessage: String?
    @State private var statusMessage: String?
    @State private var restorePassword = ""
    @State private var pendingEncryptedSnapshotURL: URL?
    @State private var pendingSnapshotInspection: SnapshotRestoreService.InspectionResult?

    var body: some View {
        List {
            Section(NSLocalizedString("远端快照", comment: "")) {
                LabeledContent(NSLocalizedString("文件名", comment: "")) {
                    Text(snapshot.fileName)
                        .multilineTextAlignment(.trailing)
                }

                if let byteSize = snapshot.byteSize {
                    LabeledContent(NSLocalizedString("大小", comment: "")) {
                        Text(StorageUtility.formatSize(byteSize))
                    }
                }

                if let lastModified = snapshot.lastModified {
                    LabeledContent(NSLocalizedString("修改时间", comment: "")) {
                        Text(lastModified.formatted(date: .abbreviated, time: .shortened))
                    }
                }
            }

            Section {
                Button {
                    downloadSnapshotForRestore()
                } label: {
                    HStack {
                        Spacer()
                        if isDownloading || isRestoring {
                            ProgressView()
                                .padding(.trailing, 4)
                        }
                        Label(downloadButtonTitle, systemImage: "tray.and.arrow.down")
                        Spacer()
                    }
                }
                .disabled(isDownloading || isRestoring)

                if let downloadProgress {
                    WatchSnapshotDownloadProgressView(progress: downloadProgress)
                }

                if pendingEncryptedSnapshotURL != nil {
                    Text(snapshotPasswordPromptMessage)
                        .etFont(.caption2)
                        .foregroundStyle(.secondary)

                    SecureField(NSLocalizedString("密码", comment: ""), text: $restorePassword.watchKeyboardNewlineBinding())
                        .textContentType(.password)

                    Button(role: .destructive) {
                        restorePendingEncryptedSnapshot()
                    } label: {
                        HStack {
                            Spacer()
                            Label(NSLocalizedString("恢复", comment: ""), systemImage: "arrow.counterclockwise")
                            Spacer()
                        }
                    }
                    .disabled(restorePassword.isEmpty || isRestoring)

                    Button(NSLocalizedString("取消", comment: "")) {
                        clearPendingEncryptedSnapshot()
                    }
                    .disabled(isRestoring)
                }
            } footer: {
                Text(NSLocalizedString("下载后会先检查快照；如需密码，会在恢复前提示输入。", comment: ""))
                    .etFont(.caption2)
                    .foregroundStyle(.secondary)
            }

            if let statusMessage, !statusMessage.isEmpty {
                Section(NSLocalizedString("状态", comment: "")) {
                    Text(statusMessage)
                        .etFont(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            if let errorMessage, !errorMessage.isEmpty {
                Section(NSLocalizedString("快照操作失败", comment: "")) {
                    Text(errorMessage)
                        .etFont(.caption2)
                        .foregroundStyle(.red)
                }
            }
        }
        .navigationTitle(snapshot.fileName)
        .guideSettingsPageContext(
            id: "snapshot-backup-archive-detail",
            title: NSLocalizedString("远端快照", comment: ""),
            documents: SnapshotBackupGuideSupport.documents,
            settings: [
                .readOnly("file_name", label: NSLocalizedString("文件名", comment: ""), value: { .string(snapshot.fileName) }),
                .readOnly("downloading", label: NSLocalizedString("正在下载快照…", comment: ""), value: { .bool(isDownloading) }),
                .readOnly("restoring", label: NSLocalizedString("正在恢复…", comment: ""), value: { .bool(isRestoring) }),
                .writeOnlyString("restore_password", label: NSLocalizedString("密码", comment: ""), isConfigured: { !restorePassword.isEmpty }, set: { restorePassword = $0 })
            ]
        )
        .watchGuideEntry()
        .onDisappear {
            clearPendingEncryptedSnapshot()
        }
    }

    private var downloadButtonTitle: String {
        if isRestoring {
            return NSLocalizedString("正在恢复…", comment: "")
        }
        if isDownloading {
            return NSLocalizedString("正在下载快照…", comment: "")
        }
        return NSLocalizedString("下载并恢复", comment: "")
    }

    private var snapshotPasswordPromptMessage: String {
        switch pendingSnapshotInspection?.encryptionMode {
        case .simplePassword:
            return NSLocalizedString("此快照使用简单密码加密，请输入导出时设置的密码。", comment: "")
        case .pbkdf2Strong:
            return NSLocalizedString("此快照使用高强度派生加密，请输入导出时设置的密码。", comment: "")
        case .none:
            return NSLocalizedString("此快照已加密，请输入导出时设置的密码。", comment: "")
        }
    }

    private func downloadSnapshotForRestore() {
        let objectKey = snapshot.key
        let uploadConfiguration = configuration

        isDownloading = true
        isRestoring = false
        downloadProgress = snapshot.byteSize.map {
            SyncPackageDownloadProgress(bytesReceived: 0, totalBytes: $0)
        }
        errorMessage = nil
        statusMessage = NSLocalizedString("正在下载快照…", comment: "")
        clearPendingEncryptedSnapshot()

        Task.detached(priority: .userInitiated) {
            var stagedSnapshotURL: URL?
            do {
                let downloadedURL = try await SyncPackageUploadService.downloadRemoteSnapshot(
                    objectKey: objectKey,
                    s3: uploadConfiguration,
                    progress: { progress in
                        Task { @MainActor in
                            downloadProgress = progress
                        }
                    }
                )
                let stagedURL = try WatchSnapshotFileWriter.stageSnapshotForRestore(downloadedURL)
                try? FileManager.default.removeItem(at: downloadedURL)
                stagedSnapshotURL = stagedURL
                let inspection = try SnapshotRestoreService.inspectSnapshot(at: stagedURL)

                await MainActor.run {
                    isDownloading = false
                    downloadProgress = nil
                    if inspection.requiresPassword {
                        pendingEncryptedSnapshotURL = stagedURL
                        pendingSnapshotInspection = inspection
                        restorePassword = ""
                        statusMessage = NSLocalizedString("请输入快照密码后恢复。", comment: "")
                    } else {
                        restoreSnapshot(from: stagedURL, password: nil, removeWhenFinished: true)
                    }
                }
            } catch {
                if let stagedSnapshotURL {
                    try? FileManager.default.removeItem(at: stagedSnapshotURL)
                }
                await MainActor.run {
                    isDownloading = false
                    downloadProgress = nil
                    errorMessage = error.localizedDescription
                    statusMessage = nil
                }
            }
        }
    }

    private func restorePendingEncryptedSnapshot() {
        guard let pendingEncryptedSnapshotURL else { return }
        let password = restorePassword
        self.pendingEncryptedSnapshotURL = nil
        pendingSnapshotInspection = nil
        restorePassword = ""
        restoreSnapshot(from: pendingEncryptedSnapshotURL, password: password, removeWhenFinished: true)
    }

    private func restoreSnapshot(
        from fileURL: URL,
        password: String?,
        removeWhenFinished: Bool
    ) {
        isRestoring = true
        errorMessage = nil
        statusMessage = nil

        Task.detached(priority: .userInitiated) {
            defer {
                if removeWhenFinished {
                    try? FileManager.default.removeItem(at: fileURL)
                }
            }

            do {
                try SnapshotRestoreService.restoreSnapshot(from: fileURL, password: password)
                await MainActor.run {
                    AppConfigStore.shared.reloadFromPersistentStore()
                    isRestoring = false
                    statusMessage = NSLocalizedString("快照已恢复。若当前界面仍显示旧数据，请返回聊天列表后重新进入。", comment: "")
                }
            } catch {
                await MainActor.run {
                    isRestoring = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func clearPendingEncryptedSnapshot() {
        if let pendingEncryptedSnapshotURL {
            try? FileManager.default.removeItem(at: pendingEncryptedSnapshotURL)
        }
        pendingEncryptedSnapshotURL = nil
        pendingSnapshotInspection = nil
        restorePassword = ""
    }
}

private struct WatchSnapshotUploadProgressView: View {
    let progress: SyncPackageUploadProgress
    let destinationKind: SnapshotUploadManager.DestinationKind?

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text(WebDAVSnapshotProgressFormatter.uploadProgressTitle(for: destinationKind))
                Spacer()
                Text(String(format: "%d%%", progress.displayPercentage))
                    .monospacedDigit()
            }
            .etFont(.caption2)

            ProgressView(value: progress.fractionCompleted)

            Text(progressText)
                .etFont(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var progressText: String {
        WebDAVSnapshotProgressFormatter.uploadDetailText(for: progress)
    }
}

private enum WatchSnapshotFileWriter {
    nonisolated static func encryptSnapshotInPlace(
        _ snapshotURL: URL,
        password: String,
        useStrongDerivation: Bool
    ) throws {
        let plainData = try Data(contentsOf: snapshotURL)
        let encryptedData = useStrongDerivation
            ? try SnapshotEncryptor.encryptStrongPassword(data: plainData, password: password)
            : try SnapshotEncryptor.encryptSimplePassword(data: plainData, password: password)
        try encryptedData.write(to: snapshotURL, options: .atomic)
    }

    nonisolated static func stageSnapshotForRestore(_ sourceURL: URL) throws -> URL {
        let fileManager = FileManager.default
        let importDirectory = temporaryImportDirectory
        try fileManager.createDirectory(at: importDirectory, withIntermediateDirectories: true)
        let destinationURL = importDirectory
            .appendingPathComponent("ETOS-Snapshot-\(UUID().uuidString)", isDirectory: false)
            .appendingPathExtension(SnapshotBuilder.fileExtension)

        let isSecurityScoped = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if isSecurityScoped {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }

        try fileManager.copyItem(at: sourceURL, to: destinationURL)
        return destinationURL
    }

    nonisolated static func downloadSnapshotForRestore(
        from sourceURL: URL,
        progress: SyncPackageUploadService.DownloadProgressHandler? = nil
    ) async throws -> URL {
        var request = URLRequest(url: sourceURL)
        request.timeoutInterval = NetworkSessionConfiguration.minimumRequestTimeout
        let (downloadedURL, response) = try await SyncPackageUploadService.downloadTemporaryFile(
            request: request,
            progress: progress
        )
        defer { try? FileManager.default.removeItem(at: downloadedURL) }
        if let httpResponse = response as? HTTPURLResponse,
           !(200..<300).contains(httpResponse.statusCode) {
            throw NSError(domain: "ETOSWatchSnapshotRestore", code: httpResponse.statusCode, userInfo: [
                NSLocalizedDescriptionKey: String(
                    format: NSLocalizedString("下载快照失败（HTTP %d）。", comment: ""),
                    httpResponse.statusCode
                )
            ])
        }
        return try stageSnapshotForRestore(downloadedURL)
    }

    nonisolated static func cleanupTemporaryImportFiles() {
        try? FileManager.default.removeItem(at: temporaryImportDirectory)
    }

    private nonisolated static var temporaryImportDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("ETOSWatchSnapshotImports", isDirectory: true)
    }
}
