import SwiftUI

public struct RoleplayCharacterGroupFields: View {
    @Binding private var card: RoleplayCharacter
    private let wrap: RoleplayGroupPageWrapper

    public init(card: Binding<RoleplayCharacter>, wrap: RoleplayGroupPageWrapper = .identity) {
        _card = card
        self.wrap = wrap
    }

    public init(card: Binding<RoleplayCharacter>, wrap: @escaping @MainActor @Sendable (AnyView) -> AnyView) {
        self.init(card: card, wrap: RoleplayGroupPageWrapper(wrap))
    }

    public var body: some View {
        Section(RoleplayGroupText.group) {
            Stepper(value: $card.talkativeness, in: 0...1, step: 0.05) {
                LabeledContent(RoleplayGroupText.chance, value: card.talkativeness.formatted(.percent))
            }
        }

        Section {
            ForEach(Array(card.groupOnlyGreetings.indices), id: \.self) { index in
                NavigationLink {
                    RoleplayCharacterGroupGreetingEditor(
                        characterID: card.id,
                        index: index,
                        greetings: $card.groupOnlyGreetings,
                        wrap: wrap
                    )
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(format: RoleplayGroupText.greetingItemTitleFormat, index + 1))
                        let preview = card.groupOnlyGreetings[index].trimmingCharacters(in: .whitespacesAndNewlines)
                        if preview.isEmpty {
                            Text(RoleplayGroupText.emptyGreetingPreview)
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        } else {
                            Text(preview)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                }
            }
            .onDelete { offsets in
                card.groupOnlyGreetings.remove(atOffsets: offsets)
            }
            .onMove { source, destination in
                card.groupOnlyGreetings.move(fromOffsets: source, toOffset: destination)
            }

            Button {
                card.groupOnlyGreetings.append("")
            } label: {
                Label(NSLocalizedString("新增开场白", comment: ""), systemImage: "plus")
            }
        } header: {
            Text(RoleplayGroupText.greetings)
        } footer: {
            Text(RoleplayGroupText.greetingsFooter)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }

        Section {
            TextField(RoleplayGroupText.depthPrompt, text: $card.depthPrompt.prompt, axis: .vertical)
            Stepper(
                value: Binding(
                    get: { min(100, max(0, card.depthPrompt.depth)) },
                    set: { card.depthPrompt.depth = min(100, max(0, $0)) }
                ),
                in: 0...100
            ) {
                LabeledContent(RoleplayGroupText.depth, value: min(100, max(0, card.depthPrompt.depth)).formatted())
            }
            Picker(NSLocalizedString("角色", comment: ""), selection: $card.depthPrompt.role) {
                Text(NSLocalizedString("系统", comment: "")).tag(RoleplayDepthPromptRole.system)
                Text(NSLocalizedString("用户", comment: "")).tag(RoleplayDepthPromptRole.user)
                Text(NSLocalizedString("助手", comment: "")).tag(RoleplayDepthPromptRole.assistant)
            }
        } header: {
            Text(RoleplayGroupText.depthPrompt)
        } footer: {
            Text(RoleplayGroupText.depthFooter)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    public static func profileGuide(
        _ card: Binding<RoleplayCharacter>,
        tags: Binding<String>,
        variables: Binding<String>,
        greetings: Binding<[String]>
    ) -> [GuidePageSetting] {
        func field(_ key: String, _ title: String, _ path: WritableKeyPath<RoleplayCharacter, String>) -> GuidePageSetting {
            .string(key, label: title, get: { card.wrappedValue[keyPath: path] }, set: { card.wrappedValue[keyPath: path] = $0 })
        }
        return [
            field("name", NSLocalizedString("名称", comment: ""), \.name),
            field("creator", NSLocalizedString("作者", comment: ""), \.creator),
            field("version", NSLocalizedString("版本", comment: ""), \.characterVersion),
            field("description", NSLocalizedString("角色描述", comment: ""), \.description),
            field("personality", NSLocalizedString("性格摘要", comment: ""), \.personality),
            field("scenario", NSLocalizedString("场景", comment: ""), \.scenario),
            field("first_message", NSLocalizedString("首条消息", comment: ""), \.firstMessage),
            field("examples", NSLocalizedString("示例对话", comment: ""), \.messageExamples),
            field("system_prompt", NSLocalizedString("系统提示词", comment: ""), \.systemPrompt),
            field("post_history", NSLocalizedString("历史后指令", comment: ""), \.postHistoryInstructions),
            field("creator_notes", NSLocalizedString("创作者备注", comment: ""), \.creatorNotes),
            .string("tags", label: NSLocalizedString("标签（逗号分隔）", comment: ""), get: { tags.wrappedValue }, set: { tags.wrappedValue = $0 }),
            .string("initial_variables", label: NSLocalizedString("初始变量", comment: ""), get: { variables.wrappedValue }, set: { variables.wrappedValue = $0 }),
            .json(
                "alternate_greetings",
                label: NSLocalizedString("候选开场白", comment: ""),
                schema: .dictionary(["type": .string("array")]),
                get: { .array(greetings.wrappedValue.map(JSONValue.string)) },
                normalize: { value in
                    guard case .array(let rows) = value, rows.allSatisfy({ if case .string = $0 { true } else { false } }) else {
                        throw GuideError.invalidToolArguments
                    }
                    return value
                },
                set: { value in
                    guard case .array(let rows) = value else { throw GuideError.invalidToolArguments }
                    greetings.wrappedValue = rows.compactMap { if case .string(let line) = $0 { line } else { nil } }
                }
            )
        ] + guide(card)
    }

    public static func guide(_ card: Binding<RoleplayCharacter>) -> [GuidePageSetting] {
        [
            .readOnly("requires_save", label: NSLocalizedString("修改后需要保存", comment: ""), value: { .bool(true) }),
            .double("talkativeness", label: RoleplayGroupText.chance, range: 0...1, get: { card.wrappedValue.talkativeness }, set: { card.wrappedValue.talkativeness = $0 }),
            .json(
                "group_only_greetings",
                label: RoleplayGroupText.greetings,
                schema: .dictionary(["type": .string("array")]),
                get: { .array(card.wrappedValue.groupOnlyGreetings.map(JSONValue.string)) },
                normalize: { value in
                    guard case .array(let rows) = value, rows.allSatisfy({ if case .string = $0 { true } else { false } }) else {
                        throw GuideError.invalidToolArguments
                    }
                    return value
                },
                set: { value in
                    guard case .array(let rows) = value else { throw GuideError.invalidToolArguments }
                    card.wrappedValue.groupOnlyGreetings = rows.compactMap { if case .string(let s) = $0 { s } else { nil } }
                }
            ),
            .string("depth_prompt", label: RoleplayGroupText.depthPrompt, get: { card.wrappedValue.depthPrompt.prompt }, set: { card.wrappedValue.depthPrompt.prompt = $0 }),
            .integer(
                "depth",
                label: RoleplayGroupText.depth,
                range: 0...100,
                get: { min(100, max(0, card.wrappedValue.depthPrompt.depth)) },
                set: { card.wrappedValue.depthPrompt.depth = min(100, max(0, $0)) }
            ),
            .string(
                "depth_role",
                label: NSLocalizedString("角色", comment: ""),
                allowedValues: ["system", "user", "assistant"],
                get: { card.wrappedValue.depthPrompt.role.rawValue },
                set: { if let role = RoleplayDepthPromptRole(rawValue: $0) { card.wrappedValue.depthPrompt.role = role } }
            )
        ]
    }
}

private struct RoleplayCharacterGroupGreetingEditor: View {
    @Environment(\.dismiss) private var dismiss
    let characterID: UUID
    let index: Int
    @Binding var greetings: [String]
    let wrap: RoleplayGroupPageWrapper

    private var titleText: String {
        String(format: RoleplayGroupText.greetingItemTitleFormat, index + 1)
    }

    private var textBinding: Binding<String> {
        Binding(
            get: { greetings.indices.contains(index) ? greetings[index] : "" },
            set: { newValue in
                if greetings.indices.contains(index) {
                    greetings[index] = newValue
                }
            }
        )
    }

    var body: some View {
        wrap(AnyView(Form {
            Section {
                #if os(watchOS)
                TextField(titleText, text: textBinding, axis: .vertical)
                #else
                TextEditor(text: textBinding)
                    .frame(minHeight: 200)
                    .accessibilityLabel(titleText)
                #endif
            } footer: {
                Text(NSLocalizedString("修改保留为草稿，点击保存后生效。", comment: ""))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if greetings.indices.contains(index) {
                Section {
                    Button(role: .destructive) {
                        if greetings.indices.contains(index) {
                            greetings.remove(at: index)
                        }
                        dismiss()
                    } label: {
                        Label(NSLocalizedString("删除此开场白", comment: ""), systemImage: "trash")
                    }
                }
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        .navigationTitle(titleText)
        .guideSettingsPageContext(
            id: GuidePageID(rawValue: "roleplay-character-group-greeting-\(characterID)-\(index)"),
            title: titleText,
            documents: [.init(id: "roleplay", title: "Roleplay")],
            settings: [
                .readOnly("requires_parent_save", label: NSLocalizedString("修改后需要保存", comment: ""), value: { .bool(true) }),
                .string("content", label: RoleplayGroupText.greetings, get: { textBinding.wrappedValue }, set: { textBinding.wrappedValue = $0 })
            ]
        )))
    }
}

public struct RoleplayCharacterGroupDetail: View {
    let card: RoleplayCharacter
    public init(card: RoleplayCharacter) { self.card = card }

    public var body: some View {
        Section(RoleplayGroupText.group) {
            LabeledContent(RoleplayGroupText.chance, value: card.talkativeness.formatted(.percent))

            if !card.groupOnlyGreetings.isEmpty {
                LabeledContent(RoleplayGroupText.greetings, value: card.groupOnlyGreetings.count.formatted())
                ForEach(Array(card.groupOnlyGreetings.prefix(3).enumerated()), id: \.offset) { _, greeting in
                    let trimmed = greeting.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        Text(trimmed)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                    }
                }
            }

            let trimmedPrompt = card.depthPrompt.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedPrompt.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(RoleplayGroupText.depthPrompt)
                        .font(.subheadline)
                    Text(trimmedPrompt)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
                LabeledContent(RoleplayGroupText.depth, value: card.depthPrompt.depth.formatted())
                LabeledContent(NSLocalizedString("角色", comment: ""), value: depthRoleName)
            }
        }
    }

    private var depthRoleName: String {
        switch card.depthPrompt.role {
        case .user: NSLocalizedString("用户", value: "User", comment: "")
        case .assistant: NSLocalizedString("助手", value: "Assistant", comment: "")
        case .system: NSLocalizedString("系统", value: "System", comment: "")
        }
    }

    public static func guide(_ card: RoleplayCharacter) -> GuidePageSetting {
        .readOnly("group_card", label: RoleplayGroupText.group, value: {
            .dictionary([
                "talkativeness": .double(card.talkativeness),
                "group_only_greetings": .array(card.groupOnlyGreetings.map(JSONValue.string)),
                "depth_prompt": .string(card.depthPrompt.prompt),
                "depth": .int(card.depthPrompt.depth),
                "role": .string(card.depthPrompt.role.rawValue)
            ])
        })
    }
}
