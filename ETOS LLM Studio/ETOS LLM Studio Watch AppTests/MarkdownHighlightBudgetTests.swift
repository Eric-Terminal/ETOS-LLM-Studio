import ETOSCore
import SwiftUI
import Testing
@testable import ETOS_LLM_Studio_Watch_App

@MainActor
@Suite("代码高亮布局预算")
struct MarkdownHighlightBudgetTests {
    @Test("密集交替的代码符号超过属性段预算时整页保留等宽纯色文字")
    func fragmentedTokensUsePlainPage() {
        let code = String(repeating: "a+", count: ChatTextPagination.maximumRunsPerPage + 1)
        let highlighter = ETCodeSyntaxHighlighter(
            baseColor: .primary, isOutgoing: false, prefersDarkPalette: false,
            syntaxHighlightingEnabled: true, maxHighlightedLength: code.utf16.count)
        #expect(highlighter.highlightCode(code, language: "swift") == Text(verbatim: code).foregroundColor(.primary))
    }

    @Test("MarkdownUI 准备代码块占位标签时跳过超长原文")
    func oversizedBlockLabelIsEmpty() {
        let code = String(repeating: "a", count: ChatTextPagination.maximumCharactersPerPage + 1)
        let highlighter = ETCodeSyntaxHighlighter(
            baseColor: .primary, isOutgoing: false, prefersDarkPalette: false,
            syntaxHighlightingEnabled: false, maxHighlightedLength: 0, preparesBlockLabel: true)
        #expect(highlighter.highlightCode(code, language: nil) == Text(""))
    }
}
