// ============================================================================
// WebDAVSnapshotArchives.swift
// ============================================================================
// ETOSCore
//
// WebDAV 远端快照列表与详情页共享状态模型、后台数据预计算及临时文件托管。
// ============================================================================

import Combine
import Foundation

/// 已在后台完成大小与时间格式化的远端快照展示行，确保 UI 渲染链路零格式化开销。
public struct WebDAVArchiveRow: Identifiable, Equatable, Sendable {
    public let snapshot: WebDAVRemoteSnapshot
    public let size: String?
    public let modified: String?
    public let summary: String
    public var id: String { snapshot.id }

    public init(snapshot: WebDAVRemoteSnapshot, size: String?, modified: String?, summary: String) {
        self.snapshot = snapshot
        self.size = size
        self.modified = modified
        self.summary = summary
    }
}

/// 统一的传输进度展示文案格式化工具。
public enum WebDAVSnapshotProgressFormatter {
    public static func downloadDetailText(for progress: SyncPackageDownloadProgress?) -> String {
        guard let progress else {
            return NSLocalizedString("正在下载快照…", comment: "")
        }
        if progress.totalBytes > 0 {
            return String(
                format: NSLocalizedString("已下载 %@ / %@", comment: ""),
                StorageUtility.formatTransferSize(progress.bytesReceived),
                StorageUtility.formatTransferSize(progress.totalBytes)
            )
        }
        if progress.bytesReceived > 0 {
            return String(
                format: NSLocalizedString("已下载 %@", comment: ""),
                StorageUtility.formatTransferSize(progress.bytesReceived)
            )
        }
        return NSLocalizedString("正在下载快照…", comment: "")
    }

    public static func uploadDetailText(for progress: SyncPackageUploadProgress) -> String {
        String(
            format: NSLocalizedString("已上传 %@ / %@", comment: ""),
            StorageUtility.formatTransferSize(progress.bytesSent),
            StorageUtility.formatTransferSize(progress.totalBytes)
        )
    }

    public static func uploadProgressTitle(for destinationKind: SnapshotUploadManager.DestinationKind?) -> String {
        guard let destinationKind else {
            return NSLocalizedString("上传进度", comment: "")
        }
        return String(
            format: NSLocalizedString("正在上传到 %@", comment: "带目标的上传进度标题"),
            destinationKind.displayName
        )
    }
}

/// 远端 WebDAV 快照列表状态模型，负责后台预计算列表行与行级删除同步。
@MainActor
public final class WebDAVSnapshotArchivesModel: ObservableObject {
    @Published public private(set) var rows: [WebDAVArchiveRow] = []
    @Published public private(set) var isLoading = false
    @Published public private(set) var hasLoadedOnce = false
    @Published public private(set) var errorMessage: String?
    @Published public private(set) var deletingRowID: String?
    @Published public var deleteErrorMessage: String?

    public init() {}

    public func load(_ configuration: WebDAVUploadConfiguration, force: Bool = false) async {
        if isLoading { return }
        if !force && hasLoadedOnce && errorMessage == nil { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let snapshots = try await WebDAVSnapshotService.listRemoteSnapshots(webdav: configuration)
            let prepared = await Task.detached(priority: .userInitiated) {
                snapshots.map { snapshot in
                    let size = snapshot.byteSize.map { StorageUtility.formatSize($0) }
                    let date = snapshot.lastModified.map { $0.formatted(date: .abbreviated, time: .shortened) }
                    return WebDAVArchiveRow(
                        snapshot: snapshot,
                        size: size,
                        modified: date,
                        summary: [size, date].compactMap { $0 }.joined(separator: " · ")
                    )
                }
            }.value
            try Task.checkCancellation()
            rows = prepared
            hasLoadedOnce = true
        } catch {
            if !Task.isCancelled {
                errorMessage = error.localizedDescription
                hasLoadedOnce = true
            }
        }
    }

