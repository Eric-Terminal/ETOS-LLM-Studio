// ============================================================================
// ToolWidgetFloatingHost.swift
// ============================================================================
// ETOS LLM Studio
//
// iOS / iPadOS 聊天内 Widget 悬浮小窗（PiP 1:1 拖拽 + 橡皮筋软边界 + 动量投射吸边）、
// 贴边折叠胶囊、大尺寸交互预览 Sheet、UIKit 下拉手势防误触仲裁器与沉浸全屏承载层。
// ============================================================================

import ETOSCore
import SwiftUI
import UIKit
import WebKit

private struct FloatingWidgetSessionKey: EnvironmentKey {
    static let defaultValue: UUID? = nil
}

extension EnvironmentValues {
    var floatingWidgetSessionID: UUID? {
        get { self[FloatingWidgetSessionKey.self] }
        set { self[FloatingWidgetSessionKey.self] = newValue }
    }
}

@MainActor
struct ToolWidgetFloatingHost: View {
    let sessionID: UUID?
    var containerSize: CGSize = CGSize(width: 390, height: 760)
    var topPadding: CGFloat = 68
    var bottomPadding: CGFloat = 84
    var isLiquidGlassEnabled: Bool = false

    @ObservedObject private var controller = ToolWidgetFloatingController.shared

    var body: some View {
        if let sessionID, let state = controller.states[sessionID] {
            ToolWidgetSessionFloatingContainer(
                sessionID: sessionID,
                state: state,
                containerSize: containerSize,
                topPadding: topPadding,
                bottomPadding: bottomPadding,
                isLiquidGlassEnabled: isLiquidGlassEnabled
            )
        }
    }
}

// MARK: - 会话级 PiP 悬浮与展开容器

