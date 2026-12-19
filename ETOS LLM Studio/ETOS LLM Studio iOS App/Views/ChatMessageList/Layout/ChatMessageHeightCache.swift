import Foundation
import ETOSCore

nonisolated struct ChatMessageHeightCache: Sendable {
    enum Source: Int, Sendable { case estimated, precomputed, measured }

    struct Key: Hashable, Sendable {
        let revision: ChatItemRevision
        let widthBucket: Int

        init(_ revision: ChatItemRevision, width: CGFloat, scale: CGFloat) {
            self.revision = revision
            widthBucket = Int((width * max(1, scale)).rounded())
        }
    }

    struct Entry: Sendable {
        let height: CGFloat
        let source: Source
    }

    // 每个项目只保留一个当前版本。流式追加不会把每一帧都留在缓存中。
    private var entries: [ChatListItem.ID: (key: Key, value: Entry)] = [:]

    subscript(key: Key) -> Entry? {
        guard let pair = entries[key.revision.itemID], pair.key == key else { return nil }
        return pair.value
    }

    @discardableResult
    mutating func store(_ height: CGFloat, for key: Key, source: Source) -> Bool {
        guard height.isFinite, height > 0 else { return false }
        if let old = self[key], old.source.rawValue > source.rawValue { return false }
        entries[key.revision.itemID] = (key, Entry(height: height, source: source))
        return true
    }

    mutating func removeAll() { entries.removeAll(keepingCapacity: true) }
}

/// 缓存存放净内容高度，首尾留白单独累加。分片由末块变为中块无需重测文字。
nonisolated struct ChatItemGeometry: Sendable {
    let x: CGFloat
    let width: CGFloat
    let horizontalInset: CGFloat
    let top: CGFloat
    let bottom: CGFloat
    let avatarX: CGFloat?
    let layoutContentWidth: CGFloat
    var contentWidth: CGFloat { max(1, width - horizontalInset * 2) }
    var verticalPadding: CGFloat { top + bottom }

    init(
        item: ChatListItem,
        snapshot: ChatPresentationSnapshot,
        detailWidth: CGFloat,
        measuredBubbleWidth: CGFloat? = nil
    ) {
        let env = snapshot.environment
        let base = max(1, detailWidth - 16)
        let row = item.messageID.flatMap { snapshot.rows[$0] }
        let bare = row?.fill == ChatBubbleFill.none
        let vertical: CGFloat = bare ? 4 : 8
        top = item.segment?.startsGroup == true ? vertical : 0
        bottom = item.segment?.endsGroup == true ? vertical : 0
        horizontalInset = item.segment == nil ? 0 : bare ? 2 : 12
        let isLink: Bool
        if case .outgoingContinuationLink = item.kind { isLink = true } else { isLink = false }
        guard let row, !isLink else {
            let margin: CGFloat
            if case .continuationSummary = item.kind { margin = 12 } else { margin = 0 }
            let resolvedWidth = max(1, base - 2 * margin)
            x = 8 + margin
            width = resolvedWidth
            layoutContentWidth = max(1, resolvedWidth - horizontalInset * 2)
            avatarX = nil
            return
        }

        // detailWidth 已由 ChatAdaptiveLayout 扣除侧栏，外层左右各 8 点只扣一次。
        // 充分释放单行可用屏宽，保证单行先撑满再自然折行，同时为用户气泡保留轻量左侧角色区分余量。
        let edge = row.avatarVisible ? CGFloat(env.avatars.edgeInset) : 8
        let slot = row.avatarVisible ? CGFloat(env.avatars.sideWidth(avatarDiameter: Double(env.avatarDiameter))) : 0
        let available = max(1, base - slot)
        let ratio: CGFloat = bare ? 0.96 : row.outgoing ? 0.95 : 0.98
        let oppositeMargin: CGFloat = bare ? 0 : (row.outgoing ? 12 : 4)
        let limit = max(1, min(available * ratio, available - edge * 2 - oppositeMargin))
        if item.segment != nil && !row.forcesWidth {
            let effectiveLimit = row.explicitWidth ? min(limit, max(1, row.preferredWidth)) : limit
            let targetWidth = measuredBubbleWidth ?? row.preferredWidth
            let resolvedWidth = min(effectiveLimit, max(36, targetWidth))
            width = row.explicitWidth ? effectiveLimit : resolvedWidth
            layoutContentWidth = max(1, effectiveLimit - horizontalInset * 2)
        } else if case .mediaAttachments = item.kind, item.segment == nil {
            let resolvedWidth = min(limit, base * 0.65)
            width = resolvedWidth
            layoutContentWidth = max(1, resolvedWidth - horizontalInset * 2)
        } else {
            width = limit
            layoutContentWidth = max(1, limit - horizontalInset * 2)
        }
        if row.outgoing {
            x = detailWidth - 8 - edge - slot - width
        } else if bare && !row.avatarVisible {
            x = (detailWidth - width) / 2
        } else {
            x = 8 + edge + slot
        }
        if row.header.showsSideAvatar,
           let first = snapshot.itemIndicesByMessageID[row.message.id]?.lowerBound, snapshot.items[first].id == item.id {
            avatarX = row.outgoing ? detailWidth - 8 - edge - env.avatarDiameter : 8 + edge
        } else {
            avatarX = nil
        }
    }
}

