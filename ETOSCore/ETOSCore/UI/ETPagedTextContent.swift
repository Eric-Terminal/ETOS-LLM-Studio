import Combine
import SwiftUI

/// 长文本分页展示策略。
public enum ETTextPaginationPresentation: Sendable, Equatable {
    /// 在纵向惰性栈中连续展示所有安全切分块，不打断垂直阅读与流式生长。
    case continuous
    /// 每次只渲染一页，并在底部提供内联翻页控件。
    case paged
    /// 每次只渲染一页但不生成内联翻页控件，供外层原生工具栏控制页码。
    case pagedWithoutControls
    /// 仅渲染尾部最近指定页数的安全块，前文折叠时显示轻量提示（用于 watchOS 流式输出）。
    case streamingTail(maxVisiblePages: Int = 2)

    public static var streamingTail: Self {
        .streamingTail()
    }
}

/// 各平台保留自己的文本样式和滚动容器，共享后台分页与单页布局边界。
@MainActor
public struct ETPagedTextContent<Content: View, ExportContent: View>: View {
    private static var eagerContinuousPageLimit: Int { 16 }
    private let source: ChatTextPaginationSource
    private let presentation: ETTextPaginationPresentation
    private let precomputedPagination: ChatTextPagination?
    private let content: (ChatTextPagination.Page) -> Content
    private let exportContent: () -> ExportContent
    @Environment(\.etFontExportPreparation) private var exportPreparation
    @StateObject private var model = ChatTextPaginationModel()
    @StateObject private var exportPages = ExportPages()

    public init(
        text: String,
        presentation: ETTextPaginationPresentation = .continuous,
        precomputedPagination: ChatTextPagination? = nil,
        @ViewBuilder content: @escaping (String) -> Content,
        @ViewBuilder exportContent: @escaping () -> ExportContent
    ) {
        self.source = .plain(text)
        self.presentation = presentation
        self.precomputedPagination = precomputedPagination?.sourceText == text ? precomputedPagination : nil
        self.content = { content($0.text) }
        self.exportContent = exportContent
    }

    public init(
        attributedText: AttributedString,
        presentation: ETTextPaginationPresentation = .continuous,
        @ViewBuilder content: @escaping (AttributedString) -> Content,
        @ViewBuilder exportContent: @escaping () -> ExportContent
    ) {
        self.source = .attributed(attributedText)
        self.presentation = presentation
        self.precomputedPagination = nil
        self.content = { content($0.attributedText) }
        self.exportContent = exportContent
    }

    private var activePagination: ChatTextPagination? {
        if let precomputedPagination {
            return precomputedPagination
        }
        return model.pagination
    }

    public var body: some View {
        Group {
            if let exportPreparation {
                if source.fitsSinglePage {
                    exportContent()
                } else {
                    allExportPages(in: exportPreparation)
                }
            } else if source.fitsSinglePage {
                switch source {
                case .plain(let text):
                    content(.init(text: text, attributedText: AttributedString(text)))
                case .attributed(let value):
                    content(.init(text: String(value.characters), attributedText: value))
                }
            } else {
                preparedContent
            }
        }
    }

    private func allExportPages(in preparation: ETFontExportPreparation) -> some View {
        exportPages.source = source
        preparation.register(exportPages)
        return VStack(alignment: .leading, spacing: 0) {
            if let pages = exportPages.pagination?.pages {
                ForEach(pages.indices, id: \.self) { index in
                    content(pages[index])
                }
            }
        }
    }

    private var preparedContent: some View {
        Group {
            switch presentation {
            case .continuous:
                continuousContent
            case .paged:
                paginatedContent(showsInlineControls: true)
            case .pagedWithoutControls:
                paginatedContent(showsInlineControls: false)
            case .streamingTail(let maxVisiblePages):
                streamingTailContent(maxVisiblePages: maxVisiblePages)
            }
        }
        .task(id: source) {
            guard precomputedPagination == nil else { return }
            await model.prepare(source: source)
        }
    }

