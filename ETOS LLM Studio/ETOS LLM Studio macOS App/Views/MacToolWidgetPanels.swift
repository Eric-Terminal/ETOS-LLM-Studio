// ============================================================================
// MacToolWidgetPanels.swift
// ============================================================================
// ETOS LLM Studio macOS App
//
// macOS 独立浮动 Widget 面板协调器：采用原生 NSPanel + unifiedCompact 工具栏、
// 置顶图钉开关、重载与内联导出 Sheet，并同步明暗外观与只读页面向导上下文。
// ============================================================================

import AppKit
import Combine
import ETOSCore
import SwiftUI
import WebKit

@MainActor
final class MacToolWidgetPanels: NSObject, NSWindowDelegate {
    static let shared = MacToolWidgetPanels()

    private let controller = ToolWidgetFloatingController.shared
    private var managedPanels: [UUID: ManagedWidgetPanel] = [:]
    private var observation: AnyCancellable?

    func observe(_ service: ChatService?) {
        guard let service else { return }
        controller.observe(service)
        guard observation == nil else { return }
        observation = controller.$states
            .combineLatest(AppLockManager.shared.$state)
            .sink { [weak self] states, lock in
                self?.update(states: states, locked: lock == .locked)
            }
    }

    func focusPanel(sessionID: UUID) {
        guard let entry = managedPanels[sessionID] else { return }
        if entry.panel.isMiniaturized {
            entry.panel.deminiaturize(nil)
        }
        entry.panel.makeKeyAndOrderFront(nil)
    }

    private func update(states: [UUID: ToolWidgetFloatingController.State], locked: Bool) {
        for id in Array(managedPanels.keys) where states[id] == nil {
            if let entry = managedPanels.removeValue(forKey: id) {
                entry.teardown()
            }
        }

        for (id, state) in states {
            if locked {
                managedPanels[id]?.panel.orderOut(nil)
                continue
            }

            let entry: ManagedWidgetPanel
            if let existing = managedPanels[id] {
                entry = existing
                entry.update(state: state)
            } else {
                let created = ManagedWidgetPanel(
                    sessionID: id,
                    state: state,
                    windowDelegate: self,
                    cascadeIndex: managedPanels.count
                )
                managedPanels[id] = created
                entry = created
            }

            if state.isMinimized, !entry.panel.isMiniaturized {
                entry.panel.miniaturize(nil)
            } else if !state.isMinimized {
                if entry.panel.isMiniaturized {
                    entry.panel.deminiaturize(nil)
                }
                if !entry.panel.isVisible {
                    entry.panel.orderFront(nil)
                }
            }
        }
    }

    private func sessionID(from notification: Notification) -> UUID? {
        guard let window = notification.object as? NSPanel,
              let raw = window.identifier?.rawValue else { return nil }
        return UUID(uuidString: raw)
    }

    func windowWillClose(_ notification: Notification) {
        guard let id = sessionID(from: notification) else { return }
        if let entry = managedPanels.removeValue(forKey: id) {
            entry.prepareForUserClose()
        }
        controller.close(sessionID: id)
    }

    func windowDidMiniaturize(_ notification: Notification) {
        guard let id = sessionID(from: notification),
              controller.states[id]?.isMinimized == false else { return }
        controller.setMinimized(true, sessionID: id)
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        guard let id = sessionID(from: notification),
              controller.states[id]?.isMinimized == true else { return }
        controller.setMinimized(false, sessionID: id)
    }
}

// MARK: - 单会话浮动面板生命周期与原生 NSToolbar

@MainActor
private final class MacFloatingWidgetPanelModel: ObservableObject {
    let sessionID: UUID
    @Published var state: ToolWidgetFloatingController.State
    @Published var isPinned = true
    @Published var showsActions = false

    init(sessionID: UUID, state: ToolWidgetFloatingController.State) {
        self.sessionID = sessionID
        self.state = state
    }
}

@MainActor
private final class ManagedWidgetPanel: NSObject, NSToolbarDelegate {
    private enum ItemID {
        static let pin = NSToolbarItem.Identifier("etos.widget.panel.pin")
        static let reload = NSToolbarItem.Identifier("etos.widget.panel.reload")
        static let actions = NSToolbarItem.Identifier("etos.widget.panel.actions")
    }

    let sessionID: UUID
    let panel: NSPanel
    let model: MacFloatingWidgetPanelModel

    private weak var pinButton: NSButton?
    private weak var reloadButton: NSButton?
    private var loadingCancellable: AnyCancellable?

