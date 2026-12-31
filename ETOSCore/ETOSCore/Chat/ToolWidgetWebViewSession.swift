#if os(iOS) || os(macOS)
import Combine
import WebKit
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// 浮层和展开面板只借用网页。销毁宿主容器时，网页的委托与 JS 运行态仍属于会话。
@MainActor
public final class ToolWidgetWebViewSession: NSObject, ObservableObject, WKNavigationDelegate {
    private static let scrollBridgeScriptSource = """
    (function() {
      if (document.getElementById('et-widget-scroll-bridge')) return;
      var style = document.createElement('style');
      style.id = 'et-widget-scroll-bridge';
      style.textContent = 'html[data-et-scrollable="true"] #et-widget-root { overflow-x: hidden !important; overflow-y: auto !important; -webkit-overflow-scrolling: touch; }';
      (document.head || document.documentElement)?.appendChild(style);
    })();
    """

    public let webView: WKWebView
    public let content = InlineHTMLContent()
    @Published public private(set) var isLoading = false

    private var widgetID: String?
    private var version: Int?
    private var prefersDarkColorScheme: Bool?
    #if os(iOS)
    private var isInteractiveScrollingEnabled = false
    #else
    private var isInteractiveScrollingEnabled = true
    #endif
    private var comparison: Task<Void, Never>?
    private var isClosed = false
    private var currentNavigation: WKNavigation?
    private var isMediaSuspendedForReplacement = false

    public override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        let scrollScript = WKUserScript(
            source: Self.scrollBridgeScriptSource,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        )
        configuration.userContentController.addUserScript(scrollScript)
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        #if os(iOS)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        applyScrollConfiguration(false)
        #else
        if webView.responds(to: NSSelectorFromString("setDrawsBackground:")) {
            webView.setValue(false, forKey: "drawsBackground")
        }
        #endif
        content.readText = { [weak webView] in
            guard let webView, !webView.isLoading else { throw InlineHTMLExportError.notReady }
            return try await webView.evaluateJavaScript("document.body?.innerText ?? ''") as? String ?? ""
        }
        content.capturePNG = { [weak webView] in
            guard let webView, !webView.isLoading else { throw InlineHTMLExportError.notReady }
            #if os(iOS)
            let scale = webView.window?.screen.scale ?? 2
            #else
            let scale = webView.window?.backingScaleFactor ?? 2
            #endif
            try InlineHTMLExportSupport.validateSnapshotSize(webView.bounds.size, scale: scale)
            let image = try await webView.takeSnapshot(configuration: nil)
            #if os(iOS)
            let bitmap = image.cgImage
            #else
            let bitmap = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
            #endif
            guard let bitmap else { throw InlineHTMLExportError.imageFailed }
            return try await Task.detached { try InlineHTMLExportSupport.pngData(image: bitmap) }.value
        }
        InlineHTMLContentRegistry.shared.register(content)
    }

    /// 同步网页明暗外观，使 CSS `prefers-color-scheme` 与应用当前主题保持一致。
    public func applyColorScheme(isDark: Bool) {
        guard prefersDarkColorScheme != isDark else { return }
        prefersDarkColorScheme = isDark
        #if os(iOS)
        webView.overrideUserInterfaceStyle = isDark ? .dark : .light
        #else
        webView.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        #endif
    }

    /// 切换迷你预览（由外层标题栏承载拖拽手势、画布禁滚）与大面板（画布自由滚动）的滚动策略。
    public func setInteractiveScrolling(_ enabled: Bool) {
        guard isInteractiveScrollingEnabled != enabled else { return }
        isInteractiveScrollingEnabled = enabled
        #if os(iOS)
        applyScrollConfiguration(enabled)
        #endif
        syncScrollableAttribute()
    }

    /// 重新加载当前缓存的完整 HTML 文档。
    public func reload() {
        guard !isClosed, !content.html.isEmpty else { return }
        navigate(to: content.html)
    }

    func update(payload: ToolWidgetPayload, html: String) {
        guard !isClosed else { return }
        comparison?.cancel()
        if let prefersDarkColorScheme {
            #if os(iOS)
            webView.overrideUserInterfaceStyle = prefersDarkColorScheme ? .dark : .light
            #else
            webView.appearance = NSAppearance(named: prefersDarkColorScheme ? .darkAqua : .aqua)
            #endif
        }
        if widgetID == payload.widgetID, version == payload.version {
            // 分支可以有相同版本号甚至相同标题；源码比较离开主线程，避免小窗切换时卡住输入。
            let loaded = content.html
            comparison = Task { [weak self] in
                let matches = await Task.detached(priority: .utility) { loaded.utf8.elementsEqual(html.utf8) }.value
                guard !Task.isCancelled, !matches else { return }
                self?.load(payload: payload, html: html)
            }
            content.title = payload.versionedTitle
            return
        }
        load(payload: payload, html: html)
    }

    private func load(payload: ToolWidgetPayload, html: String) {
        widgetID = payload.widgetID
        version = payload.version
        content.title = payload.versionedTitle
        content.code = payload.widgetCode
        content.html = html
        navigate(to: html)
    }

    private func navigate(to html: String) {
        if currentNavigation != nil {
            if !isMediaSuspendedForReplacement {
                isMediaSuspendedForReplacement = true
                webView.setAllMediaPlaybackSuspended(true, completionHandler: nil)
            }
            webView.stopInlineHTMLMedia()
        }
        isLoading = true
        currentNavigation = webView.loadHTMLString(html, baseURL: nil)
    }

    #if os(iOS)
    private func applyScrollConfiguration(_ enabled: Bool) {
        webView.scrollView.isScrollEnabled = enabled
        webView.scrollView.bounces = enabled
        webView.scrollView.showsVerticalScrollIndicator = enabled
        webView.scrollView.showsHorizontalScrollIndicator = false
        // 悬浮小窗态禁用网页自身捏合缩放，把双指手势让给外层小窗尺寸收放。
        webView.scrollView.pinchGestureRecognizer?.isEnabled = enabled
    }
    #endif

    private func syncScrollableAttribute() {
        let flag = isInteractiveScrollingEnabled ? "true" : "false"
        webView.evaluateJavaScript(
            "document.documentElement?.setAttribute('data-et-scrollable', '\(flag)');",
            completionHandler: nil
        )
    }

    public func close() {
        guard !isClosed else { return }
        isClosed = true
        comparison?.cancel()
        currentNavigation = nil
        isLoading = false
        webView.unloadInlineHTML()
        webView.removeFromSuperview()
        InlineHTMLContentRegistry.shared.remove(content)
    }

    public func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard !isClosed, navigation === currentNavigation else { return }
        isLoading = true
    }

    public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        // 新文档提交后旧脚本已失效，只有最新的导航可以恢复播放。
        guard !isClosed, navigation === currentNavigation, isMediaSuspendedForReplacement else { return }
        isMediaSuspendedForReplacement = false
        webView.setAllMediaPlaybackSuspended(false, completionHandler: nil)
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !isClosed, navigation === currentNavigation else { return }
        isLoading = false
        syncScrollableAttribute()
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard !isClosed, navigation === currentNavigation else { return }
        isLoading = false
    }

    public func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        guard !isClosed, navigation === currentNavigation else { return }
        isLoading = false
    }

    public func webView(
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
            #if os(iOS)
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
            #else
            NSWorkspace.shared.open(url)
            #endif
            decisionHandler(.cancel)
            return
        }
        let subframe = action.targetFrame?.isMainFrame == false
        let allowed = url.absoluteString == "about:blank" || (subframe && isWebURL)
        decisionHandler(allowed ? .allow : .cancel)
    }
}
#endif
