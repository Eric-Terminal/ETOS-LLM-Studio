import UIKit

/// 一个列表只允许一份排版任务进入 worker。等待中的同项修订原位替换，避免高频输入排队。
@MainActor
final class ChatTextLayoutPipeline {
    private struct Job {
        let token: UUID
        let request: ChatTextLayoutRequest
        let extraHeight: CGFloat?
        let extraWidth: CGFloat
        var visible: Bool
        let deliver: @MainActor (ChatTextLayout) -> Void
    }

    private let worker = ChatMarkdownRenderWorker()
    private weak var layout: ChatMessageListLayout?
    private var pending: [ChatListItem.ID: Job] = [:]
    private var order: [ChatListItem.ID] = []
    private var started: [ChatListItem.ID: TimeInterval] = [:]
    private var active: UUID?
    private var wake: Task<Void, Never>?
    var isInteracting = false {
        didSet { if oldValue != isInteracting { schedule() } }
    }

    init(layout: ChatMessageListLayout) { self.layout = layout }

    @discardableResult
    func submit(
        _ request: ChatTextLayoutRequest, extraHeight: CGFloat? = 0, extraWidth: CGFloat = 0, visible: Bool = true,
        deliver: @escaping @MainActor (ChatTextLayout) -> Void
    ) -> UUID {
        let id = request.key.revision.itemID
        let token = UUID()
        if pending[id] == nil { order.append(id) }
        pending[id] = Job(
            token: token, request: request, extraHeight: extraHeight, extraWidth: extraWidth,
            visible: visible, deliver: deliver
        )
        schedule()
        return token
    }

    func setVisible(_ visible: Bool, id: ChatListItem.ID, token: UUID) {
        guard pending[id]?.token == token else { return }
        pending[id]?.visible = visible
        schedule()
    }

    func cancel(id: ChatListItem.ID, token: UUID) {
        guard pending[id]?.token == token else { return }
        pending[id] = nil
        order.removeAll { $0 == id }
        schedule()
    }

    private func schedule() {
        guard active == nil else { return }
        wake?.cancel()
        wake = nil
        let now = CACurrentMediaTime()
        var wait: TimeInterval?
        // 先服务已上屏的项目。屏外预取只在没有就绪的可见任务时执行。
        var candidate: Job?
        for id in order {
            guard let job = pending[id] else { continue }
            if isInteracting && !job.visible && job.request.isLive { continue }
            let delay = (started[id] ?? 0) + job.request.interval - now
            if delay > 0 {
                wait = min(wait ?? delay, delay)
                continue
            }
            if candidate == nil || job.visible { candidate = job }
            if job.visible { break }
        }
        if let job = candidate {
            let id = job.request.key.revision.itemID
            active = job.token
            if started.count > 64 { started = started.filter { now - $0.value < 0.4 } }
            if job.request.isLive { started[id] = now } else { started[id] = nil }
            let request = job.request
            let token = job.token
            Task { @MainActor [weak self, worker] in
                let result = try? await worker.prepare(request)
                self?.complete(result, id: id, token: token)
            }
            return
        }
        if let wait {
            wake = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(wait)) } catch { return }
                self?.schedule()
            }
        }
    }

    private func complete(_ result: ChatTextLayout?, id: ChatListItem.ID, token: UUID) {
        active = nil
        defer { schedule() }
        guard let job = pending[id], job.token == token else { return }
        if isInteracting && !job.visible && job.request.isLive { return }
        pending[id] = nil
        order.removeAll { $0 == id }
        guard let result, let layout, let snapshot = layout.snapshot, snapshot.accepts(job.request.key.revision),
              let i = snapshot.indexByItemID[id],
              let attributes = layout.layoutAttributesForItem(at: IndexPath(item: i, section: 0)) as? ChatMessageCellAttributes,
              attributes.heightKey == job.request.key else { return }
        if let extra = job.extraHeight {
            layout.updateHeights([result.heightUpdate(extra: extra, extraWidth: job.extraWidth)])
        }
        job.deliver(result)
    }
}
