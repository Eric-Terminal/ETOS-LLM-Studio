import UIKit
import SwiftUI
import ETOSCore

@MainActor
final class ChatThinkingLabel: UILabel {
    private let sweep = CAGradientLayer()
    var running = false { didSet { updateSweep() } }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateSweep()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        sweep.frame = bounds
    }

    private func updateSweep() {
        guard running, window != nil, !UIAccessibility.isReduceMotionEnabled else {
            sweep.removeAllAnimations()
            layer.mask = nil
            return
        }
        guard layer.mask !== sweep else { return }
        let dim = UIColor.black.withAlphaComponent(0.53).cgColor
        sweep.colors = [dim, UIColor.black.cgColor, dim]
        sweep.startPoint = CGPoint(x: 0, y: 0.5)
        sweep.endPoint = CGPoint(x: 1, y: 0.5)
        let animation = CABasicAnimation(keyPath: "locations")
        animation.fromValue = [-0.6, -0.3, 0]
        animation.toValue = [1, 1.3, 1.6]
        animation.duration = 1.7
        animation.repeatCount = .infinity
        sweep.add(animation, forKey: "thinking")
        layer.mask = sweep
    }
}

@MainActor
class ChatProcessCell: ChatMessageListCell {
    private var updates: [(Date) -> Void] = []
    private var clock: Task<Void, Never>?

    func timed(when running: Bool, update: @escaping (Date) -> Void) {
        update(Date())
        if running { updates.append(update) }
    }

