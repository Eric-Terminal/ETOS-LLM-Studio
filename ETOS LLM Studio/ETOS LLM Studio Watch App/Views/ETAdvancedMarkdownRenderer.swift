// ============================================================================
// ETAdvancedMarkdownRenderer.swift
// ============================================================================
// ETAdvancedMarkdownRenderer 界面 (watchOS)
// - 负责该功能在 watchOS 端的交互与展示
// - 适配手表端交互与布局约束
// ============================================================================

import Foundation
import SwiftUI
import MarkdownUI
import ETOSCore

struct ETAdvancedMarkdownRenderer: View {
    let content: String
    let preparedContent: ETPreparedMarkdownRenderPayload?
    let enableMarkdown: Bool
    let isOutgoing: Bool
    let enableAdvancedRenderer: Bool
    let enableMathRendering: Bool
    let customTextColor: Color?
    let customTextStyleColors: ChatAppearanceTextStyleColors?
    let isStreaming: Bool
    let streamingState: ETStreamingMarkdownRenderState?
    let streamingChannel: ETStreamingMarkdownChannel
    let onCodeBlockHeaderTap: ((String) -> Void)?
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var appConfig = AppConfigStore.shared
    @State private var imagePreviewItem: ETWatchMarkdownImagePreviewItem?
    @State private var preparedRuleRequest: ChatAppearanceTextRuleRenderRequest?
    @State private var ruleAttributedText: AttributedString?
    @State private var asynchronouslyPreparedContent: ETPreparedMarkdownRenderPayload?

    init(
        content: String,
        preparedContent: ETPreparedMarkdownRenderPayload? = nil,
        enableMarkdown: Bool,
        isOutgoing: Bool,
        enableAdvancedRenderer: Bool,
        enableMathRendering: Bool,
        customTextColor: Color? = nil,
        customTextStyleColors: ChatAppearanceTextStyleColors? = nil,
        isStreaming: Bool = false,
        streamingState: ETStreamingMarkdownRenderState? = nil,
        streamingChannel: ETStreamingMarkdownChannel = .content,
        onCodeBlockHeaderTap: ((String) -> Void)? = nil
    ) {
        self.content = content
        self.preparedContent = preparedContent
        self.enableMarkdown = enableMarkdown
        self.isOutgoing = isOutgoing
        self.enableAdvancedRenderer = enableAdvancedRenderer
        self.enableMathRendering = enableMathRendering
        self.customTextColor = customTextColor
        self.customTextStyleColors = customTextStyleColors
        self.isStreaming = isStreaming
        self.streamingState = streamingState
        self.streamingChannel = streamingChannel
        self.onCodeBlockHeaderTap = onCodeBlockHeaderTap
    }

    private var effectivePreparedContent: ETPreparedMarkdownRenderPayload? {
        if let preparedContent, preparedContent.sourceText == content {
            return preparedContent
        }
        guard asynchronouslyPreparedContent?.sourceText == content else { return nil }
        return asynchronouslyPreparedContent
    }

    private var shouldUseStreamingRenderer: Bool {
        if isStreaming { return true }
        guard enableMarkdown,
              effectivePreparedContent == nil,
              let streamingState,
              streamingState.snapshot(for: streamingChannel) != nil else {
            return false
        }
        return streamingState.isAwaitingStaticHandoff(channel: streamingChannel)
    }