    @ViewBuilder
    private var continuousContent: some View {
        if let pages = activePagination?.pages {
            // 常规长回复使用确定性 VStack，避免在聊天列表父级 LazyVStack 行内再套同向 LazyVStack 引发高度坍缩与整表重建。
            if pages.count <= Self.eagerContinuousPageLimit {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(pages.indices, id: \.self) { index in
                        content(pages[index])
                    }
                }
            } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(pages.indices, id: \.self) { index in
                        content(pages[index])
                    }
                }
            }
        } else {
            loadingPlaceholder
        }
    }

    @ViewBuilder
    private func streamingTailContent(maxVisiblePages: Int) -> some View {
        if let pages = activePagination?.pages {
            let visibleCount = max(1, maxVisiblePages)
            let startIndex = max(0, pages.count - visibleCount)
            VStack(alignment: .leading, spacing: 0) {
                if startIndex > 0 {
                    Text(NSLocalizedString("前文已折叠以保持流畅，生成结束后可查看完整内容", comment: "Streaming tail truncation notice"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 4)
                }
                ForEach(startIndex..<pages.count, id: \.self) { index in
                    content(pages[index])
                }
            }
        } else {
            loadingPlaceholder
        }
    }

    private func paginatedContent(showsInlineControls: Bool) -> some View {
        let pages = activePagination?.pages
        let pageCount = pages?.count ?? 0
        let safeIndex = pageCount > 0 ? min(max(0, model.selectedPageIndex), pageCount - 1) : 0
        return VStack(alignment: .leading, spacing: 6) {
            if let pages, !pages.isEmpty {
                content(pages[safeIndex])
                    // 翻页后重新测量当前页并回到页首，不能沿用上一页的滚动偏移。
                    .id(safeIndex)

                if showsInlineControls, pageCount > 1 {
                    HStack(spacing: 8) {
                        Button {
                            if safeIndex > 0 {
                                model.selectPageWithLimit(safeIndex - 1, pageCount: pageCount)
                            }
                        } label: {
                            Image(systemName: "chevron.left")
                                .frame(minWidth: 28, minHeight: 24)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(safeIndex == 0)
                        .accessibilityLabel(NSLocalizedString("上一页", value: "Previous page", comment: ""))

                        Text(
                            String(
                                format: NSLocalizedString("第 %d / %d 页", value: "Page %d / %d", comment: ""),
                                safeIndex + 1,
                                pageCount
                            )
                        )
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)

                        Button {
                            if safeIndex + 1 < pageCount {
                                model.selectPageWithLimit(safeIndex + 1, pageCount: pageCount)
                            }
                        } label: {
                            Image(systemName: "chevron.right")
                                .frame(minWidth: 28, minHeight: 24)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(safeIndex + 1 == pageCount)
                        .accessibilityLabel(NSLocalizedString("下一页", value: "Next page", comment: ""))
                    }
                    .padding(.top, 2)
                }
            } else {
                loadingPlaceholder
            }
        }
    }

    private var loadingPlaceholder: some View {
        // 首帧也不能回退为全文 Text，否则系统快照仍可能触发完整排版。
        ProgressView()
            .controlSize(.small)
            .accessibilityLabel(NSLocalizedString("正在加载", value: "Loading", comment: ""))
    }
}

@MainActor
private final class ExportPages: ObservableObject, ETExportFontPreparing {
    var source: ChatTextPaginationSource?
    private var prepared: ChatTextPaginationSource?
    @Published private(set) var pagination: ChatTextPagination?
    var needsPreparation: Bool { source != prepared }

    func prepare() async throws -> Bool {
        guard let source, needsPreparation else { return false }
        let result = try await Task.detached(priority: .utility) {
            switch source {
            case .plain(let text): return try ChatTextPagination(text: text)
            case .attributed(let text): return try ChatTextPagination(attributedText: text)
            }
        }.value
        try Task.checkCancellation()
        guard self.source == source else { return false }
        prepared = source
        pagination = result
        return true
    }
}

public extension ETPagedTextContent where ExportContent == Content {
    init(
        text: String,
        presentation: ETTextPaginationPresentation = .continuous,
        precomputedPagination: ChatTextPagination? = nil,
        @ViewBuilder content: @escaping (String) -> Content
    ) {
        self.init(
            text: text,
            presentation: presentation,
            precomputedPagination: precomputedPagination,
            content: content,
            exportContent: { content(text) }
        )
    }

    init(
        attributedText: AttributedString,
        presentation: ETTextPaginationPresentation = .continuous,
        @ViewBuilder content: @escaping (AttributedString) -> Content
    ) {
        self.init(attributedText: attributedText, presentation: presentation, content: content, exportContent: { content(attributedText) })
    }
}