    override func becameVisible() {
        guard !updates.isEmpty else { return }
        clock = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                self?.refresh()
                do { try await Task.sleep(for: .seconds(1)) } catch { break }
                guard self != nil else { break }
            }
        }
    }

    private func refresh() {
        let now = Date()
        for update in updates { update(now) }
    }

    override func leftWindow() {
        clock?.cancel()
        clock = nil
    }

    override func unbind() { updates.removeAll() }

    func heading(
        expanded: Bool, running: Bool, in parent: UIStackView,
        leadingIcon: String? = nil, leadingColor: UIColor? = nil,
        title: @escaping (Date) -> String, action: @escaping @MainActor () -> Void
    ) {
        let scale = fontScale
        let iconScale = CGFloat(min(max(scale, 0.75), 1.35))
        var views: [UIView] = []
        if let leadingIcon {
            let iconConfig = UIImage.SymbolConfiguration(pointSize: 12 * iconScale, weight: .semibold)
            let iconView = UIImageView(image: UIImage(systemName: leadingIcon, withConfiguration: iconConfig))
            iconView.tintColor = leadingColor ?? ink.withAlphaComponent(0.76)
            iconView.contentMode = .scaleAspectFit
            iconView.setContentHuggingPriority(.required, for: .horizontal)
            iconView.setContentCompressionResistancePriority(.required, for: .horizontal)
            views.append(iconView)
        }
        let label = ChatThinkingLabel()
        label.font = ChatCellStyle.font(.subheadline, weight: .medium, scale: scale, monospacedDigits: true, traits: traitCollection)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = ink.withAlphaComponent(0.88)
        label.running = running
        label.numberOfLines = 1
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        views.append(label)

        let arrowConfig = UIImage.SymbolConfiguration(pointSize: 11 * iconScale, weight: .semibold)
        let arrow = UIImageView(image: UIImage(systemName: expanded ? "chevron.down" : "chevron.right", withConfiguration: arrowConfig))
        arrow.tintColor = ink.withAlphaComponent(0.55)
        arrow.contentMode = .scaleAspectFit
        arrow.setContentHuggingPriority(.required, for: .horizontal)
        arrow.setContentCompressionResistancePriority(.required, for: .horizontal)
        views.append(arrow)

        let line = ChatCellStyle.row(views, spacing: 6)
        line.isUserInteractionEnabled = false
        line.translatesAutoresizingMaskIntoConstraints = false
        let button = ChatCellStyle.PressableButton(type: .custom)
        button.addSubview(line)
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: button.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: button.trailingAnchor),
            line.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            button.heightAnchor.constraint(greaterThanOrEqualTo: line.heightAnchor, constant: 6 * iconScale),
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: max(24, ChatCellStyle.controlHeight * iconScale))
        ])
        timed(when: running) { [weak button, weak label] now in
            let value = title(now)
            label?.text = value
            button?.accessibilityLabel = value
        }
        parent.addArrangedSubview(button)
    }

    func timeline(icon: String?, above: Bool, below: Bool, tint: UIColor? = nil) -> UIStackView {
        let content = UIStackView()
        content.axis = .vertical
        content.spacing = 4
        let rail = UIView()
        rail.widthAnchor.constraint(equalToConstant: ChatCellStyle.timelineWidth - 4).isActive = true

        let lineColor = ink.withAlphaComponent(0.18)
        let bottomSpan = item?.spacingAfter ?? 6

        if let icon {
            let minHeight = rail.heightAnchor.constraint(greaterThanOrEqualToConstant: 26)
            minHeight.priority = .defaultHigh
            minHeight.isActive = true

            let symbolConfig = UIImage.SymbolConfiguration(pointSize: 13, weight: .medium)
            let iconView = UIImageView(image: UIImage(systemName: icon, withConfiguration: symbolConfig))
            iconView.tintColor = tint ?? ink.withAlphaComponent(0.72)
            iconView.contentMode = .center
            iconView.translatesAutoresizingMaskIntoConstraints = false
            rail.addSubview(iconView)
            NSLayoutConstraint.activate([
                iconView.centerXAnchor.constraint(equalTo: rail.centerXAnchor),
                iconView.topAnchor.constraint(equalTo: rail.topAnchor, constant: 4),
                iconView.widthAnchor.constraint(equalToConstant: 18),
                iconView.heightAnchor.constraint(equalToConstant: 18)
            ])

            if above {
                let line = UIView()
                line.backgroundColor = lineColor
                line.translatesAutoresizingMaskIntoConstraints = false
                rail.addSubview(line)
                NSLayoutConstraint.activate([
                    line.centerXAnchor.constraint(equalTo: iconView.centerXAnchor),
                    line.widthAnchor.constraint(equalToConstant: 1),
                    line.topAnchor.constraint(equalTo: rail.topAnchor),
                    line.bottomAnchor.constraint(equalTo: iconView.topAnchor, constant: -2)
                ])
            }
            if below {
                let line = UIView()
                line.backgroundColor = lineColor
                line.translatesAutoresizingMaskIntoConstraints = false
                rail.addSubview(line)
                NSLayoutConstraint.activate([
                    line.centerXAnchor.constraint(equalTo: iconView.centerXAnchor),
                    line.widthAnchor.constraint(equalToConstant: 1),
                    line.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 3),
                    line.bottomAnchor.constraint(equalTo: rail.bottomAnchor, constant: bottomSpan)
                ])
            }
        } else if above || below {
            // 相连的后续思考分片不重复渲染小灯泡，直接用连续竖线无缝贯通上下段落。
            let line = UIView()
            line.backgroundColor = lineColor
            line.translatesAutoresizingMaskIntoConstraints = false
            rail.addSubview(line)
            NSLayoutConstraint.activate([
                line.centerXAnchor.constraint(equalTo: rail.centerXAnchor),
                line.widthAnchor.constraint(equalToConstant: 1),
                line.topAnchor.constraint(equalTo: rail.topAnchor),
                line.bottomAnchor.constraint(equalTo: rail.bottomAnchor, constant: below ? bottomSpan : 0)
            ])
        }
        let line = ChatCellStyle.row([rail, content], spacing: 4)
        line.alignment = .fill
        stack.addArrangedSubview(line)
        return content
    }

    func toolStatus(for value: ChatToolPresentation) -> ChatBubble.ToolCallBubbleStatus {
        if value.approvalID != nil { return .pendingApproval }
        if value.call.wasRejected { return .rejected }
        if value.call.executionFailed { return .failed }
        if value.isPending { return .running }
        return .finished
    }

    func reasoning(_ part: ChatReasoningPart, in parent: UIStackView, showsHeader: Bool) {
        if showsHeader {
            let running = part.streaming && part.completedAt == nil
            heading(expanded: part.disclosure == .expanded, running: running, in: parent) { date in
                if running, let title = part.title, !title.isEmpty { return title }
                let elapsed = part.startedAt.map { (part.completedAt ?? date).timeIntervalSince($0) } ?? part.fallbackDuration
                if let elapsed {
                    let seconds = max(0, Int(elapsed))
                    if let summary = part.summary, !summary.isEmpty {
                        return String(format: NSLocalizedString("%ds: %@", comment: ""), seconds, summary)
                    }
                    return String(format: NSLocalizedString("已经思考%d秒", comment: ""), seconds)
                }
                return part.summary ?? NSLocalizedString("思考过程", comment: "")
            } action: { [weak self] in self?.send(.toggleReasoning) }
        }
        if let fragment = part.fragment {
            addText(fragment, to: parent, horizontalInset: ChatCellStyle.timelineWidth, extraHeight: nil,
                    reasoning: true, previewHeight: part.disclosure == .preview ? part.previewHeight : nil)
        }
    }

    func tool(_ value: ChatToolPresentation, in parent: UIStackView) {
        let scale = fontScale
        let iconScale = CGFloat(min(max(scale, 0.75), 1.35))
        let status = toolStatus(for: value)
        let name = owner?.settings.toolLabels[value.effectiveName] ?? value.effectiveName
        let title = value.displayTitle ?? String(format: NSLocalizedString("%@：%@", comment: ""),
                                                  NSLocalizedString("调用工具", comment: ""), name)

        let titleLabel = ChatCellStyle.label(title, style: .subheadline, weight: .medium, scale: scale, traits: traitCollection, lines: 1)
        titleLabel.textColor = ink.withAlphaComponent(0.9)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let statusIcon = UIImageView(image: UIImage(
            systemName: status.iconName,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 11 * iconScale, weight: .semibold)
        ))
        statusIcon.tintColor = UIColor(status.accentColor)
        statusIcon.contentMode = .scaleAspectFit
        statusIcon.setContentHuggingPriority(.required, for: .horizontal)
        statusIcon.setContentCompressionResistancePriority(.required, for: .horizontal)

        let stateLabel = ChatCellStyle.label(status.title, style: .caption2, scale: scale, traits: traitCollection, lines: 1)
        stateLabel.textColor = status == .finished ? ink.withAlphaComponent(0.68) : UIColor(status.accentColor)
        stateLabel.setContentHuggingPriority(.required, for: .horizontal)
        stateLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let chevron = UIImageView(image: UIImage(
            systemName: "chevron.right",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 10.5 * iconScale, weight: .semibold)
        ))
        chevron.tintColor = ink.withAlphaComponent(0.45)
        chevron.contentMode = .scaleAspectFit
        chevron.setContentHuggingPriority(.required, for: .horizontal)
        chevron.setContentCompressionResistancePriority(.required, for: .horizontal)

        let badge = ChatCellStyle.row([statusIcon, stateLabel, chevron], spacing: 4)
        let headerRow = ChatCellStyle.row([titleLabel, badge], spacing: 6)
        headerRow.isUserInteractionEnabled = false
        headerRow.translatesAutoresizingMaskIntoConstraints = false

        let detailButton = ChatCellStyle.PressableButton(type: .custom)
        detailButton.addSubview(headerRow)
        detailButton.accessibilityLabel = title
        detailButton.accessibilityValue = status.title
        detailButton.addAction(UIAction { [weak self] _ in
            self?.send(.toolDetails(value))
        }, for: .touchUpInside)
        NSLayoutConstraint.activate([
            headerRow.leadingAnchor.constraint(equalTo: detailButton.leadingAnchor),
            headerRow.trailingAnchor.constraint(equalTo: detailButton.trailingAnchor),
            headerRow.centerYAnchor.constraint(equalTo: detailButton.centerYAnchor),
            detailButton.heightAnchor.constraint(greaterThanOrEqualTo: headerRow.heightAnchor, constant: 6 * iconScale),
            detailButton.heightAnchor.constraint(greaterThanOrEqualToConstant: max(24, ChatCellStyle.controlHeight * iconScale))
        ])
        parent.addArrangedSubview(detailButton)

        if let approval = snapshot?.approval, approval.id == value.approvalID {
            approvalControls(approval, in: parent)
        } else if !value.result.isEmpty {
            let buttonFont = ChatCellStyle.font(.footnote, weight: .medium, scale: scale, traits: traitCollection)
            let expand = ChatCellStyle.button(
                NSLocalizedString("工具结果", comment: ""), icon: value.expanded ? "chevron.down" : "chevron.right"
            ) { [weak self] in self?.send(.toggleTool(value.sourceID, value.call.id)) }
            expand.tintColor = ink.withAlphaComponent(0.75)
            expand.configuration?.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 11 * iconScale, weight: .semibold)
            expand.configuration?.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 6)
            expand.configuration?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                var result = attributes
                result.font = buttonFont
                return result
            }
            parent.addArrangedSubview(expand)
            if value.expanded, let key {
                let resultCard = UIStackView()
                resultCard.axis = .vertical
                resultCard.spacing = 6
                resultCard.isLayoutMarginsRelativeArrangement = true
                resultCard.layoutMargins = UIEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
                resultCard.backgroundColor = ink.withAlphaComponent(0.06)
                resultCard.layer.cornerRadius = 8
                resultCard.layer.cornerCurve = .continuous
                let result = ChatCellStyle.label(nil, style: .footnote, scale: scale, traits: traitCollection, lines: 12)
                result.textColor = ink.withAlphaComponent(0.88)
                resultCard.addArrangedSubview(result)
                parent.addArrangedSubview(resultCard)
                retainTask(Task { [weak self, weak result, weak resultCard] in
                    let (preview, showsRaw) = await Task.detached(priority: .userInitiated) {
                        let content = MCPToolResultFormatter.displayModel(from: value.result)
                        let body = value.experimental ? content.primaryContentText ?? content.rawDisplayText : value.result
                        return (String(body.prefix(ToolCallTextPreviewConstants.previewLimit)),
                                value.experimental && content.shouldShowRawSection)
                    }.value
                    guard let self, !Task.isCancelled, self.isCurrent(key), let resultCard else { return }
                    result?.text = preview
                    if showsRaw {
                        let rawFont = ChatCellStyle.font(.footnote, weight: .medium, scale: self.fontScale, traits: self.traitCollection)
                        let rawButton = ChatCellStyle.button(NSLocalizedString("原始返回", comment: ""), icon: "doc.text") {
                            [weak self] in self?.send(.toolDetails(value))
                        }
                        rawButton.tintColor = self.ink.withAlphaComponent(0.82)
                        rawButton.configuration?.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 11.5 * iconScale, weight: .medium)
                        rawButton.configuration?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                            var attrs = attributes
                            attrs.font = rawFont
                            return attrs
                        }
                        resultCard.addArrangedSubview(rawButton)
                    }
                    self.scheduleMeasurement()
                })
            }
        }
    }

    private func approvalControls(_ request: ToolPermissionRequest, in parent: UIStackView) {
        let isDark = traitCollection.userInterfaceStyle == .dark
        let card = UIStackView()
        card.axis = .vertical
        card.spacing = 10
        card.isLayoutMarginsRelativeArrangement = true
        card.layoutMargins = UIEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        card.clipsToBounds = true
        card.layer.cornerRadius = ChatCellStyle.cardRadius
        card.layer.cornerCurve = .continuous
        card.layer.borderWidth = 0.5
        if row?.outgoing == true {
            card.backgroundColor = ink.withAlphaComponent(0.12)
            card.layer.borderColor = UIColor.white.withAlphaComponent(0.22).resolvedColor(with: traitCollection).cgColor
        } else {
            let alpha: CGFloat = UIAccessibility.isReduceTransparencyEnabled ? 1.0 : 0.85
            card.backgroundColor = (isDark
                ? UIColor.tertiarySystemBackground.withAlphaComponent(alpha)
                : UIColor.systemBackground.withAlphaComponent(alpha)).resolvedColor(with: traitCollection)
            card.layer.borderColor = UIColor.separator.withAlphaComponent(0.42).resolvedColor(with: traitCollection).cgColor
        }

        let hasMeta = request.autoReviewSummary != nil || owner?.settings.approvalDeadline != nil
        if hasMeta {
            let metaStack = UIStackView()
            metaStack.axis = .vertical
            metaStack.spacing = 5

            if let summary = request.autoReviewSummary {
                let isHighRisk = request.autoReviewRiskLevel == .high
                let riskColor: UIColor = isHighRisk ? .systemRed : .systemOrange
                let riskIconName = isHighRisk ? "exclamationmark.shield.fill" : "shield.lefthalf.filled.badge.checkmark"
                let riskIcon = UIImageView(image: UIImage(
                    systemName: riskIconName,
                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
                ))
                riskIcon.tintColor = riskColor
                riskIcon.contentMode = .scaleAspectFit
                riskIcon.setContentHuggingPriority(.required, for: .horizontal)
                riskIcon.setContentCompressionResistancePriority(.required, for: .horizontal)

                let review = ChatCellStyle.label(summary, style: .caption1, scale: fontScale, traits: traitCollection)
                review.textColor = riskColor
                let riskRow = ChatCellStyle.row([riskIcon, review], spacing: 6)
                riskRow.alignment = .top
                metaStack.addArrangedSubview(riskRow)
            }

            if let deadline = owner?.settings.approvalDeadline {
                let timerIcon = UIImageView(image: UIImage(
                    systemName: "timer",
                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .medium)
                ))
                timerIcon.tintColor = .systemOrange
                timerIcon.contentMode = .scaleAspectFit
                timerIcon.setContentHuggingPriority(.required, for: .horizontal)
                timerIcon.setContentCompressionResistancePriority(.required, for: .horizontal)

                let countdown = ChatCellStyle.label(nil, style: .caption1, scale: fontScale, traits: traitCollection, lines: 1)
                countdown.font = ChatCellStyle.font(.caption1, weight: .medium, scale: fontScale, monospacedDigits: true, traits: traitCollection)
                countdown.adjustsFontForContentSizeCategory = true
                countdown.textColor = .systemOrange
                timed(when: true) { [weak countdown] now in
                    let seconds = max(0, Int(ceil(deadline.timeIntervalSince(now))))
                    countdown?.text = String(format: NSLocalizedString("将在 %ds 后自动允许", comment: ""), seconds)
                }
                metaStack.addArrangedSubview(ChatCellStyle.row([timerIcon, countdown], spacing: 5))
            }

            card.addArrangedSubview(metaStack)
            card.addArrangedSubview(makeApprovalHairline())
        }

        // 主操作区：允许一次与拒绝横向并排，保持独立 UIButton 热区防粘连。
        let allowForeground = UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor.systemGreen : UIColor(red: 0.08, green: 0.52, blue: 0.22, alpha: 1.0)
        }.resolvedColor(with: traitCollection)
        let allowOnceButton = makeApprovalButton(
            title: NSLocalizedString("允许一次", comment: ""),
            icon: "checkmark.circle.fill",
            foreground: allowForeground,
            background: UIColor.systemGreen.withAlphaComponent(isDark ? 0.20 : 0.14),
            strokeColor: UIColor.systemGreen.withAlphaComponent(isDark ? 0.35 : 0.24),
            strokeWidth: 0.5,
            symbolPointSize: 13,
            fontStyle: .subheadline,
            minHeight: 36,
            verticalPadding: 8,
            requestID: request.id,
            decision: .allowOnce
        )
        let denyButton = makeApprovalButton(
            title: NSLocalizedString("拒绝", comment: ""),
            icon: "xmark.circle.fill",
            foreground: .systemRed,
            background: UIColor.systemRed.withAlphaComponent(0.10),
            strokeColor: UIColor.systemRed.withAlphaComponent(0.34),
            strokeWidth: 0.75,
            symbolPointSize: 13,
            fontStyle: .subheadline,
            minHeight: 36,
            verticalPadding: 8,
            requestID: request.id,
            decision: .deny
        )
        let primaryRow = UIStackView(arrangedSubviews: [allowOnceButton, denyButton])
        primaryRow.axis = .horizontal
        primaryRow.alignment = .fill
        primaryRow.distribution = .fillEqually
        primaryRow.spacing = 8
        card.addArrangedSubview(primaryRow)

        // 次级权限区：紧凑二级轻量胶囊，避免 5 行竖向堆叠与窄屏文本截断。
        let keepAllowedButton = makeApprovalButton(
            title: NSLocalizedString("保持允许", comment: ""),
            icon: "checkmark.shield.fill",
            foreground: .systemTeal,
            background: UIColor.systemTeal.withAlphaComponent(0.10),
            strokeColor: UIColor.systemTeal.withAlphaComponent(0.24),
            strokeWidth: 0.5,
            symbolPointSize: 11.5,
            fontStyle: .caption1,
            minHeight: 32,
            verticalPadding: 6,
            requestID: request.id,
            decision: .allowForTool
        )
        let supplementButton = makeApprovalButton(
            title: NSLocalizedString("补充提示", comment: ""),
            icon: "text.badge.plus",
            foreground: .systemBlue,
            background: UIColor.systemBlue.withAlphaComponent(0.10),
            strokeColor: UIColor.systemBlue.withAlphaComponent(0.24),
            strokeWidth: 0.5,
            symbolPointSize: 11.5,
            fontStyle: .caption1,
            minHeight: 32,
            verticalPadding: 6,
            requestID: request.id,
            decision: .supplement
        )
        let secondaryTopRow = UIStackView(arrangedSubviews: [keepAllowedButton, supplementButton])
        secondaryTopRow.axis = .horizontal
        secondaryTopRow.alignment = .fill
        secondaryTopRow.distribution = .fillEqually
        secondaryTopRow.spacing = 8

        let allowAllButton = makeApprovalButton(
            title: NSLocalizedString("完全权限", comment: ""),
            icon: "shield.fill",
            foreground: .systemPurple,
            background: UIColor.systemPurple.withAlphaComponent(0.10),
            strokeColor: UIColor.systemPurple.withAlphaComponent(0.24),
            strokeWidth: 0.5,
            symbolPointSize: 11.5,
            fontStyle: .caption1,
            minHeight: 32,
            verticalPadding: 6,
            requestID: request.id,
            decision: .allowAll
        )
        let secondaryStack = UIStackView(arrangedSubviews: [secondaryTopRow, allowAllButton])
        secondaryStack.axis = .vertical
        secondaryStack.spacing = 6
        card.addArrangedSubview(secondaryStack)

        if let enabled = owner?.settings.autoApproveEnabled, !request.forcePrompt {
            card.addArrangedSubview(makeApprovalHairline())
            let label = ChatCellStyle.label(NSLocalizedString("允许该工具自动批准", comment: ""), style: .footnote, scale: fontScale, traits: traitCollection)
            label.textColor = row?.outgoing == true ? ink.withAlphaComponent(0.86) : .secondaryLabel
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let toggle = UISwitch()
            toggle.isOn = enabled
            toggle.accessibilityLabel = label.text
            toggle.setContentHuggingPriority(.required, for: .horizontal)
            toggle.setContentCompressionResistancePriority(.required, for: .horizontal)
            toggle.addAction(UIAction { [weak self, weak toggle] _ in
                guard let self, self.snapshot?.approval?.id == request.id, let toggle else { return }
                self.send(.autoApprove(request.toolName, toggle.isOn))
            }, for: .valueChanged)
            card.addArrangedSubview(ChatCellStyle.row([label, toggle], spacing: 8))
        }

        parent.addArrangedSubview(card)
    }

    private func makeApprovalHairline() -> UIView {
        let hairline = UIView()
        hairline.backgroundColor = UIColor.separator.withAlphaComponent(0.32).resolvedColor(with: traitCollection)
        hairline.heightAnchor.constraint(equalToConstant: 1 / max(1, traitCollection.displayScale)).isActive = true
        return hairline
    }

    private func makeApprovalButton(
        title: String,
        icon: String,
        foreground: UIColor,
        background: UIColor,
        strokeColor: UIColor,
        strokeWidth: CGFloat,
        symbolPointSize: CGFloat,
        fontStyle: UIFont.TextStyle,
        minHeight: CGFloat,
        verticalPadding: CGFloat,
        requestID: UUID,
        decision: ToolPermissionDecision
    ) -> UIButton {
        var config = UIButton.Configuration.filled()
        config.title = title
        config.image = UIImage(systemName: icon)
        config.imagePadding = 5
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: symbolPointSize, weight: .semibold)
        config.cornerStyle = .capsule
        config.baseForegroundColor = foreground
        config.baseBackgroundColor = background
        config.background.strokeColor = strokeColor
        config.background.strokeWidth = strokeWidth
        config.contentInsets = NSDirectionalEdgeInsets(top: verticalPadding, leading: 10, bottom: verticalPadding, trailing: 10)
        config.titleLineBreakMode = .byTruncatingTail
        let buttonFont = ChatCellStyle.font(fontStyle, weight: .semibold, scale: fontScale, traits: traitCollection)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var result = attributes
            result.font = buttonFont
            return result
        }
        let button = ChatActionButton(configuration: config)
        button.accessibilityLabel = title
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: minHeight).isActive = true
        button.configurationUpdateHandler = { button in
            button.alpha = button.isHighlighted ? 0.65 : 1.0
        }
        button.addAction(UIAction { [weak self] _ in
            guard let self, self.snapshot?.approval?.id == requestID else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            self.send(.permission(requestID, decision))
        }, for: .touchUpInside)
        return button
    }
    func hasNextMergedProcessStep(for item: ChatListItem, groupID: String) -> Bool {
        guard let snapshot, let index = snapshot.indexByItemID[item.id] else {
            return item.segment?.endsGroup != true
        }
        let nextIndex = index + 1
        guard snapshot.items.indices.contains(nextIndex) else { return false }
        if case .mergedProcessStep(_, let nextGroupID, _, _) = snapshot.items[nextIndex].id {
            return nextGroupID == groupID
        }
        return false
    }

    func hasPreviousInlineTimelineItem(for item: ChatListItem) -> Bool {
        guard let snapshot, let index = snapshot.indexByItemID[item.id] else {
            return item.segment?.startsGroup != true
        }
        let prevIndex = index - 1
        guard snapshot.items.indices.contains(prevIndex) else { return false }
        let prev = snapshot.items[prevIndex]
        guard prev.messageID == item.messageID else { return false }
        switch prev.kind {
        case .inlineReasoning, .toolCallItem: return true
        default: return false
        }
    }

    func hasNextInlineTimelineItem(for item: ChatListItem) -> Bool {
        guard let snapshot, let index = snapshot.indexByItemID[item.id] else {
            return item.segment?.endsGroup != true
        }
        let nextIndex = index + 1
        guard snapshot.items.indices.contains(nextIndex) else { return false }
        let next = snapshot.items[nextIndex]
        guard next.messageID == item.messageID else { return false }
        switch next.kind {
        case .inlineReasoning, .toolCallItem: return true
        default: return false
        }
    }
}