    var body: some View {
        let textColor: Color = customTextColor ?? (isOutgoing ? .white : .primary)
        let fontScale = FontLibrary.effectiveFontScale(appConfig.fontCustomScale, isCustomFontEnabled: appConfig.fontUseCustomFonts)
        let lineSpacingEm = FontLibrary.normalizedLineSpacingEm(
            appConfig.fontLineSpacingEmWatchOS,
            fallback: FontLibrary.defaultWatchLineSpacingEm
        )
        let lineSpacing = CGFloat(
            FontLibrary.lineSpacingPoints(
                basePointSize: 16,
                lineSpacingEm: lineSpacingEm,
                fontScale: appConfig.fontCustomScale,
                isCustomFontEnabled: appConfig.fontUseCustomFonts,
                fallbackLineSpacingEm: FontLibrary.defaultWatchLineSpacingEm
            )
        )
        let streamingDisplayMode = ChatStreamingDisplayMode.normalized(
            appConfig.chatStreamingDisplayMode
        )
        Group {
            if preparedRuleRequest == ruleRenderRequest,
               let ruleAttributedText {
                ETPagedTextContent(attributedText: ruleAttributedText, presentation: .paged) { page in
                    Text(page).etFont(.body, sampleText: String(page.characters))
                }
                    .lineSpacing(lineSpacing)
                    .foregroundStyle(textColor)
            } else if shouldUseStreamingRenderer, let streamingState {
                ETWatchStreamingMarkdownLiveView(
                    state: streamingState,
                    channel: streamingChannel,
                    fallbackText: content,
                    enableMarkdown: enableMarkdown,
                    isOutgoing: isOutgoing,
                    textColor: textColor,
                    customTextStyleColors: customTextStyleColors,
                    fontScale: fontScale,
                    lineSpacing: lineSpacing,
                    streamingDisplayMode: streamingDisplayMode,
                    onCodeBlockHeaderTap: onCodeBlockHeaderTap
                )
            } else if enableMarkdown, let blocks = effectivePreparedContent?.layoutBlocks {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(blocks.indices, id: \.self) { index in
                        let block = blocks[index]
                        if let markdown = block.markdown {
                            markdownTextView(markdownContent: markdown, sampleText: String(block.source.prefix(128)),
                                             textColor: textColor, fontScale: fontScale, lineSpacing: lineSpacing)
                        } else {
                            plainTextView(
                                block.source,
                                precomputedPagination: block.pagination,
                                textColor: textColor,
                                lineSpacing: lineSpacing
                            )
                        }
                    }
                }
            } else if enableMarkdown {
                if let prepared = effectivePreparedContent {
                    markdownTextView(
                        markdownContent: prepared.markdownContent,
                        sampleText: prepared.sourceText,
                        textColor: textColor,
                        fontScale: fontScale,
                        lineSpacing: lineSpacing
                    )
                } else {
                    plainTextView(content, textColor: textColor, lineSpacing: lineSpacing)
                }
            } else {
                plainTextView(content, textColor: textColor, lineSpacing: lineSpacing)
            }
        }
        .task(id: ruleRenderRequest) {
            guard let request = ruleRenderRequest else {
                preparedRuleRequest = nil
                ruleAttributedText = nil
                return
            }
            let prepared = await ChatAppearanceTextRuleRenderer.shared.prepare(request: request)
            guard !Task.isCancelled else { return }
            preparedRuleRequest = request
            ruleAttributedText = prepared
        }
        .task(id: fallbackMarkdownRequest) {
            guard fallbackMarkdownRequest != nil else {
                asynchronouslyPreparedContent = nil
                return
            }
            let prepared = await ETMarkdownPrecomputeWorker.shared.prepare(source: content)
            guard !Task.isCancelled else { return }
            asynchronouslyPreparedContent = prepared
        }
    }

    private var fallbackMarkdownRequest: String? {
        guard enableMarkdown,
              !isStreaming,
              preparedContent?.sourceText != content else { return nil }
        return content
    }

    private var ruleRenderRequest: ChatAppearanceTextRuleRenderRequest? {
        guard !isStreaming else { return nil }
        let fontRules = FontLibrary.resolvedTextFontRules()
        let resolvedStyleColors = customTextStyleColors
            ?? ChatAppearanceTextStyleColors(defaultHex: "000000FF")
        guard !resolvedStyleColors.customRules.isEmpty || !fontRules.isEmpty else { return nil }
        return ChatAppearanceTextRuleRenderRequest(
            source: content,
            usesMarkdown: enableMarkdown,
            styleColors: resolvedStyleColors,
            fontRules: fontRules,
            fontPointSize: 15,
            fontScale: FontLibrary.customFontScale,
            fontFallbackScope: FontLibrary.fallbackScope
        )
    }

    @ViewBuilder
    private func markdownTextView(
        markdownContent: MarkdownContent,
        sampleText: String,
        textColor: Color,
        fontScale: Double,
        lineSpacing: CGFloat
    ) -> some View {
        let emphasisTextColor = resolvedStyleColor(customTextStyleColors?.emphasis, fallback: textColor)
        let strongTextColor = resolvedStyleColor(customTextStyleColors?.strong, fallback: textColor)
        let codeTextColor = resolvedStyleColor(customTextStyleColors?.code, fallback: textColor)
        Markdown(markdownContent)
            .markdownImageProvider(
                ETWatchMarkdownImageProvider { item in
                    imagePreviewItem = item
                }
            )
            .markdownInlineImageProvider(
                ETWatchMarkdownInlineImageProvider()
            )
            .etChatMarkdownBaseStyle(
                textColor: textColor,
                emphasisTextColor: emphasisTextColor,
                strongTextColor: strongTextColor,
                codeTextColor: codeTextColor,
                usesCustomCodeTextColor: customTextStyleColors?.usesAutomaticCodeSyntaxHighlighting == false,
                isOutgoing: isOutgoing,
                prefersDarkPalette: colorScheme == .dark,
                sampleText: sampleText,
                fontScale: fontScale,
                lineSpacing: lineSpacing,
                codeHighlightLimit: ChatTextPagination.maximumCharactersPerPage,
                onCodeBlockHeaderTap: onCodeBlockHeaderTap
            )
            .sheet(item: $imagePreviewItem) { item in
                ETWatchMarkdownImagePreviewSheet(item: item)
            }
    }

    @ViewBuilder
    private func plainTextView(
        _ text: String,
        precomputedPagination: ChatTextPagination? = nil,
        textColor: Color,
        lineSpacing: CGFloat
    ) -> some View {
        ETPagedTextContent(text: text, presentation: .paged, precomputedPagination: precomputedPagination) { page in
            Text(page).etFont(.body, sampleText: page)
        }
            .lineSpacing(lineSpacing)
            .foregroundStyle(textColor)
    }

    private func resolvedStyleColor(_ slot: ChatAppearanceColorSlot?, fallback: Color) -> Color {
        guard let slot, slot.isEnabled else { return fallback }
        return ChatAppearanceColorCodec.color(from: slot.hex, fallback: fallback)
    }

}

