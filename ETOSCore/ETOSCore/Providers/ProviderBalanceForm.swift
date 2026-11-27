import SwiftUI

public struct ProviderBalanceForm: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(macOS)
    @Environment(\.colorScheme) private var colorScheme
    #endif

    @ObservedObject private var editor: ProviderBalanceEditor
    private let apiFormat: String
    private let provider: () -> Provider
    private let textBinding: (Binding<String>) -> Binding<String>

    @State private var visit = UUID()
    @State private var testID: UUID?
    @State private var showsHelp = false
    @State private var showsCredentialPlaintext = false

    public init(
        editor: ProviderBalanceEditor,
        apiFormat: String,
        provider: @escaping () -> Provider,
        textBinding: @escaping (Binding<String>) -> Binding<String> = { $0 }
    ) {
        self.editor = editor
        self.apiFormat = apiFormat
        self.provider = provider
        self.textBinding = textBinding
    }

    public var body: some View {
        Form {
            settingsIntroCard
            statusSection
            requestSection
            calculationSection
            testSection
        }
        #if os(macOS)
        .formStyle(.grouped)
        #else
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        #endif
        .navigationTitle(NSLocalizedString("Balance query", comment: ""))
        .task(id: testID) {
            if testID != nil {
                await editor.sendTest(provider: provider())
            }
        }
        .guidePageContext(
            descriptor: GuidePageDescriptor(
                id: GuidePageID(rawValue: "provider-balance-\(editor.providerID)-\(apiFormat)-\(visit)"),
                title: NSLocalizedString("Balance query", comment: ""),
                documents: [ProviderBalanceKnowledge.reference],
                tools: [.init(definition: GuideToolCatalog.proposeProviderBalanceQuery, access: .proposeChange)],
                suggestedPrompts: [
                    NSLocalizedString("Help me configure this provider’s balance query.", comment: ""),
                    NSLocalizedString("Set up a New API token quota query.", comment: "")
                ]
            ),
            snapshot: { editor.snapshot(provider()) },
            buildProposal: { try await editor.proposal($0, snapshot: $1, provider: provider(), visit: visit) },
            execute: { try editor.execute($0, provider: provider(), visit: visit) }
        )
    }

    // MARK: - 1. 状态与刷新策略

    private var statusSection: some View {
        Section {
            Toggle(BalanceGuideField.enabled.title, isOn: $editor.draft.query.isEnabled)
            Toggle(BalanceGuideField.automatic.title, isOn: $editor.draft.query.autoRefreshAfterReply)
        } header: {
            Text(NSLocalizedString("balance.statusSectionHeader", value: "Status & Refresh", comment: ""))
        } footer: {
            Text(
                NSLocalizedString(
                    "balance.statusSectionFooter",
                    value: "Automatic refresh runs after an assistant reply finishes, with a 60-second cooldown per provider. Save the provider to apply changes in this draft.",
                    comment: ""
                )
            )
        }
    }

    // MARK: - 2. 请求与认证

    private var methodBinding: Binding<ProviderBalanceHTTPMethod> {
        Binding(
            get: { editor.draft.query.httpMethod },
            set: { newMethod in
                if reduceMotion {
                    editor.draft.query.httpMethod = newMethod
                } else {
                    withAnimation(.spring(response: 0.3, dampingFraction: 1.0)) {
                        editor.draft.query.httpMethod = newMethod
                    }
                }
            }
        )
    }

    private var requestSection: some View {
        Section {
            Picker(BalanceGuideField.method.title, selection: methodBinding) {
                ForEach(ProviderBalanceHTTPMethod.allCases, id: \.self) { method in
                    Text(verbatim: method.rawValue).tag(method)
                }
            }

            urlFieldRow

            Toggle(BalanceGuideField.auth.title, isOn: $editor.draft.query.inheritsProviderAuthentication)

            credentialFieldRow

            Toggle(
                NSLocalizedString(
                    "balance.credential.showPlaintext",
                    value: "Show independent token",
                    comment: ""
                ),
                isOn: $showsCredentialPlaintext
            )

            multilineFieldRow(
                field: .headers,
                binding: $editor.draft.headerLines,
                prompt: "New-Api-User: 1001",
                isOptional: true,
                minLines: 2,
                maxLines: 6
            )

            if editor.draft.query.httpMethod == .post {
                multilineFieldRow(
                    field: .body,
                    binding: $editor.draft.query.requestBody,
                    prompt: #"{"key": "{{apiKey}}"}"#,
                    isOptional: true,
                    minLines: 3,
                    maxLines: 8
                )
            }
        } header: {
            Text(NSLocalizedString("balance.requestSectionHeader", value: "Request & Authentication", comment: ""))
        } footer: {
            Text(
                NSLocalizedString(
                    "Leave the token empty to use the chat key. Enter one header per line as Name: Value.",
                    comment: ""
                )
            )
        }
    }

    // MARK: - 3. 数值提取与换算

    private var calculationSection: some View {
        Section {
            singleLineFieldRow(
                field: .balance,
                binding: $editor.draft.query.balanceFieldPath,
                prompt: "data.total_available",
                isOptional: false
            )

            singleLineFieldRow(
                field: .deducted,
                binding: $editor.draft.query.deductedFieldPath,
                prompt: "data.total_usage",
                isOptional: true
            )

            divisorFieldRow

            singleLineFieldRow(
                field: .currency,
                binding: $editor.draft.query.currencyCode,
                prompt: "USD",
                isOptional: true
            )

            singleLineFieldRow(
                field: .currencyPath,
                binding: $editor.draft.query.currencyFieldPath,
                prompt: "balance_infos[0].currency",
                isOptional: true
            )

            if let error = editor.validationError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        } header: {
            Text(NSLocalizedString("Balance calculation", comment: ""))
        } footer: {
            Text(
                NSLocalizedString(
                    "balance.calculation.footer",
                    value: "Formula: (Balance field − Deduction field) ÷ Unit divisor. A non-empty currency field path overrides the static currency.",
                    comment: ""
                )
            )
        }
    }

    // MARK: - 4. 连接测试与响应预览

    private var testSection: some View {
        Section {
            testActionRow

            if let result = editor.testResult {
                if let code = result.statusCode {
                    let isSuccessCode = (200...299).contains(code)
                    Label(
                        String(format: NSLocalizedString("HTTP %d", comment: ""), code),
                        systemImage: isSuccessCode ? "checkmark.circle.fill" : "exclamationmark.octagon.fill"
                    )
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(isSuccessCode ? Color.green : Color.red)
                }

                if let amount = result.formattedAmount {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(
                            NSLocalizedString(
                                "balance.test.parsedBalance",
                                value: "Parsed balance",
                                comment: ""
                            )
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)

                        Text(verbatim: amount)
                            .font(.title3.weight(.bold).monospacedDigit())
                            .foregroundStyle(.primary)
                            #if !os(watchOS)
                            .textSelection(.enabled)
                            #endif
                    }
                }

                if let error = result.errorMessage {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.red)
                }

                if !result.preview.isEmpty {
                    responsePreviewView(result.preview)
                }
            }
        } header: {
            Text(NSLocalizedString("balance.testSectionHeader", value: "Connection Test & Preview", comment: ""))
        } footer: {
            Text(
                NSLocalizedString(
                    "balance.testSectionFooter",
                    value: "Send a test request at any time to inspect the raw JSON before filling in field paths.",
                    comment: ""
                )
            )
        }
    }

    @ViewBuilder
    private var testActionRow: some View {
        #if os(macOS)
        HStack(spacing: 8) {
            Button {
                testID = UUID()
            } label: {
                Label(NSLocalizedString("Send test request", comment: ""), systemImage: "paperplane")
            }
            .disabled(editor.testing)

            if editor.testing {
                ProgressView()
                    .controlSize(.small)
            }
            Spacer()
        }
        #else
        Button {
            testID = UUID()
        } label: {
            HStack {
                Label(NSLocalizedString("Send test request", comment: ""), systemImage: "paperplane")
                if editor.testing {
                    Spacer()
                    ProgressView()
                        .controlSize(.small)
                }
            }
        }
        .disabled(editor.testing)
        #endif
    }

    @ViewBuilder
    private func responsePreviewView(_ preview: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(
                NSLocalizedString(
                    "balance.test.rawPreview",
                    value: "Response preview",
                    comment: ""
                )
            )
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)

            #if os(watchOS)
            Text(verbatim: preview)
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
            #else
            ScrollView {
                Text(verbatim: preview)
                    .font(.caption.monospaced())
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .frame(maxHeight: 240)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(previewBackgroundColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            )
            #endif
        }
    }

    #if !os(watchOS)
    private var previewBackgroundColor: Color {
        #if os(iOS)
        return Color(.tertiarySystemGroupedBackground)
        #else
        return Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.04)
        #endif
    }
    #endif

    // MARK: - 带常驻语义标题与具体示例 Prompt 的表单字段

    private var codeInputFont: Font {
        #if os(watchOS)
        return .footnote.monospaced()
        #else
        return .callout.monospaced()
        #endif
    }

    private func fieldHeader(title: String, isOptional: Bool) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)

            if isOptional {
                Spacer()
                Text(NSLocalizedString("balance.optional", value: "Optional", comment: ""))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private var urlFieldRow: some View {
        let title = BalanceGuideField.url.title
        return VStack(alignment: .leading, spacing: 5) {
            fieldHeader(title: title, isOptional: false)
            TextField(
                title,
                text: textBinding($editor.draft.query.urlTemplate),
                prompt: Text(verbatim: "{{origin}}/api/usage/token")
            )
            .labelsHidden()
            .accessibilityLabel(title)
            .font(codeInputFont)
            .autocorrectionDisabled()
            #if os(iOS)
            .keyboardType(.URL)
            #endif
        }
    }

    private var credentialFieldRow: some View {
        let title = BalanceGuideField.credential.title
        let promptText = Text(
            NSLocalizedString(
                "balance.credential.prompt",
                value: "Uses chat API key if empty",
                comment: ""
            )
        )
        return VStack(alignment: .leading, spacing: 5) {
            fieldHeader(title: title, isOptional: true)
            Group {
                if showsCredentialPlaintext {
                    TextField(
                        title,
                        text: textBinding($editor.draft.query.customCredential),
                        prompt: promptText
                    )
                    .font(codeInputFont)
                } else {
                    SecureField(
                        title,
                        text: textBinding($editor.draft.query.customCredential),
                        prompt: promptText
                    )
                }
            }
            .labelsHidden()
            .accessibilityLabel(title)
            .autocorrectionDisabled()
        }
    }

    private var divisorFieldRow: some View {
        let title = BalanceGuideField.divisor.title
        return VStack(alignment: .leading, spacing: 5) {
            fieldHeader(title: title, isOptional: false)
            TextField(
                title,
                text: textBinding($editor.draft.divisor),
                prompt: Text(verbatim: "1")
            )
            .labelsHidden()
            .accessibilityLabel(title)
            .font(codeInputFont)
            .autocorrectionDisabled()
            #if os(iOS)
            .keyboardType(.decimalPad)
            #endif
        }
    }

    private func singleLineFieldRow(
        field: BalanceGuideField,
        binding: Binding<String>,
        prompt: String,
        isOptional: Bool
    ) -> some View {
        let title = field.title
        return VStack(alignment: .leading, spacing: 5) {
            fieldHeader(title: title, isOptional: isOptional)
            TextField(
                title,
                text: textBinding(binding),
                prompt: Text(verbatim: prompt)
            )
            .labelsHidden()
            .accessibilityLabel(title)
            .font(codeInputFont)
            .autocorrectionDisabled()
        }
    }

    private func multilineFieldRow(
        field: BalanceGuideField,
        binding: Binding<String>,
        prompt: String,
        isOptional: Bool,
        minLines: Int,
        maxLines: Int
    ) -> some View {
        let title = field.title
        return VStack(alignment: .leading, spacing: 5) {
            fieldHeader(title: title, isOptional: isOptional)
            TextField(
                title,
                text: textBinding(binding),
                prompt: Text(verbatim: prompt),
                axis: .vertical
            )
            .labelsHidden()
            .accessibilityLabel(title)
            .font(codeInputFont)
            .autocorrectionDisabled()
            #if !os(watchOS)
            .lineLimit(minLines...maxLines)
            #endif
        }
    }

    // MARK: - 顶部内置说明与常见平台参考卡

    private var settingsIntroCard: some View {
        Section {
            #if os(watchOS)
            // watchOS 没有原生 DisclosureGroup，使用独立无边框按钮保留展开交互。
            Button {
                showsHelp.toggle()
            } label: {
                Label(
                    NSLocalizedString("Balance query examples", comment: ""),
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
                    NSLocalizedString("Balance query examples", comment: ""),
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
                "{{origin}} is the scheme, host and port. A leading / uses this origin. {{baseURL}} keeps the provider path without a trailing slash. {{apiKey}} uses the independent token or the current chat key.",
                comment: ""
            )
        )
        .font(.footnote)
        .foregroundStyle(.secondary)

        Text(
            NSLocalizedString(
                "Use a read-only endpoint. Balance = (balance field − optional deduction) ÷ divisor. A nonempty currency field overrides the static currency.",
                comment: ""
            )
        )
        .font(.footnote)
        .foregroundStyle(.secondary)

        Label(
            NSLocalizedString(
                "balance.intro.guideTip",
                value: "Tip: Open Page Guide on this screen and describe your provider or paste a sample JSON response to fill in the draft automatically.",
                comment: ""
            ),
            systemImage: "sparkles"
        )
        .font(.footnote)
        .foregroundStyle(.secondary)

        VStack(alignment: .leading, spacing: 10) {
            Text(
                NSLocalizedString(
                    "balance.intro.examplesHeader",
                    value: "Common Platform Reference",
                    comment: ""
                )
            )
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)

            #if os(watchOS)
            ForEach(ProviderBalanceKnowledge.examples) { example in
                exampleCard(example)
            }
            #else
            ForEach(Array(ProviderBalanceKnowledge.examples.enumerated()), id: \.element.id) { index, example in
                if index > 0 {
                    Divider()
                }
                exampleCard(example)
            }
            #endif
        }
        .padding(.vertical, 4)

        Text(
            NSLocalizedString(
                "Use Bearer authentication for these examples. New API token quota uses the chat key; account quota uses a separate access token and a New-Api-User header containing your numeric user ID. The example assumes 500,000 units per USD.",
                comment: ""
            )
        )
        .font(.footnote)
        .foregroundStyle(.secondary)

        Text(
            NSLocalizedString(
                "For Moonshot and SiliconFlow choose CNY in China or USD internationally. OpenRouter requires a management key. OpenAI, Google Gemini and Anthropic do not offer a remaining-balance endpoint for ordinary chat keys.",
                comment: ""
            )
        )
        .font(.footnote)
        .foregroundStyle(.secondary)
    }

    private func exampleCard(_ example: ProviderBalanceKnowledge.Example) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: example.platform)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)

            Text(verbatim: "GET \(example.url)")
                .font(.caption.monospaced())
                .foregroundStyle(.primary)
                #if !os(watchOS)
                .textSelection(.enabled)
                #endif

            exampleParameterRow(title: BalanceGuideField.balance.title, value: example.path)
            if !example.deduction.isEmpty {
                exampleParameterRow(title: BalanceGuideField.deducted.title, value: example.deduction)
            }
            exampleParameterRow(title: BalanceGuideField.divisor.title, value: example.divisor)
            if !example.currency.isEmpty {
                exampleParameterRow(title: BalanceGuideField.currency.title, value: example.currency)
            }
            if !example.currencyPath.isEmpty {
                exampleParameterRow(title: BalanceGuideField.currencyPath.title, value: example.currencyPath)
            }
        }
    }

    @ViewBuilder
    private func exampleParameterRow(title: String, value: String) -> some View {
        #if os(watchOS)
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(verbatim: value)
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
        }
        #else
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(verbatim: value)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
        #endif
    }
}
