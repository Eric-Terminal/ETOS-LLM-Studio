import CoreText
import UIKit
import SwiftUI
import ETOSCore

/// 所有动作携带触发时的五元组，宿主可以在弹窗确认或跨窗口切换后重新校验。
@MainActor
enum ChatCellAction {
    case dismissKeyboard
    case openURL(URL)
    case inlineCodeCopied(String)
    case menu(turns: [ChatProcessSourceTurn], selected: ChatProcessSourceTurn?)
    case toggleSelection
    case showFullContent
    case toggleProcess(String)
    case toggleReasoning
    case toggleTool(UUID, String)
    case toolDetails(ChatToolPresentation)
    case permission(UUID, ToolPermissionDecision)
    case autoApprove(String, Bool)
    case copyCode(String)
    case copied
    case previewCode(String, language: String?)
    case toggleCode(block: Int)
    case image(String, UIImage, source: UIView)
    case remoteImage(URL, UIImage, source: UIView)
    case downloadImage(String)
    case downloadRemoteImage(URL)
    case deleteImage(String)
    case file(String)
    case toggleAudio(String)
    case seekAudio(String, fraction: Double)
    case audioFailed(String)
    case messageAction(MessageActionBarItem)
    case version(Int)
    case loadHistory
    case openSession(UUID)
    case removeContinuation(UUID)
    case continuation(ChatDisclosure)
}

@MainActor
protocol ChatMessageListActionHandler: AnyObject {
    func handle(_ action: ChatCellAction, for revision: ChatItemRevision)
}

nonisolated struct ChatCellSettings: Sendable, Equatable {
    var fontScale: Double = 1
    var lineSpacingEm = FontLibrary.defaultIOSLineSpacingEm
    var streaming = ChatStreamingDisplayMode.defaultMode
    var autoApproveEnabled: Bool?
    var approvalDeadline: Date?
    var toolLabels: [String: String] = [:]

    @MainActor
    mutating func capture(_ config: AppConfigStore) {
        fontScale = FontLibrary.effectiveFontScale(config.fontCustomScale, isCustomFontEnabled: config.fontUseCustomFonts)
        lineSpacingEm = config.fontLineSpacingEmIOS
        streaming = ChatStreamingDisplayMode.normalized(config.chatStreamingDisplayMode)
    }
}

/// 一个实例对应一个列表。只在宿主更新配置或当前播放消息时重新绑定受影响项目。
@MainActor
final class ChatMessageListCells {
    weak var handler: (any ChatMessageListActionHandler)?
    let layout: ChatMessageListLayout
    let pipeline: ChatTextLayoutPipeline
    let audio = ChatSharedAudioPlaybackController()
    var settings: ChatCellSettings

    init(layout: ChatMessageListLayout, settings: ChatCellSettings? = nil, handler: (any ChatMessageListActionHandler)? = nil) {
        self.layout = layout
        var resolved = settings ?? ChatCellSettings()
        if settings == nil { resolved.capture(AppConfigStore.shared) }
        self.settings = resolved
        self.handler = handler
        pipeline = ChatTextLayoutPipeline(layout: layout)
    }

    func register(in list: UICollectionView) {
        layout.register(ChatBubbleGroupDecorationView.self, forDecorationViewOfKind: ChatBubbleGroupDecorationAttributes.elementKind)
        let classes: [ChatMessageListCell.Type] = [
            ChatSpacerCell.self, ChatBannerAndContinuationCell.self, ChatMessageHeaderCell.self,
            ChatUserMessageCell.self, ChatMarkdownBlockCell.self, ChatCodeBlockCell.self,
            ChatProcessGroupHeaderCell.self, ChatProcessStepCell.self, ChatReasoningBlockCell.self,
            ChatToolCallCell.self, ChatSpecialContentCell.self, ChatMediaAttachmentCell.self,
            ChatMessageActionCell.self, ChatStatusCell.self
        ]
        for type in classes { list.register(type, forCellWithReuseIdentifier: String(describing: type)) }
    }