@MainActor
private struct ToolWidgetSessionFloatingContainer: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
    @ObservedObject private var controller = ToolWidgetFloatingController.shared

    let sessionID: UUID
    let state: ToolWidgetFloatingController.State
    let containerSize: CGSize
    let topPadding: CGFloat
    let bottomPadding: CGFloat
    let isLiquidGlassEnabled: Bool

    private enum ResizeSource {
        case swiftUIMagnify
        case webCanvasPinch
        case cornerDrag
    }

    @State private var dockedTrailing = true
    @State private var verticalAnchorRatio: CGFloat = 0.08
    @State private var dragStartCenter: CGPoint?
    @State private var liveDragCenter: CGPoint?
    @State private var activeResizeSource: ResizeSource?
    @State private var resizeStartScale: CGFloat?
    @State private var resizeStartSize: CGSize?
    @State private var resizeAnchorTopY: CGFloat?
    @State private var liveInteractiveScale: CGFloat?
    @State private var suppressDragUntilUptime: TimeInterval = 0
    @State private var hasUnreadVersionPulse = false
    @State private var pulseClearTask: Task<Void, Never>?

    private let headerHeight: CGFloat = 38
    private let collapsedPillSize = CGSize(width: 76, height: 38)
    private let resizeSpec = FloatingWindowResizeSpec(
        minScale: 0.72,
        maxScale: 1.65,
        collapseThresholdScale: 0.56
    )

    private var effectiveContainerSize: CGSize {
        CGSize(
            width: containerSize.width > 1 ? containerSize.width : 390,
            height: containerSize.height > 1 ? containerSize.height : 760
        )
    }

    private var baseMiniPanelMetrics: (width: CGFloat, canvasHeight: CGFloat) {
        let baseWidth: CGFloat = effectiveContainerSize.width >= 600 ? 256 : 236
        let maxAllowedWidth = max(192, effectiveContainerSize.width - 28)
        let width = min(baseWidth, maxAllowedWidth)
        let safeRatio = max(0.35, min(3.2, CGFloat(state.payload.inlineAspectRatio.value)))
        let idealCanvasHeight = round(width / safeRatio)
        let clampedCanvasHeight = min(max(idealCanvasHeight, 112), 184)
        return (width, clampedCanvasHeight)
    }

    private var maxAllowedMiniPanelSize: CGSize {
        CGSize(
            width: max(180, effectiveContainerSize.width - 24),
            height: max(150, effectiveContainerSize.height - topPadding - bottomPadding - 8)
        )
    }

    private var effectiveScaleRange: ClosedRange<CGFloat> {
        let metrics = baseMiniPanelMetrics
        return FloatingWindowResizeGeometry.effectiveScaleRange(
            spec: resizeSpec,
            baseWidth: metrics.width,
            headerHeight: headerHeight,
            baseContentHeight: metrics.canvasHeight,
            maxAllowedSize: maxAllowedMiniPanelSize
        )
    }

    private var committedMiniPanelScale: CGFloat {
        let range = effectiveScaleRange
        return min(max(CGFloat(state.miniWindowScale), range.lowerBound), range.upperBound)
    }

    private var activeMiniPanelScale: CGFloat {
        liveInteractiveScale ?? committedMiniPanelScale
    }

    private var miniPanelSize: CGSize {
        let metrics = baseMiniPanelMetrics
        return FloatingWindowResizeGeometry.panelSize(
            baseWidth: metrics.width,
            headerHeight: headerHeight,
            baseContentHeight: metrics.canvasHeight,
            scale: activeMiniPanelScale
        )
    }

    private var resizeCorner: FloatingWindowResizeCorner {
        dockedTrailing ? .bottomLeading : .bottomTrailing
    }

    private var currentFloatingSize: CGSize {
        state.isMinimized ? collapsedPillSize : miniPanelSize
    }

    private var expandedSheetBinding: Binding<Bool> {
        Binding(
            get: { controller.states[sessionID]?.isExpanded == true },
            set: { isPresented in
                if !isPresented, controller.states[sessionID]?.isExpanded == true {
                    controller.setExpanded(false, sessionID: sessionID)
                }
            }
        )
    }

    private var settleAnimation: Animation {
        accessibilityReduceMotion
            ? .easeOut(duration: 0.18)
            : .spring(response: 0.38, dampingFraction: 0.88)
    }

    var body: some View {
        Group {
            if state.isExpanded {
                Color.clear
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
            } else {
                let targetSize = currentFloatingSize
                let resting = restingCenter(for: targetSize, trailing: dockedTrailing, verticalRatio: verticalAnchorRatio)
                let center = liveDragCenter ?? liveResizeCenter(for: targetSize, fallback: resting)

                Group {
                    if state.isMinimized {
                        minimizedPillView
                            .transition(
                                accessibilityReduceMotion
                                    ? .opacity
                                    : .opacity.combined(with: .scale(scale: 0.84, anchor: dockedTrailing ? .trailing : .leading))
                            )
                    } else {
                        ToolWidgetMiniWindowView(
                            payload: state.payload,
                            webSession: state.webSession,
                            panelSize: targetSize,
                            headerHeight: headerHeight,
                            isLiquidGlassEnabled: isLiquidGlassEnabled,
                            resizeCorner: resizeCorner,
                            isResizing: activeResizeSource != nil,
                            headerDragGesture: dragGesture(for: targetSize).exclusively(
                                before: TapGesture().onEnded {
                                    controller.setExpanded(true, sessionID: sessionID)
                                }
                            ),
                            onCanvasPinchChanged: { scale, _ in
                                handlePinchResizeChanged(magnification: scale, source: .webCanvasPinch)
                            },
                            onCanvasPinchEnded: { scale, velocity in
                                handlePinchResizeEnded(magnification: scale, velocity: velocity, source: .webCanvasPinch)
                            },
                            onCornerResizeChanged: { translation in
                                handleCornerResizeChanged(translation: translation)
                            },
                            onCornerResizeEnded: { translation, velocity in
                                handleCornerResizeEnded(translation: translation, velocity: velocity)
                            },
                            onMinimize: {
                                withAnimation(settleAnimation) {
                                    controller.setMinimized(true, sessionID: sessionID)
                                }
                            },
                            onExpand: {
                                controller.setExpanded(true, sessionID: sessionID)
                            },
                            onClose: {
                                state.webSession.close()
                                withAnimation(settleAnimation) {
                                    controller.close(sessionID: sessionID)
                                }
                            }
                        )
                        .simultaneousGesture(
                            MagnifyGesture(minimumScaleDelta: 0.01)
                                .onChanged { value in
                                    handlePinchResizeChanged(magnification: value.magnification, source: .swiftUIMagnify)
                                }
                                .onEnded { value in
                                    handlePinchResizeEnded(magnification: value.magnification, velocity: value.velocity, source: .swiftUIMagnify)
                                }
                        )
                        .accessibilityAdjustableAction { direction in
                            let advancing = direction == .increment
                            let nextScale = FloatingWindowResizeGeometry.steppedScale(
                                current: committedMiniPanelScale,
                                advancing: advancing,
                                effectiveRange: effectiveScaleRange
                            )
                            withAnimation(settleAnimation) {
                                controller.setMiniWindowScale(Double(nextScale), sessionID: sessionID)
                            }
                        }
                        .transition(
                            accessibilityReduceMotion
                                ? .opacity
                                : .opacity.combined(with: .scale(scale: 0.94, anchor: dockedTrailing ? .topTrailing : .topLeading))
                        )
                    }
                }
                .position(x: center.x, y: center.y)
            }
        }
        .animation(settleAnimation, value: state.isMinimized)
        .animation(settleAnimation, value: state.payload.version)
        .onChange(of: state.payload.version) { oldVersion, newVersion in
            guard newVersion != oldVersion, state.isMinimized, !accessibilityReduceMotion else { return }
            pulseClearTask?.cancel()
            withAnimation(.spring(response: 0.3, dampingFraction: 0.78)) {
                hasUnreadVersionPulse = true
            }
            pulseClearTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(950))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.28)) {
                    hasUnreadVersionPulse = false
                }
            }
        }
        .onDisappear {
            pulseClearTask?.cancel()
            pulseClearTask = nil
        }
        .sheet(isPresented: expandedSheetBinding) {
            if let activeState = controller.states[sessionID] {
                ToolWidgetExpandedPreviewContainer(
                    pageContextID: "tool-widget-floating-\(sessionID.uuidString)",
                    payload: activeState.payload,
                    webSession: activeState.webSession,
                    isLiquidGlassEnabled: isLiquidGlassEnabled,
                    showsReturnToFloatingButton: true,
                    onDismissPreview: {
                        controller.setExpanded(false, sessionID: sessionID)
                    },
                    onCloseFloatingWindow: {
                        activeState.webSession.close()
                        controller.setExpanded(false, sessionID: sessionID)
                        controller.close(sessionID: sessionID)
                    }
                )
                .modifier(ToolWidgetExpandedSheetPresentationModifier())
            }
        }
    }

    private var minimizedPillView: some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkles.rectangle.stack")
                .etFont(.system(size: 13, weight: .semibold))
                .foregroundStyle(TelegramColors.attachButtonColor)

            Text(state.payload.versionBadgeText)
                .font(.caption2.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .contentTransition(.numericText())
        }
        .padding(.horizontal, 11)
        .frame(width: collapsedPillSize.width, height: collapsedPillSize.height)
        .background(
            ToolWidgetGlassSurface(
                cornerRadius: collapsedPillSize.height / 2,
                isLiquidGlassEnabled: isLiquidGlassEnabled,
                shadowRadius: 8,
                shadowY: 3,
                highlightPulse: hasUnreadVersionPulse
            )
        )
        .clipShape(Capsule())
        .contentShape(Capsule())
        .scaleEffect(hasUnreadVersionPulse ? 1.05 : 1.0)
        .gesture(
            dragGesture(for: collapsedPillSize).exclusively(
                before: TapGesture().onEnded {
                    hasUnreadVersionPulse = false
                    withAnimation(settleAnimation) {
                        controller.setMinimized(false, sessionID: sessionID)
                    }
                }
            )
        )
        .contextMenu {
            Button {
                hasUnreadVersionPulse = false
                withAnimation(settleAnimation) {
                    controller.setMinimized(false, sessionID: sessionID)
                }
            } label: {
                Label(
                    NSLocalizedString("widget.floating.expand_mini", value: "Expand Mini Window", comment: "将贴边胶囊展开为悬浮小窗"),
                    systemImage: "pip.exit"
                )
            }

            Button {
                hasUnreadVersionPulse = false
                withAnimation(settleAnimation) {
                    controller.setExpanded(true, sessionID: sessionID)
                }
            } label: {
                Label(
                    NSLocalizedString("widget.preview.expand", value: "Expand Preview", comment: "将卡片放大到大尺寸交互面板"),
                    systemImage: "arrow.up.left.and.arrow.down.right"
                )
            }

            Divider()

            Button(role: .destructive) {
                state.webSession.close()
                withAnimation(settleAnimation) {
                    controller.close(sessionID: sessionID)
                }
            } label: {
                Label(
                    NSLocalizedString("widget.floating.close", value: "Close Floating Window", comment: "彻底关闭悬浮窗并停止加载"),
                    systemImage: "xmark.circle"
                )
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            String(
                format: NSLocalizedString("widget.floating.expand.accessibility", value: "Expand Widget (%@)", comment: "展开已折叠的悬浮卡片小窗"),
                state.payload.versionedTitle
            )
        )
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            withAnimation(settleAnimation) {
                controller.setMinimized(false, sessionID: sessionID)
            }
        }
    }

    // MARK: - PiP 物理手势：1:1 跟随 + 橡皮筋软边界 + 动量投射吸边

    private func dragGesture(for panelSize: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .onChanged { value in
                guard activeResizeSource == nil,
                      ProcessInfo.processInfo.systemUptime >= suppressDragUntilUptime else { return }
                let bounds = safeCenterBounds(for: panelSize)
                if dragStartCenter == nil {
                    dragStartCenter = restingCenter(
                        for: panelSize,
                        trailing: dockedTrailing,
                        verticalRatio: verticalAnchorRatio
                    )
                }
                let origin = dragStartCenter ?? CGPoint(x: bounds.maxX, y: bounds.minY)
                let rawX = origin.x + value.translation.width
                let rawY = origin.y + value.translation.height
                liveDragCenter = CGPoint(
                    x: rubberBand(rawX, min: bounds.minX, max: bounds.maxX, limit: 28),
                    y: rubberBand(rawY, min: bounds.minY, max: bounds.maxY, limit: 32)
                )
            }
            .onEnded { value in
                guard activeResizeSource == nil, let origin = dragStartCenter else {
                    dragStartCenter = nil
                    liveDragCenter = nil
                    return
                }
                let bounds = safeCenterBounds(for: panelSize)
                let rawEndX = origin.x + value.translation.width
                let rawEndY = origin.y + value.translation.height

                // 采用 Apple Fluid Interfaces 指数衰减动量投射，让轻甩手势顺着轨迹飞向目标侧边。
                let projectedX = rawEndX + project(value.velocity.width, decelerationRate: 0.992)
                let projectedY = rawEndY + project(value.velocity.height, decelerationRate: 0.990)

                let targetTrailing = projectedX >= effectiveContainerSize.width * 0.5
                let clampedY = min(max(projectedY, bounds.minY), bounds.maxY)
                let spanY = max(1, bounds.maxY - bounds.minY)
                let targetRatio = (clampedY - bounds.minY) / spanY
                let switchedEdge = targetTrailing != dockedTrailing

                dragStartCenter = nil
                withAnimation(settleAnimation) {
                    dockedTrailing = targetTrailing
                    verticalAnchorRatio = min(max(targetRatio, 0), 1)
                    liveDragCenter = nil
                }

                if switchedEdge && !accessibilityReduceMotion {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.5)
                }
            }
    }

    private func safeCenterBounds(for size: CGSize) -> (minX: CGFloat, maxX: CGFloat, minY: CGFloat, maxY: CGFloat) {
        let horizontalMargin: CGFloat = state.isMinimized ? 8 : 12
        let minX = horizontalMargin + size.width * 0.5
        let maxX = max(minX, effectiveContainerSize.width - horizontalMargin - size.width * 0.5)
        let minY = topPadding + size.height * 0.5
        let maxY = max(minY, effectiveContainerSize.height - bottomPadding - size.height * 0.5)
        return (minX, maxX, minY, maxY)
    }

    private func restingCenter(for size: CGSize, trailing: Bool, verticalRatio: CGFloat) -> CGPoint {
        let bounds = safeCenterBounds(for: size)
        let clampedRatio = min(max(verticalRatio, 0), 1)
        return CGPoint(
            x: trailing ? bounds.maxX : bounds.minX,
            y: bounds.minY + (bounds.maxY - bounds.minY) * clampedRatio
        )
    }

    private func liveResizeCenter(for size: CGSize, fallback: CGPoint) -> CGPoint {
        guard let anchorTopY = resizeAnchorTopY else { return fallback }
        let bounds = safeCenterBounds(for: size)
        return CGPoint(
            x: dockedTrailing ? bounds.maxX : bounds.minX,
            y: min(max(anchorTopY + size.height * 0.5, bounds.minY), bounds.maxY)
        )
    }

    private func beginResizeSessionIfNeeded(source: ResizeSource) -> Bool {
        if let activeResizeSource, activeResizeSource != source {
            return false
        }
        if activeResizeSource == nil {
            // 双指捏合或底角缩放优先抢占可能刚抢跑几像素的顶栏单指拖拽，消除手势死锁与跳变。
            dragStartCenter = nil
            liveDragCenter = nil
            let startScale = committedMiniPanelScale
            let metrics = baseMiniPanelMetrics
            let startSize = FloatingWindowResizeGeometry.panelSize(
                baseWidth: metrics.width,
                headerHeight: headerHeight,
                baseContentHeight: metrics.canvasHeight,
                scale: startScale
            )
            let currentCenter = restingCenter(
                for: startSize,
                trailing: dockedTrailing,
                verticalRatio: verticalAnchorRatio
            )
            activeResizeSource = source
            resizeStartScale = startScale
            resizeStartSize = startSize
            resizeAnchorTopY = currentCenter.y - startSize.height * 0.5
        }
        return true
    }

    private func handlePinchResizeChanged(magnification: CGFloat, source: ResizeSource) {
        guard !state.isMinimized, beginResizeSessionIfNeeded(source: source) else { return }
        let baseScale = resizeStartScale ?? committedMiniPanelScale
        let rawScale = baseScale * magnification
        liveInteractiveScale = FloatingWindowResizeGeometry.interactiveScale(
            rawScale: rawScale,
            spec: resizeSpec,
            effectiveRange: effectiveScaleRange
        )
    }

    private func handlePinchResizeEnded(magnification: CGFloat, velocity: CGFloat, source: ResizeSource) {
        guard activeResizeSource == source else { return }
        let baseScale = resizeStartScale ?? committedMiniPanelScale
        let rawScale = baseScale * magnification
        let scaleVelocity = baseScale * velocity
        commitResizeSession(rawScale: rawScale, scaleVelocity: scaleVelocity, baseScale: baseScale)
    }

    private func handleCornerResizeChanged(translation: CGSize) {
        guard !state.isMinimized, beginResizeSessionIfNeeded(source: .cornerDrag) else { return }
        let baseScale = resizeStartScale ?? committedMiniPanelScale
        let startSize = resizeStartSize ?? miniPanelSize
        let rawScale = FloatingWindowResizeGeometry.rawScaleFromCornerDrag(
            startScale: baseScale,
            startSize: startSize,
            translation: translation,
            corner: resizeCorner
        )
        liveInteractiveScale = FloatingWindowResizeGeometry.interactiveScale(
            rawScale: rawScale,
            spec: resizeSpec,
            effectiveRange: effectiveScaleRange
        )
    }

    private func handleCornerResizeEnded(translation: CGSize, velocity: CGSize) {
        guard activeResizeSource == .cornerDrag else { return }
        let baseScale = resizeStartScale ?? committedMiniPanelScale
        let startSize = resizeStartSize ?? miniPanelSize
        let rawScale = FloatingWindowResizeGeometry.rawScaleFromCornerDrag(
            startScale: baseScale,
            startSize: startSize,
            translation: translation,
            corner: resizeCorner
        )
        let scaleVelocity = FloatingWindowResizeGeometry.scaleVelocityFromCornerDrag(
            startScale: baseScale,
            startSize: startSize,
            velocity: velocity,
            corner: resizeCorner
        )
        commitResizeSession(rawScale: rawScale, scaleVelocity: scaleVelocity, baseScale: baseScale)
    }

    private func commitResizeSession(rawScale: CGFloat, scaleVelocity: CGFloat, baseScale: CGFloat) {
        let anchorTopY = resizeAnchorTopY
        let outcome = FloatingWindowResizeGeometry.settle(
            rawScale: rawScale,
            scaleVelocity: scaleVelocity,
            previousCommittedScale: baseScale,
            spec: resizeSpec,
            effectiveRange: effectiveScaleRange
        )
        activeResizeSource = nil
        resizeStartScale = nil
        resizeStartSize = nil
        suppressDragUntilUptime = ProcessInfo.processInfo.systemUptime + FreeformFloatingWindowInteraction.postResizeDragCooldown

        switch outcome {
        case .collapsed(let restoredScale):
            resizeAnchorTopY = nil
            liveInteractiveScale = nil
            controller.setMiniWindowScale(Double(restoredScale), sessionID: sessionID)
            withAnimation(settleAnimation) {
                controller.setMinimized(true, sessionID: sessionID)
            }
            if !accessibilityReduceMotion {
                UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.55)
            }
        case .resized(let targetScale):
            let metrics = baseMiniPanelMetrics
            let settledSize = FloatingWindowResizeGeometry.panelSize(
                baseWidth: metrics.width,
                headerHeight: headerHeight,
                baseContentHeight: metrics.canvasHeight,
                scale: targetScale
            )
            let bounds = safeCenterBounds(for: settledSize)
            let nextRatio: CGFloat
            if let anchorTopY {
                let clampedY = min(max(anchorTopY + settledSize.height * 0.5, bounds.minY), bounds.maxY)
                let spanY = max(1, bounds.maxY - bounds.minY)
                nextRatio = min(max((clampedY - bounds.minY) / spanY, 0), 1)
            } else {
                nextRatio = verticalAnchorRatio
            }
            withAnimation(settleAnimation) {
                resizeAnchorTopY = nil
                liveInteractiveScale = nil
                verticalAnchorRatio = nextRatio
                controller.setMiniWindowScale(Double(targetScale), sessionID: sessionID)
            }
        }
    }

    private func project(_ initialVelocity: CGFloat, decelerationRate: CGFloat) -> CGFloat {
        (initialVelocity / 1000.0) * decelerationRate / (1.0 - decelerationRate)
    }

    private func rubberBand(_ value: CGFloat, min minValue: CGFloat, max maxValue: CGFloat, limit: CGFloat) -> CGFloat {
        if value < minValue {
            return minValue - rubberBandDistance(minValue - value, dimension: limit)
        }
        if value > maxValue {
            return maxValue + rubberBandDistance(value - maxValue, dimension: limit)
        }
        return value
    }

    private func rubberBandDistance(_ overshoot: CGFloat, dimension: CGFloat, constant: CGFloat = 0.55) -> CGFloat {
        guard dimension > 0 else { return 0 }
        return (overshoot * dimension * constant) / (dimension + constant * abs(overshoot))
    }
}

