// ============================================================================
// GuideFloatingOverlay.swift
// ============================================================================
// ETOS LLM Studio iOS App
//
// 设置层中的 44pt 可拖动入口；展开后标题栏承接拖动，支持双指捏合与底角单指收放面板尺寸。
// ============================================================================

import SwiftUI
import UIKit
import ETOSCore

struct GuideFloatingOverlay: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @EnvironmentObject private var viewModel: ChatViewModel
    @ObservedObject var controller: GuideConversationController
    @ObservedObject private var coordinator = GuideContextCoordinator.shared

    @State private var isPanelPresented = false
    @Binding var isFullConversationPresented: Bool
    @State private var offset = CGSize.zero
    @State private var panelScale: CGFloat = 1.0
    @State private var interaction = FreeformFloatingWindowInteraction()

    private let headerHeight: CGFloat = 48
    private let resizeSpec = FloatingWindowResizeSpec(
        minScale: 0.66,
        maxScale: 1.35,
        collapseThresholdScale: 0.52
    )

    var body: some View {
        GeometryReader { geometry in
            let container = geometry.size
            let scaleRange = effectiveScaleRange(in: container)
            let committedScale = min(max(panelScale, scaleRange.lowerBound), scaleRange.upperBound)
            let activeScale = interaction.liveInteractiveScale ?? committedScale
            let baseSize = basePanelSize(in: container)
            let panelSize = resolvedPanelSize(base: baseSize, scale: activeScale)
            let displayedSize = isPanelPresented ? panelSize : CGSize(width: 44, height: 44)
            let referenceSize = isPanelPresented ? baseSize : CGSize(width: 44, height: 44)
            let viewport = makeViewport(referenceSize: referenceSize, container: container)
            let resolvedOffset = interaction.isDragging
                ? offset
                : viewport.clampedOffset(offset, panelSize: displayedSize)
            let positionedCenter: CGPoint = {
                if isPanelPresented, let liveCornerCenter = interaction.liveCornerCenter {
                    return viewport.clampedCenter(liveCornerCenter, panelSize: displayedSize)
                }
                return CGPoint(
                    x: viewport.defaultCenter.x + resolvedOffset.width,
                    y: viewport.defaultCenter.y + resolvedOffset.height
                )
            }()

            Group {
                if isPanelPresented {
                    panel(
                        size: panelSize,
                        baseSize: baseSize,
                        viewport: viewport,
                        container: container,
                        scaleRange: scaleRange,
                        committedScale: committedScale
                    )
                } else {
                    floatingButton(viewport: viewport)
                }
            }
            .frame(width: displayedSize.width, height: displayedSize.height)
            .position(x: positionedCenter.x, y: positionedCenter.y)
            .animation(settleAnimation, value: isPanelPresented)
        }
        .onReceive(NotificationCenter.default.publisher(for: .requestGuideModelManagement)) { _ in
            isFullConversationPresented = false
            isPanelPresented = false
        }
    }

    private func floatingButton(viewport: FreeformFloatingWindowViewport) -> some View {
        Button {
            if dynamicTypeSize.isAccessibilitySize {
                isFullConversationPresented = true
            } else {
                isPanelPresented = true
            }
        } label: {
            Image(systemName: "questionmark.bubble.fill")
                .font(.system(size: 18, weight: .semibold))
                .frame(width: 44, height: 44)
                .background(floatingBackground(Circle()))
        }
        .buttonStyle(.plain)
        .contentShape(Circle())
        .simultaneousGesture(dragGesture(
            size: CGSize(width: 44, height: 44),
            viewport: viewport,
            snapsToHorizontalEdge: true
        ))
        .accessibilityLabel(NSLocalizedString("打开使用助手", value: "Open App Guide", comment: "向导浮球辅助标签"))
        .accessibilityHint(currentPageAccessibilityHint)
    }

    private func panel(
        size: CGSize,
        baseSize: CGSize,
        viewport: FreeformFloatingWindowViewport,
        container: CGSize,
        scaleRange: ClosedRange<CGFloat>,
        committedScale: CGFloat
    ) -> some View {
        let baseContentHeight = max(120, baseSize.height - headerHeight)
        let bounded = viewport.clampedOffset(offset, panelSize: size)
        let corner: FloatingWindowResizeCorner =
            (viewport.defaultCenter.x + bounded.width) >= container.width * 0.5 ? .bottomLeading : .bottomTrailing

        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "questionmark.bubble.fill")
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 1) {
                    Text(NSLocalizedString("使用助手", value: "App Guide", comment: "向导面板标题"))
                        .font(.headline)
                    Text(coordinator.activePage?.title ?? NSLocalizedString("当前页面", value: "Current Page", comment: "向导未知页面标题"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Button {
                    isFullConversationPresented = true
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                }
                .accessibilityLabel(NSLocalizedString("展开向导", value: "Expand Guide", comment: "展开向导按钮"))
                Button {
                    controller.clear()
                } label: {
                    Image(systemName: "trash")
                }
                .disabled(controller.messages.isEmpty && controller.pendingProposal == nil)
                .accessibilityLabel(NSLocalizedString("清空向导上下文", value: "Clear Guide Context", comment: "清空向导按钮"))
                Button {
                    isPanelPresented = false
                } label: {
                    Image(systemName: "xmark")
                }
                .accessibilityLabel(NSLocalizedString("收起向导", value: "Collapse Guide", comment: "收起向导按钮"))
            }
            .padding(.horizontal)
            .frame(height: headerHeight)
            .contentShape(Rectangle())
            .gesture(dragGesture(size: size, viewport: viewport))

            Divider()
            GuideConversationView(controller: controller, compact: true)
                .environmentObject(viewModel)
        }
        .overlay(alignment: corner.alignment) {
            FloatingWindowCornerArcHandle(
                corner: corner,
                cornerRadius: 22,
                isActive: interaction.isResizing,
                onChanged: { translation in
                    if let rollback = interaction.updateCornerDrag(
                        translation: translation,
                        corner: corner,
                        committedScale: committedScale,
                        currentOffset: offset,
                        baseWidth: baseSize.width,
                        headerHeight: headerHeight,
                        baseContentHeight: baseContentHeight,
                        viewport: viewport,
                        spec: resizeSpec,
                        effectiveRange: scaleRange
                    ) {
                        offset = rollback
                    }
                },
                onEnded: { translation, velocity in
                    guard let settlement = interaction.endCornerDrag(
                        translation: translation,
                        velocity: velocity,
                        corner: corner,
                        baseWidth: baseSize.width,
                        headerHeight: headerHeight,
                        baseContentHeight: baseContentHeight,
                        viewport: viewport,
                        spec: resizeSpec,
                        effectiveRange: scaleRange
                    ) else { return }
                    applySettlement(settlement, container: container)
                }
            )
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .background(floatingBackground(RoundedRectangle(cornerRadius: 22, style: .continuous)))
        .shadow(color: .black.opacity(0.16), radius: 16, y: 8)
        .simultaneousGesture(
            MagnifyGesture(minimumScaleDelta: 0.01)
                .onChanged { value in
                    guard isPanelPresented else { return }
                    if let rollback = interaction.updatePinch(
                        magnification: value.magnification,
                        committedScale: committedScale,
                        spec: resizeSpec,
                        effectiveRange: scaleRange
                    ) {
                        offset = rollback
                    }
                }
                .onEnded { value in
                    guard let settlement = interaction.endPinch(
                        magnification: value.magnification,
                        velocity: value.velocity,
                        currentOffset: offset,
                        baseWidth: baseSize.width,
                        headerHeight: headerHeight,
                        baseContentHeight: baseContentHeight,
                        viewport: viewport,
                        spec: resizeSpec,
                        effectiveRange: scaleRange
                    ) else { return }
                    applySettlement(settlement, container: container)
                }
        )
        .accessibilityAdjustableAction { direction in
            let next = FloatingWindowResizeGeometry.steppedScale(
                current: committedScale,
                advancing: direction == .increment,
                effectiveRange: scaleRange
            )
            let nextSize = resolvedPanelSize(base: baseSize, scale: next)
            withAnimation(settleAnimation) {
                panelScale = next
                offset = viewport.clampedOffset(offset, panelSize: nextSize)
            }
        }
    }

    private func applySettlement(_ settlement: FreeformFloatingWindowInteraction.Settlement, container: CGSize) {
        switch settlement {
        case .collapsed(let restoredScale):
            panelScale = restoredScale
            let buttonViewport = makeViewport(referenceSize: CGSize(width: 44, height: 44), container: container)
            withAnimation(settleAnimation) {
                isPanelPresented = false
                let bounded = buttonViewport.clampedOffset(offset, panelSize: CGSize(width: 44, height: 44))
                offset = snappedToHorizontalEdge(bounded, size: CGSize(width: 44, height: 44), viewport: buttonViewport)
            }
            if !reduceMotion {
                UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.55)
            }
        case .resized(let targetScale, let nextOffset):
            withAnimation(settleAnimation) {
                panelScale = targetScale
                offset = nextOffset
            }
        }
    }

    private func floatingBackground<S: Shape>(_ shape: S) -> some View {
        Group {
            if reduceTransparency {
                shape.fill(Color(uiColor: .secondarySystemBackground))
            } else if #available(iOS 26.0, *) {
                shape
                    .fill(Color.clear)
                    .glassEffect(.clear, in: shape)
            } else {
                shape.fill(.regularMaterial)
            }
        }
        .overlay(shape.stroke(Color.white.opacity(0.24), lineWidth: 0.5))
    }

    private var settleAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.88)
    }

    private func basePanelSize(in container: CGSize) -> CGSize {
        CGSize(
            width: min(380, max(280, container.width - 24)),
            height: min(520, max(320, container.height * 0.52))
        )
    }

    private func effectiveScaleRange(in container: CGSize) -> ClosedRange<CGFloat> {
        let base = basePanelSize(in: container)
        return FloatingWindowResizeGeometry.effectiveScaleRange(
            spec: resizeSpec,
            baseWidth: base.width,
            headerHeight: headerHeight,
            baseContentHeight: max(120, base.height - headerHeight),
            maxAllowedSize: CGSize(
                width: max(220, container.width - 16),
                height: max(240, container.height - 20)
            )
        )
    }

    private func resolvedPanelSize(base: CGSize, scale: CGFloat) -> CGSize {
        FloatingWindowResizeGeometry.panelSize(
            baseWidth: base.width,
            headerHeight: headerHeight,
            baseContentHeight: max(120, base.height - headerHeight),
            scale: scale
        )
    }

    private func makeViewport(referenceSize: CGSize, container: CGSize) -> FreeformFloatingWindowViewport {
        FreeformFloatingWindowViewport(
            containerSize: container,
            topPadding: 8,
            bottomPadding: 8,
            horizontalMargin: 8,
            defaultCenter: CGPoint(
                x: max(referenceSize.width / 2 + 12, container.width - referenceSize.width / 2 - 12),
                y: max(referenceSize.height / 2 + 12, container.height - referenceSize.height / 2 - 80)
            )
        )
    }

    private func dragGesture(
        size: CGSize,
        viewport: FreeformFloatingWindowViewport,
        snapsToHorizontalEdge: Bool = false
    ) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { value in
                guard let candidate = interaction.beginOrUpdateDrag(
                    translation: value.translation,
                    currentOffset: offset
                ) else { return }
                offset = rubberBanded(candidate, size: size, viewport: viewport)
            }
            .onEnded { value in
                guard let candidate = interaction.endDrag(translation: value.translation) else { return }
                let bounded = viewport.clampedOffset(candidate, panelSize: size)
                offset = snapsToHorizontalEdge
                    ? snappedToHorizontalEdge(bounded, size: size, viewport: viewport)
                    : bounded
            }
    }

    private func snappedToHorizontalEdge(
        _ candidate: CGSize,
        size: CGSize,
        viewport: FreeformFloatingWindowViewport
    ) -> CGSize {
        let currentX = viewport.defaultCenter.x + candidate.width
        let leftX = size.width / 2 + 8
        let rightX = max(leftX, viewport.containerSize.width - size.width / 2 - 8)
        let targetX = currentX < viewport.containerSize.width / 2 ? leftX : rightX
        return CGSize(width: targetX - viewport.defaultCenter.x, height: candidate.height)
    }

    private func rubberBanded(_ candidate: CGSize, size: CGSize, viewport: FreeformFloatingWindowViewport) -> CGSize {
        let minX = size.width / 2 + 8
        let maxX = max(minX, viewport.containerSize.width - size.width / 2 - 8)
        let minY = size.height / 2 + 8
        let maxY = max(minY, viewport.containerSize.height - size.height / 2 - 8)
        let x = rubberBand(viewport.defaultCenter.x + candidate.width, minimum: minX, maximum: maxX)
        let y = rubberBand(viewport.defaultCenter.y + candidate.height, minimum: minY, maximum: maxY)
        return CGSize(width: x - viewport.defaultCenter.x, height: y - viewport.defaultCenter.y)
    }

    private func rubberBand(_ value: CGFloat, minimum: CGFloat, maximum: CGFloat) -> CGFloat {
        if value < minimum {
            return minimum - (minimum - value) * 0.2
        }
        if value > maximum {
            return maximum + (value - maximum) * 0.2
        }
        return value
    }

    private var currentPageAccessibilityHint: String {
        guard let title = coordinator.activePage?.title else { return "" }
        return String(
            format: NSLocalizedString("询问“%@”页面的配置方法", value: "Ask how to configure the “%@” page", comment: "向导浮球当前页面辅助说明"),
            title
        )
    }
}
