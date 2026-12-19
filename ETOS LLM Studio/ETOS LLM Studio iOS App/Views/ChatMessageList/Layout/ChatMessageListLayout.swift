import UIKit
import ETOSCore

@MainActor
final class ChatListInvalidationContext: UICollectionViewLayoutInvalidationContext {
    var rebuildGeometry = false
    override var invalidateEverything: Bool { rebuildGeometry || super.invalidateEverything }

    func invalidateBubbles(_ paths: Set<IndexPath>) {
        guard !paths.isEmpty else { return }
        invalidateDecorationElements(
            ofKind: ChatBubbleGroupDecorationAttributes.elementKind, at: Array(paths)
        )
    }
}

nonisolated struct ChatHeightUpdate: Sendable {
    let key: ChatMessageHeightCache.Key
    /// 与高度缓存一致，测量值不包含气泡首尾留白。
    let height: CGFloat
    let source: ChatMessageHeightCache.Source
    /// TextKit 或单元格在单行最大上限宽度下测出的实际内容宽度，供自适应气泡精确收缩贴合。
    var contentWidth: CGFloat? = nil
}

/// 单 section。宿主安装数据源时先注册本列表对应的气泡装饰类，然后原子提交快照。
@MainActor
final class ChatMessageListLayout: UICollectionViewLayout {
    override class var invalidationContextClass: AnyClass { ChatListInvalidationContext.self }
    override class var layoutAttributesClass: AnyClass { ChatMessageCellAttributes.self }

    let viewportController = ChatViewportController()
    private(set) var snapshot: ChatPresentationSnapshot?
    private(set) var heights = ChatMessageHeightIndex()
    private var cache = ChatMessageHeightCache()
    private var widthCache: [ChatListItem.ID: (key: ChatMessageHeightCache.Key, contentWidth: CGFloat, source: ChatMessageHeightCache.Source)] = [:]
    private var deferred: [ChatListItem.ID: ChatHeightUpdate] = [:]
    private var indexedWidth: CGFloat = 0
    private var pendingWidth: CGFloat?
    private var resizeTask: Task<Void, Never>?
    private var batchDeletedDecorationPaths: Set<IndexPath> = []
    private var batchInsertedDecorationPaths: Set<IndexPath> = []
    private var pendingPostBatchDecorationPaths: Set<IndexPath> = []
    private let overscan: CGFloat = 48
    private var scale: CGFloat { max(1, collectionView?.traitCollection.displayScale ?? 1) }
    private var width: CGFloat { max(1, collectionView?.bounds.width ?? indexedWidth) }
    private var interacting: Bool {
        guard let view = collectionView else { return false }
        return view.isDragging || view.isDecelerating || view.isTracking
    }

    convenience init(decorationViewClass: UICollectionReusableView.Type) {
        self.init()
        register(decorationViewClass, forDecorationViewOfKind: ChatBubbleGroupDecorationAttributes.elementKind)
    }

    override var collectionViewContentSize: CGSize {
        CGSize(width: width, height: heights.contentHeight)
    }

    func apply(_ next: ChatPresentationSnapshot, fallbackTarget: ChatNavigationTarget? = nil) {
        batchDeletedDecorationPaths.removeAll()
        batchInsertedDecorationPaths.removeAll()
        pendingPostBatchDecorationPaths.removeAll()
        if let snapshot, snapshot.sessionID != next.sessionID {
            cache.removeAll()
            widthCache.removeAll()
            deferred.removeAll()
            viewportController.pinToBottom()
        }
        snapshot = next
        rebuild(for: width, reason: .snapshot, fallbackTarget: fallbackTarget)
    }

    /// 仅供身份和顺序均未变的事务使用。调用者传入布局或内容变化的全部项，包含宽度变化的同组块。
    // 身份、内容修订与几何均未变化时仍须接收最新业务原文，供后续菜单和复制使用。
    func adoptContent(_ next: ChatPresentationSnapshot) {
        snapshot = next
    }