// MARK: - 迷你悬浮小窗内容

@MainActor
private struct ToolWidgetMiniWindowView<HeaderGesture: Gesture>: View {
    @Environment(\.colorScheme) private var colorScheme
    let payload: ToolWidgetPayload
    @ObservedObject var webSession: ToolWidgetWebViewSession
    let panelSize: CGSize
    let headerHeight: CGFloat
    let isLiquidGlassEnabled: Bool
    let resizeCorner: FloatingWindowResizeCorner
    let isResizing: Bool
    let headerDragGesture: HeaderGesture
    let onCanvasPinchChanged: (CGFloat, CGFloat) -> Void
    let onCanvasPinchEnded: (CGFloat, CGFloat) -> Void
    let onCornerResizeChanged: (CGSize) -> Void
    let onCornerResizeEnded: (CGSize, CGSize) -> Void
    let onMinimize: () -> Void
    let onExpand: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: "sparkles.rectangle.stack")
                        .etFont(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(TelegramColors.attachButtonColor)

                    Text(payload.resolvedTitle)
                        .etFont(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    ToolWidgetVersionPill(versionText: payload.versionBadgeText)

                    if webSession.isLoading {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.75)
                    }

                    Spacer(minLength: 6)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(headerDragGesture)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(payload.versionedTitle)
                .accessibilityHint(NSLocalizedString("widget.floating.header.hint", value: "Drag to reposition, tap to expand", comment: "悬浮小窗顶栏无障碍操作提示"))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction(.default, onExpand)

                HStack(spacing: 4) {
                    miniHeaderActionButton(
                        systemImage: "minus",
                        accessibilityLabel: NSLocalizedString("最小化", value: "Minimize", comment: "将悬浮卡片小窗折叠为贴边胶囊"),
                        action: onMinimize
                    )
                    miniHeaderActionButton(
                        systemImage: "arrow.up.left.and.arrow.down.right",
                        accessibilityLabel: NSLocalizedString("widget.preview.expand", value: "Expand Preview", comment: "将卡片放大到大尺寸交互面板"),
                        action: onExpand
                    )
                    miniHeaderActionButton(
                        systemImage: "xmark",
                        accessibilityLabel: NSLocalizedString("关闭", comment: "关闭悬浮卡片小窗"),
                        isCloseAction: true,
                        action: onClose
                    )
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, 6)
            .frame(height: headerHeight)

            Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08)
                .frame(height: 0.5)

            FloatingWidgetCanvas(
                session: webSession,
                interactiveScrolling: false,
                isDark: colorScheme == .dark,
                onPinchChanged: onCanvasPinchChanged,
                onPinchEnded: onCanvasPinchEnded
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(canvasBackdropColor)
            .clipped()
        }
        .frame(width: panelSize.width, height: panelSize.height)
        .overlay(alignment: resizeCorner.alignment) {
            FloatingWindowCornerArcHandle(
                corner: resizeCorner,
                cornerRadius: 16,
                isActive: isResizing,
                onChanged: onCornerResizeChanged,
                onEnded: onCornerResizeEnded
            )
        }
        .background(
            ToolWidgetGlassSurface(
                cornerRadius: 16,
                isLiquidGlassEnabled: isLiquidGlassEnabled,
                shadowRadius: 12,
                shadowY: 5
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func miniHeaderActionButton(
        systemImage: String,
        accessibilityLabel: String,
        isCloseAction: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .etFont(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(isCloseAction ? Color.primary.opacity(0.78) : Color.secondary)
                .frame(width: 24, height: 24)
                .background(
                    Circle()
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.06))
                )
                .frame(width: 28, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
    }

    private var canvasBackdropColor: Color {
        colorScheme == .dark
            ? Color(uiColor: .secondarySystemBackground).opacity(0.65)
            : Color.white.opacity(0.72)
    }
}

// MARK: - 展开大尺寸交互预览（Sheet + 沉浸全屏 + 防下拉误触 + 页面向导）

@MainActor
struct ToolWidgetExpandedSheetPresentationModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .presentationSizing(.page)
        } else {
            content
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
    }
}

