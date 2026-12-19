// ============================================================================
// WebDAVSnapshotStorage.swift
// ============================================================================
// ETOSCore
//
// WebDAV 快照存储配置就绪检查、安全摘要及连接测试共享状态模型。
// ============================================================================

import Combine
import Foundation

/// WebDAV 配置前置校验状态，供各端决定操作按钮启用状态与引导文案。
public enum WebDAVConfigurationReadiness: Equatable, Sendable {
    case ready
    case missingEndpoint
    case missingUsername
}

/// WebDAV 配置摘要；仅在基础地址合法且不含凭据时提取主机名，绝不回显原始 URL。
public enum WebDAVSnapshotConfigSummary: Equatable, Sendable {
    case unconfigured
    case incomplete
    case host(String)
}

public enum WebDAVSnapshotConfigHelper {
    public static func readiness(endpoint: String, username: String, password: String) -> WebDAVConfigurationReadiness {
        let trimmedEndpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedEndpoint.isEmpty else {
            return .missingEndpoint
        }
        if !password.isEmpty && username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .missingUsername
        }
        return .ready
    }

    @MainActor
    public static func readiness(store: AppConfigStore) -> WebDAVConfigurationReadiness {
        readiness(
            endpoint: store.syncBackupWebDAVEndpoint,
            username: store.syncBackupWebDAVUsername,
            password: store.syncBackupWebDAVPassword
        )
    }

    public static func hostSummary(endpoint: String) -> String? {
        let trimmed = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil,
              let host = components.host,
              !host.isEmpty,
              host.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            return nil
        }
        if let port = components.port {
            let isDefaultPort = (scheme == "http" && port == 80) || (scheme == "https" && port == 443)
            if !isDefaultPort {
                return "\(host):\(port)"
            }
        }
        return host
    }

    public static func summary(endpoint: String, username: String, password: String) -> WebDAVSnapshotConfigSummary {
        let trimmedEndpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedEndpoint.isEmpty else {
            return .unconfigured
        }
        guard readiness(endpoint: endpoint, username: username, password: password) == .ready,
              let host = hostSummary(endpoint: trimmedEndpoint) else {
            return .incomplete
        }
        return .host(host)
    }

    @MainActor
    public static func summary(store: AppConfigStore) -> WebDAVSnapshotConfigSummary {
        summary(
            endpoint: store.syncBackupWebDAVEndpoint,
            username: store.syncBackupWebDAVUsername,
            password: store.syncBackupWebDAVPassword
        )
    }

    public static func summaryText(for summary: WebDAVSnapshotConfigSummary) -> String {
        switch summary {
        case .unconfigured:
            return NSLocalizedString("未配置", comment: "WebDAV 配置摘要：未配置")
        case .incomplete:
            return NSLocalizedString("待完善", comment: "WebDAV 配置摘要：待完善")
        case .host(let host):
            return host
        }
    }

    public static func readinessFooterText(for readiness: WebDAVConfigurationReadiness) -> String {
        switch readiness {
        case .missingEndpoint:
            return NSLocalizedString("请先填写 WebDAV 服务器地址。", comment: "WebDAV 测试连接页脚引导")
        case .missingUsername:
            return NSLocalizedString("填写 WebDAV 密码后还需填写用户名。", comment: "")
        case .ready:
            return NSLocalizedString("测试连接会验证访问权限，并自动创建缺失的备份目录。", comment: "WebDAV 测试连接页脚")
        }
    }

    public static func uploadActionTitle(for readiness: WebDAVConfigurationReadiness) -> String {
        switch readiness {
        case .ready:
            return NSLocalizedString("上传到 WebDAV", comment: "")
        case .missingEndpoint:
            return String(
                format: NSLocalizedString("上传到 WebDAV（%@）", comment: "WebDAV 上传入口未就绪状态"),
                NSLocalizedString("未配置", comment: "")
            )
        case .missingUsername:
            return String(
                format: NSLocalizedString("上传到 WebDAV（%@）", comment: "WebDAV 上传入口未就绪状态"),
                NSLocalizedString("待完善", comment: "")
            )
        }
    }
}

/// 三端 WebDAV 设置页共用的连接测试与配置构建状态机。
@MainActor
public final class WebDAVSnapshotStorageModel: ObservableObject {
    public enum ConnectionState: Equatable, Sendable {
        case idle
        case testing
        case connected
        case failed(String)
    }

    @Published public private(set) var connectionState: ConnectionState = .idle
    private var activeOperationID: UUID?
    private var testTask: Task<Void, Never>?

    public init() {}

    public var isTesting: Bool {
        connectionState == .testing
    }

    public func testConnection(store: AppConfigStore) {
        guard !isTesting else { return }
        let target: WebDAVUploadConfiguration
        do {
            target = try WebDAVUploadConfiguration(store: store)
        } catch {
            connectionState = .failed(error.localizedDescription)
            return
        }

        let operationID = UUID()
        activeOperationID = operationID
        connectionState = .testing
        testTask?.cancel()
        testTask = Task { [weak self] in
            do {
                try await WebDAVSnapshotService.testConnection(webdav: target)
                guard let self, self.activeOperationID == operationID, !Task.isCancelled else { return }
                self.connectionState = .connected
                self.activeOperationID = nil
            } catch {
                guard let self, self.activeOperationID == operationID, !Task.isCancelled else { return }
                self.connectionState = .failed(error.localizedDescription)
                self.activeOperationID = nil
            }
        }
    }

    public func buildConfiguration(store: AppConfigStore) -> WebDAVUploadConfiguration? {
        do {
            let configuration = try WebDAVUploadConfiguration(store: store)
            if case .failed = connectionState {
                connectionState = .idle
            }
            return configuration
        } catch {
            connectionState = .failed(error.localizedDescription)
            return nil
        }
    }

    public func reset() {
        cancel()
        connectionState = .idle
    }

    public func cancel() {
        activeOperationID = nil
        testTask?.cancel()
        testTask = nil
        if connectionState == .testing {
            connectionState = .idle
        }
    }

    deinit {
        testTask?.cancel()
    }
}