    private func cellType(_ kind: ChatListItem.Kind) -> ChatMessageListCell.Type {
        switch kind {
        case .topSpacer, .bottomSpacer: return ChatSpacerCell.self
        case .historyBanner, .continuationSourceLink, .continuationSummary, .outgoingContinuationLink:
            return ChatBannerAndContinuationCell.self
        case .messageHeader: return ChatMessageHeaderCell.self
        case .userMessage: return ChatUserMessageCell.self
        case .markdownBlock: return ChatMarkdownBlockCell.self
        case .codeBlock: return ChatCodeBlockCell.self
        case .mergedProcessHeader: return ChatProcessGroupHeaderCell.self
        case .mergedProcessStep: return ChatProcessStepCell.self
        case .inlineReasoning: return ChatReasoningBlockCell.self
        case .toolCallItem: return ChatToolCallCell.self
        case .mediaAttachments: return ChatMediaAttachmentCell.self
        case .specialContentBlock: return ChatSpecialContentCell.self
        case .messageActionBar: return ChatMessageActionCell.self
        case .status: return ChatStatusCell.self
        }
    }

    func cell(in list: UICollectionView, at path: IndexPath) -> UICollectionViewCell {
        guard let snapshot = layout.snapshot, snapshot.items.indices.contains(path.item) else {
            preconditionFailure("列表数据源与呈现快照不一致")
        }
        let item = snapshot.items[path.item]
        let type = cellType(item.kind)
        let cell = list.dequeueReusableCell(withReuseIdentifier: String(describing: type), for: path)
        guard let cell = cell as? ChatMessageListCell,
              let attributes = layout.layoutAttributesForItem(at: path) as? ChatMessageCellAttributes else {
            preconditionFailure("消息列表未正确注册布局或单元格")
        }
        cell.bind(item, using: self, attributes: attributes)
        return cell
    }

    /// 语法识别可能改变复用类。宿主仅对返回 false 的路径执行 reloadItems。
    @discardableResult
    func reconfigure(_ cell: UICollectionViewCell, at path: IndexPath) -> Bool {
        guard let cell = cell as? ChatMessageListCell, let snapshot = layout.snapshot,
              snapshot.items.indices.contains(path.item),
              let attributes = layout.layoutAttributesForItem(at: path) as? ChatMessageCellAttributes else { return false }
        let item = snapshot.items[path.item]
        guard type(of: cell) == cellType(item.kind) else { return false }
        cell.bind(item, using: self, attributes: attributes)
        return true
    }

    func willDisplay(_ cell: UICollectionViewCell) {
        (cell as? ChatMessageListCell)?.setDisplayed(true)
    }

    func didEndDisplaying(_ cell: UICollectionViewCell) {
        (cell as? ChatMessageListCell)?.setDisplayed(false)
    }

    func beginInteraction() { pipeline.isInteracting = true }

    func finishInteraction(pinnedToBottom: Bool) {
        layout.finishInteraction(pinnedToBottom: pinnedToBottom)
        pipeline.isInteracting = false
    }
}

@MainActor
final class ChatActionButton: UIButton {
    override func accessibilityActivate() -> Bool {
        guard isEnabled, !isHidden, alpha > 0.01 else { return false }
        sendActions(for: .touchUpInside)
        return true
    }
}

@MainActor
enum ChatCellStyle {
    nonisolated static let gap: CGFloat = 6
    nonisolated static let cardInset: CGFloat = 8
    nonisolated static let cardRadius: CGFloat = 12
    nonisolated static let controlHeight: CGFloat = 32
    nonisolated static let timelineWidth: CGFloat = 26

    static func row(_ views: [UIView] = [], spacing: CGFloat = gap) -> UIStackView {
        let row = UIStackView(arrangedSubviews: views)
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = spacing
        return row
    }

