// ============================================================================
// ChatBubbleToolWidgetViews.swift
// ============================================================================
// ETOS LLM Studio
//
// 聊天气泡工具结果中的 Widget 渲染卡片、独立展开预览与 WKWebView 承载层。
// ============================================================================

import SwiftUI
import ETOSCore
import UIKit
import WebKit

struct ToolWidgetRendererCard: View {
    let payload: ToolWidgetPayload

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.floatingWidgetSessionID) private var sessionID
    @ObservedObject private var floatingController = ToolWidgetFloatingController.shared
    @ObservedObject private var appConfig = AppConfigStore.shared

    @State private var hasRendered = false
    @State private var inlineContent = InlineHTMLContent()
    @State private var showsInlineActions = false
    @State private var showsExpandedPreview = false
    @State private var preparedHTML: String?

    private var loadingText: String {
        if let first = payload.loadingMessages.first?.trimmingCharacters(in: .whitespacesAndNewlines),
           !first.isEmpty {
            return first
        }
        return NSLocalizedString("正在渲染 Widget…", comment: "Widget 正在渲染的加载提示")
    }

    private var isLiquidGlassEnabled: Bool {
        if #available(iOS 26.0, *) {
            return appConfig.enableLiquidGlass
        }
        return false
    }

    private var activeFloatingState: ToolWidgetFloatingController.State? {
        guard let sessionID else { return nil }
        return floatingController.states[sessionID]
    }

    private var isFloatingActiveForThisWidget: Bool {
        guard !payload.widgetID.isEmpty, let activeFloatingState else { return false }
        return activeFloatingState.widgetID == payload.widgetID
    }

    var body: some View {
        let canvasShape = RoundedRectangle(cornerRadius: 12, style: .continuous)

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles.rectangle.stack")
                    .etFont(.system(size: 11, weight: .semibold))
                    .foregroundStyle(TelegramColors.attachButtonColor)

                Text(payload.resolvedTitle)
                    .etFont(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                ToolWidgetVersionPill(versionText: payload.versionBadgeText)

                Spacer(minLength: 4)

                HStack(spacing: 2) {
                    if let sessionID, !payload.widgetID.isEmpty {
                        cardHeaderButton(
                            systemImage: isFloatingActiveForThisWidget ? "pip.fill" : "pip.enter",
                            isHighlighted: isFloatingActiveForThisWidget,
                            accessibilityLabel: isFloatingActiveForThisWidget
                                ? NSLocalizedString("widget.floating.active", value: "Focus Floating Window", comment: "当前卡片已在悬浮窗中激活，点击聚焦显示")
                                : NSLocalizedString("widget.open.floating", value: "Open in Floating Window", comment: "打开卡片小窗")
                        ) {
                            if isFloatingActiveForThisWidget, activeFloatingState?.isMinimized == true {
                                floatingController.setMinimized(false, sessionID: sessionID)
                            } else {
                                Task {
                                    await ToolWidgetFloatingController.shared.open(payload: payload, sessionID: sessionID)
                                }
                            }
                        }
                    }

                    cardHeaderButton(
                        systemImage: "arrow.up.left.and.arrow.down.right",
                        accessibilityLabel: NSLocalizedString("widget.preview.expand", value: "Expand Preview", comment: "展开卡片大尺寸交互预览")
                    ) {
                        showsExpandedPreview = true
                    }
                    .disabled(preparedHTML == nil)

                    cardHeaderButton(
                        systemImage: "ellipsis.circle",
                        accessibilityLabel: NSLocalizedString("内联内容", comment: "打开内联内容操作面板")
                    ) {
                        showsInlineActions = true
                    }
                    .disabled(preparedHTML == nil)
                }
            }

            Group {
                if let preparedHTML {
                    ToolWidgetWebView(
                        html: preparedHTML,
                        sourceCode: payload.widgetCode,
                        title: payload.versionedTitle,
                        colorScheme: colorScheme,
                        hasRendered: $hasRendered,
                        inlineContent: inlineContent
                    )
                    .overlay {
                        if !hasRendered {
                            loadingBadge
                        }
                    }
                } else {
                    ZStack {
                        Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.03)
                        loadingBadge
                    }
                }
            }
            .aspectRatio(CGFloat(payload.inlineAspectRatio.value), contentMode: .fit)
            .clipShape(canvasShape)
            .overlay(
                canvasShape.strokeBorder(
                    Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08),
                    lineWidth: 0.5
                )
            )
        }
        .task(id: payload.widgetCode) {
            let code = payload.widgetCode
            let html = await Task.detached(priority: .utility) {
                ToolWidgetHTMLDocumentFactory.document(widgetCode: code)
            }.value
            guard !Task.isCancelled else { return }
            preparedHTML = html
        }
        .sheet(isPresented: $showsInlineActions) {
            NavigationStack {
                InlineHTMLActionsView(content: inlineContent) { EmptyView() }
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(NSLocalizedString("完成", comment: "关闭内联内容操作面板")) {
                                showsInlineActions = false
                            }
                        }
                    }
            }
        }
        .sheet(isPresented: $showsExpandedPreview) {
            if let preparedHTML {
                ToolWidgetStandalonePreviewSheet(
                    payload: payload,
                    html: preparedHTML,
                    isLiquidGlassEnabled: isLiquidGlassEnabled
                ) {
                    showsExpandedPreview = false
                }
                .modifier(ToolWidgetExpandedSheetPresentationModifier())
            }
        }
    }

    private func cardHeaderButton(
        systemImage: String,
        isHighlighted: Bool = false,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .etFont(.system(size: 12, weight: .semibold))
                .foregroundStyle(isHighlighted ? TelegramColors.attachButtonColor : Color.secondary)
                .frame(width: 28, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
    }

    private var loadingBadge: some View {
        ProgressView(loadingText)
            .progressViewStyle(.circular)
            .tint(.secondary)
            .etFont(.caption)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                Capsule()
                    .fill(.ultraThinMaterial)
            )
    }
}

