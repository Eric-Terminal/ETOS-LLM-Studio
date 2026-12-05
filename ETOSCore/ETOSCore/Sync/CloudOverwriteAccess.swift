import Foundation

/// 先关闭新请求入口，让已经取得许可的请求完成取消收尾，再开始备份。
final class CloudOverwriteAccess: @unchecked Sendable {
    static let shared = CloudOverwriteAccess()
    @TaskLocal static var owner: UUID?

    private let lock = NSLock()
    private var operation: UUID?
    private var activeMutations = 0
    private var writesSealed = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    var allowsMutation: Bool {
        lock.withLock { operation == nil || operation == Self.owner }
    }

    func begin() -> UUID? {
        lock.withLock {
            guard operation == nil else { return nil }
            let id = UUID()
            operation = id
            return id
        }
    }

    func finish(_ id: UUID) {
        lock.withLock {
            guard operation == id else { return }
            operation = nil
            writesSealed = false
        }
    }

    /// 取消生成时允许已接纳的请求写入尾帧。封存后只有覆盖任务可以再登记写操作。
    func sealWrites(_ id: UUID) {
        lock.withLock { if operation == id { writesSealed = true } }
    }

    func admitPersistenceWrite() -> Bool {
        lock.withLock {
            guard !writesSealed || operation == Self.owner else { return false }
            activeMutations += 1
            return true
        }
    }

    func admitMutation() -> Bool {
        lock.withLock {
            guard operation == nil || operation == Self.owner else { return false }
            activeMutations += 1
            return true
        }
    }

    func finishMutation() {
        let ready = lock.withLock {
            activeMutations -= 1
            guard activeMutations == 0 else { return [CheckedContinuation<Void, Never>]() }
            defer { waiters.removeAll() }
            return waiters
        }
        for waiter in ready { waiter.resume() }
    }

    func waitForMutations() async {
        await withCheckedContinuation { continuation in
            let ready = lock.withLock {
                guard activeMutations != 0 else { return true }
                waiters.append(continuation)
                return false
            }
            if ready { continuation.resume() }
        }
    }
}
