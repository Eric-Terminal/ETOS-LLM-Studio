import UIKit
import SwiftUI
import ETOSCore

@MainActor
class ChatMessageListCell: UICollectionViewCell, UIGestureRecognizerDelegate {
    let stack = UIStackView()
    private(set) weak var owner: ChatMessageListCells?
    private(set) var item: ChatListItem?
    private(set) var key: ChatMessageHeightCache.Key?
    private(set) var contentWidth: CGFloat = 1
    private(set) var layoutContentWidth: CGFloat = 1
    private var measuredTextWidth: CGFloat?
    private var padding = UIEdgeInsets.zero
    private var avatar: UIView?
    private var avatarFrame: CGRect?
    private var check: UIButton?
    private var measureTask: Task<Void, Never>?
    private var pendingText: UUID?
    private var surface: ChatInteractiveTextSurface?
    private var textBox: UIView?
    private var textHeight: NSLayoutConstraint?
    private var tasks: [Task<Void, Never>] = []
    private var active = false
    private var endedDisplay = false
    var ready = true
    var selectedTurn: ChatProcessSourceTurn?
    var snapshot: ChatPresentationSnapshot? { owner?.layout.snapshot }
    var row: ChatMessageRow? { item?.messageID.flatMap { snapshot?.rows[$0] } }
    var fontScale: Double { owner?.settings.fontScale ?? 1 }
    var ink: UIColor {
        let format = textFormat
        if format.textSlot.isEnabled {
            return UIColor(ChatAppearanceColorCodec.color(from: format.textSlot.hex, fallback: .primary))
        }
        return format.outgoing || format.error ? .white : .label
    }
    var textFormat: ChatTextFormat {
        let settings = owner?.settings ?? .init()
        let environment = snapshot?.environment
        let row = self.row
        return ChatTextFormat(
            profile: environment?.profile ?? .defaultProfile, outgoing: row?.outgoing == true,
            error: row?.message.role == .error, dark: traitCollection.userInterfaceStyle == .dark,
            markdown: environment?.enableMarkdown == true,
            math: environment?.enableAdvancedRenderer == true && environment?.enableMathRendering == true,
            fontScale: settings.fontScale, lineSpacingEm: settings.lineSpacingEm,
            sizeCategory: traitCollection.preferredContentSizeCategory.rawValue,
            displayScale: max(1, traitCollection.displayScale),
            searchQuery: row?.interaction.isSearchHit == true ? row?.interaction.searchQuery : nil
        )
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = false
        contentView.clipsToBounds = false
        stack.axis = .vertical
        stack.spacing = ChatCellStyle.gap
        contentView.addSubview(stack)
        let press = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.cancelsTouchesInView = false
        press.delegate = self
        tap.delegate = self
        tap.require(toFail: press)
        contentView.addGestureRecognizer(press)
        contentView.addGestureRecognizer(tap)
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitPreferredContentSizeCategory.self]) {
            (cell: ChatMessageListCell, _: UITraitCollection) in
            guard let owner = cell.owner, let item = cell.item, let snapshot = cell.snapshot,
                  snapshot.accepts(item.revision), let index = snapshot.indexByItemID[item.id] else { return }
            owner.reconfigure(cell, at: IndexPath(item: index, section: 0))
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    final func bind(_ item: ChatListItem, using owner: ChatMessageListCells, attributes: ChatMessageCellAttributes) {
        let keepText = self.item?.id == item.id && self.item?.revision.sessionID == item.revision.sessionID
        clear(keepingText: keepText)
        self.owner = owner
        self.item = item
        key = attributes.heightKey
        padding = attributes.contentInsets
        contentWidth = max(1, attributes.size.width - padding.left - padding.right)
        layoutContentWidth = attributes.layoutContentWidth > 0 ? attributes.layoutContentWidth : contentWidth
        updateAvatarFrame(attributes)
        decorate()
        configure(item)
        if textBox == nil { discardText() }
        if window != nil && !endedDisplay { becomeVisible() }
        setNeedsLayout()
        scheduleMeasurement()
    }

    func configure(_ item: ChatListItem) {}
    func becameVisible() {}
    func leftWindow() {}
    func unbind() {}
    func additionalMinimumContentWidth() -> CGFloat { 0 }

    private func resolvedMeasuredContentWidth() -> CGFloat? {
        let extraMin = additionalMinimumContentWidth()
        guard let textWidth = measuredTextWidth else {
            return extraMin > 0 ? extraMin : nil
        }
        return max(textWidth, extraMin)
    }

    func retainTask(_ task: Task<Void, Never>) { tasks.append(task) }

    func isCurrent(_ expected: ChatMessageHeightCache.Key) -> Bool {
        key == expected && snapshot?.accepts(expected.revision) == true
    }

    func send(_ action: ChatCellAction) {
        guard let item, let owner, snapshot?.accepts(item.revision) == true else { return }
        owner.handler?.handle(action, for: item.revision)
    }

    func showMenu() {
        guard let row, row.interaction.allowsMenu else { return }
        let selected = selectedTurn
        guard row.interaction.hasTurnChoices, let merged = snapshot?.source.mergedProcessSnapshot.hostPresentations[row.message.id],
              let key else {
            send(.menu(turns: selected.map { [$0] } ?? [], selected: selected))
            return
        }
        let message = row.message
        retainTask(Task { [weak self] in
            let turns = await Task.detached(priority: .userInitiated) { merged.turnChoices(including: message) }.value
            guard let self, !Task.isCancelled, self.isCurrent(key) else { return }
            self.send(.menu(turns: turns, selected: selected))
        })
    }

    @objc private func tapped() { send(.dismissKeyboard) }
    @objc private func held(_ press: UILongPressGestureRecognizer) {
        if press.state == .began { showMenu() }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var target = touch.view
        while let view = target, view !== contentView {
            if view is ChatInteractiveTextSurface || view is UIScrollView { return false }
            if view is UIControl {
                return selectedTurn != nil && gestureRecognizer is UILongPressGestureRecognizer && check == nil
            }
            target = view.superview
        }
        return true
    }

    private func decorate() {
        guard let row, let item else { return }
        if case .outgoingContinuationLink = item.kind { return }
        if let avatarFrame, row.header.showsSideAvatar {
            let view = ChatCellStyle.hosted(ChatMessageAvatar(
                role: row.header.avatarRole, sessionID: item.revision.sessionID, message: row.message
            ))
            view.frame = avatarFrame
            view.isUserInteractionEnabled = false
            contentView.addSubview(view)
            avatar = view
        }
        let state = row.interaction
        if state.isSearchHit || state.isSelected {
            let isDark = traitCollection.userInterfaceStyle == .dark
            let amber = UIColor { traits in
                traits.userInterfaceStyle == .dark
                    ? UIColor(red: 1.0, green: 0.72, blue: 0.24, alpha: 1.0)
                    : UIColor(red: 0.88, green: 0.55, blue: 0.08, alpha: 1.0)
            }
            var mask: CACornerMask = []
            let startsTop = (item.segment?.startsGroup ?? true) && !(item.segment != nil && row.mergedAbove)
            let endsBottom = (item.segment?.endsGroup ?? true) && !(item.segment != nil && row.mergedBelow)
            if startsTop { mask.formUnion([.layerMinXMinYCorner, .layerMaxXMinYCorner]) }
            if endsBottom { mask.formUnion([.layerMinXMaxYCorner, .layerMaxXMaxYCorner]) }
            contentView.layer.maskedCorners = mask
            contentView.layer.cornerCurve = .continuous
            contentView.layer.cornerRadius = mask.isEmpty ? 0 : 18

            if state.isSelected {
                contentView.layer.borderWidth = 2
                contentView.layer.borderColor = UIColor.systemRed.resolvedColor(with: traitCollection).cgColor
                contentView.backgroundColor = (
                    state.isSearchHit
                        ? amber.withAlphaComponent(isDark ? 0.09 : 0.05)
                        : UIColor.systemRed.withAlphaComponent(isDark ? 0.08 : 0.04)
                ).resolvedColor(with: traitCollection)
            } else {
                // 搜索命中采用柔和暖琥珀色细描边与极淡底色，避免刺眼粗框。
                contentView.layer.borderWidth = 1
                contentView.layer.borderColor = amber.withAlphaComponent(isDark ? 0.52 : 0.45)
                    .resolvedColor(with: traitCollection).cgColor
                contentView.backgroundColor = amber.withAlphaComponent(isDark ? 0.10 : 0.06)
                    .resolvedColor(with: traitCollection)
            }
        }
        if state.isSelecting {
            var config = UIButton.Configuration.plain()
            config.baseBackgroundColor = .clear
            config.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10)
            if snapshot?.primaryItemID(for: row.message.id) == item.id {
                let symbolConfig = UIImage.SymbolConfiguration(pointSize: 18, weight: .medium)
                if state.isSelected {
                    let palette = UIImage.SymbolConfiguration(paletteColors: [.white, .systemRed])
                    config.image = UIImage(systemName: "checkmark.circle.fill", withConfiguration: symbolConfig.applying(palette))
                } else {
                    config.image = UIImage(systemName: "circle", withConfiguration: symbolConfig)
                    config.baseForegroundColor = (row.outgoing && row.fill != .none)
                        ? UIColor.white.withAlphaComponent(0.78)
                        : UIColor.secondaryLabel.withAlphaComponent(0.82)
                }
            }
            let button = ChatActionButton(configuration: config)
            button.contentHorizontalAlignment = row.outgoing ? .leading : .trailing
            button.contentVerticalAlignment = .top
            button.configurationUpdateHandler = { button in
                button.alpha = button.isHighlighted ? 0.72 : 1.0
            }
            button.accessibilityLabel = NSLocalizedString("选择消息", comment: "")
            if state.isSelected { button.accessibilityTraits.insert(.selected) }
            button.addAction(UIAction { [weak self] _ in
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                self?.send(.toggleSelection)
            }, for: .touchUpInside)
            contentView.addSubview(button)
            stack.accessibilityElementsHidden = true
            check = button
        }
    }

    private func updateAvatarFrame(_ attributes: ChatMessageCellAttributes) {
        avatarFrame = attributes.sideAvatarFrame?.offsetBy(dx: -attributes.frame.minX, dy: -attributes.frame.minY)
    }

    override func apply(_ layoutAttributes: UICollectionViewLayoutAttributes) {
        super.apply(layoutAttributes)
        guard let attributes = layoutAttributes as? ChatMessageCellAttributes else { return }
        updateAvatarFrame(attributes)
        if let item, let owner, attributes.heightKey?.revision == item.revision {
            if key != attributes.heightKey || padding != attributes.contentInsets {
                bind(item, using: owner, attributes: attributes)
            } else {
                contentWidth = max(1, attributes.size.width - padding.left - padding.right)
                layoutContentWidth = attributes.layoutContentWidth > 0 ? attributes.layoutContentWidth : contentWidth
                setNeedsLayout()
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        stack.frame = contentView.bounds.inset(by: padding)
        if let avatarFrame { avatar?.frame = avatarFrame }
        check?.frame = contentView.bounds
    }

    private func becomeVisible() {
        guard !active, item != nil else { return }
        active = true
        if let token = pendingText, let id = item?.id { owner?.pipeline.setVisible(true, id: id, token: token) }
        becameVisible()
        scheduleMeasurement()
    }

    /// 预取和转场期间 UIKit 可以把已滚出屏幕的 Cell 暂留在窗口层级。
    func setDisplayed(_ displayed: Bool) {
        endedDisplay = !displayed
        refreshVisibility()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        refreshVisibility()
    }

    private func refreshVisibility() {
        if window != nil && !endedDisplay { becomeVisible() }
        else if active {
            active = false
            if let token = pendingText, let id = item?.id { owner?.pipeline.setVisible(false, id: id, token: token) }
            leftWindow()
        }
    }

    func measuredHeight() -> CGFloat? {
        guard ready, !stack.arrangedSubviews.isEmpty else { return nil }
        let fitting = stack.systemLayoutSizeFitting(
            CGSize(width: contentWidth, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel
        )
        let scale = max(1, traitCollection.displayScale)
        return fitting.height > 0 ? ceil(fitting.height * scale) / scale : nil
    }

    func scheduleMeasurement() {
        guard ready, active, let key, measureTask == nil else { return }
        measureTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            self.measureTask = nil
            guard self.active, self.isCurrent(key), let height = self.measuredHeight() else { return }
            self.owner?.layout.updateHeights([
                ChatHeightUpdate(
                    key: key,
                    height: height,
                    source: .measured,
                    contentWidth: self.resolvedMeasuredContentWidth()
                )
            ])
        }
    }

    override func preferredLayoutAttributesFitting(_ layoutAttributes: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes {
        guard let original = layoutAttributes as? ChatMessageCellAttributes,
              let result = original.copy() as? ChatMessageCellAttributes else { return layoutAttributes }
        guard original.heightKey == key, let height = measuredHeight() else {
            // 不允许 UIKit 将尚未完成异步排版的占位高度提升为实测值。
            result.heightKey = nil
            return result
        }
        result.size.height = height + padding.top + padding.bottom
        return result
    }

    /// 同一项目原地修订时保留正在显示的文字，直到新排版就绪后再切换承载视图。
    func addText(
        _ fragment: ChatTextFragment, to parent: UIStackView? = nil, horizontalInset: CGFloat = 0,
        extraHeight: CGFloat? = 0, reasoning: Bool = false, previewHeight: CGFloat? = nil
    ) {
        guard let key, let owner else { return }
        ready = false
        let box: UIView
        if previewHeight != nil {
            let scroll = UIScrollView()
            scroll.showsVerticalScrollIndicator = false
            scroll.contentInsetAdjustmentBehavior = .never
            box = scroll
        } else {
            box = UIView()
        }
        box.clipsToBounds = previewHeight != nil
        let height = box.heightAnchor.constraint(equalToConstant: max(1, surface?.snapshot?.height ?? 1))
        height.isActive = true
        textBox = box
        textHeight = height
        if let surface { box.addSubview(surface) }
        (parent ?? stack).addArrangedSubview(box)
        let baseWidth = previewHeight == nil ? layoutContentWidth : contentWidth
        let request = ChatTextLayoutRequest(
            key: key, text: fragment.text, syntax: fragment.syntax, width: max(1, baseWidth - horizontalInset),
            format: textFormat, isLive: fragment.isLive, reasoning: reasoning
        )
        pendingText = owner.pipeline.submit(
            request, extraHeight: extraHeight, extraWidth: horizontalInset, visible: window != nil && !endedDisplay
        ) { [weak self] layout in
            guard let self, self.isCurrent(key), let box = self.textBox else { return }
            self.pendingText = nil
            self.measuredTextWidth = layout.naturalWidth + horizontalInset
            let live = fragment.isLive && fragment.syntax != .table
            if live != (self.surface is ChatLiveStreamingTextView) || self.surface == nil {
                self.discardText()
                self.surface = live ? ChatLiveStreamingTextView(frame: .zero) : ChatStaticMarkdownTextView(frame: .zero)
            }
            guard let surface = self.surface else { return }
            if surface.superview !== box { box.addSubview(surface) }
            (surface as? ChatLiveStreamingTextView)?.displayMode = self.owner?.settings.streaming ?? .defaultMode
            surface.onHold = { [weak self] in self?.showMenu() }
            surface.onImagePreview = { [weak self] url, image, sourceView in
                self?.send(.remoteImage(url, image, source: sourceView))
            }
            surface.onDownloadImage = { [weak self] url in
                self?.send(.downloadRemoteImage(url))
            }
            surface.onCopyImage = { [weak self] image in
                UIPasteboard.general.image = image
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                self?.send(.copied)
            }
            surface.onCopyLink = { [weak self] url in
                UIPasteboard.general.string = url.absoluteString
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                self?.send(.copied)
            }
            surface.onHit = { [weak self] hit in
                switch hit {
                case .link(let url): self?.send(.openURL(url))
                case .code(let code):
                    UIPasteboard.general.string = code
                    self?.send(.inlineCodeCopied(code))
                case nil: self?.send(.dismissKeyboard)
                }
            }
            let shown = min(layout.height, previewHeight ?? layout.height)
            self.textHeight?.constant = shown
            let surfaceWidth = live
                ? request.width
                : max(layout.naturalWidth, min(request.width, layout.naturalWidth + 2))
            surface.frame = CGRect(x: 0, y: 0, width: surfaceWidth, height: layout.height)
            if let scroll = box as? UIScrollView {
                scroll.contentSize = surface.frame.size
                scroll.isScrollEnabled = layout.height > shown
                scroll.contentOffset = CGPoint(x: 0, y: max(0, layout.height - shown))
            }
            surface.display(layout)
            self.ready = true
            self.scheduleMeasurement()
        }
    }

    private func discardText() {
        surface?.reset()
        surface?.removeFromSuperview()
        surface = nil
    }

    private func clear(keepingText: Bool) {
        if active { leftWindow() }
        active = false
        if let id = item?.id, let token = pendingText { owner?.pipeline.cancel(id: id, token: token) }
        pendingText = nil
        measureTask?.cancel()
        measureTask = nil
        tasks.forEach { $0.cancel() }
        tasks.removeAll()
        unbind()
        if !keepingText {
            discardText()
            measuredTextWidth = nil
        }
        textBox = nil
        textHeight = nil
        avatar?.removeFromSuperview()
        avatar = nil
        check?.removeFromSuperview()
        check = nil
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        stack.spacing = ChatCellStyle.gap
        stack.accessibilityElementsHidden = false
        contentView.backgroundColor = .clear
        contentView.layer.borderWidth = 0
        contentView.layer.borderColor = nil
        contentView.layer.cornerRadius = 0
        contentView.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        layer.removeAllAnimations()
        contentView.layer.removeAllAnimations()
        alpha = 1
        transform = .identity
        selectedTurn = nil
        ready = true
        key = nil
        item = nil
        owner = nil
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        clear(keepingText: false)
        endedDisplay = false
    }
}