nonisolated enum ChatMessageHeightEstimator {
    static func estimate(_ kind: ChatListItem.Kind, width: CGFloat, environment: ChatListEnvironment) -> CGFloat {
        let line = max(1, environment.lineHeight)
        let columns = max(1, width / max(1, environment.characterWidth))
        func text(_ value: ChatTextFragment) -> CGFloat {
            let units = CGFloat(value.utf8Count) * 0.8
            let lines = max(CGFloat(value.lineCount), ceil(units / columns))
            switch value.syntax {
            case .heading: return lines * line * 1.25
            case .table: return CGFloat(value.lineCount) * (line + 10)
            case .code: return CGFloat(value.lineCount) * line + (value.part == 0 ? 36 : 0)
            case .mermaid: return min(360, max(96, width * 0.65))
            default: return lines * line
            }
        }
        func reasoning(_ value: ChatReasoningPart) -> CGFloat {
            let height = value.fragment.map(text) ?? 0
            let header: CGFloat = (value.fragment?.part ?? 0) == 0 && (value.fragment?.blockIndex ?? 0) == 0 ? 28 : 0
            return header + (value.disclosure == .preview ? min(value.previewHeight, height) : height)
        }
        func tool(_ value: ChatToolPresentation) -> CGFloat {
            if value.approvalID != nil { return 118 }
            return value.expanded ? 128 : 38
        }

        switch kind {
        case .topSpacer, .bottomSpacer: return 8
        case .historyBanner: return 48
        case .continuationSourceLink, .outgoingContinuationLink: return 44
        case .continuationSummary(let summary, let mode):
            if mode == .collapsed { return 56 }
            let height = max(line, ceil(CGFloat(summary.utf8.count) * 0.8 / columns) * line)
            return 56 + (mode == .preview ? min(environment.previewHeight, height) : height)
        case .messageHeader(let header):
            let name: CGFloat = header.showsAboveAvatar || header.showsSpeaker ? environment.avatarDiameter : 0
            return name + (header.sourceSessionID == nil ? 0 : 22)
        case .userMessage(let fragment, _, let full): return text(fragment) + (full ? 26 : 0)
        case .markdownBlock(let value): return text(value)
        case .codeBlock(let value): return value.isCollapsed ? 36 : text(value)
        case .mergedProcessHeader(let header):
            let preview: CGFloat = header.disclosure == .preview ? header.previewHeight : 0
            return 30 + preview + (header.pendingCall == nil ? 0 : 118)
        case .mergedProcessStep(_, _, let content):
            switch content {
            case .reasoning(let part): return reasoning(part)
            case .tool(let value): return tool(value)
            }
        case .inlineReasoning(let part): return reasoning(part)
        case .toolCallItem(let value): return tool(value)
        case .specialContentBlock(let content):
            switch content {
            case .mermaid(let value): return text(value)
            case .roleplayHTML: return 180
            case .widget(let widget): return 42 + width / CGFloat(widget.inlineAspectRatio.value)
            }
        case .mediaAttachments(let value):
            if value.audio != nil { return 48 }
            let files = CGFloat(value.files.count) * 56
            if value.images.isEmpty { return files }
            if value.images.count == 1 { return files + 180 }
            let columns = max(1, Int((width + 4) / 104))
            return files + CGFloat((value.images.count + columns - 1) / columns) * 104 - 4
        case .status: return line
        case .messageActionBar(let value): return 24 + 14 * CGFloat(value.fontScale)
        }
    }
}
