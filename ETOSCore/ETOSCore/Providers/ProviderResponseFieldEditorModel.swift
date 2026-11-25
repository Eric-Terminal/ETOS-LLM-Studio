import Combine
import Foundation
import SwiftUI

extension ProviderResponseFieldKind {
    var title: String {
        NSLocalizedString("responseFields.slot.\(rawValue)", value: englishTitle, comment: "")
    }

    private var englishTitle: String {
        switch self {
        case .content: "Reply text"
        case .reasoningContent: "Reasoning text"
        case .promptTokens: "Input tokens"
        case .uncachedInputTokens: "Uncached input tokens"
        case .completionTokens: "Output tokens"
        case .thinkingTokens: "Reasoning tokens"
        case .totalTokens: "Total tokens"
        case .cacheReadTokens: "Cache read tokens"
        case .cacheWriteTokens: "Cache write tokens"
        case .cacheWriteFiveMinuteTokens: "5-minute cache write tokens"
        case .cacheWriteOneHourTokens: "1-hour cache write tokens"
        case .finishReason: "Finish reason"
        case .errorMessage: "Error message"
        }
    }

    var symbolName: String {
        switch self {
        case .content: "text.bubble"
        case .reasoningContent: "brain"
        case .promptTokens: "arrow.up.circle"
        case .uncachedInputTokens: "arrow.up.right.circle"
        case .completionTokens: "arrow.down.circle"
        case .thinkingTokens: "sparkles"
        case .totalTokens: "number.circle"
        case .cacheReadTokens: "bolt.circle"
        case .cacheWriteTokens: "tray.and.arrow.down"
        case .cacheWriteFiveMinuteTokens: "clock"
        case .cacheWriteOneHourTokens: "hourglass"
        case .finishReason: "flag"
        // 使用橙色对话气泡区分槽位语义，避免与表单校验错误的红色感叹号混淆。
        case .errorMessage: "exclamationmark.bubble"
        }
    }

    var tintColor: Color {
        switch self {
        case .content, .completionTokens: .blue
        case .reasoningContent, .thinkingTokens: .purple
        case .promptTokens, .finishReason: .teal
        case .uncachedInputTokens: .cyan
        case .totalTokens: .indigo
        case .cacheReadTokens: .green
        case .cacheWriteTokens, .cacheWriteFiveMinuteTokens, .cacheWriteOneHourTokens, .errorMessage: .orange
        }
    }

    private var placeholderExamples: (primary: String, secondary: String) {
        switch self {
        case .content: ("content.token", "answer.text")
        case .reasoningContent: ("think", "extra.reasoning")
        case .promptTokens: ("usage.input_tokens", "in_tokens")
        case .uncachedInputTokens: ("prompt_cache_miss_tokens", "uncached_tokens")
        case .completionTokens: ("usage.output_tokens", "out_tokens")
        case .thinkingTokens: ("reasoning_tokens", "usage.thought_tokens")
        case .totalTokens: ("usage.total_tokens", "total")
        case .cacheReadTokens: ("cache_read_input_tokens", "usage.cached_tokens")
        case .cacheWriteTokens: ("cache_creation_input_tokens", "usage.cache_write")
        case .cacheWriteFiveMinuteTokens: ("ephemeral_5m_tokens", "cache_creation.ephemeral_5m_input_tokens")
        case .cacheWriteOneHourTokens: ("ephemeral_1h_tokens", "cache_creation.ephemeral_1h_input_tokens")
        case .finishReason: ("stop_reason", "choices[0].finish_reason")
        case .errorMessage: ("error.detail", "msg")
        }
    }

    var placeholderText: String {
        let examples = placeholderExamples
        #if os(watchOS)
        return String(
            format: NSLocalizedString("responseFields.placeholderSingle", value: "e.g. %@", comment: ""),
            examples.primary
        )
        #else
        return String(
            format: NSLocalizedString("responseFields.placeholderPair", value: "e.g. %@ or %@", comment: ""),
            examples.primary,
            examples.secondary
        )
        #endif
    }
}

extension ProviderResponseFieldCategory {
    var title: String {
        NSLocalizedString("responseFields.group.\(rawValue)", value: englishTitle, comment: "")
    }

    private var englishTitle: String {
        switch self {
        case .content: "Reply content"
        case .tokenUsage: "Token usage"
        case .controlAndDiagnostics: "Stream control and diagnostics"
        }
    }

    var footerText: String {
        switch self {
        case .content:
            NSLocalizedString(
                "responseFields.groupFooter.content",
                value: "Extract assistant reply text and reasoning text. Array fragments are concatenated in order.",
                comment: ""
            )
        case .tokenUsage:
            NSLocalizedString(
                "responseFields.groupFooter.tokenUsage",
                value: "Extract nonnegative integer token counts. Explicit cache write totals take precedence over 5-minute and 1-hour breakdowns.",
                comment: ""
            )
        case .controlAndDiagnostics:
            NSLocalizedString(
                "responseFields.groupFooter.controlAndDiagnostics",
                value: "Extract stream finish reasons and error descriptions from failed responses.",
                comment: ""
            )
        }
    }

    var kinds: [ProviderResponseFieldKind] {
        switch self {
        case .content:
            [.content, .reasoningContent]
        case .tokenUsage:
            [
                .promptTokens, .uncachedInputTokens, .completionTokens, .thinkingTokens, .totalTokens,
                .cacheReadTokens, .cacheWriteTokens, .cacheWriteFiveMinuteTokens, .cacheWriteOneHourTokens
            ]
        case .controlAndDiagnostics:
            [.finishReason, .errorMessage]
        }
    }
}

@MainActor
public final class ProviderResponseFieldEditorModel: ObservableObject {
    struct Entry: Identifiable, Equatable {
        let id = UUID()
        var path: String
        var error: String?
        var priority = 1

