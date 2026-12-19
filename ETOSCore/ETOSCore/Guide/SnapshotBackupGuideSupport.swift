import SwiftUI

/// 各端共用备份字段白名单；保存、上传与覆盖恢复仍由用户在原生页面发起。
@MainActor
public enum SnapshotBackupGuideSupport {
    public static var documents: [GuideDocumentReference] {
        [GuideDocumentReference(id: "snapshot-backup", title: NSLocalizedString("快照备份", comment: ""))]
    }

    public static func draftSettings(
        kind: Binding<SnapshotBuilder.BackupKind>,
        encrypted: Binding<Bool>,
        strongDerivation: Binding<Bool>,
        password: Binding<String>,
        confirmation: Binding<String>
    ) -> [GuidePageSetting] {
        [
            .readOnly("requires_manual_action", label: NSLocalizedString("保存快照", comment: ""), value: { .bool(true) }),
            .string("snapshot_kind", label: NSLocalizedString("快照类型", comment: ""), allowedValues: ["database", "full"], get: {
                kind.wrappedValue.rawValue
            }, set: { if let value = SnapshotBuilder.BackupKind(rawValue: $0) { kind.wrappedValue = value } }),
            .bool("encrypted", label: NSLocalizedString("设置密码", comment: ""), get: { encrypted.wrappedValue }, set: { encrypted.wrappedValue = $0 }),
            .bool("strong_derivation", label: NSLocalizedString("高强度派生", comment: ""), get: { strongDerivation.wrappedValue }, set: { strongDerivation.wrappedValue = $0 }),
            .writeOnlyString("password", label: NSLocalizedString("密码", comment: ""), isConfigured: { !password.wrappedValue.isEmpty }, set: { password.wrappedValue = $0 }),
            .writeOnlyString("password_confirmation", label: NSLocalizedString("确认密码", comment: ""), isConfigured: { !confirmation.wrappedValue.isEmpty }, set: { confirmation.wrappedValue = $0 }),
            .bool("s3_enabled", label: NSLocalizedString("启用 S3/R2 保存", comment: ""), get: { AppConfigStore.shared.syncBackupS3Enabled }, set: { AppConfigStore.shared.syncBackupS3Enabled = $0 }),
            .bool("webdav_enabled", label: NSLocalizedString("启用 WebDAV 保存", comment: ""), get: { AppConfigStore.shared.syncBackupWebDAVEnabled }, set: { AppConfigStore.shared.syncBackupWebDAVEnabled = $0 }),
            .readOnly("upload_state", label: NSLocalizedString("状态", comment: ""), value: {
                switch SnapshotUploadManager.shared.state {
                case .idle: return .string("idle")
                case .preparing: return .string("preparing")
                case .uploading: return .string("uploading")
                case .succeeded: return .string("succeeded")
                case .failed: return .string("failed")
                }
            }),
            .readOnly("upload_percentage", label: NSLocalizedString("上传进度", comment: ""), value: {
                if case .succeeded = SnapshotUploadManager.shared.state { return .int(100) }
                return .int(SnapshotUploadManager.shared.progress?.displayPercentage ?? 0)
            })
        ]
    }

    public static var webdavIntroDetails: String {
        NSLocalizedString("填写 WebDAV 服务器地址和备份目录。坚果云等服务需要应用专用密码。测试连接会逐级创建缺失的目录。上传后可在历史归档中下载恢复或删除快照。建议使用 HTTPS，并单独设置快照密码。", comment: "")
    }

    public static var webdavIntroSummary: String {
        NSLocalizedString("查看常见 WebDAV 服务的地址格式、应用专用密码和备份目录说明。", comment: "WebDAV 配置介绍摘要")
    }

