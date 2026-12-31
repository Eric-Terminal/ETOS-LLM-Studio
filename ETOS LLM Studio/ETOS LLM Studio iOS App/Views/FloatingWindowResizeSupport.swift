// ============================================================================
// FloatingWindowResizeSupport.swift
// ============================================================================
// ETOS LLM Studio
//
// iOS / iPadOS 悬浮窗通用手势收放模型（双指捏合与底角单指拖拽缩放、双指抢占单指拖拽与
// 抬指防抖、橡皮筋软边界、释放速度动量收起判定、对角顶点静止锚定）及原生圆弧底角抓手。
// ============================================================================

import CoreGraphics
import Foundation
import SwiftUI

enum FloatingWindowResizeCorner: Equatable, Sendable {
    case bottomLeading
    case bottomTrailing

    /// 朝该底角向外拉伸时的水平增量正方向（左下角向左为正，右下角向右为正）。
    var horizontalExpansionSign: CGFloat {
        switch self {
        case .bottomLeading:
            return -1
        case .bottomTrailing:
            return 1
        }
    }

    var alignment: Alignment {
        switch self {
        case .bottomLeading:
            return .bottomLeading
        case .bottomTrailing:
            return .bottomTrailing
        }
    }
}

struct FloatingWindowResizeSpec: Equatable, Sendable {
    let minScale: CGFloat
    let maxScale: CGFloat
    /// 向内深捏越过该倍率（结合释放速度投射）时顺势触发折叠收起；nil 表示不自动收起。
    let collapseThresholdScale: CGFloat?
    /// 超出有效上下界时的橡皮筋弹性余量。
    var rubberBandAllowance: CGFloat = 0.18
}

enum FloatingWindowResizeOutcome: Equatable, Sendable {
    /// 停留在有效缩放区间内的目标倍率。
    case resized(scale: CGFloat)
    /// 向内深捏触发折叠收起，并保留恢复展开时的舒适倍率。
    case collapsed(restoredScale: CGFloat)
}

enum FloatingWindowResizeGeometry {
    /// 根据固定顶栏高度与当前视口可用空间，计算不会溢出屏幕安全区的有效倍率区间。
    static func effectiveScaleRange(
        spec: FloatingWindowResizeSpec,
        baseWidth: CGFloat,
        headerHeight: CGFloat,
        baseContentHeight: CGFloat,
        maxAllowedSize: CGSize
    ) -> ClosedRange<CGFloat> {
        guard baseWidth > 1, baseContentHeight > 1 else {
            let low = min(spec.minScale, spec.maxScale)
            let high = max(spec.minScale, spec.maxScale)
            return low...high
        }
        let widthCap = max(0.45, maxAllowedSize.width / baseWidth)
        let availableContentHeight = max(36, maxAllowedSize.height - headerHeight)
        let heightCap = max(0.45, availableContentHeight / baseContentHeight)
        let effectiveMax = max(0.45, min(spec.maxScale, min(widthCap, heightCap)))
        let effectiveMin = min(spec.minScale, effectiveMax)
        return effectiveMin...effectiveMax
    }

    /// 保持顶栏标准触控高度恒定，对面板宽度与内容画布高度按倍率等比缩放并像素取整。
    static func panelSize(
        baseWidth: CGFloat,
        headerHeight: CGFloat,
        baseContentHeight: CGFloat,
        scale: CGFloat
    ) -> CGSize {
        let clampedScale = max(0.25, scale)
        return CGSize(
            width: round(baseWidth * clampedScale),
            height: round(headerHeight + baseContentHeight * clampedScale)
        )
    }

    /// 手势进行中的实时倍率：区间内 1:1 跟随，越界后施加渐进橡皮筋阻尼。
    static func interactiveScale(
        rawScale: CGFloat,
        spec: FloatingWindowResizeSpec,
        effectiveRange: ClosedRange<CGFloat>
    ) -> CGFloat {
        if rawScale > effectiveRange.upperBound {
            let overshoot = rawScale - effectiveRange.upperBound
            return effectiveRange.upperBound + rubberBandDistance(overshoot, dimension: spec.rubberBandAllowance)
        }
        if rawScale < effectiveRange.lowerBound {
            let undershoot = effectiveRange.lowerBound - rawScale
            if let threshold = spec.collapseThresholdScale {
                // 支持深捏收起时留出更充裕的向内收缩行程，给用户提供“继续捏紧即可收起”的轨迹暗示。
                let span = max(spec.rubberBandAllowance, (effectiveRange.lowerBound - threshold) * 1.65)
                let damped = effectiveRange.lowerBound - rubberBandDistance(undershoot, dimension: span, constant: 0.72)
                return max(max(0.36, threshold * 0.72), damped)
            }
            let damped = effectiveRange.lowerBound - rubberBandDistance(undershoot, dimension: spec.rubberBandAllowance)
            return max(0.40, damped)
        }
        return rawScale
    }