@MainActor
final class ChatProcessGroupHeaderCell: ChatProcessCell {
    override func configure(_ item: ChatListItem) {
        guard case .mergedProcessHeader(let header) = item.kind,
              case .mergedProcessHeader(let host, let id) = item.id,
              let group = snapshot?.source.mergedProcessSnapshot.hostPresentations[host]?.allGroups.first(where: { $0.id == id })
        else { return }
        let toolTitle = header.activeToolTitle ?? header.activeTool.map { call in
            owner?.settings.toolLabels[call.toolName] ?? call.toolName
        }
        let leadingIcon: String
        let leadingColor: UIColor
        if header.awaitsApproval {
            leadingIcon = "exclamationmark.shield.fill"
            leadingColor = .systemOrange
        } else if header.reasoningCount > 0 || (header.toolCount == 0 && header.running) {
            leadingIcon = "brain.head.profile"
            leadingColor = ink.withAlphaComponent(0.76)
        } else {
            leadingIcon = "wrench.and.screwdriver"
            leadingColor = (!header.running && header.failedCount > 0 && header.reasoningCount == 0)
                ? .systemRed
                : ink.withAlphaComponent(0.76)
        }
        heading(
            expanded: header.disclosure == .expanded,
            running: header.running,
            in: stack,
            leadingIcon: leadingIcon,
            leadingColor: leadingColor
        ) { now in
            ChatMergedProcessSupport.headerTitle(
                for: group, referenceDate: now, liveThinkingTitle: header.liveThinkingTitle,
                activeToolTitle: toolTitle, hasPendingApproval: header.awaitsApproval
            )
        } action: { [weak self] in self?.send(.toggleProcess(id)) }
        if let pending = header.pendingCall { tool(pending, in: stack) }
        if header.disclosure == .preview, let preview = header.preview {
            let guide = UIView()
            guide.backgroundColor = ink.withAlphaComponent(0.22)
            guide.layer.cornerRadius = 1
            guide.layer.cornerCurve = .continuous
            guide.widthAnchor.constraint(equalToConstant: 2).isActive = true

            let previewContainer = UIStackView()
            previewContainer.axis = .vertical
            let previewRow = UIStackView(arrangedSubviews: [guide, previewContainer])
            previewRow.axis = .horizontal
            previewRow.alignment = .fill
            previewRow.spacing = 10
            previewRow.isLayoutMarginsRelativeArrangement = true
            previewRow.layoutMargins = UIEdgeInsets(top: 4, left: 2, bottom: 2, right: 2)
            stack.addArrangedSubview(previewRow)
            // previewRow 横向扣除了左右各 2pt 边距 + 2pt 引导线 + 10pt 间距，合计 16pt。
            addText(preview, to: previewContainer, horizontalInset: 16, extraHeight: nil,
                    reasoning: true, previewHeight: header.previewHeight)
        }
    }
}

