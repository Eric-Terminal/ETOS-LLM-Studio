// ============================================================================
// ChatInlineMarkdownImageView.swift
// ============================================================================
// ETOS LLM Studio (iOS)
//
// 纯 UIKit 实现的聊天内联 Markdown 图片卡片视图：
// - 直接在异步加载完成后驱动 UIImageView 与自身布局刷新，彻底消除独立
//   UIHostingConfiguration 子视图因缺少宿主驱动导致需“小退 App”才显示的问题；
// - 加载成功后按图片真实宽高比收紧连续圆角与细内描边容器，不留多余外框；
// - 支持点按打开应用内全屏缩放预览、失败点按重试以及长按原生上下文菜单。
// ============================================================================

import UIKit
import ETOSCore

@MainActor
final class ChatInlineMarkdownImageView: UIView, UIContextMenuInteractionDelegate {
    enum LoadState {
        case idle
        case loading
        case loaded(UIImage)
        case failed
    }

    private enum Style {
        static let cornerRadius: CGFloat = 14
        static let minimumCardDimension: CGFloat = 48
    }

    let cardView = UIView()
    let imageView = UIImageView()

    private(set) var imageURL: URL?
    private(set) var loadState: LoadState = .idle
    private var explicitLinkURL: URL?
    private var altText: String?
    private var displayScale: CGFloat = 2
    private var isOutgoing = false
    private var loader: MarkdownRemoteImageLoader = .shared
    private var loadTask: Task<Void, Never>?
    private var activeTarget: DisplayImageTarget?

    private let spinner = UIActivityIndicatorView(style: .medium)
    private let failureStack = UIStackView()
    private let failureIconView = UIImageView()
    private let failureTitleLabel = UILabel()
    private let failureRetryLabel = UILabel()

    var onPreview: ((URL, UIImage, UIView) -> Void)?
    var onDownload: ((URL) -> Void)?
    var onCopyImage: ((UIImage) -> Void)?
    var onCopyLink: ((URL) -> Void)?
    var onOpenLink: ((URL) -> Void)?
    var onShowMessageMenu: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear

        cardView.clipsToBounds = true
        cardView.layer.cornerRadius = Style.cornerRadius
        cardView.layer.cornerCurve = .continuous
        cardView.layer.borderWidth = 0.5
        cardView.backgroundColor = .tertiarySystemFill
        addSubview(cardView)

        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.isHidden = true
        cardView.addSubview(imageView)

        spinner.hidesWhenStopped = true
        spinner.color = .secondaryLabel
        cardView.addSubview(spinner)