    /// 将底角单指拖拽位移沿面板对角线做 1:1 投影，换算为原始缩放倍率。
    static func rawScaleFromCornerDrag(
        startScale: CGFloat,
        startSize: CGSize,
        translation: CGSize,
        corner: FloatingWindowResizeCorner
    ) -> CGFloat {
        let w = max(1, startSize.width)
        let h = max(1, startSize.height)
        let denominator = w * w + h * h
        let expandedX = corner.horizontalExpansionSign * translation.width
        let expandedY = translation.height
        let deltaRatio = (expandedX * w + expandedY * h) / denominator
        return max(0.15, startScale * (1 + deltaRatio))
    }

    /// 将底角拖拽释放速度投影为每秒倍率变化率，与双指捏合速度语义对齐。
    static func scaleVelocityFromCornerDrag(
        startScale: CGFloat,
        startSize: CGSize,
        velocity: CGSize,
        corner: FloatingWindowResizeCorner
    ) -> CGFloat {
        let w = max(1, startSize.width)
        let h = max(1, startSize.height)
        let denominator = w * w + h * h
        let expandedVX = corner.horizontalExpansionSign * velocity.width
        let expandedVY = velocity.height
        return startScale * ((expandedVX * w + expandedVY * h) / denominator)
    }

    /// 手势结束时的动量落点与收起判定。
    static func settle(
        rawScale: CGFloat,
        scaleVelocity: CGFloat,
        previousCommittedScale: CGFloat,
        spec: FloatingWindowResizeSpec,
        effectiveRange: ClosedRange<CGFloat>
    ) -> FloatingWindowResizeOutcome {
        let projectedForCollapse = rawScale + scaleVelocity * 0.075
        // 仅当真实倍率已低于最小尺寸（防止从大尺寸快速微缩时因高负速度误判为收起）且越过收起阈值时折叠。
        if let threshold = spec.collapseThresholdScale,
           rawScale < effectiveRange.lowerBound * 0.92,
           rawScale <= threshold || projectedForCollapse <= threshold {
            let restored = min(
                max(previousCommittedScale, effectiveRange.lowerBound),
                effectiveRange.upperBound
            )
            return .collapsed(restoredScale: restored)
        }

        let projectedTarget = rawScale + scaleVelocity * 0.035
        let clamped = min(max(projectedTarget, effectiveRange.lowerBound), effectiveRange.upperBound)
        return .resized(scale: clamped)
    }

    /// 供无障碍可调动作（VoiceOver 上下轻扫）按固定步长缩放。
    static func steppedScale(
        current: CGFloat,
        advancing: Bool,
        effectiveRange: ClosedRange<CGFloat>,
        step: CGFloat = 0.16
    ) -> CGFloat {
        let delta = advancing ? step : -step
        return min(max(current + delta, effectiveRange.lowerBound), effectiveRange.upperBound)
    }

    /// 单指拖拽底角时固定对角顶点不动，计算新尺寸对应的面板中心点。
    static func cornerAnchoredCenter(
        startCenter: CGPoint,
        startSize: CGSize,
        newSize: CGSize,
        activeCorner: FloatingWindowResizeCorner
    ) -> CGPoint {
        let topY = startCenter.y - startSize.height * 0.5
        let newCenterY = topY + newSize.height * 0.5
        switch activeCorner {
        case .bottomLeading:
            let topRightX = startCenter.x + startSize.width * 0.5
            return CGPoint(x: topRightX - newSize.width * 0.5, y: newCenterY)
        case .bottomTrailing:
            let topLeftX = startCenter.x - startSize.width * 0.5
            return CGPoint(x: topLeftX + newSize.width * 0.5, y: newCenterY)
        }
    }

