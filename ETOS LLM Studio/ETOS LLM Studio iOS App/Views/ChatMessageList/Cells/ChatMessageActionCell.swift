import SwiftUI
import UIKit
import ETOSCore

@MainActor
final class ChatMessageActionCell: ChatMessageListCell {
    private var speechButton: UIButton?

    override func configure(_ item: ChatListItem) {
        guard case .messageActionBar(let actions) = item.kind else { return }
        let bar = ChatCellStyle.row(spacing: 6)
        bar.isLayoutMarginsRelativeArrangement = true
        bar.layoutMargins = UIEdgeInsets(top: 5, left: 7, bottom: 5, right: 7)
        let scale = CGFloat(actions.fontScale)
        let isDark = traitCollection.userInterfaceStyle == .dark
        let tint: UIColor = actions.showsBorder ? ink : .secondaryLabel
        bar.tintColor = tint
        if actions.showsBorder {
            let profile = snapshot?.environment.profile ?? .defaultProfile
            let backgroundEnabled = snapshot?.environment.enableBackground == true
            let effectiveBackground = backgroundEnabled && !UIAccessibility.isReduceTransparencyEnabled
            if row?.outgoing == true {
                let endColor = ChatOutgoingBubbleColors(profile: profile).end
                bar.backgroundColor = UIColor(endColor.opacity(effectiveBackground ? 0.85 : 1.0))
            } else if row?.message.role == .error {
                bar.backgroundColor = UIColor.systemRed.withAlphaComponent(0.7 * (effectiveBackground ? 0.8 : 1.0))
            } else if profile.assistantBubble.isEnabled {
                let custom = ChatAppearanceColorCodec.color(
                    from: profile.assistantBubble.hex,
                    fallback: Color(uiColor: .secondarySystemBackground)
                )
                bar.backgroundColor = UIColor(custom.opacity(effectiveBackground ? 0.75 : 1.0))
            } else {
                let base: UIColor = (backgroundEnabled || isDark) ? .secondarySystemBackground : .systemBackground
                bar.backgroundColor = base.withAlphaComponent(effectiveBackground ? 0.75 : 1.0)
            }
            bar.layer.cornerRadius = 18
            bar.layer.cornerCurve = .continuous
            bar.layer.borderWidth = 0.5
            bar.layer.borderColor = UIColor.label
                .withAlphaComponent(isDark ? 0.14 : 0.10)
                .resolvedColor(with: traitCollection)
                .cgColor
            bar.layer.shadowColor = UIColor.black.cgColor
            bar.layer.shadowOpacity = isDark ? 0.16 : 0.05
            bar.layer.shadowRadius = 2.5
            bar.layer.shadowOffset = CGSize(width: 0, height: 1)
        }

        for value in actions.items {
            if value == .versionSwitcher {
                versions(actions, in: bar, tint: tint)
                continue
            }
            let text: String?
            switch value {
            case .requestTime:
                text = actions.requestDate?.formatted(date: .omitted, time: .shortened)
            case .inputTokens: text = actions.usage?.promptTokens.map { String($0) }
            case .outputTokens: text = actions.usage?.completionTokens.map { String($0) }
            case .costEstimate: text = actions.cost.map { MessageCostFormatter.formatCompact($0) }
            default: text = nil
            }
            let button = ChatCellStyle.button(text ?? value.title, icon: value.systemImage, iconOnly: text == nil) {
                [weak self] in self?.send(.messageAction(value))
            }
            button.accessibilityLabel = value.title
            button.accessibilityValue = text
            let symbolSize = (text == nil ? 13 : 11.5) * scale
            button.configuration?.preferredSymbolConfigurationForImage = .init(pointSize: symbolSize, weight: .semibold)
            button.configuration?.imagePadding = 4
            button.configuration?.contentInsets = text == nil
                ? .init(top: 6, leading: 7, bottom: 6, trailing: 7)
                : .init(top: 5, leading: 6, bottom: 5, trailing: 6)
            button.configuration?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                var result = attributes
                result.font = .monospacedDigitSystemFont(ofSize: 12 * scale, weight: .semibold)
                return result
            }
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            if value == .readAloud {
                speechButton = button
                updateSpeech(actions.speech, messageID: item.messageID)
            }
            if value == .copyMessage {
                let expectedKey = key
                button.addAction(UIAction { [weak self, weak button] _ in
                    guard let self, let button else { return }
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    button.configuration?.image = UIImage(systemName: "checkmark")
                    button.accessibilityLabel = NSLocalizedString("已复制", comment: "")
                    self.retainTask(Task { [weak self, weak button] in
                        do { try await Task.sleep(for: .seconds(1.2)) } catch { return }
                        guard let self, let expectedKey, self.isCurrent(expectedKey) else { return }
                        button?.configuration?.image = UIImage(systemName: value.systemImage)
                        button?.accessibilityLabel = value.title
                    })
                }, for: .touchUpInside)
            }
            bar.addArrangedSubview(button)
            if value == .requestTime, let duration = actions.duration {
                let title = String(format: NSLocalizedString("耗时 %d ms", comment: ""), Int((duration * 1_000).rounded()))
                let elapsed = ChatCellStyle.label(title, style: .caption2, lines: 1)
                elapsed.font = .monospacedDigitSystemFont(ofSize: 11.5 * scale, weight: .medium)
                elapsed.textColor = tint.withAlphaComponent(0.85)
                bar.addArrangedSubview(elapsed)
            }
        }
        if row?.interaction.allowsMenu == true {
            let more = ChatCellStyle.button(NSLocalizedString("更多", comment: ""), icon: "ellipsis", iconOnly: true) {
                [weak self] in self?.showMenu()
            }
            more.configuration?.preferredSymbolConfigurationForImage = .init(pointSize: 13 * scale, weight: .semibold)
            more.configuration?.contentInsets = .init(top: 6, leading: 7, bottom: 6, trailing: 7)
            bar.addArrangedSubview(more)
        }

        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceHorizontal = false
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        bar.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(container)
        container.addSubview(bar)
        let guide = scroll.contentLayoutGuide
        let fit = container.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
        fit.priority = .defaultLow
        NSLayoutConstraint.activate([
            scroll.heightAnchor.constraint(equalToConstant: max(38, 24 + 14 * scale)),
            container.topAnchor.constraint(equalTo: guide.topAnchor),
            container.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
            container.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            container.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            container.widthAnchor.constraint(greaterThanOrEqualTo: scroll.frameLayoutGuide.widthAnchor),
            container.widthAnchor.constraint(greaterThanOrEqualTo: bar.widthAnchor), fit,
            bar.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            actions.alignment == .trailing
                ? bar.trailingAnchor.constraint(equalTo: container.trailingAnchor)
                : bar.leadingAnchor.constraint(equalTo: container.leadingAnchor)
        ])
        stack.addArrangedSubview(scroll)
    }

    private func versions(_ actions: ChatMessageActions, in bar: UIStackView, tint: UIColor) {
        let current = actions.versionIndex
        let total = actions.versionCount
        let scale = CGFloat(actions.fontScale)
        let format = NSLocalizedString("切换版本 (%d/%d)", comment: "")
        for offset in [-1, 1] {
            let index = current + offset
            let button = ChatCellStyle.button(
                String(format: format, min(total, max(1, index + 1)), total),
                icon: offset < 0 ? "chevron.left" : "chevron.right", iconOnly: true
            ) { [weak self] in self?.send(.version(index)) }
            let enabled = (0..<total).contains(index)
            button.isEnabled = enabled
            button.configurationUpdateHandler = { button in
                button.alpha = button.isHighlighted ? 0.55 : (button.isEnabled ? 1.0 : 0.35)
            }
            button.configuration?.preferredSymbolConfigurationForImage = .init(pointSize: 12 * scale, weight: .bold)
            button.configuration?.contentInsets = .init(top: 6, leading: 7, bottom: 6, trailing: 7)
            bar.addArrangedSubview(button)
            if offset < 0 {
                let indicator = ChatCellStyle.label("\(current + 1)/\(total)", style: .caption1, lines: 1)
                indicator.font = .monospacedDigitSystemFont(ofSize: 13 * scale, weight: .semibold)
                indicator.textColor = tint
                bar.addArrangedSubview(indicator)
            }
        }
    }

    /// 播放器只通知旧、新两条消息的可见操作栏，不需要为朗读进度重建整份快照。
    func updateSpeech(_ state: ChatMessageActions.Speech, messageID: UUID?) {
        guard item?.messageID == messageID, let button = speechButton else { return }
        button.configuration?.showsActivityIndicator = state == .preparing
        button.configuration?.image = UIImage(systemName: state == .playing ? "pause.fill" : state == .paused ? "play.fill" : "speaker.wave.2")
        switch state {
        case .idle: button.accessibilityLabel = NSLocalizedString("朗读消息", comment: "")
        case .playing: button.accessibilityLabel = NSLocalizedString("暂停朗读", comment: "")
        case .paused: button.accessibilityLabel = NSLocalizedString("继续朗读", comment: "")
        case .preparing: button.accessibilityLabel = NSLocalizedString("正在准备", comment: "")
        }
    }

    override func unbind() { speechButton = nil }
}
