import ETOSCore
import Foundation

enum MacStorageMutation: Sendable {
    case cache
    case orphans
    case files([MacStorageFile])
    case restoreQuarantine(id: String, kindName: String)
    case deleteQuarantine(id: String, fileName: String)

    var kind: String {
        switch self {
        case .cache: "cache"
        case .orphans: "orphans"
        case .files: "files"
        case .restoreQuarantine: "restore_quarantine"
        case .deleteQuarantine: "delete_quarantine"
        }
    }

    var title: String {
        switch self {
        case .cache: NSLocalizedString("清理所有缓存", comment: "")
        case .orphans: NSLocalizedString("清理孤立数据", comment: "")
        case .files: NSLocalizedString("删除", comment: "")
        case .restoreQuarantine: NSLocalizedString("恢复此数据库", comment: "")
        case .deleteQuarantine: NSLocalizedString("删除隔离副本", comment: "")
        }
    }

    var isDestructive: Bool {
        switch self {
        case .restoreQuarantine:
            false
        case .cache, .orphans, .files, .deleteQuarantine:
            true
        }
    }

    var count: Int {
        switch self {
        case .files(let files):
            files.count
        case .restoreQuarantine, .deleteQuarantine:
            1
        case .cache, .orphans:
            0
        }
    }

    var confirmationNote: String {
        switch self {
        case .restoreQuarantine(_, let kindName):
            String(
                format: NSLocalizedString("将使用该隔离副本替换当前的%@。若当前数据库包含新记录，系统会先将其归档保留在隔离区。", comment: ""),
                kindName
            )
        case .deleteQuarantine:
            NSLocalizedString("将永久删除所选隔离数据库副本。此操作不可撤销。", comment: "")
        case .cache, .orphans, .files:
            NSLocalizedString("Mac 存储清理确认说明", comment: "")
        }
    }

    func apply(access: StorageFileAccess = .application()) throws -> String {
        switch self {
        case .cache:
            let result = StorageUtility.clearCacheFiles()
            return String(format: NSLocalizedString("已删除 %d 个语音文件和 %d 个图片文件。", comment: ""), result.audioDeleted, result.imageDeleted)
        case .orphans:
            return String(format: NSLocalizedString("已清理：%@", comment: ""), StorageUtility.cleanupAllOrphans().description)
        case .files(let files):
            let manager = FileManager.default
            // 在删除任何文件之前检查整组原件；数据库维护等待期间的变化不能被旧确认覆盖。
            for file in files {
                try access.validateDeletion(file.item.url)
                let attributes = try manager.attributesOfItem(atPath: file.item.url.path)
                let current = FileItem(url: file.item.url, attributes: attributes)
                let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
                guard current.size == file.item.size, current.modificationDate == file.item.modificationDate,
                      current.isDirectory == file.item.isDirectory, inode == file.inode else { throw StorageFileAccessError.changed }
            }
            let result = StorageUtility.deleteFiles(files.map { $0.item.url })
            return String(format: NSLocalizedString("成功删除 %d 个文件，%d 个失败。", comment: ""), result.success, result.failed)
        case .restoreQuarantine(let id, _):
            let result = try Persistence.restoreQuarantinedDatabase(id: id)
            if result.archivedPreviousActiveDatabaseFileName != nil {
                return String(
                    format: NSLocalizedString("%@\n原活动数据库已自动归档保留在隔离区。", comment: ""),
                    result.restoredMessage
                )
            }
            return result.restoredMessage
        case .deleteQuarantine(let id, _):
            try Persistence.deleteQuarantinedDatabase(id: id)
            return NSLocalizedString("已删除隔离数据库副本。", comment: "")
        }
    }
}

struct MacStorageConfirmation: Identifiable {
    let id = UUID()
    let mutation: MacStorageMutation
    let detail: String

    static func files(_ files: [MacStorageFile]) -> Self {
        Self(mutation: .files(files), detail: files.map { $0.item.name }.joined(separator: "\n"))
    }
}
