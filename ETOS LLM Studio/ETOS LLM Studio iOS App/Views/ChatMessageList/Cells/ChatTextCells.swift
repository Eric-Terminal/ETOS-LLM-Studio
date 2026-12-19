import UIKit
import ETOSCore

@MainActor
final class ChatMarkdownBlockCell: ChatMessageListCell {
    override func configure(_ item: ChatListItem) {
        guard case .markdownBlock(let fragment) = item.kind else { return }
        addText(fragment)
    }
}

@MainActor
final class ChatUserMessageCell: ChatMessageListCell {
    private var fullContentButtonMinWidth: CGFloat = 0

    override func additionalMinimumContentWidth() -> CGFloat {
        fullContentButtonMinWidth
    }

    override func unbind() {
        fullContentButtonMinWidth = 0
    }

    override func configure(_ item: ChatListItem) {
        guard case .userMessage(let text, _, let full) = item.kind else { return }
        addText(text, extraHeight: full ? nil : 0)
        if full {
            var config = UIButton.Configuration.filled()
            config.title = NSLocalizedString("查看完整内容", comment: "")
            config.image = UIImage(systemName: "arrow.up.left.and.arrow.down.right")
            config.imagePadding = 5
            let iconScale = CGFloat(min(max(fontScale, 0.75), 1.35))
            config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 11 * iconScale, weight: .semibold)
            config.cornerStyle = .capsule
            config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)
            config.baseForegroundColor = ink.withAlphaComponent(0.92)
            config.baseBackgroundColor = ink.withAlphaComponent(row?.outgoing == true ? 0.18 : 0.10)
            let buttonFont = ChatCellStyle.font(.footnote, weight: .medium, scale: fontScale, traits: traitCollection)
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                var result = attributes
                result.font = buttonFont
                return result
            }
            let button = ChatActionButton(configuration: config)
            button.accessibilityLabel = NSLocalizedString("查看完整内容", comment: "")
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: max(26, 32 * iconScale)).isActive = true
            button.configurationUpdateHandler = { button in
                button.alpha = button.isHighlighted ? 0.65 : 1.0
            }
            button.addAction(UIAction { [weak self] _ in self?.send(.showFullContent) }, for: .touchUpInside)
            fullContentButtonMinWidth = ceil(button.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width)

            let spacer = UIView()
            spacer.isUserInteractionEnabled = false
            stack.addArrangedSubview(ChatCellStyle.row([button, spacer], spacing: 0))
        }
    }
}

@MainActor
final class ChatCodeBlockCell: ChatMessageListCell {
    private enum Style {
        static let inset: CGFloat = 9
        static let headerHeight: CGFloat = 36
        static let radius: CGFloat = 10
    }

