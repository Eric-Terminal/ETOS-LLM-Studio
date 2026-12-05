import Darwin
import Dispatch
import Foundation
import Testing
#if os(iOS)
import UIKit
#endif
@testable import ETOSCore

@Suite("本地模型后台执行与内存压力")
struct LocalLLMExecutorTests {
    @Test("原生工作线程具有独立的大栈，返回值能传回调用方")
    func nativeThreadStack() async throws {
        let size = try await LocalLLMExecutor().run { _ in
            #expect(!Thread.isMainThread)
            return pthread_get_stacksize_np(pthread_self())
        }
        #expect(size >= 8 * 1024 * 1024)
    }

    @Test("同步错误保留原始错误类型和内容")
    func propagatesError() async {
        enum Failure: Error, Equatable { case invalidModel(Int) }
        await #expect(throws: Failure.invalidModel(184)) {
            try await LocalLLMExecutor().run { _ -> Void in throw Failure.invalidModel(184) }
        }
    }

    @Test("已取消的请求不会进入原生调用")
    func cancelledBeforeSubmission() async {
        let start = AsyncStream<Void>.makeStream()
        let task = Task {
            var iterator = start.stream.makeAsyncIterator()
            _ = await iterator.next()
            try await LocalLLMExecutor().run { _ -> Void in
                Issue.record("已取消的请求仍然开始执行")
            }
        }
        task.cancel()
        start.continuation.finish()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test("执行中取消会传给同步回调，并丢弃已经取消的返回值")
    func cancellationDuringExecution() async {
        let started = AsyncStream<Void>.makeStream()
        let resume = DispatchSemaphore(value: 0)
        let task = Task {
            try await LocalLLMExecutor().run { state in
                started.continuation.yield(())
                #expect(resume.wait(timeout: .now() + 5) == .success)
                #expect(state.isCancelled())
                return 42
            }
        }
        var iterator = started.stream.makeAsyncIterator()
        _ = await iterator.next()
        task.cancel()
        resume.signal()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }

    @Test("当前推理完成后只回收一次缓存，随后才加载排队模型")
    func cacheCleanupOrder() async throws {
        let executor = LocalLLMExecutor()
        let started = AsyncStream<Void>.makeStream()
        let events = AsyncStream<String>.makeStream()
        let resume = DispatchSemaphore(value: 0)
        executor.submit {
            started.continuation.yield(())
            #expect(resume.wait(timeout: .now() + 5) == .success)
            events.continuation.yield("归还上下文")
        }
        var iterator = started.stream.makeAsyncIterator()
        _ = await iterator.next()
        executor.submit { events.continuation.yield("加载新模型") }
        for _ in 0..<2 {
            executor.submit(cacheCleanup: true) { events.continuation.yield("回收缓存") }
        }
        resume.signal()
        try await executor.run { _ in events.continuation.finish() }
        var order: [String] = []
        for await event in events.stream { order.append(event) }
        #expect(order == ["归还上下文", "回收缓存", "加载新模型"])
    }

    #if os(iOS)
    @Test("系统内存警告触发后台清理，监听器释放后停止响应")
    func memoryWarningObservation() async throws {
        let center = NotificationCenter()
        let executor = LocalLLMExecutor()
        let events = AsyncStream<Bool>.makeStream()
        var monitor: LocalLLMMemoryPressureMonitor? = LocalLLMMemoryPressureMonitor(
            executor: executor, center: center
        ) {
            events.continuation.yield(!Thread.isMainThread)
        }
        withExtendedLifetime(monitor) {
            center.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        }
        try await executor.run { _ in }
        monitor = nil
        center.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        try await executor.run { _ in events.continuation.finish() }
        var callbacks: [Bool] = []
        for await event in events.stream { callbacks.append(event) }
        #expect(callbacks == [true])
    }
    #endif
}