@MainActor
struct ToolWidgetExpandedPreviewContainer: View {
    @Environment(\.colorScheme) private var colorScheme

    let pageContextID: String
    let payload: ToolWidgetPayload
    @ObservedObject var webSession: ToolWidgetWebViewSession
    let isLiquidGlassEnabled: Bool
    let showsReturnToFloatingButton: Bool
    let onDismissPreview: () -> Void
    var onCloseFloatingWindow: (() -> Void)? = nil

    @State private var showsActionsSheet = false
    @State private var showsImmersiveFullscreen = false
    @State private var showsFullscreenActionsSheet = false

    var body: some View {
        NavigationStack {
            ZStack {
                Color(uiColor: .systemBackground)
                    .ignoresSafeArea()

                if !showsImmersiveFullscreen {
                    FloatingWidgetCanvas(
                        session: webSession,
                        interactiveScrolling: true,
                        isDark: colorScheme == .dark
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(
                        ToolWidgetSheetDismissArbiter(protectedWebView: webSession.webView)
                    )
                }

                if webSession.isLoading && !showsImmersiveFullscreen {
                    ProgressView()
                        .padding(10)
                        .background(.ultraThinMaterial, in: Capsule())
                        .allowsHitTesting(false)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(action: onDismissPreview) {
                        Label(
                            showsReturnToFloatingButton
                                ? NSLocalizedString("widget.floating.return", value: "Return to Mini Window", comment: "收起大面板回到悬浮小窗")
                                : NSLocalizedString("关闭", comment: "关闭卡片预览"),
                            systemImage: showsReturnToFloatingButton ? "pip.enter" : "xmark"
                        )
                    }
                }

                ToolbarItem(placement: .principal) {
                    HStack(spacing: 6) {
                        Text(payload.resolvedTitle)
                            .etFont(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        ToolWidgetVersionPill(versionText: payload.versionBadgeText)
                    }
                }

                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        webSession.reload()
                    } label: {
                        Label(
                            NSLocalizedString("widget.action.reload", value: "Reload Widget", comment: "重新加载网页卡片"),
                            systemImage: "arrow.clockwise"
                        )
                    }
                    .disabled(webSession.isLoading)

                    Button {
                        showsImmersiveFullscreen = true
                    } label: {
                        Label(
                            NSLocalizedString("widget.fullscreen.enter", value: "Immersive Full Screen", comment: "进入无状态栏沉浸全屏预览"),
                            systemImage: "arrow.up.left.and.arrow.down.right"
                        )
                    }

                    if let onCloseFloatingWindow {
                        Menu {
                            Button {
                                showsActionsSheet = true
                            } label: {
                                Label(
                                    NSLocalizedString("内联内容", comment: "打开内联内容导出与源码菜单"),
                                    systemImage: "square.and.arrow.up"
                                )
                            }

                            Divider()

                            Button(role: .destructive) {
                                webSession.close()
                                onCloseFloatingWindow()
                            } label: {
                                Label(
                                    NSLocalizedString("widget.floating.close", value: "Close Floating Window", comment: "彻底关闭悬浮窗并停止加载"),
                                    systemImage: "xmark.circle"
                                )
                            }
                        } label: {
                            Label(
                                NSLocalizedString("更多", comment: ""),
                                systemImage: "ellipsis.circle"
                            )
                        }
                    } else {
                        Button {
                            showsActionsSheet = true
                        } label: {
                            Label(
                                NSLocalizedString("内联内容", comment: "打开内联内容导出与源码菜单"),
                                systemImage: "ellipsis.circle"
                            )
                        }
                    }
                }
            }
        }
        .guideSettingsPageContext(
            id: GuidePageID(rawValue: pageContextID),
            title: payload.resolvedTitle,
            documents: [
                GuideDocumentReference(id: "inline-html-actions", title: NSLocalizedString("内联内容", comment: "内联内容向导文档标题"))
            ],
            settings: [
                .readOnly("title", label: NSLocalizedString("widget.meta.title", value: "Title", comment: "卡片标题只读字段"), value: { .string(payload.resolvedTitle) }),
                .readOnly("version", label: NSLocalizedString("widget.meta.version", value: "Version", comment: "卡片版本只读字段"), value: { .int(payload.version) }),
                .readOnly("aspect_ratio", label: NSLocalizedString("widget.meta.aspect_ratio", value: "Aspect Ratio", comment: "卡片画幅比例只读字段"), value: { .string(payload.inlineAspectRatio.rawValue) }),
                .readOnly("loading", label: NSLocalizedString("widget.meta.loading", value: "Loading", comment: "卡片加载状态只读字段"), value: { .bool(webSession.isLoading) })
            ]
        )
        .sheet(isPresented: $showsActionsSheet) {
            NavigationStack {
                InlineHTMLActionsView(content: webSession.content) { EmptyView() }
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(NSLocalizedString("完成", comment: "关闭内联内容操作面板")) {
                                showsActionsSheet = false
                            }
                        }
                    }
            }
        }
        .fullScreenCover(isPresented: $showsImmersiveFullscreen) {
            ZStack(alignment: .bottomTrailing) {
                Color(uiColor: .systemBackground)
                    .ignoresSafeArea()

                FloatingWidgetCanvas(
                    session: webSession,
                    interactiveScrolling: true,
                    isDark: colorScheme == .dark
                )
                .ignoresSafeArea()

                Menu {
                    Button {
                        showsImmersiveFullscreen = false
                    } label: {
                        Label(
                            NSLocalizedString("widget.fullscreen.exit", value: "Exit Full Screen", comment: "退出沉浸全屏返回预览面板"),
                            systemImage: "arrow.down.right.and.arrow.up.left"
                        )
                    }

                    Button {
                        webSession.reload()
                    } label: {
                        Label(
                            NSLocalizedString("widget.action.reload", value: "Reload Widget", comment: "重新加载网页卡片"),
                            systemImage: "arrow.clockwise"
                        )
                    }

                    Button {
                        showsFullscreenActionsSheet = true
                    } label: {
                        Label(
                            NSLocalizedString("内联内容", comment: "打开内联内容导出与源码菜单"),
                            systemImage: "square.and.arrow.up"
                        )
                    }

                    Divider()

                    Button {
                        showsImmersiveFullscreen = false
                        DispatchQueue.main.async {
                            onDismissPreview()
                        }
                    } label: {
                        Label(
                            showsReturnToFloatingButton
                                ? NSLocalizedString("widget.floating.return", value: "Return to Mini Window", comment: "收起大面板回到悬浮小窗")
                                : NSLocalizedString("关闭", comment: "关闭卡片预览"),
                            systemImage: showsReturnToFloatingButton ? "pip.enter" : "xmark"
                        )
                    }

                    if let onCloseFloatingWindow {
                        Button(role: .destructive) {
                            webSession.close()
                            showsImmersiveFullscreen = false
                            DispatchQueue.main.async {
                                onCloseFloatingWindow()
                            }
                        } label: {
                            Label(
                                NSLocalizedString("widget.floating.close", value: "Close Floating Window", comment: "彻底关闭悬浮窗并停止加载"),
                                systemImage: "xmark.circle"
                            )
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .etFont(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 42, height: 42)
                        .background(
                            ToolWidgetGlassSurface(
                                cornerRadius: 21,
                                isLiquidGlassEnabled: isLiquidGlassEnabled,
                                shadowRadius: 8,
                                shadowY: 3
                            )
                        )
                        .clipShape(Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, 18)
                .padding(.bottom, 18)
                .accessibilityLabel(NSLocalizedString("widget.fullscreen.menu", value: "Full Screen Options", comment: "沉浸全屏右下角悬浮操作菜单"))
            }
            .statusBarHidden(true)
            .sheet(isPresented: $showsFullscreenActionsSheet) {
                NavigationStack {
                    InlineHTMLActionsView(content: webSession.content) { EmptyView() }
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button(NSLocalizedString("完成", comment: "关闭内联内容操作面板")) {
                                    showsFullscreenActionsSheet = false
                                }
                            }
                        }
                }
            }
        }
    }
}

