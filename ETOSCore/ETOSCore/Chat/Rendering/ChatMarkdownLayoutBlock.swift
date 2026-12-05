import Foundation

/// 保留可以独立排版的 Markdown 块；超预算段落交给分页器，代码块沿用带复制按钮的专用视图。
public struct ChatMarkdownLayoutBlock<Rendered: Equatable>: Equatable {
    public let source: String
    public let markdown: Rendered?
    public let pagination: ChatTextPagination?

    public init(source: String, markdown: Rendered?, pagination: ChatTextPagination? = nil) {
        self.source = source
        self.markdown = markdown
        self.pagination = pagination
    }

    public static func prepare(_ source: String, render: (String) -> Rendered) -> [Self]? {
        guard ChatTextPagination.requiresPaging(source) else { return nil }
        let split = ETStreamingMarkdownASTParser.split(source)
        let blocks = split.committedBlocks + [split.activeBlock].compactMap { $0 }
        // 气泡本身是一行。父列表测量行高时也不能让成百上千个短块同时参与布局。
        if blocks.count > ChatTextPagination.maximumLineBreaksPerPage {
            return [Self(source: source, markdown: nil, pagination: try? ChatTextPagination(text: source))]
        }
        return blocks.map { block in
            let useMarkdown: Bool
            switch block.kind {
            case .fencedCode: useMarkdown = true
            default: useMarkdown = !ChatTextPagination.requiresPaging(block.source)
            }
            if useMarkdown {
                return Self(source: block.source, markdown: render(block.source), pagination: nil)
            }
            return Self(source: block.source, markdown: nil, pagination: try? ChatTextPagination(text: block.source))
        }
    }
}
