import SwiftUI

extension RoleplayGroupEditorView {
    @ViewBuilder
    var settingsSection: some View {
        Section {
            Picker(RoleplayGroupText.strategy, selection: $draft.settings.activationStrategy) {
                Text(RoleplayGroupText.natural).tag(RoleplayGroupActivationStrategy.natural)
                Text(RoleplayGroupText.list).tag(RoleplayGroupActivationStrategy.list)
                Text(RoleplayGroupText.manual).tag(RoleplayGroupActivationStrategy.manual)
                Text(RoleplayGroupText.pooled).tag(RoleplayGroupActivationStrategy.pooled)
            }

            if draft.settings.activationStrategy != .manual {
                Toggle(RoleplayGroupText.selfReplies, isOn: $draft.settings.allowSelfResponses)
            }

            Picker(RoleplayGroupText.mode, selection: $draft.settings.generationMode) {
                Text(RoleplayGroupText.swap).tag(RoleplayGroupGenerationMode.swap)
                Text(RoleplayGroupText.append).tag(RoleplayGroupGenerationMode.append)
                Text(RoleplayGroupText.all).tag(RoleplayGroupGenerationMode.appendIncludeDisabled)
            }
        } header: {
            Text(RoleplayGroupText.strategy)
        } footer: {
            Text(strategyFooterText)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }

        Section(RoleplayGroupText.displayAndOpeningSection) {
            Toggle(RoleplayGroupText.seed, isOn: $draft.settings.seedGreetingsOnNewChat)
            Toggle(RoleplayGroupText.hideMuted, isOn: $draft.settings.hideMutedAvatars)
            Stepper(value: $draft.settings.autoModeDelaySeconds, in: 1...999) {
                LabeledContent(RoleplayGroupText.delay, value: draft.settings.autoModeDelaySeconds.formatted())
            }
        }

        Section {
            NavigationLink {
                RoleplayGroupAdvancedPromptsView(
                    contextID: sessionID ?? draft.id,
                    settings: $draft.settings,
                    wrap: wrap
                )
            } label: {
                Label(RoleplayGroupText.advancedPrompts, systemImage: "slider.horizontal.below.text.and.square.filled")
            }
        }
    }

    private var strategyFooterText: String {
        switch draft.settings.activationStrategy {
        case .natural: return RoleplayGroupText.strategyNaturalFooter
        case .list: return RoleplayGroupText.strategyListFooter
        case .manual: return RoleplayGroupText.strategyManualFooter
        case .pooled: return RoleplayGroupText.strategyPooledFooter
        }
    }

