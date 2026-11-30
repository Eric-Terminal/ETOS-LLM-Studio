// ============================================================================
// MacToolWidgetView.swift
// ============================================================================
// ETOS LLM Studio macOS App
//
// macOS 聊天消息流内的 Widget 内联渲染卡片与本地文件导出桥接。
// ============================================================================

import AppKit
import ETOSCore
import SwiftUI
import UniformTypeIdentifiers
import WebKit

@MainActor
struct MacToolWidgetView: View {
    let widget: CompletedToolWidget
    let messageID: UUID
    var sessionID: UUID? = nil

    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var floatingController = ToolWidgetFloatingController.shared

    @State private var content = InlineHTMLContent()
    @State private var isReady = false
    @State private var error: String?
    @State private var showsActions = false
    @State private var reloadToken = UUID()

    private var isFloatingActiveForThisWidget: Bool {
        guard let sessionID, !widget.payload.widgetID.isEmpty,
              let state = floatingController.states[sessionID] else {
            return false
        }
        return state.widgetID == widget.payload.widgetID
    }

    private var loadingText: String {
        if let first = widget.payload.loadingMessages.first?.trimmingCharacters(in: .whitespacesAndNewlines),
           !first.isEmpty {
            return first
        }
        return NSLocalizedString("正在渲染 Widget…", comment: "桌面端内联卡片渲染中提示")
    }

    var body: some View {
        let canvasShape = RoundedRectangle(cornerRadius: 10, style: .continuous)

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles.rectangle.stack")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.accentColor)

                Text(widget.payload.resolvedTitle)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(widget.payload.versionBadgeText)
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(
                        Capsule()
                            .fill(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.07))
                    )

                Spacer(minLength: 8)

                HStack(spacing: 4) {
                    if let sessionID {
                        let floatingHelp = isFloatingActiveForThisWidget
                            ? NSLocalizedString("widget.floating.active", value: "Focus Floating Window", comment: "当前卡片已在浮动窗口打开，点击前置显示")
                            : NSLocalizedString("widget.open.floating", value: "Open in Floating Window", comment: "在独立浮动窗口中打开卡片")

                        Button {
                            Task {
                                await ToolWidgetFloatingController.shared.open(payload: widget.payload, sessionID: sessionID)
                                MacToolWidgetPanels.shared.focusPanel(sessionID: sessionID)
                            }
                        } label: {
                            Image(systemName: isFloatingActiveForThisWidget ? "macwindow.badge.plus" : "macwindow.on.rectangle")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(isFloatingActiveForThisWidget ? Color.accentColor : Color.secondary)
                                .frame(width: 24, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .help(floatingHelp)
                        .accessibilityLabel(floatingHelp)
                    }

                    let reloadHelp = NSLocalizedString("widget.action.reload", value: "Reload Widget", comment: "重新加载网页卡片")
                    Button {
                        reloadToken = UUID()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .help(reloadHelp)
                    .accessibilityLabel(reloadHelp)

                    let actionsHelp = NSLocalizedString("内联内容", comment: "打开内联内容导出与源码菜单")
                    Button {
                        showsActions = true
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .help(actionsHelp)
                    .accessibilityLabel(actionsHelp)
                }
            }

            MacWidgetWebView(
                widget: widget,
                messageID: messageID,
                reloadToken: reloadToken,
                content: content,
                isReady: $isReady,
                error: $error
            )
            .aspectRatio(CGFloat(widget.payload.inlineAspectRatio.value), contentMode: .fit)
            .frame(maxHeight: 600)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))
            .overlay {
                if !isReady && error == nil {
                    ProgressView(loadingText)
                        .controlSize(.small)
                        .font(.caption)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.regularMaterial, in: Capsule())
                }
            }
            .clipShape(canvasShape)
            .overlay(
                canvasShape.strokeBorder(
                    Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.10),
                    lineWidth: 0.5
                )
            )

            if let error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
        .sheet(isPresented: $showsActions) {
            NavigationStack {
                InlineHTMLActionsView(
                    content: content,
                    onCopy: { text in
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    },
                    onExport: { try await MacInlineHTMLExport.save($0, $1) }
                ) { EmptyView() }
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(NSLocalizedString("完成", comment: "关闭内联内容操作面板")) {
                            showsActions = false
                        }
                    }
                }
            }
            .modifier(MacGuideInspector())
            .frame(minWidth: 520, minHeight: 420)
        }
    }
}

@MainActor
private struct MacWidgetWebView: NSViewRepresentable {
    let widget: CompletedToolWidget
    let messageID: UUID
    let reloadToken: UUID
    let content: InlineHTMLContent
    @Binding var isReady: Bool
    @Binding var error: String?
    @Environment(\.colorScheme) private var colorScheme

    func makeCoordinator() -> Coordinator {
        Coordinator(isReady: $isReady, error: $error, content: content)
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        if webView.responds(to: NSSelectorFromString("setDrawsBackground:")) {
            webView.setValue(false, forKey: "drawsBackground")
        }
        // 不安装 native message handler；Widget 脚本没有直接执行 App 工具的能力。
        MacInlineHTMLWebViewSupport.connect(content, to: webView)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        webView.appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        content.messageID = messageID
        content.title = widget.payload.versionedTitle
        content.code = widget.payload.widgetCode
        content.html = widget.html
        let key = RenderKey(widgetID: widget.id, reloadToken: reloadToken)
        guard context.coordinator.renderKey != key else { return }
        context.coordinator.renderKey = key
        webView.loadHTMLString(widget.html, baseURL: nil)
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.navigationDelegate = nil
        webView.stopLoading()
        InlineHTMLContentRegistry.shared.remove(coordinator.content)
    }

    private struct RenderKey: Equatable {
        let widgetID: UUID
        let reloadToken: UUID
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
        @Binding var isReady: Bool
        @Binding var error: String?
        let content: InlineHTMLContent
        var renderKey: RenderKey?

        init(isReady: Binding<Bool>, error: Binding<String?>, content: InlineHTMLContent) {
            _isReady = isReady
            _error = error
            self.content = content
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            isReady = false
            error = nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isReady = true
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            self.error = error.localizedDescription
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            self.error = error.localizedDescription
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
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            // 内联画布只保留自身文档；外部网页仅允许子框架加载，不能用自定义协议启动应用。
            let allowed = url.absoluteString == "about:blank" || (action.targetFrame?.isMainFrame == false && isWebURL)
            decisionHandler(allowed ? .allow : .cancel)
        }
    }
}

@MainActor
enum MacInlineHTMLExport {
    static func save(_ data: Data, _ fileExtension: String) async throws -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [fileExtension == "png" ? .png : .html]
        panel.nameFieldStringValue = "ETOS-Widget.\(fileExtension)"
        let response: NSApplication.ModalResponse = await withCheckedContinuation { continuation in
            panel.begin { continuation.resume(returning: $0) }
        }
        guard response == .OK, let url = panel.url else { return nil }
        return try await Task.detached(priority: .userInitiated) {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            try data.write(to: url, options: .atomic)
            return url
        }.value
    }
}
