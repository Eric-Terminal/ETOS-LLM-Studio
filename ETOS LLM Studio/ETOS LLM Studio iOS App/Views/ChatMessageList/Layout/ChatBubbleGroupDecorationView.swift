import UIKit
import SwiftUI
import ETOSCore

/// 纵向裁剪只改变局部坐标系。将完整气泡对角线的两个端点反投影到裁剪层，保留横向分量。
nonisolated struct ChatBubbleGradientCoordinates: Equatable, Sendable {
    let start: CGPoint
    let end: CGPoint

    init(startRatio: CGFloat, endRatio: CGFloat) {
        let span = endRatio - startRatio
        guard span > 0 else {
            start = .zero
            end = CGPoint(x: 1, y: 1)
            return
        }
        start = CGPoint(x: 0, y: -startRatio / span)
        end = CGPoint(x: 1, y: (1 - startRatio) / span)
    }
}

@MainActor
final class ChatBubbleGroupDecorationView: UICollectionReusableView {
    let gradient = CAGradientLayer()
    private let separator = CALayer()
    private let borderLayer = CAShapeLayer()
    private(set) var glass: UIVisualEffectView?
    private var style: ChatBubbleDecorationStyle?
    var representedGroupID: UUID? { style?.groupID }
    private var wantsSurface = false
    private var isTopClipped = false
    private var isBottomClipped = false
    private let release = ChatSurfaceRelease()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        clipsToBounds = true
        layer.cornerCurve = .continuous
        borderLayer.fillColor = UIColor.clear.cgColor
        layer.addSublayer(gradient)
        layer.addSublayer(separator)
        layer.addSublayer(borderLayer)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: ChatBubbleGroupDecorationView, _: UITraitCollection) in
            view.refreshColors()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func apply(_ layoutAttributes: UICollectionViewLayoutAttributes) {
        super.apply(layoutAttributes)
        guard let attributes = layoutAttributes as? ChatBubbleGroupDecorationAttributes else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let next = attributes.style else {
            wantsSurface = false
            style = nil
            gradient.colors = nil
            gradient.isHidden = true
            separator.isHidden = true
            borderLayer.isHidden = true
            glass?.isHidden = true
            return
        }
        let changed = style != next
        style = next
        wantsSurface = !attributes.isHidden && attributes.clip != nil && next.fill != .none
        isTopClipped = attributes.clip?.showsTopCorners == false
        isBottomClipped = attributes.clip?.showsBottomCorners == false
        gradient.isHidden = !wantsSurface
        separator.isHidden = !wantsSurface || next.separatorY == nil
        borderLayer.isHidden = !wantsSurface || next.fill != .solid
        if changed || gradient.colors == nil { refreshColors() }
        let coordinates = ChatBubbleGradientCoordinates(
            startRatio: attributes.gradientStartRatio, endRatio: attributes.gradientEndRatio
        )
        gradient.startPoint = coordinates.start
        gradient.endPoint = coordinates.end
        var mask: CACornerMask = []
        if attributes.showsTopCorners { mask.formUnion([.layerMinXMinYCorner, .layerMaxXMinYCorner]) }
        if attributes.showsBottomCorners { mask.formUnion([.layerMinXMaxYCorner, .layerMaxXMaxYCorner]) }
        layer.maskedCorners = mask
        layer.cornerRadius = max(attributes.showsTopCorners ? next.topRadius : 0,
                                 attributes.showsBottomCorners ? next.bottomRadius : 0)
        updateGlass()
        setNeedsLayout()
    }

    private func refreshColors() {
        guard let style else { return }
        let profile = style.profile ?? .defaultProfile
        let isDark = traitCollection.userInterfaceStyle == .dark
        let reduceTransparency = UIAccessibility.isReduceTransparencyEnabled
        let effectiveBackground = style.backgroundEnabled && !reduceTransparency
        let colors: [UIColor]
        if style.role == .error {
            let alpha = effectiveBackground ? 0.8 : 1.0
            colors = [UIColor(Color.red.opacity(0.85 * alpha)), UIColor(Color.red.opacity(0.70 * alpha))]
        } else if style.outgoing {
            let outgoing = ChatOutgoingBubbleColors(profile: profile)
            let alpha = effectiveBackground ? 0.85 : 1.0
            colors = [UIColor(outgoing.start.opacity(alpha)), UIColor(outgoing.end.opacity(alpha))]
        } else {
            let slot = profile.assistantBubble
            let color: UIColor
            if slot.isEnabled {
                // 保留自定义助手气泡颜色自带的不透明度（0% ~ 100%），壁纸启用时按乘法缩放而非覆写 alpha。
                let custom = ChatAppearanceColorCodec.color(
                    from: slot.hex,
                    fallback: Color(uiColor: .secondarySystemBackground)
                )
                color = UIColor(custom.opacity(effectiveBackground ? 0.75 : 1.0))
            } else {
                let base: UIColor
                if style.backgroundEnabled {
                    base = .secondarySystemBackground
                } else {
                    // 无壁纸时暗色模式抬升为 secondarySystemBackground，浅色模式保持白底并辅以细描边。
                    base = isDark ? .secondarySystemBackground : .systemBackground
                }
                color = base.withAlphaComponent(effectiveBackground ? 0.78 : 1.0)
            }
            colors = [color, color]
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.colors = colors.map { $0.resolvedColor(with: traitCollection).cgColor }
        let separatorColor = style.outgoing
            ? UIColor.white.withAlphaComponent(0.20)
            : (isDark ? UIColor.white.withAlphaComponent(0.09) : UIColor.black.withAlphaComponent(0.08))
        separator.backgroundColor = separatorColor.resolvedColor(with: traitCollection).cgColor
        let borderColor = isDark ? UIColor.white.withAlphaComponent(0.10) : UIColor.black.withAlphaComponent(0.08)
        borderLayer.strokeColor = borderColor.resolvedColor(with: traitCollection).cgColor
        CATransaction.commit()
    }

    private func updateGlass() {
        guard let style else {
            glass?.isHidden = true
            return
        }
        guard style.fill == .liquidGlass else {
            removeGlass()
            return
        }
        guard wantsSurface, window != nil else {
            glass?.isHidden = true
            return
        }
        release.cancel()
        if #available(iOS 26.0, *), glass == nil {
            let surface = UIVisualEffectView(effect: UIGlassEffect(style: .clear))
            surface.frame = bounds
            surface.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            surface.isUserInteractionEnabled = false
            surface.clipsToBounds = true
            surface.layer.cornerCurve = .continuous
            insertSubview(surface, at: 0)
            // 与原来的填色后覆盖玻璃保持一致。全不透明的气泡底色不能遮住玻璃高光。
            layer.insertSublayer(gradient, below: surface.layer)
            layer.insertSublayer(separator, above: surface.layer)
            layer.insertSublayer(borderLayer, above: separator)
            glass = surface
            setNeedsLayout()
        }
        if let glass {
            glass.frame = bounds
            glass.isHidden = false
        }
        if #available(iOS 26.0, *), let glass {
            let top = layer.maskedCorners.contains(.layerMinXMinYCorner) ? style.topRadius : 0
            let bottom = layer.maskedCorners.contains(.layerMinXMaxYCorner) ? style.bottomRadius : 0
            let corners = UICornerConfiguration.uniformEdges(topRadius: .fixed(Double(top)), bottomRadius: .fixed(Double(bottom)))
            if glass.cornerConfiguration != corners { glass.cornerConfiguration = corners }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        glass?.frame = bounds
        if let style, let y = style.separatorY {
            separator.frame = CGRect(x: 0, y: y, width: bounds.width, height: style.separatorThickness)
        }
        if !borderLayer.isHidden, let style {
            let pixel = 1 / max(1, traitCollection.displayScale)
            borderLayer.frame = bounds
            borderLayer.lineWidth = pixel
            borderLayer.path = bubbleOutlinePath(
                in: bounds,
                topRadius: layer.maskedCorners.contains(.layerMinXMinYCorner) ? style.topRadius : 0,
                bottomRadius: layer.maskedCorners.contains(.layerMinXMaxYCorner) ? style.bottomRadius : 0,
                drawTopEdge: !isTopClipped,
                drawBottomEdge: !isBottomClipped,
                inset: pixel / 2
            )
        }
        CATransaction.commit()
    }

    /// 仅描边真实气泡外轮廓，跨视口裁剪的断口处不绘制虚假横线。
    private func bubbleOutlinePath(
        in bounds: CGRect,
        topRadius: CGFloat,
        bottomRadius: CGFloat,
        drawTopEdge: Bool,
        drawBottomEdge: Bool,
        inset: CGFloat
    ) -> CGPath {
        let rect = bounds.insetBy(dx: inset, dy: inset)
        guard rect.width > 0, rect.height > 0 else { return CGPath(rect: .zero, transform: nil) }
        let maxR = min(rect.width / 2, rect.height / 2)
        let rT = drawTopEdge ? min(max(0, topRadius - inset), maxR) : 0
        let rB = drawBottomEdge ? min(max(0, bottomRadius - inset), maxR) : 0

        let path = CGMutablePath()
        let leftStartY = rect.maxY - rB
        let leftEndY = rect.minY + rT
        path.move(to: CGPoint(x: rect.minX, y: leftStartY))
        path.addLine(to: CGPoint(x: rect.minX, y: leftEndY))

        if drawTopEdge {
            if rT > 0 {
                path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY),
                            tangent2End: CGPoint(x: rect.minX + rT, y: rect.minY),
                            radius: rT)
            }
            path.addLine(to: CGPoint(x: rect.maxX - rT, y: rect.minY))
            if rT > 0 {
                path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY),
                            tangent2End: CGPoint(x: rect.maxX, y: rect.minY + rT),
                            radius: rT)
            }
        } else {
            path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
        }

        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - rB))

        if drawBottomEdge {
            if rB > 0 {
                path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY),
                            tangent2End: CGPoint(x: rect.maxX - rB, y: rect.maxY),
                            radius: rB)
            }
            path.addLine(to: CGPoint(x: rect.minX + rB, y: rect.maxY))
            if rB > 0 {
                path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY),
                            tangent2End: CGPoint(x: rect.minX, y: rect.maxY - rB),
                            radius: rB)
            }
        }
        return path
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            release.schedule { [weak self] in
                guard let self, self.window == nil else { return }
                self.removeGlass()
            }
        } else {
            release.cancel()
            // UIKit 先调用 apply(_:) 再将装饰视图挂入窗口；入窗后须按窗口真实 Trait 解析动态色并立即同步玻璃尺寸。
            refreshColors()
            updateGlass()
            setNeedsLayout()
        }
    }

    private func removeGlass() {
        glass?.removeFromSuperview()
        glass = nil
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        alpha = 1
        wantsSurface = false
        isTopClipped = false
        isBottomClipped = false
        style = nil
        gradient.colors = nil
        separator.isHidden = true
        borderLayer.isHidden = true
        borderLayer.path = nil
        glass?.isHidden = true
    }
}
