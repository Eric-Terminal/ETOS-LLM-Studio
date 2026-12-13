import UIKit
import ETOSCore

@MainActor
final class ChatMediaAttachmentCell: ChatMessageListCell {
    private var thumbnails: [(name: String, target: DisplayImageTarget, button: UIButton)] = []
    private var imageTasks: [Task<Void, Never>] = []
    private var audioName: String?
    private var playButton: UIButton?
    private var slider: UISlider?
    private var caption: UILabel?

    override func configure(_ item: ChatListItem) {
        guard case .mediaAttachments(let media) = item.kind else { return }
        if !media.images.isEmpty { images(media.images) }
        for file in media.files {
            let video = VideoAttachmentSupport.isVideo(fileName: file)
            let isOutgoingBubble = row?.outgoing == true && row?.fill != .none
            var config = UIButton.Configuration.plain()
            config.title = file
            config.image = UIImage(systemName: video ? "video" : "doc")
            config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
            config.imagePadding = 10
            config.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12)
            config.titleLineBreakMode = .byTruncatingMiddle
            config.baseForegroundColor = isOutgoingBubble ? ink : .label
            let fileFont = ChatCellStyle.font(.footnote, weight: .medium, traits: traitCollection)
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                var result = attributes
                result.font = fileFont
                return result
            }
            let button = UIButton(configuration: config)
            button.contentHorizontalAlignment = .leading
            button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            button.configurationUpdateHandler = { button in
                button.alpha = button.isHighlighted ? 0.68 : 1.0
            }
            button.addAction(UIAction { [weak self] _ in self?.send(.file(file)) }, for: .touchUpInside)
            if isOutgoingBubble {
                button.backgroundColor = UIColor.white.withAlphaComponent(0.16)
                button.layer.borderColor = UIColor.white.withAlphaComponent(0.24).resolvedColor(with: traitCollection).cgColor
            } else {
                let bgAlpha: CGFloat = UIAccessibility.isReduceTransparencyEnabled ? 1.0 : 0.88
                button.backgroundColor = UIColor.secondarySystemBackground.withAlphaComponent(bgAlpha)
                button.layer.borderColor = UIColor.separator.withAlphaComponent(0.45).resolvedColor(with: traitCollection).cgColor
            }
            button.layer.cornerRadius = ChatCellStyle.cardRadius
            button.layer.cornerCurve = .continuous
            button.layer.borderWidth = 0.5
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            button.accessibilityLabel = file
            button.accessibilityHint = NSLocalizedString("预览", comment: "")
            stack.addArrangedSubview(button)
        }
        if let audio = media.audio { player(audio) }
    }

    private func images(_ names: [String]) {
        guard let key else { return }
        let gap: CGFloat = 4
        let single = names.count == 1
        let columns = single ? 1 : min(names.count, max(1, Int((contentWidth + gap) / 104)))
        let width = min(single ? 220 : 140, (contentWidth + gap) / CGFloat(columns) - gap)
        let height: CGFloat = single ? 180 : 100
        let target = DisplayImageTarget(size: CGSize(width: width, height: height), scale: traitCollection.displayScale)
        let grid = UIStackView()
        grid.axis = .vertical
        grid.spacing = gap
        grid.alignment = row?.outgoing == true ? .trailing : .leading
        stack.addArrangedSubview(grid)
        var line = ChatCellStyle.row(spacing: gap)
        for (index, name) in names.enumerated() {
            if index % columns == 0 {
                line = ChatCellStyle.row(spacing: gap)
                grid.addArrangedSubview(line)
            }
            let button = UIButton(type: .custom)
            button.clipsToBounds = true
            button.layer.cornerRadius = 16
            button.layer.cornerCurve = .continuous
            // 极细内描边避免浅色/白底图片与白色气泡或浅色背景边界融成一片。
            button.layer.borderWidth = 0.5
            button.layer.borderColor = UIColor.separator.withAlphaComponent(0.18).resolvedColor(with: traitCollection).cgColor
            button.backgroundColor = .tertiarySystemFill
            button.imageView?.contentMode = .scaleAspectFill
            button.contentHorizontalAlignment = .fill
            button.contentVerticalAlignment = .fill
            button.widthAnchor.constraint(equalToConstant: width).isActive = true
            button.heightAnchor.constraint(equalToConstant: height).isActive = true
            button.accessibilityLabel = NSLocalizedString("图片预览", comment: "")
            button.addAction(UIAction { [weak self, weak button] _ in
                guard let self, self.isCurrent(key), let button, let image = button.image(for: .normal) else { return }
                self.send(.image(name, image, source: button))
            }, for: .touchUpInside)
            button.menu = UIMenu(children: [
                UIAction(title: NSLocalizedString("下载", comment: ""), image: UIImage(systemName: "arrow.down.to.line")) {
                    [weak self] _ in
                    guard let self, self.isCurrent(key) else { return }
                    self.send(.downloadImage(name))
                },
                UIAction(title: NSLocalizedString("更多", comment: ""), image: UIImage(systemName: "ellipsis.circle")) {
                    [weak self] _ in
                    guard let self, self.isCurrent(key) else { return }
                    self.showMenu()
                },
                UIAction(title: NSLocalizedString("删除图片", comment: ""), image: UIImage(systemName: "trash"),
                         attributes: .destructive) { [weak self] _ in
                    guard let self, self.isCurrent(key) else { return }
                    self.send(.deleteImage(name))
                }
            ])
            line.addArrangedSubview(button)
            thumbnails.append((name, target, button))
        }
    }

    override func becameVisible() {
        if let audioName { owner?.audio.attach(self, fileName: audioName) }
        guard let key else { return }
        for (name, target, button) in thumbnails where button.image(for: .normal) == nil {
            imageTasks.append(Task { @MainActor [weak self, weak button] in
                // 复用 Core 的 ImageIO 降采样、按文件修订和目标尺寸索引的 NSCache 与并发请求合并。
                let image = await DisplayImageLoader.shared.attachment(named: name, target: target)
                guard let self, !Task.isCancelled, self.isCurrent(key), self.window != nil, let button else { return }
                if let image {
                    button.setTitle(nil, for: .normal)
                    button.setImage(image.image, for: .normal)
                } else {
                    button.setTitle(NSLocalizedString("图片丢失", comment: ""), for: .normal)
                    button.setTitleColor(.secondaryLabel, for: .normal)
                    button.titleLabel?.font = .preferredFont(forTextStyle: .caption1)
                }
            })
        }
    }

    override func leftWindow() {
        imageTasks.forEach { $0.cancel() }
        imageTasks.removeAll()
        if let audioName { owner?.audio.detach(self, fileName: audioName) }
        for entry in thumbnails { entry.button.setImage(nil, for: .normal) }
    }

    override func unbind() {
        thumbnails.removeAll()
        audioName = nil
        playButton = nil
        slider = nil
        caption = nil
    }

    private func player(_ name: String) {
        audioName = name
        let isOutgoingBubble = row?.outgoing == true && row?.fill != .none
        var config = UIButton.Configuration.filled()
        config.image = UIImage(systemName: "play.fill")
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        config.cornerStyle = .capsule
        config.baseForegroundColor = ink
        config.baseBackgroundColor = ink.withAlphaComponent(isOutgoingBubble ? 0.20 : 0.10)
        let play = UIButton(configuration: config)
        play.accessibilityLabel = NSLocalizedString("播放", comment: "")
        play.configurationUpdateHandler = { button in
            button.alpha = button.isHighlighted ? 0.68 : 1.0
        }
        play.addAction(UIAction { [weak self] _ in
            self?.owner?.audio.toggle(name)
            self?.send(.toggleAudio(name))
        }, for: .touchUpInside)
        play.widthAnchor.constraint(equalToConstant: 44).isActive = true
        play.heightAnchor.constraint(equalToConstant: 44).isActive = true

        let slider = UISlider()
        slider.tintColor = ink
        slider.minimumTrackTintColor = ink
        slider.maximumTrackTintColor = ink.withAlphaComponent(0.22)
        slider.accessibilityLabel = NSLocalizedString("播放进度", comment: "")
        slider.addAction(UIAction { [weak self, weak slider] _ in
            guard let self, let slider else { return }
            let fraction = Double(slider.value)
            self.owner?.audio.seek(name, fraction: fraction)
            self.send(.seekAudio(name, fraction: fraction))
        }, for: .valueChanged)

        let label = ChatCellStyle.label(name, style: .caption2, lines: 1)
        label.font = ChatCellStyle.font(.caption2, weight: .regular, monospacedDigits: true, traits: traitCollection)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = ink.withAlphaComponent(0.78)

        let column = UIStackView(arrangedSubviews: [slider, label])
        column.axis = .vertical
        column.spacing = 2
        stack.addArrangedSubview(ChatCellStyle.row([play, column], spacing: 12))
        playButton = play
        self.slider = slider
        caption = label
    }

    func updateAudio(_ state: ChatSharedAudioPlaybackController.State) {
        playButton?.configuration?.showsActivityIndicator = state.loading
        playButton?.configuration?.image = UIImage(systemName: state.playing ? "pause.fill" : "play.fill")
        playButton?.accessibilityLabel = state.playing ? NSLocalizedString("暂停", comment: "") : NSLocalizedString("播放", comment: "")
        if slider?.isTracking == false { slider?.value = Float(state.fraction) }
        if state.duration > 0 {
            let current = Duration.seconds(Int(state.elapsed)).formatted(.time(pattern: .minuteSecond))
            let total = Duration.seconds(Int(state.duration)).formatted(.time(pattern: .minuteSecond))
            caption?.text = String(format: NSLocalizedString("%@ · %@", comment: ""), current, total)
        } else { caption?.text = audioName }
    }
}
