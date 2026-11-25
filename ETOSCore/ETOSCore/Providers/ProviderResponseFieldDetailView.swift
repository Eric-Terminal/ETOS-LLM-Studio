import SwiftUI

/// 单个响应字段的专注配置页，按平台原生习惯提供有序路径编辑、回退参考与二级向导支持。
public struct ProviderResponseFieldDetailView: View {
    @ObservedObject private var editor: ProviderResponseFieldEditorModel
    private let kind: ProviderResponseFieldKind
    private let apiFormat: String
    private let textBinding: (Binding<String>) -> Binding<String>
    @FocusState private var focusedEntryID: UUID?

    #if os(watchOS)
    @State private var isReordering = false
    @State private var activeActionEntryID: UUID?
    #endif

    public init(
        editor: ProviderResponseFieldEditorModel,
        kind: ProviderResponseFieldKind,
        apiFormat: String,
        textBinding: @escaping (Binding<String>) -> Binding<String> = { $0 }
    ) {
        self.editor = editor
        self.kind = kind
        self.apiFormat = apiFormat
        self.textBinding = textBinding
    }

    public var body: some View {
        let rows = editor.entries[kind] ?? []
        let builtInPaths = editor.builtInPathsByKind[kind] ?? []

        Form {
            builtInReferenceSection(builtInPaths: builtInPaths)
            customPathsSection(rows: rows)

            if !rows.isEmpty {
                Section {
                    Button(role: .destructive) {
                        focusedEntryID = nil
                        editor.clear(kind)
                    } label: {
                        Label(
                            NSLocalizedString(
                                "responseFields.resetSlot",
                                value: "Use Built-in Default (Clear Field)",
                                comment: ""
                            ),
                            systemImage: "arrow.counterclockwise"
                        )
                    }
                }
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        #if os(iOS)
        .toolbar {
            if !rows.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    EditButton()
                }
            }
        }
        #endif
        #if os(watchOS)
        .onChange(of: rows.count) { _, count in
            if count <= 1 && isReordering {
                isReordering = false
            }
        }
        .confirmationDialog(
            kind.title,
            isPresented: Binding(
                get: { activeActionEntryID != nil },
                set: { if !$0 { activeActionEntryID = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let entryID = activeActionEntryID,
               let entry = rows.first(where: { $0.id == entryID }) {
                if entry.priority > 1 {
                    Button(NSLocalizedString("responseFields.moveUp", value: "Move Up", comment: "")) {
                        editor.move(kind, id: entry.id, offset: -1)
                        activeActionEntryID = nil
                    }
                }
                if entry.priority < rows.count {
                    Button(NSLocalizedString("responseFields.moveDown", value: "Move Down", comment: "")) {
                        editor.move(kind, id: entry.id, offset: 1)
                        activeActionEntryID = nil
                    }
                }
                Button(
                    NSLocalizedString("responseFields.deletePath", value: "Delete Path", comment: ""),
                    role: .destructive
                ) {
                    editor.removeEntry(for: kind, id: entry.id)
                    activeActionEntryID = nil
                }
            }
        }
        #endif
        .onChange(of: apiFormat, initial: true) { _, format in
            editor.updateReferences(apiFormat: format)
        }
        .navigationTitle(kind.title)
        .guidePageContext(
            descriptor: GuidePageDescriptor(
                id: editor.detailPageID(kind, apiFormat: apiFormat),
                title: kind.title,
                documents: [GuideDocumentReference(id: "provider-model-basics", title: "Provider and Model Basics")],
                tools: [GuidePageTool(definition: GuideToolCatalog.updateProviderResponseFieldMappings, access: .proposeChange)]
            ),
            snapshot: { editor.detailSnapshot(for: kind, apiFormat: apiFormat) },
            buildProposal: { try editor.detailProposal($0, for: kind, snapshot: $1, apiFormat: apiFormat) },
            execute: { try editor.detailExecute($0, for: kind, apiFormat: apiFormat) }
        )
    }

    private func builtInReferenceSection(builtInPaths: [String]) -> some View {
        Section {
            if builtInPaths.isEmpty {
                Text(
                    NSLocalizedString(
                        "responseFields.noBuiltInDetail",
                        value: "This API format does not map this field by default. Add a custom JSON path if your provider returns it.",
                        comment: ""
                    )
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
            } else {
                Text(verbatim: builtInPaths.joined(separator: "  →  "))
                    .font(.footnote.monospaced())
                    .foregroundStyle(.secondary)
                    #if !os(watchOS)
                    .textSelection(.enabled)
                    #endif
            }
        } header: {
            Text(NSLocalizedString("responseFields.defaults", value: "Built-in fields", comment: ""))
        } footer: {
            Text(
                NSLocalizedString(
                    "responseFields.priorityFallbackHint",
                    value: "Custom paths are matched from top to bottom. If none match, the built-in rule for the current API format is used.",
                    comment: ""
                )
            )
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func customPathsSection(rows: [ProviderResponseFieldEditorModel.Entry]) -> some View {
        Section {
            if rows.isEmpty {
                Text(
                    NSLocalizedString(
                        "responseFields.noCustomPaths",
                        value: "No custom paths configured. Built-in fields are currently used.",
                        comment: ""
                    )
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
                addPathButton
            } else {
                #if os(iOS)
                iosPathRows(rows: rows)
                addPathButton
                #elseif os(macOS)
                macPathRows(rows: rows)
                addPathButton
                #elseif os(watchOS)
                watchPathRows(rows: rows)
                #endif
            }
        } header: {
            Text(NSLocalizedString("responseFields.customPathsHeader", value: "Custom Path Priority", comment: ""))
        } footer: {
            Text(
                NSLocalizedString(
                    "responseFields.detailFooter",
                    value: "Duplicate paths within the same field are automatically merged when saved. Changes stay in the draft until you save the provider.",
                    comment: ""
                )
            )
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
    }

    private var addPathButton: some View {
        Button {
            focusedEntryID = editor.addEntry(for: kind)
        } label: {
            Label(
                NSLocalizedString("responseFields.add", value: "Add path", comment: ""),
                systemImage: "plus"
            )
        }
    }

    private func pathBinding(for entry: ProviderResponseFieldEditorModel.Entry) -> Binding<String> {
        textBinding(
            Binding(
                get: { entry.path },
                set: { editor.edit(kind, id: entry.id, path: $0) }
            )
        )
    }

    #if os(iOS)
    private func iosPathRows(rows: [ProviderResponseFieldEditorModel.Entry]) -> some View {
        ForEach(rows) { entry in
            VStack(alignment: .leading) {
                HStack {
                    Text("#\(entry.priority)")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.secondary)
                    TextField(kind.placeholderText, text: pathBinding(for: entry))
                        .font(.body.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focusedEntryID, equals: entry.id)
                }
                if let error = entry.error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
        }
        .onDelete { offsets in
            editor.removeEntries(for: kind, at: offsets)
        }
        .onMove { source, destination in
            editor.moveEntries(for: kind, from: source, to: destination)
        }
    }
    #endif

    #if os(macOS)
    private func macPathRows(rows: [ProviderResponseFieldEditorModel.Entry]) -> some View {
        ForEach(rows) { entry in
            VStack(alignment: .leading) {
                HStack {
                    Text("#\(entry.priority)")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.secondary)
                    TextField(kind.placeholderText, text: pathBinding(for: entry))
                        .font(.body.monospaced())
                        .autocorrectionDisabled()
                        .focused($focusedEntryID, equals: entry.id)
                    if rows.count > 1 {
                        let moveUpLabel = NSLocalizedString("responseFields.moveUp", value: "Move Up", comment: "")
                        Button {
                            editor.move(kind, id: entry.id, offset: -1)
                        } label: {
                            Image(systemName: "arrow.up")
                        }
                        .buttonStyle(.borderless)
                        .disabled(entry.priority <= 1)
                        .help(moveUpLabel)
                        .accessibilityLabel(moveUpLabel)

                        let moveDownLabel = NSLocalizedString("responseFields.moveDown", value: "Move Down", comment: "")
                        Button {
                            editor.move(kind, id: entry.id, offset: 1)
                        } label: {
                            Image(systemName: "arrow.down")
                        }
                        .buttonStyle(.borderless)
                        .disabled(entry.priority >= rows.count)
                        .help(moveDownLabel)
                        .accessibilityLabel(moveDownLabel)
                    }
                    let deleteLabel = NSLocalizedString("responseFields.deletePath", value: "Delete Path", comment: "")
                    Button(role: .destructive) {
                        editor.removeEntry(for: kind, id: entry.id)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .help(deleteLabel)
                    .accessibilityLabel(deleteLabel)
                }
                if let error = entry.error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
        }
    }
    #endif

    #if os(watchOS)
    /// 编辑态每行仅含单个 TextField，排序态切换为单按钮行并收起输入框，防止手表整行点击串联或误弹键盘。
    @ViewBuilder
    private func watchPathRows(rows: [ProviderResponseFieldEditorModel.Entry]) -> some View {
        if isReordering && rows.count > 1 {
            let emptyLabel = NSLocalizedString("responseFields.emptyDraftEntry", value: "(Empty path)", comment: "")
            ForEach(rows) { entry in
                Button {
                    activeActionEntryID = entry.id
                } label: {
                    HStack {
                        Text("#\(entry.priority)")
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(verbatim: entry.path.isEmpty ? emptyLabel : entry.path)
                            .font(.footnote.monospaced())
                            .foregroundStyle(entry.path.isEmpty ? .secondary : .primary)
                            .lineLimit(1)
                        Spacer()
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Button {
                isReordering = false
            } label: {
                Label(
                    NSLocalizedString("responseFields.reorderDone", value: "Done Reordering", comment: ""),
                    systemImage: "checkmark.circle"
                )
            }
        } else {
            ForEach(rows) { entry in
                VStack(alignment: .leading) {
                    Text("#\(entry.priority)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    TextField(kind.placeholderText, text: pathBinding(for: entry))
                        .font(.footnote.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focusedEntryID, equals: entry.id)
                    if let error = entry.error {
                        Text(error)
                            .font(.caption2)
                            .foregroundStyle(.red)
                    }
                }
            }
            .onDelete { offsets in
                editor.removeEntries(for: kind, at: offsets)
            }
            addPathButton
            if rows.count > 1 {
                Button {
                    focusedEntryID = nil
                    isReordering = true
                } label: {
                    Label(
                        NSLocalizedString("responseFields.reorderStart", value: "Reorder Paths", comment: ""),
                        systemImage: "arrow.up.arrow.down"
                    )
                }
            }
        }
    }
    #endif
}
