import Dispatch
import Foundation
#if os(iOS)
import UIKit
#endif

final class LocalLLMMemoryPressureMonitor: @unchecked Sendable {
    static let shared = LocalLLMMemoryPressureMonitor {
        // 原生入口依次释放 KV、模型权重和语音模型缓存。
        LocalLLMEngine.shared.clearModelCache()
    }

    #if os(iOS)
    private let center: NotificationCenter
    private let observer: NSObjectProtocol
    #else
    private let source: DispatchSourceMemoryPressure
    #endif

    init(
        executor: LocalLLMExecutor = .inference,
        center: NotificationCenter = .default,
        clearCaches: @escaping @Sendable () -> Void
    ) {
        // 当前调用归还上下文后再清理，以免推理结束时把刚回收的 KV 重新存入缓存。
        let onPressure: @Sendable () -> Void = { executor.submit(cacheCleanup: true, clearCaches) }
        #if os(iOS)
        self.center = center
        observer = center.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil
        ) { _ in onPressure() }
        #else
        source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical], queue: .global(qos: .utility)
        )
        source.setEventHandler(handler: onPressure)
        source.activate()
        #endif
    }

    deinit {
        #if os(iOS)
        center.removeObserver(observer)
        #else
        source.cancel()
        #endif
    }
}