@MainActor
final class ChatProcessStepCell: ChatProcessCell {
    override func configure(_ item: ChatListItem) {
        guard case .mergedProcessStep(let source, let number, let content) = item.kind,
              case .mergedProcessStep(let host, let groupID, _, _) = item.id,
              let group = snapshot?.source.mergedProcessSnapshot.hostPresentations[host]?.allGroups.first(where: { $0.id == groupID })
        else { return }
        if group.sourceTurns.indices.contains(number - 1), group.sourceTurns[number - 1].id == source {
            selectedTurn = group.sourceTurns[number - 1]
        }
        let hasNextStep = hasNextMergedProcessStep(for: item, groupID: groupID)
        switch content {
        case .reasoning(let part):
            let parent = timeline(
                icon: part.showsIcon ? "lightbulb" : nil,
                above: true,
                below: hasNextStep
            )
            reasoning(part, in: parent, showsHeader: false)
        case .tool(let value):
            let status = toolStatus(for: value)
            let parent = timeline(
                icon: "wrench.and.screwdriver",
                above: true,
                below: hasNextStep,
                tint: UIColor(status.accentColor)
            )
            tool(value, in: parent)
        }
    }
}

@MainActor
final class ChatReasoningBlockCell: ChatProcessCell {
    override func configure(_ item: ChatListItem) {
        guard case .inlineReasoning(let part) = item.kind, case .inlineReasoning(_, let index) = item.id else { return }
        let connectsAbove = index > 0
            || hasPreviousInlineTimelineItem(for: item)
            || (item.segment?.startsGroup == true && row?.timelineFromPrevious == true)
        let connectsBelow = hasNextInlineTimelineItem(for: item)
            || (item.segment?.endsGroup == true && row?.timelineToNext == true)
        let parent = timeline(
            icon: part.showsIcon ? "lightbulb" : nil,
            above: connectsAbove,
            below: connectsBelow
        )
        reasoning(part, in: parent, showsHeader: index == 0)
    }
}