    private func allDecorationPaths(in snapshot: ChatPresentationSnapshot) -> Set<IndexPath> {
        var paths = Set<IndexPath>()
        paths.reserveCapacity(snapshot.bubbleGroupSpans.count)
        for (group, span) in snapshot.bubbleGroupSpans {
            guard let row = snapshot.rows[group], row.fill != .none else { continue }
            paths.insert(IndexPath(item: span.lowerBound, section: 0))
        }
        return paths
    }

    // 批量增删期间由 UIKit 在读完新旧数量后统一失效；中途主动 invalidate 会让
    // UICollectionViewData 在旧计数下请求新坐标。偏移由宿主在本轮布局结束时解算。
    func installForBatch(_ next: ChatPresentationSnapshot) {
        let oldPaths = snapshot.map(allDecorationPaths(in:)) ?? []
        let newPaths = allDecorationPaths(in: next)
        batchDeletedDecorationPaths = oldPaths.subtracting(newPaths)
        batchInsertedDecorationPaths = newPaths.subtracting(oldPaths)
        pendingPostBatchDecorationPaths = newPaths
        snapshot = next
        rebuild(for: width, reason: .snapshot, insideBatch: true)
    }

    /// 批量增删并恢复阅读偏移后，强制刷新全部新气泡装饰，杜绝下标重合或视口平移导致的旧样式残留。
    func refreshBatchDecorations() {
        guard !pendingPostBatchDecorationPaths.isEmpty else { return }
        let paths = pendingPostBatchDecorationPaths
        pendingPostBatchDecorationPaths.removeAll()
        let context = ChatListInvalidationContext()
        context.invalidateBubbles(paths)
        invalidateLayout(with: context)
    }

    override func indexPathsToDeleteForDecorationView(ofKind elementKind: String) -> [IndexPath] {
        guard elementKind == ChatBubbleGroupDecorationAttributes.elementKind else { return [] }
        return Array(batchDeletedDecorationPaths)
    }

    override func indexPathsToInsertForDecorationView(ofKind elementKind: String) -> [IndexPath] {
        guard elementKind == ChatBubbleGroupDecorationAttributes.elementKind else { return [] }
        return Array(batchInsertedDecorationPaths)
    }

    override func finalLayoutAttributesForDisappearingDecorationElement(
        ofKind elementKind: String, at decorationIndexPath: IndexPath
    ) -> UICollectionViewLayoutAttributes? {
        guard elementKind == ChatBubbleGroupDecorationAttributes.elementKind else {
            return super.finalLayoutAttributesForDisappearingDecorationElement(ofKind: elementKind, at: decorationIndexPath)
        }
        if batchDeletedDecorationPaths.contains(decorationIndexPath) {
            return hiddenDecorationPlaceholder(at: decorationIndexPath)
        }
        return layoutAttributesForDecorationView(ofKind: elementKind, at: decorationIndexPath)
    }

    override func finalizeCollectionViewUpdates() {
        super.finalizeCollectionViewUpdates()
        batchDeletedDecorationPaths.removeAll()
        batchInsertedDecorationPaths.removeAll()
    }