    var guideSettings: [GuidePageSetting] {
        var fields: [GuidePageSetting] = [
            .readOnly("requires_save", label: NSLocalizedString("修改后需要保存", comment: ""), value: { .bool(true) }),
            .string("name", label: NSLocalizedString("名称", comment: ""), get: { draft.name }, set: { draft.name = $0 }),
            .json(
                "members",
                label: RoleplayGroupText.members,
                schema: .dictionary(["type": .string("array")]),
                get: {
                    .array(draft.characterIDs.map { id in
                        .dictionary([
                            "id": .string(id.uuidString),
                            "muted": .bool(mutedIDs.contains(id)),
                            "talkativeness": draft.settings.talkativenessOverrides[id].map(JSONValue.double) ?? .null
                        ])
                    })
                },
                normalize: { value in
                    _ = try parsedMembers(value)
                    return value
                },
                set: { value in
                    let members = try parsedMembers(value)
                    draft.characterIDs = members.map(\.0)
                    draft.settings.disabledCharacterIDs = members.filter(\.1).map(\.0)
                    memberIDs = Set(draft.characterIDs)
                    mutedIDs = Set(draft.settings.disabledCharacterIDs)
                    draft.settings.talkativenessOverrides = Dictionary(uniqueKeysWithValues: members.compactMap { id, _, chance in
                        chance.map { (id, $0) }
                    })
                }
            ),
            .integer(
                "activationStrategy",
                label: RoleplayGroupText.strategy,
                range: 0...3,
                get: { draft.settings.activationStrategy.rawValue },
                set: { if let value = RoleplayGroupActivationStrategy(rawValue: $0) { draft.settings.activationStrategy = value } }
            ),
            .integer(
                "generationMode",
                label: RoleplayGroupText.mode,
                range: 0...2,
                get: { draft.settings.generationMode.rawValue },
                set: { if let value = RoleplayGroupGenerationMode(rawValue: $0) { draft.settings.generationMode = value } }
            ),
            .integer(
                "namesBehavior",
                label: RoleplayGroupText.names,
                range: -1...1,
                get: { draft.settings.namesBehavior.rawValue },
                set: { if let value = RoleplayGroupNamesBehavior(rawValue: $0) { draft.settings.namesBehavior = value } }
            ),
            .bool("allowSelfResponses", label: RoleplayGroupText.selfReplies, get: { draft.settings.allowSelfResponses }, set: { draft.settings.allowSelfResponses = $0 }),
            .bool("hideMutedAvatars", label: RoleplayGroupText.hideMuted, get: { draft.settings.hideMutedAvatars }, set: { draft.settings.hideMutedAvatars = $0 }),
            .bool("seedGreetingsOnNewChat", label: RoleplayGroupText.seed, get: { draft.settings.seedGreetingsOnNewChat }, set: { draft.settings.seedGreetingsOnNewChat = $0 }),
            .integer("autoModeDelaySeconds", label: RoleplayGroupText.delay, range: 1...999, get: { draft.settings.autoModeDelaySeconds }, set: { draft.settings.autoModeDelaySeconds = $0 }),
            .string("generationModeJoinPrefix", label: RoleplayGroupText.prefix, get: { draft.settings.generationModeJoinPrefix }, set: { draft.settings.generationModeJoinPrefix = $0 }),
            .string("generationModeJoinSuffix", label: RoleplayGroupText.suffix, get: { draft.settings.generationModeJoinSuffix }, set: { draft.settings.generationModeJoinSuffix = $0 }),
            .string("scenarioOverride", label: RoleplayGroupText.scenario, get: { draft.settings.scenarioOverride }, set: { draft.settings.scenarioOverride = $0 }),
            .string("messageExamplesOverride", label: RoleplayGroupText.examples, get: { draft.settings.messageExamplesOverride }, set: { draft.settings.messageExamplesOverride = $0 }),
            .string("newGroupChatPrompt", label: RoleplayGroupText.opening, get: { draft.settings.newGroupChatPrompt }, set: { draft.settings.newGroupChatPrompt = $0 }),
            .string("groupNudgePrompt", label: RoleplayGroupText.nudge, get: { draft.settings.groupNudgePrompt }, set: { draft.settings.groupNudgePrompt = $0 })
        ]
        if sessionID == nil {
            fields.append(.bool("favorite", label: NSLocalizedString("收藏", comment: ""), get: { draft.isFavorite }, set: { draft.isFavorite = $0 }))
        } else {
            fields.append(.string("group_id", label: RoleplayGroupText.apply, allowedValues: presetIDs, get: { sourceID?.uuidString ?? "" }, set: { raw in
                if let group = presets.first(where: { $0.id == UUID(uuidString: raw) }) { applyPreset(group) }
                else if raw.isEmpty { sourceID = nil }
            }))
        }
        return fields
    }

    private func parsedMembers(_ value: JSONValue) throws -> [(UUID, Bool, Double?)] {
        guard case .array(let entries) = value else { throw GuideError.invalidToolArguments }
        var seen = Set<UUID>()
        return try entries.map { item in
            guard case .dictionary(let row) = item, case .string(let raw) = row["id"],
                  let id = UUID(uuidString: raw), cardsByID[id] != nil, seen.insert(id).inserted,
                  case .bool(let muted) = row["muted"] else { throw GuideError.invalidToolArguments }
            let chance: Double?
            switch row["talkativeness"] {
            case .double(let v): chance = v
            case .int(let v): chance = Double(v)
            case .null, nil: chance = nil
            default: throw GuideError.invalidToolArguments
            }
            if let chance, !(0...1).contains(chance) { throw GuideError.invalidToolArguments }
            return (id, muted, chance)
        }
    }
}

struct RoleplayGroupMemberPickerView: View {
    let contextID: UUID
    let cards: [RoleplayCharacter]
    @Binding var selectedIDs: [UUID]
    let onToggleMember: (UUID) -> Void
    let wrap: RoleplayGroupPageWrapper

    @State private var query = ""
    @State private var filteredCards: [RoleplayCharacter] = []

