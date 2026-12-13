import Foundation

/// 每个节点的权重为项目高度加其后间距。首尾留白不参与建树，间距不属于命中区域。
nonisolated struct ChatMessageHeightIndex: Sendable {
    private var tree: [CGFloat] = [0]
    private var heights: [CGFloat] = []
    private var spacings: [CGFloat] = []
    private var highestBit = 0
    private(set) var topPadding: CGFloat = 0
    private(set) var bottomPadding: CGFloat = 0

    var count: Int { heights.count }
    var contentHeight: CGFloat { topPadding + prefix(count) + bottomPadding }

    mutating func rebuild(
        heights: [CGFloat], spacings: [CGFloat] = [], topPadding: CGFloat = 0, bottomPadding: CGFloat = 0
    ) {
        precondition(spacings.isEmpty || spacings.count == heights.count)
        self.heights = heights.map { max(0, $0) }
        self.spacings = spacings.isEmpty ? Array(repeating: 0, count: heights.count) : spacings.map { max(0, $0) }
        self.topPadding = max(0, topPadding)
        self.bottomPadding = max(0, bottomPadding)
        tree = Array(repeating: 0, count: count + 1)
        highestBit = 0
        // 从小到大，每个已完成的子树仅向直接父节点累加一次。
        for i in heights.indices {
            let node = i + 1
            if node & (node - 1) == 0 { highestBit = node }
            tree[node] += self.heights[i] + self.spacings[i]
            let parent = node + (node & -node)
            if parent <= count { tree[parent] += tree[node] }
        }
    }

    func height(at index: Int) -> CGFloat { heights[index] }
    func spacing(at index: Int) -> CGFloat { spacings[index] }
    func minY(at index: Int) -> CGFloat { topPadding + prefix(index) }

    func frameYRange(at index: Int) -> ClosedRange<CGFloat> {
        let start = minY(at: index)
        return start...(start + heights[index])
    }

    @discardableResult
    mutating func updateHeight(at index: Int, to value: CGFloat) -> CGFloat {
        let delta = max(0, value) - heights[index]
        heights[index] = max(0, value)
        add(delta, at: index)
        return delta
    }

    @discardableResult
    mutating func updateSpacing(at index: Int, to value: CGFloat) -> CGFloat {
        let delta = max(0, value) - spacings[index]
        spacings[index] = max(0, value)
        add(delta, at: index)
        return delta
    }

    private mutating func add(_ delta: CGFloat, at index: Int) {
        var node = index + 1
        while node <= count {
            tree[node] += delta
            node += node & -node
        }
    }

    private func prefix(_ end: Int) -> CGFloat {
        var node = end
        var total: CGFloat = 0
        while node > 0 {
            total += tree[node]
            node &= node - 1
        }
        return total
    }

    /// 闭区间相交包含恰好接触的边界。首候选可能仅尾随间距命中，至多跳过一项。
    func indexRange(intersecting region: ClosedRange<CGFloat>) -> Range<Int> {
        guard count > 0, region.upperBound >= topPadding else { return 0..<0 }
        var first = prefixCount(before: region.lowerBound - topPadding, inclusive: false)
        if first < count, minY(at: first) + heights[first] < region.lowerBound { first += 1 }
        let end = min(count, prefixCount(before: region.upperBound - topPadding, inclusive: true) + 1)
        return first..<max(first, end)
    }

    /// 在树上从最高位试探可接纳的完整前缀，避免在普通二分中反复调用前缀求和。
    private func prefixCount(before limit: CGFloat, inclusive: Bool) -> Int {
        var step = highestBit
        var node = 0
        var sum: CGFloat = 0
        while step != 0 {
            let next = node + step
            if next <= count {
                let candidate = sum + tree[next]
                if inclusive ? candidate <= limit : candidate < limit {
                    node = next
                    sum = candidate
                }
            }
            step >>= 1
        }
        return node
    }
}
