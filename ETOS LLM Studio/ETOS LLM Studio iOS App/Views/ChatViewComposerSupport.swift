// ============================================================================
// ChatViewComposerSupport.swift
// ============================================================================
// ETOS LLM Studio
//
// 本文件收纳 ChatView 输入栏相关的轻量共享类型。
// ============================================================================

import SwiftUI
import UIKit

enum AudioRecorderEntryMode {
    case attachment
    case speechInput
}

/// 将局部自适应前景字色同步给底层 UITextView / UITextField，防止清玻璃容器或展开态切换将输入文字重置为白色。
struct ComposerEditorAppearanceSync: UIViewRepresentable {
    let colorScheme: ColorScheme
    var presentationToken: Int = 0

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.isUserInteractionEnabled = false
        view.isHidden = true
        view.apply(colorScheme: colorScheme, presentationToken: presentationToken)
        return view
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {
        uiView.apply(colorScheme: colorScheme, presentationToken: presentationToken)
    }

    final class ProbeView: UIView {
        private var targetScheme: ColorScheme = .light
        private var lastPresentationToken: Int = 0
        private weak var trackedEditor: UIView?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            synchronizeIfNeeded(scheduleFollowUp: true)
        }

        override func didMoveToSuperview() {
            super.didMoveToSuperview()
            synchronizeIfNeeded(scheduleFollowUp: true)
        }

        func apply(colorScheme: ColorScheme, presentationToken: Int = 0) {
            let presentationChanged = lastPresentationToken != presentationToken
            let schemeChanged = targetScheme != colorScheme
            targetScheme = colorScheme
            lastPresentationToken = presentationToken
            synchronizeIfNeeded(scheduleFollowUp: presentationChanged || schemeChanged)
        }

        private func synchronizeIfNeeded(scheduleFollowUp: Bool) {
            guard window != nil else { return }
            if let editor = trackedEditor?.window != nil ? trackedEditor : locateEditor() {
                applyStyleIfNeeded(to: editor)
            }
            if scheduleFollowUp || trackedEditor == nil {
                // 同轮 SwiftUI 更新中兄弟 TextEditor 可能稍后覆写 textColor（如胶囊切换为多行展开态），下一主循环复核一次。
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.window != nil else { return }
                    guard let resolved = self.trackedEditor?.window != nil ? self.trackedEditor : self.locateEditor() else {
                        return
                    }
                    self.applyStyleIfNeeded(to: resolved)
                }
            }
        }

        private func applyStyleIfNeeded(to editor: UIView) {
            trackedEditor = editor
            let inkColor = TelegramColors.primaryTextUIColor(for: targetScheme)

            if let textView = editor as? UITextView {
                if textView.backgroundColor != .clear {
                    textView.backgroundColor = .clear
                }
                if textView.textColor != inkColor {
                    textView.textColor = inkColor
                }
                // 避开输入法拼音预编辑态，防止打断正在组合的 markedText。
                if textView.markedTextRange == nil,
                   (textView.typingAttributes[.foregroundColor] as? UIColor) != inkColor {
                    var typing = textView.typingAttributes
                    typing[.foregroundColor] = inkColor
                    textView.typingAttributes = typing
                }
            } else if let textField = editor as? UITextField {
                if textField.textColor != inkColor {
                    textField.textColor = inkColor
                }
            }
        }

        private func locateEditor() -> UIView? {
            var current = superview
            var depth = 0
            while let container = current, depth < 5 {
                if let match = Self.findTextControl(in: container) {
                    return match
                }
                current = container.superview
                depth += 1
            }
            return nil
        }

        private static func findTextControl(in root: UIView) -> UIView? {
            if root is UITextView || root is UITextField {
                return root
            }
            for child in root.subviews {
                if let found = findTextControl(in: child) {
                    return found
                }
            }
            return nil
        }
    }
}