    var body: some View {
        let selectedSet = Set(selectedIDs)
        #if os(watchOS)
        let avatarSize: CGFloat = 22
        #else
        let avatarSize: CGFloat = 28
        #endif

        return wrap(AnyView(List {
            if cards.isEmpty {
                Text(RoleplayGroupText.noCardsAvailable)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(filteredCards) { card in
                    let isSelected = selectedSet.contains(card.id)
                    Button {
                        onToggleMember(card.id)
                    } label: {
                        HStack {
                            ChatAvatarImage(fileName: card.avatarFileName, size: avatarSize)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(card.name)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                if !card.creator.isEmpty {
                                    Text(card.creator)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        #if !os(watchOS)
        .searchable(text: $query, prompt: NSLocalizedString("搜索", comment: ""))
        #endif
        .navigationTitle(RoleplayGroupText.selectMembersTitle)
        .onAppear {
            filteredCards = cards
        }
        .task(id: query) {
            let allCards = cards
            let searchQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
            let matched = await Task.detached {
                guard !searchQuery.isEmpty else { return allCards }
                return allCards.filter { card in
                    card.name.localizedStandardContains(searchQuery)
                        || card.creator.localizedStandardContains(searchQuery)
                        || card.tags.contains { $0.localizedStandardContains(searchQuery) }
                }
            }.value
            if !Task.isCancelled {
                filteredCards = matched
            }
        }
        .guideSettingsPageContext(
            id: GuidePageID(rawValue: "roleplay-group-member-picker-\(contextID)"),
            title: RoleplayGroupText.selectMembersTitle,
            documents: [.init(id: "roleplay", title: "Roleplay")],
            settings: [
                .readOnly("requires_parent_save", label: NSLocalizedString("修改后需要保存", comment: ""), value: { .bool(true) }),
                .readOnly("available_characters", label: NSLocalizedString("角色卡", comment: ""), value: {
                    .array(cards.map { .dictionary(["id": .string($0.id.uuidString), "name": .string($0.name)]) })
                }),
                .readOnly("selected_character_ids", label: RoleplayGroupText.members, value: {
                    .array(selectedIDs.map { .string($0.uuidString) })
                })
            ]
        )))
    }
}

struct RoleplayGroupMemberSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    let contextID: UUID
    let card: RoleplayCharacter
    @Binding var isMuted: Bool
    @Binding var talkativenessOverride: Double?
    let canMoveUp: Bool
    let canMoveDown: Bool
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onRemove: () -> Void
    let wrap: RoleplayGroupPageWrapper

    private var effectiveTalkativeness: Double {
        talkativenessOverride ?? card.talkativeness
    }

    var body: some View {
        wrap(AnyView(Form {
            Section {
                Toggle(RoleplayGroupText.muted, isOn: $isMuted)

                Stepper(
                    value: Binding(
                        get: { effectiveTalkativeness },
                        set: { talkativenessOverride = min(1, max(0, $0)) }
                    ),
                    in: 0...1,
                    step: 0.05
                ) {
                    LabeledContent(RoleplayGroupText.chance, value: effectiveTalkativeness.formatted(.percent))
                }

                Button(RoleplayGroupText.cardChance) {
                    talkativenessOverride = nil
                }
                .disabled(talkativenessOverride == nil)
            } footer: {
                Text(RoleplayGroupText.mutedFooter)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section(RoleplayGroupText.orderSection) {
                Button {
                    onMoveUp()
                } label: {
                    Label(RoleplayGroupText.up, systemImage: "arrow.up")
                }
                .disabled(!canMoveUp)

                Button {
                    onMoveDown()
                } label: {
                    Label(RoleplayGroupText.down, systemImage: "arrow.down")
                }
                .disabled(!canMoveDown)
            }

            Section {
                Button(role: .destructive) {
                    onRemove()
                    dismiss()
                } label: {
                    Label(RoleplayGroupText.removeFromGroup, systemImage: "person.badge.minus")
                }
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        .navigationTitle(card.name)
        .guideSettingsPageContext(
            id: GuidePageID(rawValue: "roleplay-group-member-\(contextID)-\(card.id)"),
            title: card.name,
            documents: [.init(id: "roleplay", title: "Roleplay")],
            settings: [
                .readOnly("requires_parent_save", label: NSLocalizedString("修改后需要保存", comment: ""), value: { .bool(true) }),
                .bool("muted", label: RoleplayGroupText.muted, get: { isMuted }, set: { isMuted = $0 }),
                .double(
                    "talkativeness",
                    label: RoleplayGroupText.chance,
                    range: 0...1,
                    get: { effectiveTalkativeness },
                    set: { talkativenessOverride = min(1, max(0, $0)) }
                ),
                .readOnly("uses_custom_talkativeness", label: RoleplayGroupText.cardChance, value: { .bool(talkativenessOverride != nil) })
            ]
        )))
    }
}

struct RoleplayGroupAdvancedPromptsView: View {
    let contextID: UUID
    @Binding var settings: RoleplayGroupSettings
    let wrap: RoleplayGroupPageWrapper

    private static let defaultSettings = RoleplayGroupSettings()

    private var hasDefaultGuidancePrompts: Bool {
        settings.newGroupChatPrompt == Self.defaultSettings.newGroupChatPrompt
            && settings.groupNudgePrompt == Self.defaultSettings.groupNudgePrompt
    }

    var body: some View {
        wrap(AnyView(Form {
            Section {
                Picker(RoleplayGroupText.names, selection: $settings.namesBehavior) {
                    Text(RoleplayGroupText.noNames).tag(RoleplayGroupNamesBehavior.none)
                    Text(RoleplayGroupText.speakerNames).tag(RoleplayGroupNamesBehavior.default)
                    Text(RoleplayGroupText.everyone).tag(RoleplayGroupNamesBehavior.content)
                }
            } footer: {
                Text(RoleplayGroupText.namesFooter)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section {
                if settings.generationMode == .swap {
                    Text(RoleplayGroupText.joinSwapHint)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    TextField(RoleplayGroupText.prefix, text: $settings.generationModeJoinPrefix, axis: .vertical)
                    TextField(RoleplayGroupText.suffix, text: $settings.generationModeJoinSuffix, axis: .vertical)
                }
            } header: {
                Text(RoleplayGroupText.joinFormatSection)
            } footer: {
                if settings.generationMode != .swap {
                    Text(RoleplayGroupText.joinMacrosFooter)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                TextField(RoleplayGroupText.scenario, text: $settings.scenarioOverride, axis: .vertical)
                TextField(RoleplayGroupText.examples, text: $settings.messageExamplesOverride, axis: .vertical)
            } header: {
                Text(NSLocalizedString("提示词覆盖", comment: ""))
            } footer: {
                Text(RoleplayGroupText.overrideFooter)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section(RoleplayGroupText.promptsSection) {
                TextField(RoleplayGroupText.opening, text: $settings.newGroupChatPrompt, axis: .vertical)
                TextField(RoleplayGroupText.nudge, text: $settings.groupNudgePrompt, axis: .vertical)
                Button(RoleplayGroupText.restoreDefaultPrompts) {
                    settings.newGroupChatPrompt = Self.defaultSettings.newGroupChatPrompt
                    settings.groupNudgePrompt = Self.defaultSettings.groupNudgePrompt
                }
                .disabled(hasDefaultGuidancePrompts)
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        .navigationTitle(RoleplayGroupText.advancedPrompts)
        .guideSettingsPageContext(
            id: GuidePageID(rawValue: "roleplay-group-advanced-\(contextID)"),
            title: RoleplayGroupText.advancedPrompts,
            documents: [.init(id: "roleplay", title: "Roleplay")],
            settings: [
                .readOnly("requires_parent_save", label: NSLocalizedString("修改后需要保存", comment: ""), value: { .bool(true) }),
                .readOnly("generation_mode", label: RoleplayGroupText.mode, value: { .int(settings.generationMode.rawValue) }),
                .integer(
                    "namesBehavior",
                    label: RoleplayGroupText.names,
                    range: -1...1,
                    get: { settings.namesBehavior.rawValue },
                    set: { if let value = RoleplayGroupNamesBehavior(rawValue: $0) { settings.namesBehavior = value } }
                ),
                .string("generationModeJoinPrefix", label: RoleplayGroupText.prefix, get: { settings.generationModeJoinPrefix }, set: { settings.generationModeJoinPrefix = $0 }),
                .string("generationModeJoinSuffix", label: RoleplayGroupText.suffix, get: { settings.generationModeJoinSuffix }, set: { settings.generationModeJoinSuffix = $0 }),
                .string("scenarioOverride", label: RoleplayGroupText.scenario, get: { settings.scenarioOverride }, set: { settings.scenarioOverride = $0 }),
                .string("messageExamplesOverride", label: RoleplayGroupText.examples, get: { settings.messageExamplesOverride }, set: { settings.messageExamplesOverride = $0 }),
                .string("newGroupChatPrompt", label: RoleplayGroupText.opening, get: { settings.newGroupChatPrompt }, set: { settings.newGroupChatPrompt = $0 }),
                .string("groupNudgePrompt", label: RoleplayGroupText.nudge, get: { settings.groupNudgePrompt }, set: { settings.groupNudgePrompt = $0 })
            ]
        )))
    }
}