@MainActor
final class ChatToolCallCell: ChatProcessCell {
    override func configure(_ item: ChatListItem) {
        guard case .toolCallItem(let value) = item.kind else { return }
        let status = toolStatus(for: value)
        let connectsAbove = hasPreviousInlineTimelineItem(for: item)
            || (item.segment?.startsGroup == true && row?.timelineFromPrevious == true)
        let connectsBelow = hasNextInlineTimelineItem(for: item)
            || (item.segment?.endsGroup == true && row?.timelineToNext == true)
        let parent = timeline(
            icon: "wrench.and.screwdriver",
            above: connectsAbove,
            below: connectsBelow,
            tint: UIColor(status.accentColor)
        )
        tool(value, in: parent)
    }
}

@MainActor
final class ChatStatusCell: ChatProcessCell {
    override func configure(_ item: ChatListItem) {
        guard case .status(let thinking, let shimmer, let retry) = item.kind else { return }
        let title = ChatThinkingLabel()
        title.text = retry?.thinkingText ?? NSLocalizedString("正在思考...", comment: "")
        let style: UIFont.TextStyle = thinking ? .subheadline : .caption1
        title.font = ChatCellStyle.font(style, weight: .regular, scale: fontScale, monospacedDigits: true, traits: traitCollection)
        title.adjustsFontForContentSizeCategory = true
        title.textColor = ink.withAlphaComponent(0.8)
        title.running = shimmer
        stack.addArrangedSubview(title)
    }
}