// MARK: - 共享视觉组件与 WebView 承载层

@MainActor
struct ToolWidgetVersionPill: View {
    @Environment(\.colorScheme) private var colorScheme
    let versionText: String

    var body: some View {
        Text(versionText)
            .font(.system(size: 10, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .contentTransition(.numericText())
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(
                Capsule()
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.07))
            )
    }
}

@MainActor
struct ToolWidgetGlassSurface: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var appConfig = AppConfigStore.shared

    let cornerRadius: CGFloat
    let isLiquidGlassEnabled: Bool
    var shadowRadius: CGFloat = 10
    var shadowY: CGFloat = 4
    var highlightPulse: Bool = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        Group {
            if isLiquidGlassEnabled {
                if #available(iOS 26.0, *) {
                    shape
                        .fill(Color.clear)
                        .glassEffect(.clear, in: shape)
                        .overlay(shape.fill(glassOverlayColor))
                        .overlay(shape.stroke(strokeColor, lineWidth: highlightPulse ? 1.2 : 0.5))
                        .shadow(color: shadowColor, radius: shadowRadius, x: 0, y: shadowY)
                } else {
                    fallbackMaterial(shape: shape)
                }
            } else {
                fallbackMaterial(shape: shape)
            }
        }
    }

    private func fallbackMaterial(shape: RoundedRectangle) -> some View {
        shape
            .fill(.ultraThinMaterial)
            .overlay(shape.fill(glassOverlayColor))
            .overlay(shape.stroke(strokeColor, lineWidth: highlightPulse ? 1.2 : 0.5))
            .shadow(color: shadowColor, radius: shadowRadius, x: 0, y: shadowY)
    }

    private var glassOverlayColor: Color {
        let opacity = LiquidGlassTintSetting.normalized(appConfig.liquidGlassTintOpacity)
        return colorScheme == .dark ? Color.black.opacity(opacity) : Color.white.opacity(opacity)
    }

    private var strokeColor: Color {
        if highlightPulse {
            return TelegramColors.attachButtonColor.opacity(0.85)
        }
        return Color.white.opacity(colorScheme == .dark ? 0.18 : 0.28)
    }

    private var shadowColor: Color {
        Color.black.opacity(colorScheme == .dark ? 0.32 : 0.12)
    }
}