    init(
        sessionID: UUID,
        state: ToolWidgetFloatingController.State,
        windowDelegate: NSWindowDelegate,
        cascadeIndex: Int
    ) {
        self.sessionID = sessionID
        self.model = MacFloatingWidgetPanelModel(sessionID: sessionID, state: state)

        let initialSize = Self.initialContentSize(for: state.payload.inlineAspectRatio)
        let createdPanel = NSPanel(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        createdPanel.identifier = NSUserInterfaceItemIdentifier(sessionID.uuidString)
        createdPanel.isReleasedWhenClosed = false
        createdPanel.minSize = NSSize(width: 320, height: 240)
        createdPanel.level = .floating
        createdPanel.hidesOnDeactivate = false
        createdPanel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        createdPanel.toolbarStyle = .unifiedCompact
        createdPanel.titleVisibility = .visible
        createdPanel.title = state.payload.versionedTitle
        self.panel = createdPanel

        super.init()

        let toolbar = NSToolbar(identifier: NSToolbar.Identifier("ETOSToolWidgetFloatingToolbar.\(sessionID.uuidString)"))
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        createdPanel.toolbar = toolbar

        let rootView = MacFloatingWidgetPanelContentView(
            model: model,
            webSession: state.webSession
        )
        createdPanel.contentViewController = NSHostingController(rootView: rootView)
        createdPanel.setContentSize(initialSize)
        createdPanel.center()
        if cascadeIndex > 0 {
            let step = CGFloat((cascadeIndex % 5) * 24)
            let frame = createdPanel.frame
            createdPanel.setFrameOrigin(NSPoint(x: frame.origin.x + step, y: frame.origin.y - step))
        }
        createdPanel.delegate = windowDelegate

        bindWebSession(state.webSession)
    }

    func update(state: ToolWidgetFloatingController.State) {
        let previousSession = model.state.webSession
        model.state = state
        panel.title = state.payload.versionedTitle

        if previousSession !== state.webSession {
            panel.contentViewController = NSHostingController(
                rootView: MacFloatingWidgetPanelContentView(
                    model: model,
                    webSession: state.webSession
                )
            )
            bindWebSession(state.webSession)
        }
        syncToolbarState()
    }

    func prepareForUserClose() {
        loadingCancellable?.cancel()
        loadingCancellable = nil
        panel.delegate = nil
        panel.contentViewController = nil
    }

    func teardown() {
        prepareForUserClose()
        panel.close()
    }

    private func bindWebSession(_ webSession: ToolWidgetWebViewSession) {
        loadingCancellable?.cancel()
        loadingCancellable = webSession.$isLoading
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncToolbarState()
            }
        syncToolbarState()
    }

    private func syncToolbarState() {
        if let pinButton {
            let symbolName = model.isPinned ? "pin.fill" : "pin"
            let label = model.isPinned
                ? NSLocalizedString("widget.window.unpin", value: "Unpin from Top", comment: "取消浮动窗口置顶")
                : NSLocalizedString("窗口置顶", value: "Keep on Top", comment: "将独立卡片窗口保持在最前")
            pinButton.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: label)
            pinButton.contentTintColor = model.isPinned ? .controlAccentColor : nil
            pinButton.toolTip = label
            pinButton.setAccessibilityLabel(label)
        }
        if let reloadButton {
            reloadButton.isEnabled = !model.state.webSession.isLoading
        }
    }

    @objc private func togglePinAction() {
        model.isPinned.toggle()
        panel.level = model.isPinned ? .floating : .normal
        syncToolbarState()
    }

    @objc private func reloadWidgetAction() {
        model.state.webSession.reload()
    }

    @objc private func showActionsSheetAction() {
        model.showsActions = true
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, ItemID.pin, ItemID.reload, ItemID.actions]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, ItemID.pin, ItemID.reload, ItemID.actions]
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        switch itemIdentifier {
        case ItemID.pin:
            let stableLabel = NSLocalizedString("窗口置顶", value: "Keep on Top", comment: "独立卡片窗口置顶按钮")
            let stateLabel = model.isPinned
                ? NSLocalizedString("widget.window.unpin", value: "Unpin from Top", comment: "取消浮动窗口置顶")
                : stableLabel
            let button = makeToolbarButton(
                symbolName: model.isPinned ? "pin.fill" : "pin",
                accessibilityDescription: stateLabel,
                action: #selector(togglePinAction)
            )
            button.contentTintColor = model.isPinned ? .controlAccentColor : nil
            button.toolTip = stateLabel
            pinButton = button

            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = stableLabel
            item.paletteLabel = stableLabel
            item.view = button
            return item

        case ItemID.reload:
            let label = NSLocalizedString("widget.action.reload", value: "Reload Widget", comment: "重新加载网页卡片")
            let button = makeToolbarButton(
                symbolName: "arrow.clockwise",
                accessibilityDescription: label,
                action: #selector(reloadWidgetAction)
            )
            button.toolTip = label
            button.isEnabled = !model.state.webSession.isLoading
            reloadButton = button

            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = label
            item.paletteLabel = label
            item.view = button
            return item

        case ItemID.actions:
            let label = NSLocalizedString("内联内容", comment: "打开内联内容导出与源码操作")
            let button = makeToolbarButton(
                symbolName: "ellipsis.circle",
                accessibilityDescription: label,
                action: #selector(showActionsSheetAction)
            )
            button.toolTip = label

            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = label
            item.paletteLabel = label
            item.view = button
            return item

        default:
            return nil
        }
    }

    private func makeToolbarButton(
        symbolName: String,
        accessibilityDescription: String,
        action: Selector
    ) -> NSButton {
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: accessibilityDescription) ?? NSImage()
        let button = NSButton(image: image, target: self, action: action)
        button.bezelStyle = .toolbar
        button.setButtonType(.momentaryPushIn)
        button.imagePosition = .imageOnly
        button.setAccessibilityLabel(accessibilityDescription)
        return button
    }

    private static func initialContentSize(for aspectRatio: ToolWidgetAspectRatio) -> NSSize {
        let width: CGFloat = 480
        let safeRatio = max(0.35, min(3.2, CGFloat(aspectRatio.value)))
        let height = min(max(round(width / safeRatio), 280), 620)
        return NSSize(width: width, height: height)
    }
}

