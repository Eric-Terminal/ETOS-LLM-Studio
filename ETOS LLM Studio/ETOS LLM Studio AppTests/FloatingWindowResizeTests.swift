import CoreGraphics
import Testing
@testable import ETOS_LLM_Studio_App

@MainActor
@Suite("悬浮窗手势缩放几何与收起判定")
struct FloatingWindowResizeTests {
    private let widgetSpec = FloatingWindowResizeSpec(
        minScale: 0.72,
        maxScale: 1.65,
        collapseThresholdScale: 0.56
    )

    @Test("有效缩放区间按视口可用宽高自动封顶，紧凑分屏下仍保持合法区间")
    func effectiveScaleRangeAdaptsToViewport() {
        // 标准 iPhone 13 竖屏可用区域（390 - 24 = 366 宽）
        let standardRange = FloatingWindowResizeGeometry.effectiveScaleRange(
            spec: widgetSpec,
            baseWidth: 236,
            headerHeight: 38,
            baseContentHeight: 140,
            maxAllowedSize: CGSize(width: 366, height: 600)
        )
        #expect(standardRange.lowerBound == 0.72)
        #expect(abs(standardRange.upperBound - (366.0 / 236.0)) < 0.0001)

        // 键盘弹起或极端紧凑高度下不会触发 lowerBound > upperBound
        let compactRange = FloatingWindowResizeGeometry.effectiveScaleRange(
            spec: widgetSpec,
            baseWidth: 236,
            headerHeight: 38,
            baseContentHeight: 140,
            maxAllowedSize: CGSize(width: 150, height: 110)
        )
        #expect(compactRange.lowerBound <= compactRange.upperBound)
        let maxSize = FloatingWindowResizeGeometry.panelSize(
            baseWidth: 236,
            headerHeight: 38,
            baseContentHeight: 140,
            scale: compactRange.upperBound
        )
        #expect(maxSize.width <= 150)
        #expect(maxSize.height <= 110)
    }

    @Test("区间内 1:1 跟随双指倍率，超出上下界后施加渐进橡皮筋阻尼")
    func interactiveScaleTracksLinearlyInsideBoundsAndRubberBandsOutside() {
        let range: ClosedRange<CGFloat> = 0.72...1.55
        #expect(FloatingWindowResizeGeometry.interactiveScale(rawScale: 1.18, spec: widgetSpec, effectiveRange: range) == 1.18)

        let overOne = FloatingWindowResizeGeometry.interactiveScale(rawScale: 1.80, spec: widgetSpec, effectiveRange: range)
        let overTwo = FloatingWindowResizeGeometry.interactiveScale(rawScale: 2.30, spec: widgetSpec, effectiveRange: range)
        #expect(overOne > 1.55 && overOne < 1.80)
        #expect(overTwo > overOne && overTwo < 1.55 + widgetSpec.rubberBandAllowance)

        let under = FloatingWindowResizeGeometry.interactiveScale(rawScale: 0.50, spec: widgetSpec, effectiveRange: range)
        #expect(under < 0.72 && under > 0.36)
    }

    @Test("底角单指拖拽沿对角线 1:1 映射尺寸，且对角固定顶点保持静止")
    func cornerDragProjectsOneToOneAndPreservesOppositeCorner() {
        let startSize = CGSize(width: 200, height: 150)
        let startCenter = CGPoint(x: 270, y: 200)

        // 贴右停靠拉左下角：向左 60、向下 45 恰好放大到 1.3x
        let expandedBottomLeading = FloatingWindowResizeGeometry.rawScaleFromCornerDrag(
            startScale: 1.0,
            startSize: startSize,
            translation: CGSize(width: -60, height: 45),
            corner: .bottomLeading
        )
        #expect(abs(expandedBottomLeading - 1.3) < 0.0001)

        let newSize = CGSize(width: 260, height: 195)
        let newCenter = FloatingWindowResizeGeometry.cornerAnchoredCenter(
            startCenter: startCenter,
            startSize: startSize,
            newSize: newSize,
            activeCorner: .bottomLeading
        )
        // 右上角坐标必须保持完全静止
        let oldTopRight = CGPoint(x: startCenter.x + startSize.width * 0.5, y: startCenter.y - startSize.height * 0.5)
        let newTopRight = CGPoint(x: newCenter.x + newSize.width * 0.5, y: newCenter.y - newSize.height * 0.5)
        #expect(abs(oldTopRight.x - newTopRight.x) < 0.0001)
        #expect(abs(oldTopRight.y - newTopRight.y) < 0.0001)

        // 贴左停靠拉右下角：向右 50、向下 37.5 恰好放大到 1.25x
        let expandedBottomTrailing = FloatingWindowResizeGeometry.rawScaleFromCornerDrag(
            startScale: 1.0,
            startSize: startSize,
            translation: CGSize(width: 50, height: 37.5),
            corner: .bottomTrailing
        )
        #expect(abs(expandedBottomTrailing - 1.25) < 0.0001)
    }