    func reconfigure(_ next: ChatPresentationSnapshot, changedIDs: Set<ChatListItem.ID>) {
        guard let old = snapshot, old.sessionID == next.sessionID, old.items.count == next.items.count,
              old.environment.revision == next.environment.revision, indexedWidth == width,
              changedIDs.allSatisfy({ old.indexByItemID[$0] == next.indexByItemID[$0] }) else {
            apply(next)
            return
        }
        let changedIndices = changedIDs.compactMap { next.indexByItemID[$0] }
        // 装饰的增删或首项迁移属于结构变化，不能让 UIKit 按已经消失的旧路径回查属性。
        guard changedIndices.allSatisfy({ decorationPath(at: $0, in: old) == decorationPath(at: $0, in: next) }) else {
            apply(next)
            return
        }
        snapshot = next
        let oldContentHeight = heights.contentHeight
        var firstShiftedIndex: Int?
        for i in changedIndices {
            let item = next.items[i]
            let oldItem = old.items[i]
            let height: CGFloat
            if shouldKeepLiveHeight(from: oldItem, to: item) {
                // 等待下一次 TextKit 回写期间仍展示上一帧正文。不要在每个 token 到来时
                // 先把已测高度换成粗估值，随后又按真实值反向补偿滚动位置。
                let geometry = itemGeometry(for: item, in: next, detailWidth: width)
                let value = max(1, heights.height(at: i) - geometry.verticalPadding)
                let key = ChatMessageHeightCache.Key(item.revision, width: geometry.layoutContentWidth, scale: scale)
                cache.store(value, for: key, source: .estimated)
                height = (cache[key]?.height ?? value) + geometry.verticalPadding
            } else {
                height = cachedHeight(item, in: next, width: width)
            }
            let heightDelta = heights.updateHeight(at: i, to: height)
            let spacingDelta = heights.updateSpacing(at: i, to: item.spacingAfter)
            if heightDelta != 0 || spacingDelta != 0 {
                firstShiftedIndex = min(firstShiftedIndex ?? i, i)
            }
        }
        let context = ChatListInvalidationContext()
        invalidateGeometry(
            in: next, context: context, oldContentHeight: oldContentHeight,
            firstShiftedIndex: firstShiftedIndex, changedIndices: changedIndices
        )
        compensate(context, reason: .snapshot)
        invalidateLayout(with: context)
    }

    private func shouldKeepLiveHeight(from old: ChatListItem, to new: ChatListItem) -> Bool {
        guard old.segment == new.segment else { return false }
        switch (old.kind, new.kind) {
        case (.markdownBlock(let a), .markdownBlock(let b)),
             (.codeBlock(let a), .codeBlock(let b)):
            return a.isLive && a.syntax == b.syntax && !a.isCollapsed && !b.isCollapsed
        default: return false
        }
    }

    /// 净高度只决定滚动范围。即使多项增减抵消，中间项目的前缀和仍可能改变。
    private func invalidateGeometry(
        in snapshot: ChatPresentationSnapshot, context: ChatListInvalidationContext,
        oldContentHeight: CGFloat, firstShiftedIndex: Int?, changedIndices: [Int] = []
    ) {
        let start = firstShiftedIndex ?? snapshot.items.count
        // 保留起点之前只改了内容的项。后缀仅标记缓存失效，不在此生成布局属性。
        var paths = changedIndices.filter { $0 < start }.map { IndexPath(item: $0, section: 0) }
        paths.reserveCapacity(paths.count + snapshot.items.count - start)
        for i in start..<snapshot.items.count {
            paths.append(IndexPath(item: i, section: 0))
        }
        if !paths.isEmpty { context.invalidateItems(at: paths) }
        // 后缀首项可能落在跨块气泡内部，必须回溯它的组首。之后只需处理各组首块。
        var bubbles = Set<IndexPath>()
        for path in paths {
            let i = path.item
            guard i <= start || snapshot.items[i].segment?.startsGroup == true else { continue }
            if let decoration = decorationPath(at: i, in: snapshot) { bubbles.insert(decoration) }
        }
        context.invalidateBubbles(bubbles)
        let totalHeightDelta = heights.contentHeight - oldContentHeight
        context.contentSizeAdjustment = CGSize(width: 0, height: totalHeightDelta)
    }

    override func prepare() {
        super.prepare()
        // UIKit 即使只失效装饰也会调用 prepare。拖动时这里没有建树或属性遍历。
        guard snapshot != nil, let view = collectionView, view.bounds.width > 0 else { return }
        if indexedWidth != view.bounds.width {
            scheduleResize(to: view.bounds.width)
        } else if pendingWidth != nil {
            resizeTask?.cancel()
            pendingWidth = nil
        }
    }

