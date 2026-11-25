import SwiftUI

/// 按三大语义分组平铺展示全部 13 个响应槽位，一眼总览自定义路径、内置回退与校验错误。
public struct ProviderResponseFieldForm: View {
    @ObservedObject private var editor: ProviderResponseFieldEditorModel
    private let apiFormat: String
    private let textBinding: (Binding<String>) -> Binding<String>
    private let decorateDetail: (AnyView) -> AnyView
    @State private var showsHelp = false
    @State private var showsResetAllConfirmation = false

    public init(
        editor: ProviderResponseFieldEditorModel,
        apiFormat: String,
        textBinding: @escaping (Binding<String>) -> Binding<String> = { $0 },
        decorateDetail: @escaping (AnyView) -> AnyView = { $0 }
    ) {
        self.editor = editor
        self.apiFormat = apiFormat
        self.textBinding = textBinding
        self.decorateDetail = decorateDetail
    }

    public var body: some View {
        let pageTitle = NSLocalizedString("responseFields.title", value: "Custom Response Fields", comment: "")

        Form {
            settingsIntroCard

            if !editor.isValid {
                Section {
                    Label(
                        String(
                            format: NSLocalizedString(
                                "responseFields.invalidSlotsBanner",
                                value: "%d field(s) contain empty or invalid paths. Fix or clear them before saving the provider.",
                                comment: ""
                            ),
                            editor.invalidSlotCount
                        ),
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.footnote)
                    .foregroundStyle(.red)
                }
            }

            ForEach(ProviderResponseFieldCategory.allCases, id: \.self) { category in
                Section {
                    ForEach(category.kinds, id: \.self) { kind in
                        NavigationLink {
                            decorateDetail(
                                AnyView(
                                    ProviderResponseFieldDetailView(
                                        editor: editor,
                                        kind: kind,
                                        apiFormat: apiFormat,
                                        textBinding: textBinding
                                    )
                                )
                            )
                        } label: {
                            slotRow(for: kind)
                        }
                    }
                } header: {
                    Text(category.title)
                } footer: {
                    if category == .controlAndDiagnostics && !editor.hasAnyEntries {
                        VStack(alignment: .leading) {
                            Text(category.footerText)
                            Text(draftNoticeText)
                        }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    } else {
                        Text(category.footerText)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if editor.hasAnyEntries {
                Section {
                    Button(role: .destructive) {
                        showsResetAllConfirmation = true
                    } label: {
                        Label(
                            NSLocalizedString(
                                "responseFields.resetAll",
                                value: "Reset All Custom Fields",
                                comment: ""
                            ),
                            systemImage: "arrow.counterclockwise"
                        )
                    }
                } footer: {
                    Text(draftNoticeText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        .onChange(of: apiFormat, initial: true) { _, format in
            editor.updateReferences(apiFormat: format)
        }
        .confirmationDialog(
            NSLocalizedString(
                "responseFields.resetAllConfirmTitle",
                value: "Reset All Custom Response Fields?",
                comment: ""
            ),
            isPresented: $showsResetAllConfirmation,
            titleVisibility: .visible
        ) {
            Button(
                NSLocalizedString("responseFields.resetAll", value: "Reset All Custom Fields", comment: ""),
                role: .destructive
            ) {
                editor.clearAll()
            }
        } message: {
            Text(
                NSLocalizedString(
                    "responseFields.resetAllConfirmMessage",
                    value: "All 13 fields in the current draft will revert to the built-in paths for this API format.",
                    comment: ""
                )
            )
        }
        .navigationTitle(pageTitle)
        .guidePageContext(
            descriptor: GuidePageDescriptor(
                id: editor.pageID(apiFormat),
                title: pageTitle,
                documents: [GuideDocumentReference(id: "provider-model-basics", title: "Provider and Model Basics")],
                tools: [GuidePageTool(definition: GuideToolCatalog.updateProviderResponseFieldMappings, access: .proposeChange)]
            ),
            snapshot: { editor.snapshot(apiFormat) },
            buildProposal: { try editor.proposal($0, snapshot: $1, apiFormat: apiFormat) },
            execute: { try editor.execute($0, apiFormat: apiFormat) }
        )
    }

    private var draftNoticeText: String {
        NSLocalizedString(
            "responseFields.draftNotice",
            value: "Changes stay in the draft until you return to the provider page and tap Save.",
            comment: ""
        )
    }

    private var settingsIntroCard: some View {
        Section {
            #if os(watchOS)
            // watchOS 没有原生 DisclosureGroup，使用独立无边框按钮保留展开交互。
            Button {
                showsHelp.toggle()
            } label: {
                Label(
                    NSLocalizedString("responseFields.helpTitle", value: "How paths are matched", comment: ""),
                    systemImage: showsHelp ? "chevron.up" : "chevron.down"
                )
            }
            .buttonStyle(.borderless)
            if showsHelp {
                introDetails
            }
            #else
            DisclosureGroup(isExpanded: $showsHelp) {
                introDetails
            } label: {
                Label(
                    NSLocalizedString("responseFields.helpTitle", value: "How paths are matched", comment: ""),
                    systemImage: "doc.text.magnifyingglass"
                )
            }
            #endif
        }
    }

    @ViewBuilder
    private var introDetails: some View {
        Text(
            NSLocalizedString(
                "responseFields.help.syntax",
                value: "Use dot notation and nonnegative bracket indices (such as think, extra.reasoning, or choices[0].delta.think) without spaces or line breaks.",
                comment: ""
            )
        )
        .font(.footnote)
        .foregroundStyle(.secondary)

        Text(
            NSLocalizedString(
                "responseFields.help.resolution",
                value: "Paths are checked in priority order from top to bottom—first in the current message or stream event, then at the response root. If none match, built-in fields are used automatically.",
                comment: ""
            )
        )
        .font(.footnote)
        .foregroundStyle(.secondary)

        Text(draftNoticeText)
            .font(.footnote)
            .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func slotRow(for kind: ProviderResponseFieldKind) -> some View {
        let status = editor.slotStatuses[kind] ?? .unmappedByDefault

        #if os(watchOS)
        VStack(alignment: .leading) {
            HStack {
                Image(systemName: kind.symbolName)
                    .foregroundStyle(kind.tintColor)
                Text(kind.title)
                if case .invalid = status {
                    Spacer()
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                }
            }
            slotSubtitle(for: status)
        }
        #else
        HStack {
            Label {
                VStack(alignment: .leading) {
                    Text(kind.title)
                    slotSubtitle(for: status)
                }
            } icon: {
                Image(systemName: kind.symbolName)
                    .foregroundStyle(kind.tintColor)
            }
            Spacer()
            slotTrailingAccessory(for: status)
        }
        #endif
    }

    @ViewBuilder
    private func slotSubtitle(for status: ProviderResponseFieldEditorModel.SlotStatus) -> some View {
        switch status {
        case .invalid(let firstError):
            Text(firstError)
                .font(.caption)
                .foregroundStyle(.red)
                .lineLimit(2)
        case .custom(let preview, _):
            Text(verbatim: preview)
                .font(.caption.monospaced())
                .foregroundStyle(.primary)
                .lineLimit(1)
        case .builtIn(let reference):
            Text(
                String(
                    format: NSLocalizedString("responseFields.defaultSummary", value: "Default: %@", comment: ""),
                    reference
                )
            )
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
            .lineLimit(1)
        case .unmappedByDefault:
            Text(NSLocalizedString("responseFields.unmappedSummary", value: "Not mapped by default", comment: ""))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func slotTrailingAccessory(for status: ProviderResponseFieldEditorModel.SlotStatus) -> some View {
        switch status {
        case .invalid:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .accessibilityLabel(
                    NSLocalizedString("responseFields.status.invalid", value: "Invalid path", comment: "")
                )
        case .custom(_, let count):
            Text(
                String(
                    format: NSLocalizedString("responseFields.pathCount", value: "%d", comment: ""),
                    count
                )
            )
            .font(.subheadline.monospacedDigit())
            .foregroundStyle(.secondary)
        case .builtIn, .unmappedByDefault:
            EmptyView()
        }
    }
}