@MainActor
struct FloatingWidgetCanvas: UIViewRepresentable {
    let session: ToolWidgetWebViewSession
    let interactiveScrolling: Bool
    let isDark: Bool
    var onPinchChanged: ((CGFloat, CGFloat) -> Void)? = nil
    var onPinchEnded: ((CGFloat, CGFloat) -> Void)? = nil

    func makeUIView(context: Context) -> WidgetHostContainerView {
        let container = WidgetHostContainerView()
        container.backgroundColor = .clear
        return container
    }

    func updateUIView(_ container: WidgetHostContainerView, context: Context) {
        session.applyColorScheme(isDark: isDark)
        session.setInteractiveScrolling(interactiveScrolling)
        container.configurePinchCallbacks(
            isEnabled: !interactiveScrolling && onPinchChanged != nil,
            onChanged: onPinchChanged,
            onEnded: onPinchEnded
        )

        let webView = session.webView
        container.hostedWebView = webView
        if webView.superview !== container {
            webView.removeFromSuperview()
            for subview in container.subviews {
                subview.removeFromSuperview()
            }
            webView.frame = container.bounds
            webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            container.addSubview(webView)
        } else if webView.frame != container.bounds, !container.bounds.isEmpty {
            webView.frame = container.bounds
        }
    }

