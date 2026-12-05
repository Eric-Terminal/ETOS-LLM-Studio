import Foundation

/// 同一执行器只在有工作时持有一个大栈线程，排队的请求不额外预留栈空间。
final class LocalLLMExecutor: @unchecked Sendable {
    static let inference = LocalLLMExecutor()

    static var auxiliary: LocalLLMExecutor {
        #if os(watchOS)
        // 手表上的独立模板解析和语音转写也不能与推理同时加载模型。
        return inference
        #else
        return LocalLLMExecutor()
        #endif
    }

    private let lock = NSLock()
    private var pending: [@Sendable () -> Void] = []
    private var pendingCacheCleanup: (@Sendable () -> Void)?
    private var running = false

    func submit(cacheCleanup: Bool = false, _ operation: @escaping @Sendable () -> Void) {
        _ = LocalLLMMemoryPressureMonitor.shared
        lock.lock()
        if cacheCleanup {
            // 压力升级时合并重复回收，并在加载下一个排队模型之前执行。
            pendingCacheCleanup = operation
        } else {
            pending.append(operation)
        }
        let needsThread = !running
        running = true
        lock.unlock()
        guard needsThread else { return }

        let thread = Thread {
            while let job = self.nextJob() {
                autoreleasepool(invoking: job)
            }
        }
        thread.name = "ETOS.LocalLLM"
        thread.qualityOfService = .userInitiated
        // Jinja 模板与工具语法树会递归进入 C++，必须在线程启动前设置栈大小。
        thread.stackSize = 8 * 1024 * 1024
        thread.start()
    }

    private func nextJob() -> (@Sendable () -> Void)? {
        lock.lock()
        defer { lock.unlock() }
        if let cleanup = pendingCacheCleanup {
            pendingCacheCleanup = nil
            return cleanup
        }
        guard !pending.isEmpty else {
            running = false
            return nil
        }
        return pending.removeFirst()
    }

    func run<Value: Sendable>(
        _ operation: @escaping @Sendable (LocalLLMCancellationState) throws -> Value
    ) async throws -> Value {
        let state = LocalLLMCancellationState()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                submit {
                    let result = Result {
                        try state.checkCancellation()
                        return try operation(state)
                    }
                    // 没有原生取消回调的解析或嵌入调用也应丢弃已取消的结果。
                    if state.isCancelled() {
                        continuation.resume(throwing: CancellationError())
                    } else {
                        continuation.resume(with: result)
                    }
                }
            }
        } onCancel: {
            state.cancel()
        }
    }
}

final class LocalLLMCancellationState: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    func isCancelled() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func checkCancellation() throws {
        if isCancelled() { throw CancellationError() }
    }
}