    static func rubberBandDistance(_ overshoot: CGFloat, dimension: CGFloat, constant: CGFloat = 0.55) -> CGFloat {
        guard dimension > 0 else { return 0 }
        return (overshoot * dimension * constant) / (dimension + constant * abs(overshoot))
    }
}

/// 自由偏移型悬浮窗（Agent 工具预览、Linux 用户终端预览、向导面板）的视口边界参数。
struct FreeformFloatingWindowViewport: Equatable, Sendable {
    let containerSize: CGSize
    let topPadding: CGFloat
    let bottomPadding: CGFloat
    let horizontalMargin: CGFloat
    let defaultCenter: CGPoint

    func clampedCenter(_ candidateCenter: CGPoint, panelSize: CGSize) -> CGPoint {
        let minX = panelSize.width * 0.5 + horizontalMargin
        let maxX = max(minX, containerSize.width - panelSize.width * 0.5 - horizontalMargin)
        let minY = topPadding + panelSize.height * 0.5
        let maxY = max(minY, containerSize.height - bottomPadding - panelSize.height * 0.5)
        return CGPoint(
            x: min(max(candidateCenter.x, minX), maxX),
            y: min(max(candidateCenter.y, minY), maxY)
        )
    }

    func clampedOffset(_ candidateOffset: CGSize, panelSize: CGSize) -> CGSize {
        let bounded = clampedCenter(
            CGPoint(
                x: defaultCenter.x + candidateOffset.width,
                y: defaultCenter.y + candidateOffset.height
            ),
            panelSize: panelSize
        )
        return CGSize(
            width: bounded.x - defaultCenter.x,
            height: bounded.y - defaultCenter.y
        )
    }
}

/// 统一管理自由偏移悬浮窗的单指拖拽、双指捏合抢占、底角单指缩放及双指抬起后的残余触摸防抖。
struct FreeformFloatingWindowInteraction: Equatable, Sendable {
    static let postResizeDragCooldown: TimeInterval = 0.14

    private(set) var dragStartOffset: CGSize?
    private(set) var isDragging = false
    private(set) var isPinchResizing = false
    private(set) var isCornerResizing = false
    private(set) var resizeStartScale: CGFloat?
    private(set) var resizeStartSize: CGSize?
    private(set) var resizeStartCenter: CGPoint?
    private(set) var liveInteractiveScale: CGFloat?
    private(set) var liveCornerCenter: CGPoint?
    private(set) var suppressDragUntilUptime: TimeInterval = 0

    var isResizing: Bool {
        isPinchResizing || isCornerResizing
    }

    enum Settlement: Equatable, Sendable {
        case collapsed(restoredScale: CGFloat)
        case resized(scale: CGFloat, offset: CGSize)
    }