    @discardableResult
    public func delete(_ row: WebDAVArchiveRow, configuration: WebDAVUploadConfiguration) async -> Bool {
        guard deletingRowID == nil else { return false }
        deletingRowID = row.id
        deleteErrorMessage = nil
        defer { deletingRowID = nil }

        do {
            try await WebDAVSnapshotService.deleteRemoteSnapshot(
                remotePath: row.snapshot.remotePath,
                webdav: configuration
            )
            removeRow(id: row.id)
            return true
        } catch {
            if !Task.isCancelled {
                deleteErrorMessage = error.localizedDescription
            }
            return false
        }
    }

    public func removeRow(id: String) {
        rows.removeAll { $0.id == id }
    }
}

/// 远端 WebDAV 快照详情页状态模型，负责下载进度、取消、删除及临时恢复文件生命周期管理。
@MainActor
public final class WebDAVSnapshotDetailModel: ObservableObject {
    /// 恢复面板持有该句柄直至关闭，确保密码输入与恢复期间文件不被提前删除，关闭或取消后自动清理。
    public final class DownloadedSnapshot: Identifiable {
        public let id = UUID()
        public let url: URL

        init(url: URL) {
            self.url = url
        }

        deinit {
            let fileURL = url
            Task.detached(priority: .utility) {
                try? FileManager.default.removeItem(at: fileURL)
            }
        }
    }

    @Published public var incoming: DownloadedSnapshot?
    @Published public private(set) var progress: SyncPackageDownloadProgress?
    @Published public private(set) var isDownloading = false
    @Published public private(set) var isDeleting = false
    @Published public private(set) var errorMessage: String?

    private var downloadTask: Task<Void, Never>?
    private var operationID = UUID()

    public init() {}

    public var isBusy: Bool {
        isDownloading || isDeleting
    }

    public func download(_ row: WebDAVArchiveRow, configuration: WebDAVUploadConfiguration) {
        guard !isBusy else { return }
        let id = UUID()
        operationID = id
        isDownloading = true
        errorMessage = nil
        let expectedTotalBytes = (row.snapshot.byteSize ?? 0) > 0 ? row.snapshot.byteSize : nil
        if let expectedTotalBytes {
            progress = SyncPackageDownloadProgress(bytesReceived: 0, totalBytes: expectedTotalBytes)
        } else {
            progress = nil
        }

        downloadTask?.cancel()
        downloadTask = Task { [weak self] in
            do {
                let url = try await WebDAVSnapshotService.downloadRemoteSnapshot(
                    remotePath: row.snapshot.remotePath,
                    webdav: configuration,
                    progress: { [weak self] value in
                        Task { @MainActor [weak self] in
                            guard let self, self.operationID == id, self.isDownloading else { return }
                            if value.totalBytes <= 0, let expectedTotalBytes, value.bytesReceived <= expectedTotalBytes {
                                self.progress = SyncPackageDownloadProgress(
                                    bytesReceived: value.bytesReceived,
                                    totalBytes: expectedTotalBytes
                                )
                            } else {
                                self.progress = value
                            }
                        }
                    }
                )
                // 即使任务刚被取消或页面已释放，局部变量 file 走出作用域后也会通过 deinit 清理临时文件。
                let file = DownloadedSnapshot(url: url)
                guard let self, !Task.isCancelled, self.operationID == id else { return }
                self.incoming = file
            } catch {
                if !Task.isCancelled, self?.operationID == id {
                    self?.errorMessage = error.localizedDescription
                }
            }
            if self?.operationID == id {
                self?.isDownloading = false
                self?.progress = nil
            }
        }
    }

    public func cancelDownload() {
        operationID = UUID()
        downloadTask?.cancel()
        downloadTask = nil
        isDownloading = false
        progress = nil
    }

    public func clearIncoming() {
        incoming = nil
    }

    public func delete(_ row: WebDAVArchiveRow, configuration: WebDAVUploadConfiguration) async -> Bool {
        guard !isBusy else { return false }
        isDeleting = true
        errorMessage = nil
        defer { isDeleting = false }

        do {
            try await WebDAVSnapshotService.deleteRemoteSnapshot(
                remotePath: row.snapshot.remotePath,
                webdav: configuration
            )
            return true
        } catch {
            if !Task.isCancelled {
                errorMessage = error.localizedDescription
            }
            return false
        }
    }

    deinit {
        downloadTask?.cancel()
    }
}