    static func dismantleUIView(_ container: WidgetHostContainerView, coordinator: ()) {
        container.configurePinchCallbacks(isEnabled: false, onChanged: nil, onEnded: nil)
        if let webView = container.hostedWebView, webView.superview === container {
            webView.removeFromSuperview()
        }
        container.hostedWebView = nil
    }
}

@MainActor
final class WidgetHostContainerView: UIView, UIGestureRecognizerDelegate {
    weak var hostedWebView: WKWebView?
    private var onPinchChanged: ((CGFloat, CGFloat) -> Void)?
    private var onPinchEnded: ((CGFloat, CGFloat) -> Void)?
    private lazy var pinchRecognizer: UIPinchGestureRecognizer = {
        let recognizer = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        recognizer.delegate = self
        recognizer.cancelsTouchesInView = false
        addGestureRecognizer(recognizer)
        return recognizer
    }()

    func configurePinchCallbacks(
        isEnabled: Bool,
        onChanged: ((CGFloat, CGFloat) -> Void)?,
        onEnded: ((CGFloat, CGFloat) -> Void)?
    ) {
        onPinchChanged = onChanged
        onPinchEnded = onEnded
        pinchRecognizer.isEnabled = isEnabled
    }

    @objc private func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
        switch recognizer.state {
        case .began, .changed:
            onPinchChanged?(recognizer.scale, recognizer.velocity)
        case .ended, .cancelled, .failed:
            onPinchEnded?(recognizer.scale, recognizer.velocity)
        default:
            break
        }
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        // 允许穿过 WebKit 内部触摸识别器捕获小窗上的双指捏合，且不阻塞单指按钮点击。
        gestureRecognizer === pinchRecognizer
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let hostedWebView, hostedWebView.superview === self, hostedWebView.frame != bounds {
            hostedWebView.frame = bounds
        }
    }
}