        failureIconView.image = UIImage(
            systemName: "photo",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .medium)
        )
        failureIconView.tintColor = .secondaryLabel
        failureIconView.contentMode = .scaleAspectFit

        failureTitleLabel.text = NSLocalizedString("图片载入失败", comment: "")
        failureTitleLabel.font = .preferredFont(forTextStyle: .caption1)
        failureTitleLabel.textColor = .secondaryLabel
        failureTitleLabel.textAlignment = .center
        failureTitleLabel.numberOfLines = 1

        failureRetryLabel.text = NSLocalizedString("重试", comment: "")
        failureRetryLabel.font = .preferredFont(forTextStyle: .caption2)
        failureRetryLabel.textColor = .tertiaryLabel
        failureRetryLabel.textAlignment = .center
        failureRetryLabel.numberOfLines = 1

        failureStack.axis = .vertical
        failureStack.alignment = .center
        failureStack.spacing = 4
        failureStack.addArrangedSubview(failureIconView)
        failureStack.addArrangedSubview(failureTitleLabel)
        failureStack.addArrangedSubview(failureRetryLabel)
        failureStack.isHidden = true
        failureStack.isUserInteractionEnabled = false
        cardView.addSubview(failureStack)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleCardTap))
        cardView.addGestureRecognizer(tap)
        cardView.addInteraction(UIContextMenuInteraction(delegate: self))

        updateBorderColor()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: ChatInlineMarkdownImageView, _: UITraitCollection) in
            view.updateBorderColor()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var loadedImage: UIImage? {
        if case .loaded(let image) = loadState {
            return image
        }
        return nil
    }

    func configure(
        url: URL,
        altText: String?,
        displayScale: CGFloat,
        isOutgoing: Bool,
        explicitLinkURL: URL?,
        loader: MarkdownRemoteImageLoader = .shared
    ) {
        let normalizedScale = max(1, displayScale)
        let urlChanged = imageURL != url || self.loader !== loader
        self.imageURL = url
        self.altText = altText
        self.displayScale = normalizedScale
        self.isOutgoing = isOutgoing
        self.explicitLinkURL = explicitLinkURL
        self.loader = loader

        if urlChanged {
            cancelLoading()
            activeTarget = nil
            applyState(.idle)
        }

        let target = currentTarget()
        if !target.isEmpty, let cached = loader.cachedImage(from: url, target: target) {
            cancelLoading()
            activeTarget = target
            applyState(.loaded(cached.image))
            return
        }

        if case .loaded = loadState, !urlChanged {
            setNeedsLayout()
            return
        }

        if case .idle = loadState {
            applyState(.loading)
        }
        startLoadingIfNeeded()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            startLoadingIfNeeded()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if window != nil {
            startLoadingIfNeeded()
        }
        updateSubframes()
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard !isHidden, alpha > 0.01, isUserInteractionEnabled else { return false }
        return cardView.frame.contains(point)
    }

    func cancelLoading() {
        loadTask?.cancel()
        loadTask = nil
    }

    private func updateSubframes() {
        cardView.frame = resolvedCardFrame()
        imageView.frame = cardView.bounds
        spinner.center = CGPoint(x: cardView.bounds.midX, y: cardView.bounds.midY)

        let fittingSize = failureStack.systemLayoutSizeFitting(
            CGSize(width: max(1, cardView.bounds.width - 24), height: UIView.layoutFittingCompressedSize.height)
        )
        let stackWidth = min(max(1, cardView.bounds.width - 24), max(fittingSize.width, 64))
        let stackHeight = min(max(1, cardView.bounds.height - 16), max(fittingSize.height, 44))
        failureStack.frame = CGRect(
            x: (cardView.bounds.width - stackWidth) / 2,
            y: (cardView.bounds.height - stackHeight) / 2,
            width: stackWidth,
            height: stackHeight
        )
    }

    private func currentTarget() -> DisplayImageTarget {
        DisplayImageTarget(size: bounds.size, scale: displayScale, fillsBounds: false)
    }

    private func resolvedCardFrame() -> CGRect {
        guard bounds.width > 0, bounds.height > 0 else { return .zero }
        guard case .loaded(let image) = loadState,
              image.size.width > 0,
              image.size.height > 0 else {
            return bounds
        }

        let ratio = min(bounds.width / image.size.width, bounds.height / image.size.height)
        let scale = max(1, displayScale)
        let rawWidth = image.size.width * ratio
        let rawHeight = image.size.height * ratio
        let fittedWidth = min(bounds.width, max(min(Style.minimumCardDimension, bounds.width), ceil(rawWidth * scale) / scale))
        let fittedHeight = min(bounds.height, max(min(Style.minimumCardDimension, bounds.height), ceil(rawHeight * scale) / scale))
        let originX = isOutgoing ? max(0, bounds.width - fittedWidth) : 0
        let originY = max(0, floor(((bounds.height - fittedHeight) / 2) * scale) / scale)
        return CGRect(x: originX, y: originY, width: fittedWidth, height: fittedHeight)
    }

    private func startLoadingIfNeeded() {
        guard let url = imageURL else { return }
        let target = currentTarget()
        guard !target.isEmpty else { return }

        if let cached = loader.cachedImage(from: url, target: target) {
            cancelLoading()
            activeTarget = target
            applyState(.loaded(cached.image))
            return
        }

        switch loadState {
        case .loaded, .failed:
            return
        case .idle, .loading:
            break
        }

        guard loadTask == nil || activeTarget != target else { return }
        loadTask?.cancel()
        activeTarget = target

        let currentLoader = loader
        loadTask = Task { @MainActor [weak self] in
            let prepared = await currentLoader.image(from: url, target: target)
            guard let self, !Task.isCancelled, self.imageURL == url else { return }
            self.loadTask = nil
            if let prepared {
                self.applyState(.loaded(prepared.image))
            } else {
                self.applyState(.failed)
            }
        }
        applyState(.loading)
    }

    private func retryLoading() {
        guard let url = imageURL else { return }
        cancelLoading()
        activeTarget = nil
        let currentLoader = loader
        let target = currentTarget()
        guard !target.isEmpty else {
            applyState(.loading)
            return
        }
        activeTarget = target
        loadTask = Task { @MainActor [weak self] in
            await currentLoader.invalidate(url: url)
            let prepared = await currentLoader.image(from: url, target: target)
            guard let self, !Task.isCancelled, self.imageURL == url else { return }
            self.loadTask = nil
            if let prepared {
                self.applyState(.loaded(prepared.image))
            } else {
                self.applyState(.failed)
            }
        }
        applyState(.loading)
    }

    private func applyState(_ state: LoadState) {
        loadState = state
        switch state {
        case .idle, .loading:
            imageView.image = nil
            imageView.isHidden = true
            failureStack.isHidden = true
            cardView.backgroundColor = .tertiarySystemFill
            spinner.startAnimating()
        case .loaded(let image):
            spinner.stopAnimating()
            failureStack.isHidden = true
            imageView.image = image
            imageView.isHidden = false
            cardView.backgroundColor = .tertiarySystemFill
        case .failed:
            spinner.stopAnimating()
            imageView.image = nil
            imageView.isHidden = true
            failureStack.isHidden = false
            cardView.backgroundColor = .tertiarySystemFill
        }
        updateSubframes()
        setNeedsLayout()
    }

    private func updateBorderColor() {
        cardView.layer.borderColor = UIColor.separator
            .withAlphaComponent(0.18)
            .resolvedColor(with: traitCollection)
            .cgColor
    }

    @objc private func handleCardTap() {
        guard let url = imageURL else { return }
        switch loadState {
        case .loaded(let image):
            onPreview?(url, image, cardView)
        case .failed:
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            retryLoading()
        case .idle, .loading:
            break
        }
    }

    // MARK: - UIContextMenuInteractionDelegate

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let url = imageURL else { return nil }
        let scheme = url.scheme?.lowercased()
        let isWebURL = scheme == "http" || scheme == "https"
        let currentImage = loadedImage
        guard currentImage != nil || isWebURL || explicitLinkURL != nil else { return nil }

        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return UIMenu(children: []) }
            var actions: [UIMenuElement] = []

            if currentImage != nil {
                actions.append(
                    UIAction(
                        title: NSLocalizedString("下载", comment: ""),
                        image: UIImage(systemName: "arrow.down.to.line")
                    ) { [weak self] _ in
                        self?.onDownload?(url)
                    }
                )
            }

            if let currentImage {
                actions.append(
                    UIAction(
                        title: NSLocalizedString("复制图片", comment: ""),
                        image: UIImage(systemName: "doc.on.doc")
                    ) { [weak self] _ in
                        self?.onCopyImage?(currentImage)
                    }
                )
            }

            if isWebURL {
                actions.append(
                    UIAction(
                        title: NSLocalizedString("复制链接", comment: ""),
                        image: UIImage(systemName: "link")
                    ) { [weak self] _ in
                        self?.onCopyLink?(url)
                    }
                )
            }

            if let explicitLink = self.explicitLinkURL {
                actions.append(
                    UIAction(
                        title: NSLocalizedString("打开链接", comment: ""),
                        image: UIImage(systemName: "safari")
                    ) { [weak self] _ in
                        self?.onOpenLink?(explicitLink)
                    }
                )
            }

            if case .failed = self.loadState {
                actions.append(
                    UIAction(
                        title: NSLocalizedString("重试", comment: ""),
                        image: UIImage(systemName: "arrow.clockwise")
                    ) { [weak self] _ in
                        self?.retryLoading()
                    }
                )
            }

            actions.append(
                UIAction(
                    title: NSLocalizedString("更多", comment: ""),
                    image: UIImage(systemName: "ellipsis.circle")
                ) { [weak self] _ in
                    self?.onShowMessageMenu?()
                }
            )

            return UIMenu(children: actions)
        }
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        previewForHighlightingMenuWithConfiguration configuration: UIContextMenuConfiguration
    ) -> UITargetedPreview? {
        targetedCardPreview()
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        previewForDismissingMenuWithConfiguration configuration: UIContextMenuConfiguration
    ) -> UITargetedPreview? {
        targetedCardPreview()
    }

    private func targetedCardPreview() -> UITargetedPreview? {
        guard cardView.window != nil, cardView.bounds.width > 0, cardView.bounds.height > 0 else {
            return nil
        }
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.visiblePath = UIBezierPath(
            roundedRect: cardView.bounds,
            cornerRadius: Style.cornerRadius
        )
        return UITargetedPreview(view: cardView, parameters: parameters)
    }
}