    public static var webdavTutorialDetails: String {
        [
            NSLocalizedString("常见 WebDAV 服务器地址写法：", comment: "WebDAV 教程标题"),
            NSLocalizedString("• 坚果云：填写 https://dav.jianguoyun.com/dav/，并设置备份目录（例如 ETOS-Backups）。坚果云不支持直接写入根目录，且密码必须使用网页端「安全选项 → 第三方应用管理」生成的应用专用密码，填写登录密码会返回 401。", comment: "WebDAV 坚果云说明"),
            NSLocalizedString("• Nextcloud：填写 https://你的域名/remote.php/dav/files/你的用户名/。若开启了两步验证，请在「安全 → 设备和会话」中创建应用密码。", comment: "WebDAV Nextcloud 说明"),
            NSLocalizedString("• 群晖 Synology / Alist / 自建 NAS：填写开启 WebDAV 后的服务地址（例如 https://nas.example.com:5006/ 或 https://alist.example.com/dav/），并确认账号具备目标目录的读写和新建目录权限。", comment: "WebDAV NAS 说明"),
            NSLocalizedString("备份目录与安全提示：\n• 备份目录留空时会直接保存在服务器地址指向的位置；填写多级目录（例如 Backups/ETOS）时，测试连接和上传会自动逐级创建缺失目录。\n• 匿名 WebDAV 服务可将用户名和密码都留空。\n• 建议优先使用 HTTPS，并为快照单独设置加密密码。", comment: "WebDAV 目录与安全说明")
        ].joined(separator: "\n\n")
    }

    public static var webdavStorageSettings: [GuidePageSetting] {
        let store = AppConfigStore.shared
        return [
            .string("webdav_endpoint", label: NSLocalizedString("WebDAV 服务器地址", comment: ""), get: {
                // 用户可能误把含凭据的链接粘进地址栏，校验前也不能交给向导。
                let address = store.syncBackupWebDAVEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let parts = URLComponents(string: address), parts.host != nil,
                      parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else { return "" }
                return address
            }, set: { store.syncBackupWebDAVEndpoint = $0 }),
            .string("webdav_path", label: NSLocalizedString("备份目录（可选）", comment: ""), get: { store.syncBackupWebDAVPath }, set: { store.syncBackupWebDAVPath = $0 }),
            .string("webdav_username", label: NSLocalizedString("用户名", comment: ""), get: { store.syncBackupWebDAVUsername }, set: { store.syncBackupWebDAVUsername = $0 }),
            .writeOnlyString("webdav_password", label: NSLocalizedString("密码或应用专用密码", comment: ""), isConfigured: { !store.syncBackupWebDAVPassword.isEmpty }, set: { store.syncBackupWebDAVPassword = $0 }),
            .readOnly("requires_manual_action", label: NSLocalizedString("测试连接", comment: ""), value: { .bool(true) })
        ]
    }

    public static var storageSettings: [GuidePageSetting] {
        let store = AppConfigStore.shared
        return [
            .string("endpoint", label: NSLocalizedString("对象存储 Endpoint", comment: ""), get: { store.syncBackupUploadEndpoint }, set: { store.syncBackupUploadEndpoint = $0 }),
            .string("region", label: NSLocalizedString("auto 或 us-east-1", comment: ""), get: { store.syncBackupS3Region }, set: { store.syncBackupS3Region = $0 }),
            .string("bucket", label: NSLocalizedString("存储桶名称", comment: ""), get: { store.syncBackupS3Bucket }, set: { store.syncBackupS3Bucket = $0 }),
            .string("key_prefix", label: NSLocalizedString("备份路径前缀（可选）", comment: ""), get: { store.syncBackupS3KeyPrefix }, set: { store.syncBackupS3KeyPrefix = $0 }),
            .writeOnlyString("access_key_id", label: NSLocalizedString("Access Key ID", comment: ""), isConfigured: { !store.syncBackupS3AccessKeyID.isEmpty }, set: { store.syncBackupS3AccessKeyID = $0 }),
            .writeOnlyString("secret_access_key", label: NSLocalizedString("Secret Access Key", comment: ""), isConfigured: { !store.syncBackupS3SecretAccessKey.isEmpty }, set: { store.syncBackupS3SecretAccessKey = $0 }),
            .writeOnlyString("session_token", label: NSLocalizedString("Session Token（可选）", comment: ""), isConfigured: { !store.syncBackupS3SessionToken.isEmpty }, set: { store.syncBackupS3SessionToken = $0 })
        ]
    }
}