    static func font(
        _ style: UIFont.TextStyle,
        weight: UIFont.Weight = .regular,
        scale: Double = 1,
        monospaced: Bool = false,
        monospacedDigits: Bool = false,
        traits: UITraitCollection? = nil
    ) -> UIFont {
        // 先以标准 .large 字号取基准点值并乘上用户字号倍率，再经 UIFontMetrics 缩放一次，避免动态字体双重放大。
        let baseTraits = UITraitCollection(preferredContentSizeCategory: .large)
        let rawBaseSize = UIFont.preferredFont(forTextStyle: style, compatibleWith: baseTraits).pointSize
        let pointSize = max(1, rawBaseSize * CGFloat(FontLibrary.normalizedFontScale(scale)))
        let isStrong = weight == .semibold || weight == .bold || weight == .heavy || weight == .black
        let role: FontSemanticRole = monospaced ? .code : (isStrong ? .strong : .body)

        var customBase: UIFont?
        if FontLibrary.isCustomFontEnabled,
           let postScript = FontLibrary.resolvedPostScriptName(for: role),
           var custom = UIFont(name: postScript, size: pointSize) {
            let fallbacks = FontLibrary.fallbackPostScriptNames(for: role).dropFirst().map {
                UIFontDescriptor(name: $0, size: pointSize)
            }
            if !fallbacks.isEmpty {
                custom = UIFont(descriptor: custom.fontDescriptor.addingAttributes([.cascadeList: fallbacks]), size: pointSize)
            }
            var descriptor = custom.fontDescriptor
            if isStrong, let boldDesc = descriptor.withSymbolicTraits(descriptor.symbolicTraits.union(.traitBold)) {
                descriptor = boldDesc
            }
            if monospacedDigits {
                let settings: [[UIFontDescriptor.FeatureKey: Int]] = [[
                    .type: Int(kNumberSpacingType),
                    .selector: Int(kMonospacedNumbersSelector)
                ]]
                descriptor = descriptor.addingAttributes([.featureSettings: settings])
            }
            customBase = UIFont(descriptor: descriptor, size: pointSize)
        }

        let baseFont: UIFont
        if let customBase {
            baseFont = customBase
        } else if monospaced {
            baseFont = .monospacedSystemFont(ofSize: pointSize, weight: weight)
        } else if monospacedDigits {
            baseFont = .monospacedDigitSystemFont(ofSize: pointSize, weight: weight)
        } else {
            baseFont = .systemFont(ofSize: pointSize, weight: weight)
        }
        return UIFontMetrics(forTextStyle: style).scaledFont(for: baseFont, compatibleWith: traits)
    }

    static func label(
        _ text: String?,
        style: UIFont.TextStyle = .subheadline,
        weight: UIFont.Weight = .regular,
        scale: Double = 1,
        traits: UITraitCollection? = nil,
        lines: Int = 0
    ) -> UILabel {
        let label = UILabel()
        label.font = font(style, weight: weight, scale: scale, traits: traits)
        label.adjustsFontForContentSizeCategory = true
        label.text = text
        label.numberOfLines = lines
        return label
    }

    static func button(
        _ title: String, icon: String? = nil, iconOnly: Bool = false, action: @escaping @MainActor () -> Void
    ) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.title = iconOnly ? nil : title
        config.image = icon.flatMap { UIImage(systemName: $0) }
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        config.imagePadding = 5
        config.contentInsets = .init(top: 4, leading: 5, bottom: 4, trailing: 5)
        config.titleLineBreakMode = .byTruncatingTail
        let button = ChatActionButton(configuration: config)
        button.configurationUpdateHandler = { button in
            // 按下即刻反馈，禁用态同步降透明以保持明确视觉层级。
            button.alpha = button.isHighlighted ? 0.55 : (button.isEnabled ? 1.0 : 0.38)
        }
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        button.accessibilityLabel = title
        button.contentHorizontalAlignment = iconOnly ? .center : .leading
        button.setContentCompressionResistancePriority(iconOnly ? .required : .defaultLow, for: .horizontal)
        return button
    }

    /// 供自建子视图的自定义容器按钮使用，提供即时按压反馈并遵循减弱动态效果设置。
    @MainActor
    final class PressableButton: UIButton {
        override var isHighlighted: Bool {
            didSet {
                guard oldValue != isHighlighted else { return }
                if UIAccessibility.isReduceMotionEnabled {
                    alpha = isHighlighted ? 0.62 : 1.0
                } else {
                    UIView.animate(
                        withDuration: isHighlighted ? 0.08 : 0.18,
                        delay: 0,
                        options: [.allowUserInteraction, .beginFromCurrentState]
                    ) {
                        self.alpha = self.isHighlighted ? 0.62 : 1.0
                        self.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.985, y: 0.985) : .identity
                    }
                }
            }
        }
    }

    static func hosted<Content: View>(_ content: Content) -> UIView {
        let view = UIHostingConfiguration { content }.margins(.all, 0).minSize(width: 0, height: 0).makeContentView()
        view.backgroundColor = .clear
        return view
    }
}