// MARK: - UIKit Sheet 下拉关闭手势仲裁器

/// 同步拦截落点位于交互式 WebView 内部的 Sheet 下拉关闭手势，保留顶部导航栏的原生下拉关闭能力。
@MainActor
struct ToolWidgetSheetDismissArbiter: UIViewRepresentable {
    let protectedWebView: WKWebView

    func makeUIView(context: Context) -> SheetDismissArbiterProbeView {
        let view = SheetDismissArbiterProbeView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.protectedWebView = protectedWebView
        return view
    }

    func updateUIView(_ uiView: SheetDismissArbiterProbeView, context: Context) {
        uiView.protectedWebView = protectedWebView
        uiView.installProxiesIfNeeded()
    }

    static func dismantleUIView(_ uiView: SheetDismissArbiterProbeView, coordinator: ()) {
        uiView.restoreAllDelegates()
    }
}

@MainActor
final class SheetDismissArbiterProbeView: UIView {
    private struct HookedGestureEntry {
        weak var gesture: UIPanGestureRecognizer?
        let proxy: SheetPanGestureDelegateProxy
    }

    weak var protectedWebView: WKWebView? {
        didSet {
            for entry in hookedEntries {
                entry.proxy.protectedView = protectedWebView
            }
        }
    }

    private var hookedEntries: [HookedGestureEntry] = []

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            installProxiesIfNeeded()
            DispatchQueue.main.async { [weak self] in
                self?.installProxiesIfNeeded()
            }
        } else {
            restoreAllDelegates()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if window != nil {
            installProxiesIfNeeded()
        }
    }

    func installProxiesIfNeeded() {
        guard let window, let protectedWebView else { return }
        hookedEntries.removeAll { $0.gesture == nil }

        var cursor: UIView? = superview
        while let ancestor = cursor, ancestor !== window {
            if let recognizers = ancestor.gestureRecognizers {
                for recognizer in recognizers {
                    guard let pan = recognizer as? UIPanGestureRecognizer,
                          !(pan is UIScreenEdgePanGestureRecognizer),
                          !isOwnedByWebView(pan, webView: protectedWebView) else {
                        continue
                    }
                    if let existingProxy = pan.delegate as? SheetPanGestureDelegateProxy {
                        existingProxy.protectedView = protectedWebView
                        continue
                    }
                    let proxy = SheetPanGestureDelegateProxy(
                        originalDelegate: pan.delegate,
                        protectedView: protectedWebView
                    )
                    pan.delegate = proxy
                    hookedEntries.append(HookedGestureEntry(gesture: pan, proxy: proxy))
                }
            }
            cursor = ancestor.superview
        }
    }

    func restoreAllDelegates() {
        for entry in hookedEntries {
            if let gesture = entry.gesture, gesture.delegate === entry.proxy {
                gesture.delegate = entry.proxy.originalDelegate
            }
        }
        hookedEntries.removeAll()
    }

    private func isOwnedByWebView(_ recognizer: UIGestureRecognizer, webView: WKWebView) -> Bool {
        guard let hostView = recognizer.view else { return false }
        return hostView === webView || hostView.isDescendant(of: webView)
    }
}

@MainActor
private final class SheetPanGestureDelegateProxy: NSObject, UIGestureRecognizerDelegate {
    weak var originalDelegate: UIGestureRecognizerDelegate?
    weak var protectedView: UIView?

    init(originalDelegate: UIGestureRecognizerDelegate?, protectedView: UIView?) {
        self.originalDelegate = originalDelegate
        self.protectedView = protectedView
        super.init()
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if let protectedView,
           protectedView.window != nil,
           !protectedView.isHidden,
           protectedView.alpha > 0.01 {
            let touchPoint = gestureRecognizer.location(in: protectedView)
            if protectedView.bounds.contains(touchPoint) {
                return false
            }
        }
        return originalDelegate?.gestureRecognizerShouldBegin?(gestureRecognizer) ?? true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        originalDelegate?.gestureRecognizer?(gestureRecognizer, shouldRecognizeSimultaneouslyWith: otherGestureRecognizer) ?? false
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        originalDelegate?.gestureRecognizer?(gestureRecognizer, shouldRequireFailureOf: otherGestureRecognizer) ?? false
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        originalDelegate?.gestureRecognizer?(gestureRecognizer, shouldBeRequiredToFailBy: otherGestureRecognizer) ?? false
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        originalDelegate?.gestureRecognizer?(gestureRecognizer, shouldReceive: touch) ?? true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive press: UIPress) -> Bool {
        originalDelegate?.gestureRecognizer?(gestureRecognizer, shouldReceive: press) ?? true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive event: UIEvent) -> Bool {
        originalDelegate?.gestureRecognizer?(gestureRecognizer, shouldReceive: event) ?? true
    }
}
