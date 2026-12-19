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

/// 将局部自适应明暗方案同步给底层 UITextView / UITextField，阻断 Liquid Glass `.clear` 容器篡改输入文字颜色。
struct ComposerEditorAppearanceSync: UIViewRepresentable {
    let colorScheme: ColorScheme

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.isUserInteractionEnabled = false
        view.isHidden = true
        view.apply(colorScheme: colorScheme)
        return view
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {
        uiView.apply(colorScheme: colorScheme)
    }

    final class ProbeView: UIView {
        private var targetScheme: ColorScheme = .light
        private var appliedScheme: ColorScheme?
        private weak var trackedEditor: UIView?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            synchronizeIfNeeded()
        }

        override func didMoveToSuperview() {
            super.didMoveToSuperview()
            synchronizeIfNeeded()
        }

        func apply(colorScheme: ColorScheme) {
            targetScheme = colorScheme
            synchronizeIfNeeded()
        }

        private func synchronizeIfNeeded() {
            guard window != nil else { return }
            let editor = trackedEditor?.window != nil ? trackedEditor : locateEditor()
            guard let editor else {
                // 首帧挂载时同级 UITextView 可能尚未插入父容器，延迟到下一主循环补齐一次。
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.window != nil, let resolved = self.locateEditor() else { return }
                    self.applyStyle(to: resolved)
                }
                return
            }
            if trackedEditor === editor, appliedScheme == targetScheme {
                return
            }
            applyStyle(to: editor)
        }

        private func applyStyle(to editor: UIView) {
            trackedEditor = editor
            appliedScheme = targetScheme
            let uiStyle: UIUserInterfaceStyle = targetScheme == .dark ? .dark : .light
            let inkColor = TelegramColors.primaryTextUIColor(for: targetScheme)

            if editor.overrideUserInterfaceStyle != uiStyle {
                editor.overrideUserInterfaceStyle = uiStyle
            }
            if let textView = editor as? UITextView {
                if textView.textColor != inkColor {
                    textView.textColor = inkColor
                }
                // 避开输入法拼音预编辑态，防止打断正在组合的 markedText。
                if textView.markedTextRange == nil {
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