    override func configure(_ item: ChatListItem) {
        guard case .codeBlock(let fragment) = item.kind, case .code(let language) = fragment.syntax,
              let id = item.messageID else { return }
        let first = fragment.part == 0
        let next = ChatListItem.ID.markdownBlock(id, blockIndex: fragment.blockIndex, part: fragment.part + 1)
        let last = snapshot?.indexByItemID[next] == nil
        let block = UIStackView()
        block.axis = .vertical
        block.clipsToBounds = true
        block.layer.cornerCurve = .continuous
        block.layer.cornerRadius = Style.radius
        var corners: CACornerMask = []
        if first { corners.formUnion([.layerMinXMinYCorner, .layerMaxXMinYCorner]) }
        if last { corners.formUnion([.layerMinXMaxYCorner, .layerMaxXMaxYCorner]) }
        block.layer.maskedCorners = corners
        block.backgroundColor = ink.withAlphaComponent(row?.outgoing == true ? 0.16 : 0.08)
        stack.addArrangedSubview(block)
        if first {
            let header = ChatCellStyle.row(spacing: 4)
            header.isLayoutMarginsRelativeArrangement = true
            header.layoutMargins = UIEdgeInsets(top: 0, left: 6, bottom: 0, right: 6)
            header.heightAnchor.constraint(equalToConstant: Style.headerHeight).isActive = true
            header.backgroundColor = ink.withAlphaComponent(row?.outgoing == true ? 0.08 : 0.05)

            let collapseTitle = fragment.isCollapsed
                ? NSLocalizedString("展开代码块", comment: "")
                : NSLocalizedString("折叠代码块", comment: "")
            header.addArrangedSubview(makeHeaderButton(
                title: collapseTitle,
                icon: fragment.isCollapsed ? "chevron.right" : "chevron.down"
            ) { [weak self] _ in
                self?.send(.toggleCode(block: fragment.blockIndex))
            })

            let languageTitle = (language?.isEmpty == false ? language : nil) ?? NSLocalizedString("代码", comment: "")
            let label = ChatCellStyle.label(languageTitle, style: .caption1, lines: 1)
            label.font = ChatCellStyle.font(.caption1, weight: .semibold, scale: fontScale, monospaced: true, traits: traitCollection)
            label.adjustsFontForContentSizeCategory = true
            label.textColor = ink.withAlphaComponent(0.84)
            label.setContentHuggingPriority(.defaultLow, for: .horizontal)
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            header.addArrangedSubview(label)

            if ETCodePreviewSupport.canPreview(language) {
                header.addArrangedSubview(makeHeaderButton(
                    title: NSLocalizedString("预览代码", comment: ""),
                    icon: "eye"
                ) { [weak self] _ in
                    self?.performCodeAction(fragment, language: language, copyButton: nil)
                })
            }

            let copy = makeHeaderButton(
                title: NSLocalizedString("复制代码", comment: ""),
                icon: "doc.on.doc"
            ) { [weak self] button in
                self?.performCodeAction(fragment, language: language, copyButton: button)
            }
            header.addArrangedSubview(copy)

            if !fragment.isCollapsed {
                // 分隔线内置于标题栏底部，保持 headerHeight == 36 与估算高度完全一致。
                let divider = UIView()
                divider.backgroundColor = ink.withAlphaComponent(row?.outgoing == true ? 0.16 : 0.12)
                divider.translatesAutoresizingMaskIntoConstraints = false
                header.addSubview(divider)
                let pixel = 1 / max(1, traitCollection.displayScale)
                NSLayoutConstraint.activate([
                    divider.leadingAnchor.constraint(equalTo: header.leadingAnchor),
                    divider.trailingAnchor.constraint(equalTo: header.trailingAnchor),
                    divider.bottomAnchor.constraint(equalTo: header.bottomAnchor),
                    divider.heightAnchor.constraint(equalToConstant: pixel)
                ])
            }
            block.addArrangedSubview(header)
        }
        guard !fragment.isCollapsed else { return }
        let body = UIStackView()
        body.axis = .vertical
        body.isLayoutMarginsRelativeArrangement = true
        let top = first ? Style.inset : 0
        let bottom = last ? Style.inset : 0
        body.layoutMargins = UIEdgeInsets(top: top, left: Style.inset, bottom: bottom, right: Style.inset)
        block.addArrangedSubview(body)
        addText(fragment, to: body, horizontalInset: 2 * Style.inset,
                extraHeight: top + bottom + (first ? Style.headerHeight : 0))
    }

    private func makeHeaderButton(
        title: String,
        icon: String,
        action: @escaping @MainActor (UIButton) -> Void
    ) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: icon)
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 12.5, weight: .medium)
        config.contentInsets = .zero
        config.baseForegroundColor = ink.withAlphaComponent(0.78)
        let button = ChatActionButton(configuration: config)
        button.accessibilityLabel = title
        button.widthAnchor.constraint(equalToConstant: 32).isActive = true
        button.heightAnchor.constraint(equalToConstant: 32).isActive = true
        button.configurationUpdateHandler = { button in
            button.alpha = button.isHighlighted ? 0.45 : 1.0
        }
        button.addAction(UIAction { [weak button] _ in
            guard let button else { return }
            action(button)
        }, for: .touchUpInside)
        return button
    }

    private func performCodeAction(_ fragment: ChatTextFragment, language: String?, copyButton: UIButton?) {
        guard let key, let row else { return }
        // 代码头可能已经封口，始终从当前快照读取整个语法块，包含最新的尾片。
        let body = row.preparedBody
        let index = fragment.blockIndex
        retainTask(Task { [weak self, weak copyButton] in
            let source = await Task.detached(priority: .userInitiated) {
                body?.fragments.lazy.filter { $0.blockIndex == index }.map(\.text).joined() ?? fragment.text
            }.value
            guard let self, !Task.isCancelled, self.isCurrent(key) else { return }
            if let copyButton {
                UIPasteboard.general.string = source
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                self.send(.copyCode(source))
                copyButton.configuration?.image = UIImage(systemName: "checkmark")
                copyButton.configuration?.baseForegroundColor = self.row?.outgoing == true ? self.ink : .systemGreen
                copyButton.accessibilityLabel = NSLocalizedString("已复制", comment: "")
                do { try await Task.sleep(for: .seconds(1.2)) } catch { return }
                guard !Task.isCancelled, self.isCurrent(key) else { return }
                copyButton.configuration?.image = UIImage(systemName: "doc.on.doc")
                copyButton.configuration?.baseForegroundColor = self.ink.withAlphaComponent(0.78)
                copyButton.accessibilityLabel = NSLocalizedString("复制代码", comment: "")
            } else {
                self.send(.previewCode(source, language: language))
            }
        })
    }
}
