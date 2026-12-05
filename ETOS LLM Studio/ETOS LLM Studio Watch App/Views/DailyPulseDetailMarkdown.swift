import ETOSCore
@preconcurrency import MarkdownUI
import SwiftUI

/// MarkdownUI 的只读语法树和字体匹配结果一起交回界面，勾选操作不会触发重复解析。
nonisolated private struct PreparedWatchDailyPulseMarkdown: @unchecked Sendable {
    let markdown: MarkdownContent
    let body: String?
    let emphasis: String?
    let strong: String?
    let code: String?

    init(_ source: String) {
        markdown = MarkdownContent(source)
        body = FontLibrary.resolvePostScriptName(for: .body, sampleText: source)
        emphasis = FontLibrary.resolvePostScriptName(for: .emphasis, sampleText: source)
        strong = FontLibrary.resolvePostScriptName(for: .strong, sampleText: source)
        code = FontLibrary.resolvePostScriptName(for: .code, sampleText: source)
    }
}

struct DailyPulseDetailMarkdown: View {
    let source: String
    @State private var prepared: PreparedWatchDailyPulseMarkdown?

    var body: some View {
        Group {
            if let prepared {
                Markdown(prepared.markdown)
                    .etFont(.footnote)
                    .markdownTextStyle {
                        if let name = prepared.body { FontFamily(.custom(name)) }
                    }
                    .markdownTextStyle(\.emphasis) {
                        if let name = prepared.emphasis { FontFamily(.custom(name)) }
                        FontStyle(.italic)
                    }
                    .markdownTextStyle(\.strong) {
                        if let name = prepared.strong { FontFamily(.custom(name)) }
                    }
                    .markdownTextStyle(\.code) {
                        if let name = prepared.code { FontFamily(.custom(name)) }
                        else { FontFamily(.system(.monospaced)) }
                    }
            } else { ProgressView() }
        }
        .task(id: source) {
            let value = await Task.detached(priority: .userInitiated) { [source] in PreparedWatchDailyPulseMarkdown(source) }.value
            guard !Task.isCancelled else { return }
            prepared = value
        }
    }
}