    mutating func beginOrUpdateDrag(
        translation: CGSize,
        currentOffset: CGSize,
        nowUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> CGSize? {
        guard !isResizing, nowUptime >= suppressDragUntilUptime else { return nil }
        if dragStartOffset == nil {
            dragStartOffset = currentOffset
        }
        isDragging = true
        let start = dragStartOffset ?? currentOffset
        return CGSize(
            width: start.width + translation.width,
            height: start.height + translation.height
        )
    }

    mutating func endDrag(translation: CGSize) -> CGSize? {
        guard isDragging, !isResizing, let start = dragStartOffset else {
            dragStartOffset = nil
            isDragging = false
            return nil
        }
        dragStartOffset = nil
        isDragging = false
        return CGSize(
            width: start.width + translation.width,
            height: start.height + translation.height
        )
    }

    /// 双指捏合更新；若第一根手指此前已抢跑触发了单指拖拽，返回拖拽前的原始 offset 供视图立即回滚。
    mutating func updatePinch(
        magnification: CGFloat,
        committedScale: CGFloat,
        spec: FloatingWindowResizeSpec,
        effectiveRange: ClosedRange<CGFloat>
    ) -> CGSize? {
        guard !isCornerResizing else { return nil }
        var rollbackOffset: CGSize?
        if isDragging {
            rollbackOffset = dragStartOffset
            dragStartOffset = nil
            isDragging = false
        }
        if !isPinchResizing {
            isPinchResizing = true
            resizeStartScale = committedScale
        }
        let baseScale = resizeStartScale ?? committedScale
        liveInteractiveScale = FloatingWindowResizeGeometry.interactiveScale(
            rawScale: baseScale * magnification,
            spec: spec,
            effectiveRange: effectiveRange
        )
        return rollbackOffset
    }

    mutating func endPinch(
        magnification: CGFloat,
        velocity: CGFloat,
        currentOffset: CGSize,
        baseWidth: CGFloat,
        headerHeight: CGFloat,
        baseContentHeight: CGFloat,
        viewport: FreeformFloatingWindowViewport,
        spec: FloatingWindowResizeSpec,
        effectiveRange: ClosedRange<CGFloat>,
        nowUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Settlement? {
        guard isPinchResizing, let baseScale = resizeStartScale else { return nil }
        isPinchResizing = false
        resizeStartScale = nil
        liveInteractiveScale = nil
        liveCornerCenter = nil
        suppressDragUntilUptime = nowUptime + Self.postResizeDragCooldown

        let outcome = FloatingWindowResizeGeometry.settle(
            rawScale: baseScale * magnification,
            scaleVelocity: baseScale * velocity,
            previousCommittedScale: baseScale,
            spec: spec,
            effectiveRange: effectiveRange
        )
        switch outcome {
        case .collapsed(let restoredScale):
            return .collapsed(restoredScale: restoredScale)
        case .resized(let targetScale):
            let settledSize = FloatingWindowResizeGeometry.panelSize(
                baseWidth: baseWidth,
                headerHeight: headerHeight,
                baseContentHeight: baseContentHeight,
                scale: targetScale
            )
            let boundedOffset = viewport.clampedOffset(currentOffset, panelSize: settledSize)
            return .resized(scale: targetScale, offset: boundedOffset)
        }
    }

    mutating func updateCornerDrag(
        translation: CGSize,
        corner: FloatingWindowResizeCorner,
        committedScale: CGFloat,
        currentOffset: CGSize,
        baseWidth: CGFloat,
        headerHeight: CGFloat,
        baseContentHeight: CGFloat,
        viewport: FreeformFloatingWindowViewport,
        spec: FloatingWindowResizeSpec,
        effectiveRange: ClosedRange<CGFloat>
    ) -> CGSize? {
        guard !isPinchResizing else { return nil }
        var rollbackOffset: CGSize?
        if isDragging {
            rollbackOffset = dragStartOffset
            dragStartOffset = nil
            isDragging = false
        }
        if !isCornerResizing {
            let startSize = FloatingWindowResizeGeometry.panelSize(
                baseWidth: baseWidth,
                headerHeight: headerHeight,
                baseContentHeight: baseContentHeight,
                scale: committedScale
            )
            let activeOffset = rollbackOffset ?? currentOffset
            let boundedOffset = viewport.clampedOffset(activeOffset, panelSize: startSize)
            isCornerResizing = true
            resizeStartScale = committedScale
            resizeStartSize = startSize
            resizeStartCenter = CGPoint(
                x: viewport.defaultCenter.x + boundedOffset.width,
                y: viewport.defaultCenter.y + boundedOffset.height
            )
        }
        let baseScale = resizeStartScale ?? committedScale
        let startSize = resizeStartSize ?? FloatingWindowResizeGeometry.panelSize(
            baseWidth: baseWidth,
            headerHeight: headerHeight,
            baseContentHeight: baseContentHeight,
            scale: baseScale
        )
        let startCenter = resizeStartCenter ?? viewport.defaultCenter
        let rawScale = FloatingWindowResizeGeometry.rawScaleFromCornerDrag(
            startScale: baseScale,
            startSize: startSize,
            translation: translation,
            corner: corner
        )
        let interactive = FloatingWindowResizeGeometry.interactiveScale(
            rawScale: rawScale,
            spec: spec,
            effectiveRange: effectiveRange
        )
        let nextSize = FloatingWindowResizeGeometry.panelSize(
            baseWidth: baseWidth,
            headerHeight: headerHeight,
            baseContentHeight: baseContentHeight,
            scale: interactive
        )
        liveInteractiveScale = interactive
        liveCornerCenter = FloatingWindowResizeGeometry.cornerAnchoredCenter(
            startCenter: startCenter,
            startSize: startSize,
            newSize: nextSize,
            activeCorner: corner
        )
        return rollbackOffset
    }

    mutating func endCornerDrag(
        translation: CGSize,
        velocity: CGSize,
        corner: FloatingWindowResizeCorner,
        baseWidth: CGFloat,
        headerHeight: CGFloat,
        baseContentHeight: CGFloat,
        viewport: FreeformFloatingWindowViewport,
        spec: FloatingWindowResizeSpec,
        effectiveRange: ClosedRange<CGFloat>,
        nowUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Settlement? {
        guard isCornerResizing,
              let baseScale = resizeStartScale,
              let startSize = resizeStartSize,
              let startCenter = resizeStartCenter else { return nil }
        isCornerResizing = false
        resizeStartScale = nil
        resizeStartSize = nil
        resizeStartCenter = nil
        liveInteractiveScale = nil
        liveCornerCenter = nil
        suppressDragUntilUptime = nowUptime + Self.postResizeDragCooldown

        let rawScale = FloatingWindowResizeGeometry.rawScaleFromCornerDrag(
            startScale: baseScale,
            startSize: startSize,
            translation: translation,
            corner: corner
        )
        let scaleVelocity = FloatingWindowResizeGeometry.scaleVelocityFromCornerDrag(
            startScale: baseScale,
            startSize: startSize,
            velocity: velocity,
            corner: corner
        )
        let outcome = FloatingWindowResizeGeometry.settle(
            rawScale: rawScale,
            scaleVelocity: scaleVelocity,
            previousCommittedScale: baseScale,
            spec: spec,
            effectiveRange: effectiveRange
        )
        switch outcome {
        case .collapsed(let restoredScale):
            return .collapsed(restoredScale: restoredScale)
        case .resized(let targetScale):
            let settledSize = FloatingWindowResizeGeometry.panelSize(
                baseWidth: baseWidth,
                headerHeight: headerHeight,
                baseContentHeight: baseContentHeight,
                scale: targetScale
            )
            let targetCenter = viewport.clampedCenter(
                FloatingWindowResizeGeometry.cornerAnchoredCenter(
                    startCenter: startCenter,
                    startSize: startSize,
                    newSize: settledSize,
                    activeCorner: corner
                ),
                panelSize: settledSize
            )
            return .resized(
                scale: targetScale,
                offset: CGSize(
                    width: targetCenter.x - viewport.defaultCenter.x,
                    height: targetCenter.y - viewport.defaultCenter.y
                )
            )
        }
    }
}

/// 贴合悬浮窗圆角内缘的极简圆弧缩放抓手（28×28pt 触控热区）。
struct FloatingWindowCornerArcHandle: View {
    let corner: FloatingWindowResizeCorner
    let cornerRadius: CGFloat
    let isActive: Bool
    let onChanged: (CGSize) -> Void
    let onEnded: (CGSize, CGSize) -> Void

    var body: some View {
        FloatingCornerArcShape(corner: corner, inset: 4.5, arcRadius: max(5.5, cornerRadius - 5.5))
            .stroke(
                Color.primary.opacity(isActive ? 0.56 : 0.24),
                style: StrokeStyle(lineWidth: 2.2, lineCap: .round)
            )
            .frame(width: 28, height: 28)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 3, coordinateSpace: .global)
                    .onChanged { value in
                        onChanged(value.translation)
                    }
                    .onEnded { value in
                        onEnded(value.translation, value.velocity)
                    }
            )
            .accessibilityHidden(true)
    }
}

private struct FloatingCornerArcShape: Shape {
    let corner: FloatingWindowResizeCorner
    let inset: CGFloat
    let arcRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        switch corner {
        case .bottomLeading:
            let center = CGPoint(x: rect.minX + inset + arcRadius, y: rect.maxY - inset - arcRadius)
            path.addArc(
                center: center,
                radius: arcRadius,
                startAngle: .degrees(90),
                endAngle: .degrees(180),
                clockwise: false
            )
        case .bottomTrailing:
            let center = CGPoint(x: rect.maxX - inset - arcRadius, y: rect.maxY - inset - arcRadius)
            path.addArc(
                center: center,
                radius: arcRadius,
                startAngle: .degrees(0),
                endAngle: .degrees(90),
                clockwise: false
            )
        }
        return path
    }
}