    @Test("向内深捏越过阈值触发折叠并保留恢复倍率，大尺寸快速微缩不会误折叠")
    func settleDistinguishesIntentionalCollapseFromFastShrink() {
        let range: ClosedRange<CGFloat> = 0.72...1.55

        // 深捏至阈值以下触发折叠，并保留手势前的 1.28x 供下次展开恢复
        let directCollapse = FloatingWindowResizeGeometry.settle(
            rawScale: 0.54,
            scaleVelocity: -0.4,
            previousCommittedScale: 1.28,
            spec: widgetSpec,
            effectiveRange: range
        )
        #expect(directCollapse == .collapsed(restoredScale: 1.28))

        // 尺寸已低于下界且带明显向内捏合速度时，动量投射顺势完成折叠
        let momentumCollapse = FloatingWindowResizeGeometry.settle(
            rawScale: 0.62,
            scaleVelocity: -1.5,
            previousCommittedScale: 1.0,
            spec: widgetSpec,
            effectiveRange: range
        )
        #expect(momentumCollapse == .collapsed(restoredScale: 1.0))

        // 从 1.5x 快速缩到 0.95x（仍在有效区间内），即使负速度很大也绝不能误触发折叠
        let fastShrink = FloatingWindowResizeGeometry.settle(
            rawScale: 0.95,
            scaleVelocity: -8.0,
            previousCommittedScale: 1.50,
            spec: widgetSpec,
            effectiveRange: range
        )
        #expect(fastShrink == .resized(scale: 0.72))
    }

    @Test("双指捏合抢占刚触发的单指拖拽并回滚偏移，双指抬起冷却期内屏蔽残留单指跳变")
    func pinchPreemptsOngoingDragAndSuppressesTrailingTouchJitter() {
        var interaction = FreeformFloatingWindowInteraction()
        let range: ClosedRange<CGFloat> = 0.78...1.95
        let spec = FloatingWindowResizeSpec(minScale: 0.78, maxScale: 2.15, collapseThresholdScale: 0.60)
        let viewport = FreeformFloatingWindowViewport(
            containerSize: CGSize(width: 390, height: 760),
            topPadding: 68,
            bottomPadding: 84,
            horizontalMargin: 12,
            defaultCenter: CGPoint(x: 100, y: 620)
        )
        let initialOffset = CGSize(width: 24, height: -30)

        // 第一根手指先微移 10pt 触发了单指拖拽
        let dragged = interaction.beginOrUpdateDrag(
            translation: CGSize(width: 10, height: -6),
            currentOffset: initialOffset,
            nowUptime: 100.0
        )
        #expect(dragged == CGSize(width: 34, height: -36))
        #expect(interaction.isDragging)

        // 第二根手指落下触发双指放大：应立即终止拖拽并返回拖拽前的原始偏移
        let rollback = interaction.updatePinch(
            magnification: 1.25,
            committedScale: 1.0,
            spec: spec,
            effectiveRange: range
        )
        #expect(rollback == initialOffset)
        #expect(!interaction.isDragging && interaction.isPinchResizing)

        // 缩放期间的单指拖拽更新与结束均被屏蔽
        #expect(interaction.beginOrUpdateDrag(translation: CGSize(width: 40, height: 40), currentOffset: initialOffset, nowUptime: 100.05) == nil)
        #expect(interaction.endDrag(translation: CGSize(width: 40, height: 40)) == nil)

        // 双指松开落定在 1.25x
        let settlement = interaction.endPinch(
            magnification: 1.25,
            velocity: 0,
            currentOffset: initialOffset,
            baseWidth: 168,
            headerHeight: 30,
            baseContentHeight: 82,
            viewport: viewport,
            spec: spec,
            effectiveRange: range,
            nowUptime: 100.2
        )
        #expect(settlement == .resized(scale: 1.25, offset: viewport.clampedOffset(initialOffset, panelSize: CGSize(width: 210, height: 133))))

        // 松手后 50ms 内的残余单指触摸被防抖屏蔽，冷却期过后恢复正常拖拽
        #expect(interaction.beginOrUpdateDrag(translation: CGSize(width: 12, height: 0), currentOffset: initialOffset, nowUptime: 100.25) == nil)
        #expect(interaction.beginOrUpdateDrag(translation: CGSize(width: 12, height: 0), currentOffset: initialOffset, nowUptime: 100.40) == CGSize(width: 36, height: -30))
    }
}