    private func scheduleResize(to newWidth: CGFloat) {
        guard pendingWidth != newWidth else { return }
        pendingWidth = newWidth
        resizeTask?.cancel()
        resizeTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 33_000_000) } catch { return }
            guard let self, self.pendingWidth == newWidth else { return }
            self.pendingWidth = nil
            guard self.width == newWidth, self.indexedWidth != newWidth else { return }
            self.rebuild(for: newWidth, reason: .resize)
        }
    }

    private func rebuild(
        for detailWidth: CGFloat, reason: ChatListTransaction.Reason,
        fallbackTarget: ChatNavigationTarget? = nil, insideBatch: Bool = false
    ) {
        guard let snapshot else { return }
        indexedWidth = detailWidth
        var values: [CGFloat] = []
        var gaps: [CGFloat] = []
        values.reserveCapacity(snapshot.items.count)
        gaps.reserveCapacity(snapshot.items.count)
        for item in snapshot.items {
            values.append(cachedHeight(item, in: snapshot, width: detailWidth))
            gaps.append(item.spacingAfter)
        }
        heights.rebuild(heights: values, spacings: gaps)
        guard !insideBatch else { return }
        let context = ChatListInvalidationContext()
        context.rebuildGeometry = true
        compensate(context, reason: reason, fallbackTarget: fallbackTarget)
        invalidateLayout(with: context)
    }

    private func itemGeometry(
        for item: ChatListItem, in snapshot: ChatPresentationSnapshot, detailWidth: CGFloat
    ) -> ChatItemGeometry {
        var measuredBubbleWidth: CGFloat?
        if let group = item.bubbleGroupID,
           let row = snapshot.rows[group],
           !row.forcesWidth, !row.explicitWidth, row.preferredWidth.isFinite,
           let span = snapshot.bubbleGroupSpans[group] {
            let probe = ChatItemGeometry(item: snapshot.items[span.lowerBound], snapshot: snapshot, detailWidth: detailWidth)
            let keyWidth = probe.layoutContentWidth
            let inset = probe.horizontalInset * 2
            var maxMeasured: CGFloat = 0
            var allMeasured = true
            for index in span {
                let member = snapshot.items[index]
                let memberKey = ChatMessageHeightCache.Key(member.revision, width: keyWidth, scale: scale)
                if let hit = widthCache[member.id], hit.key == memberKey {
                    maxMeasured = max(maxMeasured, hit.contentWidth + inset)
                } else {
                    allMeasured = false
                }
            }
            if allMeasured && maxMeasured > 0 {
                measuredBubbleWidth = maxMeasured
            } else if maxMeasured > 0 {
                measuredBubbleWidth = max(maxMeasured, row.preferredWidth)
            }
        }
        return ChatItemGeometry(
            item: item, snapshot: snapshot, detailWidth: detailWidth, measuredBubbleWidth: measuredBubbleWidth
        )
    }

    private func cachedHeight(
        _ item: ChatListItem, in snapshot: ChatPresentationSnapshot, width: CGFloat
    ) -> CGFloat {
        let geometry = itemGeometry(for: item, in: snapshot, detailWidth: width)
        let key = ChatMessageHeightCache.Key(item.revision, width: geometry.layoutContentWidth, scale: scale)
        if let hit = cache[key] { return hit.height + geometry.verticalPadding }
        let estimate = ChatMessageHeightEstimator.estimate(
            item.kind, width: geometry.layoutContentWidth, environment: snapshot.environment
        )
        let height = max(1, ceil(estimate * scale) / scale)
        cache.store(height, for: key, source: .estimated)
        return height + geometry.verticalPadding
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard let snapshot, indexPath.section == 0, snapshot.items.indices.contains(indexPath.item) else { return nil }
        return cell(at: indexPath.item, y: heights.minY(at: indexPath.item), in: snapshot)
    }

    private func cell(at index: Int, y: CGFloat, in snapshot: ChatPresentationSnapshot) -> ChatMessageCellAttributes {
        let item = snapshot.items[index]
        let geometry = itemGeometry(for: item, in: snapshot, detailWidth: width)
        let attributes = ChatMessageCellAttributes(forCellWith: IndexPath(item: index, section: 0))
        attributes.frame = CGRect(x: geometry.x, y: y, width: geometry.width, height: heights.height(at: index))
        attributes.heightKey = ChatMessageHeightCache.Key(item.revision, width: geometry.layoutContentWidth, scale: scale)
        attributes.layoutContentWidth = geometry.layoutContentWidth
        attributes.contentInsets = UIEdgeInsets(
            top: geometry.top, left: geometry.horizontalInset, bottom: geometry.bottom, right: geometry.horizontalInset
        )
        if let avatarX = geometry.avatarX {
            let diameter = snapshot.environment.avatarDiameter
            attributes.sideAvatarFrame = CGRect(x: avatarX, y: y, width: diameter, height: diameter)
        }
        return attributes
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        guard let snapshot, let viewport = collectionView?.bounds, !rect.isNull else { return [] }
        let range = heights.indexRange(intersecting: rect.minY...rect.maxY)
        var attributes: [UICollectionViewLayoutAttributes] = []
        var y = heights.minY(at: range.lowerBound)
        var groups: [UUID: ClosedRange<CGFloat>] = [:]
        for index in range {
            let value = cell(at: index, y: y, in: snapshot)
            if value.frame.intersects(rect) { attributes.append(value) }
            if let group = snapshot.items[index].bubbleGroupID {
                groups[group] = (groups[group]?.lowerBound ?? y)...value.frame.maxY
            }
            y += heights.height(at: index) + heights.spacing(at: index)
        }
        // 查询矩形可能只落在两个块之间的留白中。
        if range.isEmpty, range.lowerBound > 0, range.lowerBound < heights.count,
           let group = snapshot.items[range.lowerBound].bubbleGroupID,
           snapshot.items[range.lowerBound - 1].bubbleGroupID == group {
            groups[group] = rect.minY...rect.maxY
        }
        for (group, covered) in groups {
            guard let span = snapshot.bubbleGroupSpans[group] else { continue }
            // 完全覆盖的组已经知道首尾坐标。只有视口两端被截断的组才需要再查询前缀和。
            let fullY = range.contains(span.lowerBound) && range.contains(span.upperBound - 1) ? covered : nil
            if let value = bubble(group, span: span, viewport: viewport, knownY: fullY),
               !value.isHidden, value.frame.intersects(rect) {
                attributes.append(value)
            }
        }
        return attributes
    }

    private func decorationPath(at index: Int, in snapshot: ChatPresentationSnapshot) -> IndexPath? {
        guard snapshot.items.indices.contains(index), let group = snapshot.items[index].bubbleGroupID,
              let row = snapshot.rows[group], row.fill != .none,
              let first = snapshot.bubbleGroupSpans[group]?.lowerBound else { return nil }
        return IndexPath(item: first, section: 0)
    }

    private func hiddenDecorationPlaceholder(at indexPath: IndexPath) -> ChatBubbleGroupDecorationAttributes {
        let attributes = ChatBubbleGroupDecorationAttributes(
            forDecorationViewOfKind: ChatBubbleGroupDecorationAttributes.elementKind,
            with: indexPath
        )
        attributes.isHidden = true
        attributes.alpha = 0
        attributes.frame = .zero
        attributes.zIndex = -1
        return attributes
    }

    override func layoutAttributesForDecorationView(
        ofKind elementKind: String, at indexPath: IndexPath
    ) -> UICollectionViewLayoutAttributes? {
        guard elementKind == ChatBubbleGroupDecorationAttributes.elementKind, let snapshot,
              indexPath.section == 0 else { return nil }
        if batchDeletedDecorationPaths.contains(indexPath) {
            return hiddenDecorationPlaceholder(at: indexPath)
        }
        guard snapshot.items.indices.contains(indexPath.item), let id = snapshot.items[indexPath.item].bubbleGroupID,
              let span = snapshot.bubbleGroupSpans[id], span.lowerBound == indexPath.item else { return nil }
        return bubble(id, span: span, viewport: collectionView?.bounds ?? .zero, includeHidden: true)
    }

    private func bubble(
        _ group: UUID, span: Range<Int>, viewport: CGRect, knownY: ClosedRange<CGFloat>? = nil,
        includeHidden: Bool = false
    ) -> ChatBubbleGroupDecorationAttributes? {
        guard let snapshot, let row = snapshot.rows[group], row.fill != .none else { return nil }
        let geometry = itemGeometry(
            for: snapshot.items[span.lowerBound], in: snapshot, detailWidth: width
        )
        let top = knownY?.lowerBound ?? heights.minY(at: span.lowerBound)
        let bottom = knownY?.upperBound ?? heights.frameYRange(at: span.upperBound - 1).upperBound
        let full = CGRect(x: geometry.x, y: top, width: geometry.width, height: bottom - top)
        let clip = ChatBubbleClip(fullGroupFrame: full, viewport: viewport, overscan: overscan)
        guard clip != nil || includeHidden else { return nil }
        let attributes = ChatBubbleGroupDecorationAttributes(
            forDecorationViewOfKind: ChatBubbleGroupDecorationAttributes.elementKind,
            with: IndexPath(item: span.lowerBound, section: 0)
        )
        attributes.fullGroupFrame = full
        attributes.clip = clip
        attributes.style = ChatBubbleDecorationStyle(
            groupID: group, role: row.message.role, outgoing: row.outgoing, fill: row.fill,
            profile: snapshot.environment.profile, backgroundEnabled: snapshot.environment.enableBackground,
            topRadius: row.mergedAbove ? 0 : 18, bottomRadius: row.mergedBelow ? 0 : 18,
            separatorY: row.mergedAbove && !row.outgoing && clip?.showsTopCorners == true ? 0 : nil,
            separatorThickness: 1 / scale
        )
        if let clip {
            attributes.frame = clip.frame
        } else {
            // UIKit 可按已失效路径回查刚滚出视口的装饰。维持路径有效，避免创建整条长消息的表面。
            attributes.isHidden = true
            attributes.alpha = 0
            attributes.frame = CGRect(x: full.minX, y: full.minY, width: max(1, full.width), height: 1)
        }
        attributes.zIndex = -1
        return attributes
    }

    /// 扫描扩展视口顶边与底边在两次滚动位置之间扫过的连续区间带，确保快速跨步滑动不漏掉完整进出视口的短气泡。
    private func changedBubbles(from old: CGRect, to new: CGRect) -> Set<IndexPath> {
        guard let snapshot, old != new, heights.count > 0 else { return [] }
        let oldMin = old.minY - overscan
        let oldMax = old.maxY + overscan
        let newMin = new.minY - overscan
        let newMax = new.maxY + overscan
        let bands = [
            min(oldMin, newMin)...max(oldMin, newMin),
            min(oldMax, newMax)...max(oldMax, newMax)
        ]
        var candidates = Set<IndexPath>()
        for band in bands {
            let range = heights.indexRange(intersecting: band)
            let lower = max(0, range.lowerBound - 1)
            let upper = min(heights.count - 1, max(range.lowerBound, range.upperBound) + 1)
            if lower <= upper {
                for index in lower...upper {
                    if let path = decorationPath(at: index, in: snapshot) { candidates.insert(path) }
                }
            }
        }
        var changes = Set<IndexPath>()
        for path in candidates {
            guard let id = snapshot.items[path.item].bubbleGroupID, let span = snapshot.bubbleGroupSpans[id] else { continue }
            let geometry = itemGeometry(for: snapshot.items[span.lowerBound], in: snapshot, detailWidth: width)
            let y = heights.minY(at: span.lowerBound)
            let end = heights.frameYRange(at: span.upperBound - 1).upperBound
            let full = CGRect(x: geometry.x, y: y, width: geometry.width, height: end - y)
            let oldClip = ChatBubbleClip(fullGroupFrame: full, viewport: old, overscan: overscan)
            let newClip = ChatBubbleClip(fullGroupFrame: full, viewport: new, overscan: overscan)
            if oldClip != newClip {
                changes.insert(path)
            }
        }
        return changes
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        guard let current = collectionView?.bounds else { return false }
        return current.size != newBounds.size || !changedBubbles(from: current, to: newBounds).isEmpty
    }

    override func invalidationContext(forBoundsChange newBounds: CGRect) -> UICollectionViewLayoutInvalidationContext {
        let context = ChatListInvalidationContext()
        guard let current = collectionView?.bounds else { return context }
        if current.width != newBounds.width {
            // 当帧直接按最新宽度生成可见属性，连续分屏拖动结束后再统一重估全表。
            context.rebuildGeometry = true
            scheduleResize(to: newBounds.width)
        } else {
            context.invalidateBubbles(changedBubbles(from: current, to: newBounds))
        }
        if current.height != newBounds.height {
            compensate(context, reason: .resize, bounds: newBounds)
        }
        return context
    }

    override func shouldInvalidateLayout(
        forPreferredLayoutAttributes preferredAttributes: UICollectionViewLayoutAttributes,
        withOriginalAttributes originalAttributes: UICollectionViewLayoutAttributes
    ) -> Bool {
        guard let update = measurement(preferredAttributes, original: originalAttributes) else { return false }
        let id = update.key.revision.itemID
        if interacting && viewportController.deferNonCriticalSelfSizing
            && preferredAttributes.size.height < originalAttributes.size.height {
            deferred[id] = update
            return false
        }
        deferred.removeValue(forKey: id)
        if abs(preferredAttributes.size.height - originalAttributes.size.height) < 0.5 / scale {
            cache.store(update.height, for: update.key, source: .measured)
            return false
        }
        return true
    }

    override func invalidationContext(
        forPreferredLayoutAttributes preferredAttributes: UICollectionViewLayoutAttributes,
        withOriginalAttributes originalAttributes: UICollectionViewLayoutAttributes
    ) -> UICollectionViewLayoutInvalidationContext {
        let context = ChatListInvalidationContext()
        if let update = measurement(preferredAttributes, original: originalAttributes) {
            applyHeights([update], to: context)
        }
        return context
    }

    private func measurement(
        _ preferred: UICollectionViewLayoutAttributes, original: UICollectionViewLayoutAttributes
    ) -> ChatHeightUpdate? {
        guard let original = original as? ChatMessageCellAttributes,
              let key = original.heightKey, preferred.indexPath == original.indexPath,
              (preferred as? ChatMessageCellAttributes)?.heightKey == key,
              let snapshot, snapshot.accepts(key.revision),
              snapshot.indexByItemID[key.revision.itemID] == original.indexPath.item,
              let current = layoutAttributesForItem(at: original.indexPath) as? ChatMessageCellAttributes,
              current.heightKey == key, current.contentInsets == original.contentInsets else { return nil }
        let raw = preferred.size.height - original.contentInsets.top - original.contentInsets.bottom
        guard raw.isFinite, raw > 0 else { return nil }
        return ChatHeightUpdate(key: key, height: ceil(raw * scale) / scale, source: .measured)
    }

    func updateHeights(_ updates: [ChatHeightUpdate]) {
        guard !updates.isEmpty else { return }
        let context = ChatListInvalidationContext()
        if applyHeights(updates, to: context) { invalidateLayout(with: context) }
    }

    @discardableResult
    private func applyHeights(_ updates: [ChatHeightUpdate], to context: ChatListInvalidationContext) -> Bool {
        guard let snapshot else { return false }
        let oldContentHeight = heights.contentHeight
        var firstShiftedIndex: Int?
        var widthChangedIndices: [Int] = []
        var widthChangedGroups = Set<UUID>()
        for update in updates {
            let key = update.key
            let id = key.revision.itemID
            guard snapshot.accepts(key.revision), let i = snapshot.indexByItemID[id] else { continue }
            let beforeGeometry = itemGeometry(for: snapshot.items[i], in: snapshot, detailWidth: width)
            guard key == ChatMessageHeightCache.Key(key.revision, width: beforeGeometry.layoutContentWidth, scale: scale),
                  update.height.isFinite, update.height > 0 else { continue }
            if let contentWidth = update.contentWidth, contentWidth.isFinite, contentWidth > 0 {
                if let existing = widthCache[id], existing.key == key, existing.source.rawValue > update.source.rawValue {
                    // 保留更高优先级的单元格级实测宽度。
                } else {
                    widthCache[id] = (key, ceil(contentWidth * scale) / scale, update.source)
                    let afterGeometry = itemGeometry(for: snapshot.items[i], in: snapshot, detailWidth: width)
                    if abs(afterGeometry.width - beforeGeometry.width) >= 0.5 / scale,
                       let group = snapshot.items[i].bubbleGroupID {
                        widthChangedGroups.insert(group)
                    }
                }
            }
            if let queued = deferred[id], queued.key == key, queued.source.rawValue > update.source.rawValue { continue }
            if interacting && viewportController.deferNonCriticalSelfSizing
                && update.height + beforeGeometry.verticalPadding < heights.height(at: i) {
                deferred[id] = update
                continue
            }
            deferred.removeValue(forKey: id)
            guard cache.store(update.height, for: key, source: update.source) else { continue }
            let delta = heights.updateHeight(at: i, to: update.height + beforeGeometry.verticalPadding)
            guard delta != 0 else { continue }
            firstShiftedIndex = min(firstShiftedIndex ?? i, i)
        }
        for group in widthChangedGroups {
            if let span = snapshot.bubbleGroupSpans[group] {
                widthChangedIndices.append(contentsOf: span)
            }
        }
        guard firstShiftedIndex != nil || !widthChangedIndices.isEmpty else { return false }
        invalidateGeometry(
            in: snapshot, context: context, oldContentHeight: oldContentHeight,
            firstShiftedIndex: firstShiftedIndex, changedIndices: widthChangedIndices
        )
        if firstShiftedIndex != nil {
            compensate(context, reason: .selfSizing)
        }
        return true
    }

    /// 在拖拽结束且没有减速，或减速结束时调用。先取用户实际停下的位置，再一次合入延迟测量。
    func finishInteraction(pinnedToBottom: Bool) {
        guard let view = collectionView, let snapshot, !interacting else { return }
        if pinnedToBottom {
            viewportController.pinToBottom()
        } else {
            viewportController.recordReadingPosition(in: snapshot, heights: heights, viewport: ChatViewportMetrics(view))
        }
        let pending = Array(deferred.values)
        deferred.removeAll(keepingCapacity: true)
        updateHeights(pending)
    }

    func adjustedContentInsetDidChange() {
        let context = ChatListInvalidationContext()
        compensate(context, reason: .insets)
        if context.contentOffsetAdjustment.y != 0 { invalidateLayout(with: context) }
    }

    func navigate(to target: ChatNavigationTarget) {
        viewportController.navigate(to: target)
        let context = ChatListInvalidationContext()
        compensate(context, reason: .navigation)
        invalidateLayout(with: context)
    }

    private func compensate(
        _ context: ChatListInvalidationContext, reason: ChatListTransaction.Reason,
        bounds: CGRect? = nil, fallbackTarget: ChatNavigationTarget? = nil
    ) {
        guard let view = collectionView, let snapshot, !interacting, view.bounds.height > 0 else { return }
        let metrics = ChatViewportMetrics(
            offsetY: view.contentOffset.y, viewportHeight: bounds?.height ?? view.bounds.height,
            adjustedContentInset: view.adjustedContentInset
        )
        let transaction = ChatListTransaction(reason: reason, viewport: metrics, fallbackTarget: fallbackTarget)
        let result = viewportController.resolve(transaction, in: snapshot, heights: heights)
        // 贴底时只补超过可见高度的部分。阅读时只有锚点上方的前缀和变化能改变目标。
        context.contentOffsetAdjustment = CGPoint(x: 0, y: result.targetOffsetY - metrics.offsetY)
        viewportController.complete(result, in: snapshot, heights: heights, viewport: metrics)
    }
}
