import SwiftUI
import UIKit
import ETOSCore

/// 只在有窗口时创建稀有的复杂宿主。尺寸回传同时校验挂载代次与高度键，挡住旧网页的迟到回调。
@MainActor
class ChatHostedContentCell: ChatMessageListCell {
    private var mountID: UUID?
    private var hosted: UIView?
    private var height: NSLayoutConstraint?

    override func configure(_ item: ChatListItem) { ready = false }

    func mount<Content: View>(_ content: Content) {
        guard let key, window != nil else { return }
        let generation = UUID()
        mountID = generation
        let view = ChatCellStyle.hosted(
            content.frame(width: contentWidth)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak self] value in
                    guard let self, self.mountID == generation, self.isCurrent(key), value.isFinite, value > 0 else { return }
                    self.height?.constant = ceil(value)
                    self.ready = true
                    self.scheduleMeasurement()
                }
        )
        let constraint = view.heightAnchor.constraint(equalToConstant: max(1, bounds.height))
        constraint.priority = .defaultHigh
        constraint.isActive = true
        height = constraint
        hosted = view
        stack.addArrangedSubview(view)
    }

    override func leftWindow() {
        mountID = nil
        ready = false
        hosted?.removeFromSuperview()
        hosted = nil
        height = nil
    }
}

@MainActor
final class ChatSpecialContentCell: ChatHostedContentCell {
    override func becameVisible() {
        guard let item, case .specialContentBlock(let content) = item.kind, let snapshot, let row else { return }
        let version = row.message.getCurrentVersionIndex()
        let identity = InlineHTMLMessageIdentity(messageID: row.message.id, versionIndex: version)
        switch content {
        case .widget(let payload):
            mount(ToolWidgetRendererCard(payload: payload)
                .environment(\.inlineHTMLMessageIdentity, identity)
                .environment(\.floatingWidgetSessionID, snapshot.sessionID))
        case .roleplayHTML(let document, let index):
            guard let session = snapshot.sessionID else { return }
            mount(RoleplayHTMLCardView(
                extraction: RoleplayHTMLExtraction(remainingText: "", documents: [document]),
                sessionID: session, messageID: row.message.id, versionIndex: index,
                chatMessages: snapshot.source.messages
            ).environment(\.inlineHTMLMessageIdentity, identity))
        case .mermaid(let fragment):
            let format = textFormat
            let styles = format.styles
            mount(ETMathWebMarkdownView(
                content: "~~~mermaid\n" + fragment.text + "\n~~~", enableMarkdown: true, isOutgoing: row.outgoing,
                customTextHex: ChatAppearanceColorCodec.hexRGBA(from: Color(uiColor: ink)),
                customEmphasisTextHex: styles.emphasis.isEnabled ? styles.emphasis.hex : nil,
                customStrongTextHex: styles.strong.isEnabled ? styles.strong.hex : nil,
                customCodeTextHex: styles.code.isEnabled ? styles.code.hex : nil,
                prefersDarkPalette: format.dark, fontScale: format.fontScale, lineSpacingEm: format.lineSpacingEm
            ))
        }
    }
}

@MainActor
final class ChatSpacerCell: ChatMessageListCell {
    override func configure(_ item: ChatListItem) {
        ready = false
        isAccessibilityElement = false
        isUserInteractionEnabled = false
    }
}

@MainActor
final class ChatBannerAndContinuationCell: ChatHostedContentCell {
    override func becameVisible() {
        guard let item, let snapshot else { return }
        switch item.kind {
        case .historyBanner(.manual(let count)):
            let title = String(format: NSLocalizedString("加载更早的 %d 条消息", comment: ""), count)
            mount(Button { [weak self] in self?.send(.loadHistory) } label: {
                Label(title, systemImage: "arrow.up.circle")
            }.buttonStyle(.bordered).buttonBorderShape(.capsule).padding(.vertical, 8))
        case .historyBanner(.loading):
            mount(ProgressView().accessibilityLabel(Text(NSLocalizedString("正在加载…", comment: ""))).padding(.vertical, 8))
        case .continuationSourceLink(let session, let name, let available):
            guard case .continuationSourceLink(let contextID) = item.id else { return }
            link(.sourceSession, id: contextID, session: session, name: name, available: available)
        case .outgoingContinuationLink(let session, let name, let available):
            guard case .outgoingContinuationLink(_, let contextID) = item.id else { return }
            link(.continuationSession, id: contextID, session: session,
                 name: name ?? String(session.uuidString.prefix(8)), available: available)
        case .continuationSummary(_, let mode):
            guard case .continuationSummary(let id) = item.id, let context = snapshot.continuations[id] else { return }
            let state: ConversationContinuationExpansionState = mode == .collapsed ? .collapsed : mode == .preview ? .preview : .full
            let environment = snapshot.environment
            mount(ConversationContinuationBubble(
                context: context, expansionState: .constant(state), enableAdvancedRenderer: environment.enableAdvancedRenderer,
                enableBackground: environment.enableBackground, enableLiquidGlass: environment.enableLiquidGlass,
                enableNoBubbleUI: environment.enableNoBubbleUI
            ) { [weak self] value in
                self?.send(.continuation(value == .collapsed ? .collapsed : value == .preview ? .preview : .expanded))
            })
        default: break
        }
    }

    private func link(_ kind: ConversationContinuationLinkKind, id: UUID, session: UUID, name: String, available: Bool) {
        mount(ConversationContinuationLinkBubble(
            kind: kind, linkedSessionName: name, linkedSessionAvailable: available,
            onOpen: { [weak self] in self?.send(.openSession(session)) },
            onDelete: { [weak self] in self?.send(.removeContinuation(id)) }
        ))
    }
}

@MainActor
final class ChatMessageHeaderCell: ChatMessageListCell {
    override func configure(_ item: ChatListItem) {
        guard case .messageHeader(let header) = item.kind, let row else { return }
        if header.showsSpeaker {
            stack.addArrangedSubview(ChatCellStyle.hosted(RoleplaySpeakerBadge(
                row.message, sessionID: item.revision.sessionID, showsCompactAvatar: !header.showsSideAvatar
            ).frame(maxWidth: .infinity, alignment: .leading)))
        } else if header.showsAboveAvatar {
            stack.addArrangedSubview(ChatCellStyle.hosted(ChatAvatarHeader(
                role: header.avatarRole, sessionID: item.revision.sessionID, message: row.message,
                date: header.timestamp, outgoing: row.outgoing
            ).frame(maxWidth: .infinity, alignment: row.outgoing ? .trailing : .leading)))
        }
        if let session = header.sourceSessionID {
            let name = header.sourceName ?? String(session.uuidString.prefix(8))
            let title = String(format: NSLocalizedString("来自“%@”", comment: ""), name)
            let button = ChatCellStyle.button(title, icon: "bubble.left.and.bubble.right") { [weak self] in
                self?.send(.openSession(session))
            }
            button.tintColor = .secondaryLabel
            button.configuration?.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 11.5, weight: .medium)
            let baseFont = UIFont.preferredFont(forTextStyle: .caption1)
            button.configuration?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                var result = attributes
                result.font = baseFont
                return result
            }
            stack.addArrangedSubview(button)
        }
    }
}
