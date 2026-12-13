import UIKit
import ETOSCore

/// 活动块使用与直绘完全相同的 TextKit 1 容器；唯一高度来源是后台快照。
@MainActor
final class ChatLiveStreamingTextView: ChatInteractiveTextSurface {
    let textView = UITextView(usingTextLayoutManager: false)
    var displayMode = ChatStreamingDisplayMode.defaultMode
    private let fade = ETStreamingMarkdownTextView.TextFadeAnimator()

    override init(frame: CGRect) {
        super.init(frame: frame)
        textView.isEditable = false
        textView.isSelectable = false
        textView.isScrollEnabled = false
        textView.isUserInteractionEnabled = false
        textView.accessibilityElementsHidden = true
        textView.backgroundColor = .clear
        textView.isOpaque = false
        textView.textContainerInset = .zero
        textView.contentInsetAdjustmentBehavior = .never
        textView.adjustsFontForContentSizeCategory = false
        textView.linkTextAttributes = [:]
        ChatTextKitStack.configure(textView.layoutManager, textView.textContainer)
        addSubview(textView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let frame = snapshot?.parts.first?.frame { textView.frame = frame }
    }

    override func display(_ layout: ChatTextLayout) {
        guard let part = layout.parts.first else { return }
        let storage = textView.textStorage
        fade.finishImmediately(in: storage)
        let old = snapshot
        let next = part.string
        let prefix = NSRange(location: 0, length: storage.length)
        let previousString = old?.parts.first?.string
        // 增量 Markdown 可能在闭合标记到来时追溯修改旧字形的样式，必须连同原始属性一起验证前缀。
        let append = old?.request.key.revision.itemID == layout.request.key.revision.itemID
            && previousString?.length == storage.length && storage.length <= next.length
            && previousString?.isEqual(to: next.attributedSubstring(from: prefix)) == true
        let start = append ? storage.length : 0
        let delta = NSRange(location: start, length: next.length - start)
        UIView.performWithoutAnimation {
            textView.frame = part.frame
            if append {
                storage.append(next.attributedSubstring(from: delta))
            } else {
                storage.setAttributedString(next)
            }
        }
        super.display(layout)
        guard !UIAccessibility.isReduceMotionEnabled, window != nil, delta.length > 0,
              append || old == nil else { return }
        next.enumerateAttribute(.foregroundColor, in: delta) { [self] value, range, _ in
            guard let color = value as? UIColor else { return }
            fade.reveal(
                range: range, color: color, duration: displayMode.textRevealDuration,
                staggerWindow: displayMode.textRevealStaggerWindow, in: textView
            )
        }
    }

    override func releaseBacking() {
        fade.finishImmediately(in: textView.textStorage)
        super.releaseBacking()
    }

    override func reset() {
        super.reset()
        textView.textStorage.setAttributedString(NSAttributedString(string: ""))
    }
}
