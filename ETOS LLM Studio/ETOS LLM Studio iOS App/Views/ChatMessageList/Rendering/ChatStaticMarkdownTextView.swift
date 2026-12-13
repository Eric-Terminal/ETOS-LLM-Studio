import UIKit
import CoreFoundation
import SwiftUI

/// 滚动和重排可能在一次事件循环里暂时摘下又挂回视图。只在主循环即将休眠时释放表面。
@MainActor
final class ChatSurfaceRelease {
    private var observer: CFRunLoopObserver?

    func cancel() {
        if let observer { CFRunLoopObserverInvalidate(observer) }
        observer = nil
    }

    func schedule(_ action: @escaping @MainActor () -> Void) {
        cancel()
        let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
        let next = CFRunLoopObserverCreateWithHandler(nil, activities, false, 0) { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.observer = nil
                action()
            }
        }
        observer = next
        CFRunLoopAddObserver(CFRunLoopGetMain(), next, kCFRunLoopCommonModes)
    }
}

@MainActor
class ChatInteractiveTextSurface: UIView {
    private(set) var snapshot: ChatTextLayout?
    var onHit: ((ChatTextHit?) -> Void)?
    var onHold: (() -> Void)?
    private let release = ChatSurfaceRelease()
    private var images: [URL: [UIView]] = [:]

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        isAccessibilityElement = true
        accessibilityTraits = .staticText
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.require(toFail: hold)
        addGestureRecognizer(hold)
        addGestureRecognizer(tap)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: snapshot?.height ?? 0)
    }

    override var accessibilityFrame: CGRect {
        get { UIAccessibility.convertToScreenCoordinates(bounds, in: self) }
        set { super.accessibilityFrame = newValue }
    }

    func display(_ layout: ChatTextLayout) {
        snapshot = layout
        if window != nil { displayImages() }
        accessibilityLabel = layout.readableText
        accessibilityValue = nil
        accessibilityCustomActions = layout.links.map { url in
            UIAccessibilityCustomAction(name: url.absoluteString) { [weak self] _ in
                guard let self, self.snapshot === layout else { return false }
                self.onHit?(.link(url))
                return true
            }
        }
        invalidateIntrinsicContentSize()
        setNeedsDisplay()
    }

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        onHit?(snapshot?.hit(at: tap.location(in: self)))
    }

    @objc private func held(_ gesture: UILongPressGestureRecognizer) {
        if gesture.state == .began { onHold?() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            release.cancel()
            displayImages()
            setNeedsDisplay()
        } else {
            release.schedule { [weak self] in
                guard let self, self.window == nil else { return }
                self.releaseBacking()
            }
        }
    }

    private func displayImages() {
        guard let snapshot else { return }
        var next: [URL: [UIView]] = [:]
        for region in snapshot.regions {
            guard case .image(let url) = region.kind else { continue }
            let view: UIView
            if let existing = images[url]?.popLast() {
                view = existing
            } else {
                let provider = ETIOSMarkdownImageProvider(
                    textColor: ETIOSMathColorComponents(.primary), fontScale: snapshot.request.format.fontScale
                )
                view = UIHostingConfiguration {
                    provider.makeImage(url: url).aspectRatio(contentMode: .fit)
                }.margins(.all, 0).minSize(width: 0, height: 0).makeContentView()
                view.isUserInteractionEnabled = false
                view.accessibilityElementsHidden = true
                view.clipsToBounds = true
                addSubview(view)
            }
            view.frame = region.rect
            next[url, default: []].append(view)
        }
        for views in images.values { views.forEach { $0.removeFromSuperview() } }
        images = next
    }

    func releaseBacking() {
        for views in images.values { views.forEach { $0.removeFromSuperview() } }
        images.removeAll()
        layer.contents = nil
    }

    func reset() {
        release.cancel()
        releaseBacking()
        snapshot = nil
        onHit = nil
        onHold = nil
        accessibilityCustomActions = nil
        accessibilityLabel = nil
        accessibilityValue = nil
        invalidateIntrinsicContentSize()
    }

    override func draw(_ rect: CGRect) {
        guard let snapshot else { return }
        let isLightText = snapshot.request.format.outgoing || snapshot.request.format.error
        let isDark = traitCollection.userInterfaceStyle == .dark
        let ink: UIColor = isLightText ? .white : UIColor.label.resolvedColor(with: traitCollection)
        let secondaryInk: UIColor = isLightText ? .white : UIColor.secondaryLabel.resolvedColor(with: traitCollection)
        let pixel = 1 / max(1, traitCollection.displayScale)
        for region in snapshot.regions where region.rect.intersects(rect) {
            guard case .table(let header) = region.kind else { continue }
            let path = UIBezierPath(rect: region.rect.insetBy(dx: pixel / 2, dy: pixel / 2))
            let fillAlpha: CGFloat
            if header {
                fillAlpha = isLightText ? 0.16 : (isDark ? 0.13 : 0.08)
            } else {
                fillAlpha = isLightText ? 0.04 : (isDark ? 0.035 : 0.02)
            }
            ink.withAlphaComponent(fillAlpha).setFill()
            path.fill()
            ink.withAlphaComponent(isLightText ? 0.22 : (isDark ? 0.18 : 0.12)).setStroke()
            path.lineWidth = pixel
            path.stroke()
        }
        for region in snapshot.regions where region.rect.intersects(rect) {
            switch region.kind {
            case .quote:
                let quoteAlpha: CGFloat = isLightText ? 0.56 : (isDark ? 0.52 : 0.44)
                secondaryInk.withAlphaComponent(quoteAlpha).setFill()
                UIBezierPath(roundedRect: region.rect, cornerRadius: 1.5).fill()
            case .code:
                let codeAlpha: CGFloat = isLightText ? 0.18 : (isDark ? 0.14 : 0.075)
                ink.withAlphaComponent(codeAlpha).setFill()
                UIBezierPath(roundedRect: region.rect.insetBy(dx: -2.5, dy: 0), cornerRadius: 4.5).fill()
            case .search:
                let amber = UIColor(red: 1.0, green: 0.76, blue: 0.18, alpha: isLightText ? 0.42 : 0.34)
                amber.setFill()
                UIBezierPath(roundedRect: region.rect, cornerRadius: 3).fill()
            case .table, .link, .image: continue
            }
        }
    }
}

/// 已提交内容只保留单层位图。TextKit 对象按可见分片建立，离窗后仅保留不可变快照。
@MainActor
final class ChatStaticMarkdownTextView: ChatInteractiveTextSurface {
    private var stacks: [Int: ChatTextKitStack] = [:]

    override func display(_ layout: ChatTextLayout) {
        if snapshot !== layout { stacks.removeAll(keepingCapacity: true) }
        super.display(layout)
    }

    override func draw(_ rect: CGRect) {
        super.draw(rect)
        guard let snapshot else { return }
        for (index, part) in snapshot.parts.enumerated() where part.frame.intersects(rect) {
            let stack = stacks[index] ?? part.drawingStack()
            stacks[index] = stack
            let glyphs = stack.manager.glyphRange(for: stack.container)
            stack.manager.drawGlyphs(forGlyphRange: glyphs, at: part.frame.origin)
        }
    }

    override func releaseBacking() {
        stacks.removeAll()
        super.releaseBacking()
    }
}
