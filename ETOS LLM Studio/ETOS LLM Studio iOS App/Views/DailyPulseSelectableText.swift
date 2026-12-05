import ETOSCore
@preconcurrency import MarkdownUI
import SwiftUI

struct DailyPulseMarkdownFonts: Equatable, Sendable {
    let body: String?
    let emphasis: String?
    let strong: String?
    let code: String?

    nonisolated init(sampleText: String) {
        body = FontLibrary.resolvePostScriptName(for: .body, sampleText: sampleText)
        emphasis = FontLibrary.resolvePostScriptName(for: .emphasis, sampleText: sampleText)
        strong = FontLibrary.resolvePostScriptName(for: .strong, sampleText: sampleText)
        code = FontLibrary.resolvePostScriptName(for: .code, sampleText: sampleText)
    }
}

nonisolated private struct PreparedDailyPulseMarkdown: @unchecked Sendable {
    let source: String
    let markdown: MarkdownContent
    let fonts: DailyPulseMarkdownFonts

    init(_ source: String) {
        self.source = source
        self.markdown = MarkdownContent(source)
        self.fonts = DailyPulseMarkdownFonts(sampleText: source)
    }
}

/// 在后台预解析 Markdown 语法树与自定义字体，避免在主线程渲染链路中执行解析与字体枚举。
struct DailyPulseDetailMarkdown: View {
    let source: String
    @State private var prepared: PreparedDailyPulseMarkdown?

    var body: some View {
        Group {
            if let prepared, prepared.source == source {
                Markdown(prepared.markdown)
                    .etDailyPulseMarkdownFontStyle(prepared.fonts)
            } else {
                Text(source)
                    .etFont(.subheadline)
            }
        }
        .textSelection(.enabled)
        .task(id: source) {
            let value = await Task.detached(priority: .userInitiated) { [source] in
                PreparedDailyPulseMarkdown(source)
            }.value
            guard !Task.isCancelled else { return }
            prepared = value
        }
    }
}

extension View {
    @ViewBuilder
    func etDailyPulseMarkdownFontStyle(_ fonts: DailyPulseMarkdownFonts) -> some View {
        self
            .markdownTextStyle {
                if let body = fonts.body, !body.isEmpty {
                    FontFamily(.custom(body))
                }
            }
            .markdownTextStyle(\.emphasis) {
                if let emphasis = fonts.emphasis, !emphasis.isEmpty {
                    FontFamily(.custom(emphasis))
                }
                FontStyle(.italic)
            }
            .markdownTextStyle(\.strong) {
                if let strong = fonts.strong, !strong.isEmpty {
                    FontFamily(.custom(strong))
                }
            }
            .markdownTextStyle(\.code) {
                if let code = fonts.code, !code.isEmpty {
                    FontFamily(.custom(code))
                } else {
                    FontFamily(.system(.monospaced))
                }
            }
    }
}