        init(_ path: String) {
            self.path = path
            self.error = ProviderResponseFieldMappings.validationError(for: path)
        }
    }

    enum SlotStatus: Equatable {
        case invalid(firstError: String)
        case custom(preview: String, count: Int)
        case builtIn(reference: String)
        case unmappedByDefault
    }

    @Published private(set) var entries: [ProviderResponseFieldKind: [Entry]] = [:]
    @Published public private(set) var isValid = true
    @Published public private(set) var hasUnsavedChanges = false
    @Published public private(set) var configuredCount = 0
    @Published public private(set) var invalidSlotCount = 0
    @Published public private(set) var hasAnyEntries = false
    @Published private(set) var references: [ProviderResponseFieldKind: String] = [:]
    @Published private(set) var builtInPathsByKind: [ProviderResponseFieldKind: [String]] = [:]
    @Published private(set) var slotStatuses: [ProviderResponseFieldKind: SlotStatus] = [:]

    let providerID: UUID
    private let original: ProviderResponseFieldMappings
    private(set) var mappings: ProviderResponseFieldMappings
    var pendingUndo: GuideActionProposal?

    public init(provider: Provider) {
        providerID = provider.id
        original = provider.responseFieldMappings
        mappings = provider.responseFieldMappings
        for kind in ProviderResponseFieldKind.allCases where !mappings[kind].isEmpty {
            entries[kind] = mappings[kind].enumerated().map { offset, path in
                var entry = Entry(path)
                entry.priority = offset + 1
                return entry
            }
        }
        updateReferences(apiFormat: provider.apiFormat)
    }

    func updateReferences(apiFormat: String) {
        var pathsMap: [ProviderResponseFieldKind: [String]] = [:]
        var refsMap: [ProviderResponseFieldKind: String] = [:]
        for kind in ProviderResponseFieldKind.allCases {
            let paths = ProviderResponseFieldMappings.builtInPaths(for: kind, apiFormat: apiFormat)
            pathsMap[kind] = paths
            refsMap[kind] = paths.joined(separator: ", ")
        }
        builtInPathsByKind = pathsMap
        references = refsMap
        rebuildDerivedState()
    }

    func replace(_ kind: ProviderResponseFieldKind, with rows: [Entry]) {
        if rows.isEmpty {
            entries.removeValue(forKey: kind)
        } else {
            entries[kind] = rows.enumerated().map { offset, entry in
                var entry = entry
                entry.priority = offset + 1
                return entry
            }
        }
        mappings[kind] = rows.map(\.path)
        rebuildDerivedState()
    }

    @discardableResult
    func addEntry(for kind: ProviderResponseFieldKind) -> UUID {
        let entry = Entry("")
        replace(kind, with: (entries[kind] ?? []) + [entry])
        return entry.id
    }

    func edit(_ kind: ProviderResponseFieldKind, id: UUID, path: String) {
        guard var rows = entries[kind], let index = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[index].path = path
        rows[index].error = ProviderResponseFieldMappings.validationError(for: path)
        replace(kind, with: rows)
    }

    func move(_ kind: ProviderResponseFieldKind, id: UUID, offset: Int) {
        guard var rows = entries[kind], let index = rows.firstIndex(where: { $0.id == id }),
              rows.indices.contains(index + offset) else { return }
        rows.swapAt(index, index + offset)
        replace(kind, with: rows)
    }

    func moveEntries(for kind: ProviderResponseFieldKind, from source: IndexSet, to destination: Int) {
        guard var rows = entries[kind] else { return }
        rows.move(fromOffsets: source, toOffset: destination)
        replace(kind, with: rows)
    }

    func removeEntries(for kind: ProviderResponseFieldKind, at offsets: IndexSet) {
        guard var rows = entries[kind] else { return }
        rows.remove(atOffsets: offsets)
        replace(kind, with: rows)
    }

    func removeEntry(for kind: ProviderResponseFieldKind, id: UUID) {
        guard let rows = entries[kind] else { return }
        replace(kind, with: rows.filter { $0.id != id })
    }

    func clear(_ kind: ProviderResponseFieldKind) {
        replace(kind, with: [])
    }

    func clearAll() {
        entries.removeAll()
        mappings = .empty
        rebuildDerivedState()
    }

    public func apply(to provider: inout Provider) {
        if isValid { provider.responseFieldMappings = mappings }
    }

    /// 预计算全部槽位摘要与统计计数，保持 SwiftUI 渲染链路无额外遍历与拼接开销。
    private func rebuildDerivedState() {
        var valid = true
        var invalidSlots = 0
        var anyEntries = false
        var configured = 0
        var statuses: [ProviderResponseFieldKind: SlotStatus] = [:]

        for kind in ProviderResponseFieldKind.allCases {
            let rows = entries[kind] ?? []
            if !rows.isEmpty {
                anyEntries = true
            }
            let activePaths = mappings[kind]
            if !activePaths.isEmpty {
                configured += 1
            }

            if let firstInvalid = rows.first(where: { $0.error != nil }), let error = firstInvalid.error {
                valid = false
                invalidSlots += 1
                statuses[kind] = .invalid(firstError: error)
            } else if !activePaths.isEmpty {
                statuses[kind] = .custom(
                    preview: activePaths.joined(separator: " → "),
                    count: activePaths.count
                )
            } else if let reference = references[kind], !reference.isEmpty {
                statuses[kind] = .builtIn(reference: reference)
            } else {
                statuses[kind] = .unmappedByDefault
            }
        }

        isValid = valid
        invalidSlotCount = invalidSlots
        hasAnyEntries = anyEntries
        configuredCount = configured
        hasUnsavedChanges = !valid || mappings != original
        slotStatuses = statuses
    }
}