extension View {
    @ViewBuilder
    func etChatMarkdownBaseStyle(
        textColor: Color,
        emphasisTextColor: Color,
        strongTextColor: Color,
        codeTextColor: Color,
        usesCustomCodeTextColor: Bool,
        isOutgoing: Bool,
        prefersDarkPalette: Bool,
        sampleText: String,
        fontScale: Double,
        lineSpacing: CGFloat,
        codeHighlightLimit: Int = ChatTextPagination.maximumCharactersPerPage,
        onCodeBlockHeaderTap: ((String) -> Void)? = nil
    ) -> some View {
        ETMarkdownFontPreparation(sampleText: sampleText) { names in
            self.etPreparedChatMarkdownBaseStyle(
                textColor: textColor, emphasisTextColor: emphasisTextColor,
                strongTextColor: strongTextColor, codeTextColor: codeTextColor,
                usesCustomCodeTextColor: usesCustomCodeTextColor, isOutgoing: isOutgoing,
                prefersDarkPalette: prefersDarkPalette, sampleText: sampleText,
                fontScale: fontScale, lineSpacing: lineSpacing,
                codeHighlightLimit: codeHighlightLimit, onCodeBlockHeaderTap: onCodeBlockHeaderTap,
                fontNames: names
            )
        }
    }