// MARK: - 浮动面板托管 SwiftUI 内容与向导声明

@MainActor
private struct MacFloatingWidgetPanelContentView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var model: MacFloatingWidgetPanelModel
    @ObservedObject var webSession: ToolWidgetWebViewSession

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color(nsColor: .windowBackgroundColor)

            MacFloatingWidgetWebCanvas(
                session: webSession,
                isDark: colorScheme == .dark
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if webSession.isLoading {
                ProgressView()
                    .controlSize(.small)
                    .padding(8)
                    .background(.regularMaterial, in: Capsule())
                    .padding(10)
                    .allowsHitTesting(false)
            }
        }
        .frame(minWidth: 320, minHeight: 200)
        .guideSettingsPageContext(
            id: GuidePageID(rawValue: "mac-tool-widget-panel-\(model.sessionID.uuidString)"),
            title: model.state.payload.resolvedTitle,
            documents: [
                GuideDocumentReference(
                    id: "inline-html-actions",
                    title: NSLocalizedString("内联内容", comment: "内联内容向导文档标题")
                )
            ],
            settings: [
                .readOnly(
                    "title",
                    label: NSLocalizedString("widget.meta.title", value: "Title", comment: "卡片标题只读字段"),
                    value: { .string(model.state.payload.resolvedTitle) }
                ),
                .readOnly(
                    "version",
                    label: NSLocalizedString("widget.meta.version", value: "Version", comment: "卡片版本只读字段"),
                    value: { .int(model.state.payload.version) }
                ),
                .readOnly(
                    "aspect_ratio",
                    label: NSLocalizedString("widget.meta.aspect_ratio", value: "Aspect Ratio", comment: "卡片画幅比例只读字段"),
                    value: { .string(model.state.payload.inlineAspectRatio.rawValue) }
                ),
                .readOnly(
                    "keep_on_top",
                    label: NSLocalizedString("窗口置顶", value: "Keep on Top", comment: "窗口置顶状态只读字段"),
                    value: { .bool(model.isPinned) }
                ),
                .readOnly(
                    "loading",
                    label: NSLocalizedString("widget.meta.loading", value: "Loading", comment: "卡片加载状态只读字段"),
                    value: { .bool(webSession.isLoading) }
                )
            ]
        )
        .sheet(isPresented: $model.showsActions) {
            NavigationStack {
                InlineHTMLActionsView(
                    content: webSession.content,
                    onCopy: { text in
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    },
                    onExport: { try await MacInlineHTMLExport.save($0, $1) }
                ) { EmptyView() }
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(NSLocalizedString("完成", comment: "关闭内联内容操作面板")) {
                            model.showsActions = false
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
private struct MacFloatingWidgetWebCanvas: NSViewRepresentable {
    let session: ToolWidgetWebViewSession
    let isDark: Bool

    func makeNSView(context: Context) -> MacWidgetHostContainerView {
        let container = MacWidgetHostContainerView()
        container.wantsLayer = true
        return container
    }

    func updateNSView(_ container: MacWidgetHostContainerView, context: Context) {
        session.applyColorScheme(isDark: isDark)
        session.setInteractiveScrolling(true)

        let webView = session.webView
        container.hostedWebView = webView
        if webView.superview !== container {
            webView.removeFromSuperview()
            for child in container.subviews {
                child.removeFromSuperview()
            }
            webView.frame = container.bounds
            webView.autoresizingMask = [.width, .height]
            container.addSubview(webView)
        } else if webView.frame != container.bounds, !container.bounds.isEmpty {
            webView.frame = container.bounds
        }
    }

    static func dismantleNSView(_ container: MacWidgetHostContainerView, coordinator: ()) {
        if let webView = container.hostedWebView, webView.superview === container {
            webView.removeFromSuperview()
        }
        container.hostedWebView = nil
    }
}

@MainActor
private final class MacWidgetHostContainerView: NSView {
    weak var hostedWebView: WKWebView?

    override func layout() {
        super.layout()
        if let hostedWebView, hostedWebView.superview === self, hostedWebView.frame != bounds {
            hostedWebView.frame = bounds
        }
    }
}