/// 气泡内联卡片的独立展开预览，保留所点选历史卡片自身的源码快照，不覆盖会话悬浮窗的新版本。
@MainActor
private struct ToolWidgetStandalonePreviewSheet: View {
    let payload: ToolWidgetPayload
    let html: String
    let isLiquidGlassEnabled: Bool
    let onClose: () -> Void

    @StateObject private var previewSession = ToolWidgetWebViewSession()
    @State private var contextIdentity = UUID()

    var body: some View {
        ToolWidgetExpandedPreviewContainer(
            pageContextID: "tool-widget-inline-preview-\(contextIdentity.uuidString)",
            payload: payload,
            webSession: previewSession,
            isLiquidGlassEnabled: isLiquidGlassEnabled,
            showsReturnToFloatingButton: false,
            onDismissPreview: onClose
        )
        .onAppear {
            loadSnapshot()
        }
        .onDisappear {
            previewSession.close()
        }
    }

    private func loadSnapshot() {
        previewSession.content.title = payload.versionedTitle
        previewSession.content.code = payload.widgetCode
        previewSession.content.html = html
        previewSession.reload()
    }
}

struct ToolWidgetWebView: UIViewRepresentable {
    let html: String
    let sourceCode: String
    let title: String?
    let colorScheme: ColorScheme
    @Binding var hasRendered: Bool
    var inlineContent: InlineHTMLContent? = nil
    @Environment(\.inlineHTMLMessageIdentity) private var messageIdentity

    func makeCoordinator() -> Coordinator {
        Coordinator(hasRendered: $hasRendered)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.scrollView.showsVerticalScrollIndicator = false
        webView.scrollView.showsHorizontalScrollIndicator = false
        if let inlineContent {
            context.coordinator.inlineContent = inlineContent
            InlineHTMLWebViewSupport.connect(inlineContent, to: webView)
        }
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        if let inlineContent {
            inlineContent.messageID = messageIdentity?.messageID
            inlineContent.versionIndex = messageIdentity?.versionIndex ?? 0
            inlineContent.title = title ?? NSLocalizedString("可视化 Widget", comment: "")
            inlineContent.code = sourceCode
            inlineContent.html = html
        }
        webView.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        let renderKey = html
        guard context.coordinator.lastRenderKey != renderKey else { return }
        context.coordinator.lastRenderKey = renderKey

        DispatchQueue.main.async {
            hasRendered = false
        }
        webView.loadHTMLString(html, baseURL: nil)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.navigationDelegate = nil
        webView.stopLoading()
        if let content = coordinator.inlineContent { InlineHTMLContentRegistry.shared.remove(content) }
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
        @Binding var hasRendered: Bool
        var lastRenderKey: String?
        var inlineContent: InlineHTMLContent?

        init(hasRendered: Binding<Bool>) {
            self._hasRendered = hasRendered
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            DispatchQueue.main.async {
                self.hasRendered = true
            }
        }

        func webView(
            _ webView: WKWebView,
            didFail navigation: WKNavigation!,
            withError error: Error
        ) {
            DispatchQueue.main.async {
                self.hasRendered = true
            }
        }

        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: Error
        ) {
            DispatchQueue.main.async {
                self.hasRendered = true
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor action: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = action.request.url else {
                decisionHandler(.cancel)
                return
            }
            let scheme = url.scheme?.lowercased()
            let isWebURL = scheme == "https" || scheme == "http"
            if action.navigationType == .linkActivated, isWebURL {
                UIApplication.shared.open(url, options: [:], completionHandler: nil)
                decisionHandler(.cancel)
                return
            }
            let allowed = url.absoluteString == "about:blank" || (action.targetFrame?.isMainFrame == false && isWebURL)
            decisionHandler(allowed ? .allow : .cancel)
        }
    }
}