    private func etPreparedChatMarkdownBaseStyle(
        textColor: Color, emphasisTextColor: Color, strongTextColor: Color, codeTextColor: Color,
        usesCustomCodeTextColor: Bool, isOutgoing: Bool, prefersDarkPalette: Bool,
        sampleText: String, fontScale: Double, lineSpacing: CGFloat,
        codeHighlightLimit: Int, onCodeBlockHeaderTap: ((String) -> Void)?, fontNames: ETMarkdownFontNames
    ) -> some View {
        let codeBlockBackground = isOutgoing
            ? Color.white.opacity(0.16)
            : Color.primary.opacity(0.09)
        let codeHeaderBackground = isOutgoing
            ? Color.white.opacity(0.2)
            : Color.primary.opacity(0.11)
        let codeBorderColor = isOutgoing
            ? Color.white.opacity(0.24)
            : Color.primary.opacity(0.16)
        // 标题与操作按钮沿用正文色，避免自定义气泡颜色下固定白色失去对比度。
        let codeHeaderTextColor = textColor
        let bodyFontName = fontNames.body
        let emphasisFontName = fontNames.emphasis
        let strongFontName = fontNames.strong
        let codeFontName = fontNames.code
        let bodyFontSize = CGFloat(16 * FontLibrary.normalizedFontScale(fontScale))

        return self
            .markdownSoftBreakMode(.lineBreak)
            .modifier(ETCodeBlockHighlighting(
                highlighter: ETCodeSyntaxHighlighter(
                    baseColor: codeTextColor,
                    isOutgoing: isOutgoing,
                    prefersDarkPalette: prefersDarkPalette,
                    syntaxHighlightingEnabled: !usesCustomCodeTextColor,
                    maxHighlightedLength: codeHighlightLimit
                )
            ))
            .etFont(.body, sampleText: sampleText)
            .markdownTextStyle {
                if let bodyFontName,
                   !bodyFontName.isEmpty {
                    FontFamily(.custom(bodyFontName))
                } else {
                    FontFamily(.system(.default))
                }
                FontSize(bodyFontSize)
                ForegroundColor(textColor)
            }
            .markdownTextStyle(\.emphasis) {
                if let emphasisFontName,
                   !emphasisFontName.isEmpty {
                    FontFamily(.custom(emphasisFontName))
                } else {
                    FontFamily(.system(.default))
                }
                FontStyle(.italic)
                ForegroundColor(emphasisTextColor)
            }
            .markdownTextStyle(\.strong) {
                if let strongFontName,
                   !strongFontName.isEmpty {
                    FontFamily(.custom(strongFontName))
                } else {
                    FontFamily(.system(.default))
                }
                FontWeight(.bold)
                ForegroundColor(strongTextColor)
            }
            .markdownTextStyle(\.code) {
                if let codeFontName,
                   !codeFontName.isEmpty {
                    FontFamily(.custom(codeFontName))
                } else {
                    FontFamily(.system(.monospaced))
                }
                ForegroundColor(codeTextColor)
            }
            .markdownBlockStyle(\.paragraph) { configuration in
                configuration.label
                    .fixedSize(horizontal: false, vertical: true)
                    .markdownMargin(top: .zero, bottom: .em(1))
            }
            .markdownBlockStyle(\.blockquote) { configuration in
                configuration.label
                    .padding(.leading, 10)
                    .overlay(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(isOutgoing ? Color.white.opacity(0.56) : Color.secondary.opacity(0.48))
                            .frame(width: 3)
                            .padding(.vertical, 2)
                    }
                    .markdownMargin(top: .em(0.2), bottom: .em(0.7))
            }
            .markdownBlockStyle(\.image) { configuration in
                configuration.label
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .markdownMargin(top: .em(0.3), bottom: .em(0.75))
            }
            .markdownBlockStyle(\.codeBlock) { configuration in
                ETWatchCollapsibleCodeBlockView(
                    language: configuration.language,
                    headerTextColor: codeHeaderTextColor,
                    headerBackground: codeHeaderBackground,
                    blockBackground: codeBlockBackground,
                    borderColor: codeBorderColor,
                    onHeaderTap: onCodeBlockHeaderTap.map { action in
                        {
                            let code = configuration.content.trimmingCharacters(in: .newlines)
                            guard !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                            action(code)
                        }
                    }
                ) { isCollapsed in
                    if !isCollapsed, ETCodeClipboard.supportsCopy {
                        ETCodeCopyButton(
                            content: configuration.content,
                            normalColor: codeHeaderTextColor,
                            successColor: isOutgoing ? Color.white : Color.green
                        )
                    }
                } bodyContent: {
                    ETPagedTextContent(text: configuration.content, presentation: .paged) { page in
                        ScrollView(.horizontal, showsIndicators: false) {
                            ETHighlightedCodePage(
                                content: page, language: configuration.language, color: codeTextColor,
                                isOutgoing: isOutgoing, prefersDarkPalette: prefersDarkPalette,
                                highlights: !usesCustomCodeTextColor, highlightLimit: codeHighlightLimit
                            )
                            .font(codeFontName.map { .custom($0, size: bodyFontSize * 0.88) }
                                  ?? .system(size: bodyFontSize * 0.88, design: .monospaced))
                            .fixedSize(horizontal: true, vertical: true)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                        }
                    } exportContent: {
                        ScrollView(.horizontal, showsIndicators: false) {
                            configuration.label
                                .fixedSize(horizontal: true, vertical: true)
                                .markdownTextStyle {
                                    if let codeFontName, !codeFontName.isEmpty {
                                        FontFamily(.custom(codeFontName))
                                    } else {
                                        FontFamily(.system(.monospaced))
                                    }
                                    FontSize(.em(0.88))
                                    ForegroundColor(codeTextColor)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                        }
                    }
                }
                .markdownMargin(top: .em(0.2), bottom: .em(0.7))
            }
            .markdownBlockStyle(\.table) { configuration in
                ScrollView(.horizontal) {
                    configuration.label
                        .fixedSize(horizontal: true, vertical: true)
                }
                .markdownMargin(top: .zero, bottom: .em(1))
            }
            .markdownBlockStyle(\.tableCell) { configuration in
                configuration.label
                    .markdownTextStyle {
                        if configuration.row == 0 {
                            FontWeight(.semibold)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .relativePadding(.horizontal, length: .em(0.72))
                    .relativePadding(.vertical, length: .em(0.35))
            }
            .lineSpacing(lineSpacing)
    }
}
