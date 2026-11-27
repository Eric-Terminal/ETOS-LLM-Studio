import SwiftUI

public struct RoleplayGroupEditorView: View {
    @Environment(\.dismiss) private var dismiss
    let sessionID: UUID?
    let originalGroup: RoleplayGroup?
    let initialBinding: SessionRoleplayBinding?
    let showsCancelButton: Bool
    let applyDraft: ((SessionRoleplayBinding) -> Void)?
    let wrap: RoleplayGroupPageWrapper

    @State var originalBinding: SessionRoleplayBinding?
    @State var draft: RoleplayGroup
    @State var sourceID: UUID?
    @State var cards: [RoleplayCharacter] = []
    @State var cardsByID: [UUID: RoleplayCharacter] = [:]
    @State var presets: [RoleplayGroup] = []
    @State var presetIDs: [String] = []
    @State var memberIDs = Set<UUID>()
    @State var mutedIDs = Set<UUID>()
    @State private var loaded = false
    @State private var busy = false
    @State private var savedPresetBanner = false
    @State private var error: String?

    public init(
        group: RoleplayGroup?,
        showsCancelButton: Bool = false,
        wrap: RoleplayGroupPageWrapper = .identity
    ) {
        self.wrap = wrap
        self.showsCancelButton = showsCancelButton
        sessionID = nil
        originalGroup = group
        initialBinding = nil
        applyDraft = nil
        _draft = State(initialValue: group ?? RoleplayGroup(name: ""))
    }

    public init(
        group: RoleplayGroup?,
        showsCancelButton: Bool = false,
        wrap: @escaping @MainActor @Sendable (AnyView) -> AnyView
    ) {
        self.init(group: group, showsCancelButton: showsCancelButton, wrap: RoleplayGroupPageWrapper(wrap))
    }

    public init(
        sessionID: UUID,
        draft: SessionRoleplayBinding? = nil,
        showsCancelButton: Bool = false,
        applyDraft: ((SessionRoleplayBinding) -> Void)? = nil,
        wrap: RoleplayGroupPageWrapper = .identity
    ) {
        self.sessionID = sessionID
        self.wrap = wrap
        self.showsCancelButton = showsCancelButton
        self.applyDraft = applyDraft
        initialBinding = draft
        originalGroup = nil
        _draft = State(initialValue: RoleplayGroup(name: ""))
    }

    public init(
        sessionID: UUID,
        draft: SessionRoleplayBinding? = nil,
        showsCancelButton: Bool = false,
        applyDraft: ((SessionRoleplayBinding) -> Void)? = nil,
        wrap: @escaping @MainActor @Sendable (AnyView) -> AnyView
    ) {
        self.init(
            sessionID: sessionID,
            draft: draft,
            showsCancelButton: showsCancelButton,
            applyDraft: applyDraft,
            wrap: RoleplayGroupPageWrapper(wrap)
        )
    }

    private var canSavePrimary: Bool {
        guard loaded, !busy else { return false }
        if sessionID != nil { return true }
        return !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !draft.characterIDs.isEmpty
    }

    private var editorTitle: String {
        if sessionID != nil { return RoleplayGroupText.group }
        return originalGroup == nil ? RoleplayGroupText.newGroup : RoleplayGroupText.group
    }

    public var body: some View {
        wrap(AnyView(Form {
            if loaded {
                if sessionID != nil {
                    sessionPresetSection
                } else {
                    presetIdentitySection
                }

                membersSection
                settingsSection

                if sessionID != nil {
                    sessionPresetSaveAsSection
                }

                #if os(watchOS)
                Section {
                    Button {
                        save(copy: false)
                    } label: {
                        Label(NSLocalizedString("保存", comment: ""), systemImage: "checkmark")
                    }
                    .disabled(!canSavePrimary)
                } footer: {
                    Text(NSLocalizedString("修改保留为草稿，点击保存后生效。", comment: ""))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                #else
                Section {
                    EmptyView()
                } footer: {
                    Text(NSLocalizedString("修改保留为草稿，点击保存后生效。", comment: ""))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                #endif
            } else {
                ProgressView()
            }

            if let error {
                Section {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        .disabled(busy)
        .navigationTitle(editorTitle)
        #if !os(watchOS)
        .toolbar {
            if showsCancelButton {
                ToolbarItem(placement: .cancellationAction) {
                    Button(NSLocalizedString("取消", comment: "")) {
                        dismiss()
                    }
                    .disabled(busy)
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(NSLocalizedString("保存", comment: "")) {
                    save(copy: false)
                }
                .disabled(!canSavePrimary)
            }
        }
        #endif
        .task { await load() }
        .guideSettingsPageContext(
            id: GuidePageID(rawValue: "roleplay-group-editor-\(sessionID ?? draft.id)"),
            title: editorTitle,
            documents: [.init(id: "roleplay", title: "Roleplay")],
            settings: loaded && !busy ? guideSettings : []
        )))
    }

    @ViewBuilder
    private var presetIdentitySection: some View {
        Section {
            TextField(NSLocalizedString("名称", comment: ""), text: $draft.name)
            Toggle(NSLocalizedString("收藏", comment: ""), isOn: $draft.isFavorite)
            if let existing = originalGroup {
                NavigationLink {
                    wrap(AnyView(ChatAvatarEditorView(target: .group(existing.id))))
                } label: {
                    HStack {
                        Text(NSLocalizedString("avatar.set", value: "Set Avatar", comment: ""))
                        Spacer()
                        RoleplayGroupAvatar(groupID: existing.id, size: 24)
                    }
                }
                #if !os(watchOS)
                if !existing.characterIDs.isEmpty {
                    Button {
                        error = nil
                        Task {
                            do {
                                _ = try await Task.detached {
                                    try await ChatService.shared.createRoleplayGroupSession(existing)
                                }.value
                                dismiss()
                            } catch {
                                self.error = error.localizedDescription
                            }
                        }
                    } label: {
                        Label(RoleplayGroupText.start, systemImage: "bubble.left.and.bubble.right")
                    }
                }
                #endif
            }
        }
    }

    @ViewBuilder
    private var sessionPresetSection: some View {
        if !presets.isEmpty {
            Section {
                #if os(watchOS)
                NavigationLink {
                    RoleplayGroupPresetPickerView(
                        presets: presets,
                        selectedGroupID: sourceID,
                        onSelect: { selected in
                            if let selected {
                                applyPreset(selected)
                            } else {
                                sourceID = nil
                            }
                        },
                        wrap: wrap
                    )
                } label: {
                    HStack {
                        Text(RoleplayGroupText.apply)
                        Spacer()
                        Text(presets.first(where: { $0.id == sourceID })?.name ?? RoleplayGroupText.customSetup)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                #else
                Menu {
                    Button {
                        sourceID = nil
                    } label: {
                        Label(
                            RoleplayGroupText.customSetup,
                            systemImage: sourceID == nil ? "checkmark" : "slider.horizontal.3"
                        )
                    }
                    Divider()
                    ForEach(presets) { group in
                        Button {
                            applyPreset(group)
                        } label: {
                            Label(
                                group.name,
                                systemImage: sourceID == group.id ? "checkmark" : "person.3"
                            )
                        }
                    }
                } label: {
                    HStack {
                        Text(RoleplayGroupText.apply)
                            .foregroundStyle(.primary)
                        Spacer()
                        Text(presets.first(where: { $0.id == sourceID })?.name ?? RoleplayGroupText.customSetup)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                #endif
            }
        }
    }

    @ViewBuilder
    private var sessionPresetSaveAsSection: some View {
        Section {
            TextField(NSLocalizedString("名称", comment: ""), text: $draft.name)
            Button {
                save(copy: true)
            } label: {
                HStack {
                    Label(RoleplayGroupText.saveAs, systemImage: "plus.square.on.square")
                    if savedPresetBanner {
                        Spacer()
                        Label(RoleplayGroupText.savedPresetNotice, systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                }
            }
            .disabled(busy || draft.characterIDs.isEmpty)
        }
    }

    @ViewBuilder
    var membersSection: some View {
        Section {
            if draft.characterIDs.isEmpty {
                Text(RoleplayGroupText.noMembers)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(draft.characterIDs, id: \.self) { id in
                    if let card = cardsByID[id] {
                        memberRow(card: card)
                    }
                }
                .onMove { indices, newOffset in
                    draft.characterIDs.move(fromOffsets: indices, toOffset: newOffset)
                }
                .onDelete { offsets in
                    let removedIDs = offsets.map { draft.characterIDs[$0] }
                    for id in removedIDs {
                        removeMember(id)
                    }
                }
            }

            NavigationLink {
                RoleplayGroupMemberPickerView(
                    contextID: sessionID ?? draft.id,
                    cards: cards,
                    selectedIDs: $draft.characterIDs,
                    onToggleMember: toggleMemberSelection,
                    wrap: wrap
                )
            } label: {
                Label(RoleplayGroupText.addMembers, systemImage: "plus.circle")
            }
        } header: {
            Text(RoleplayGroupText.members)
        } footer: {
            Text(RoleplayGroupText.membersFooter)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func memberRow(card: RoleplayCharacter) -> some View {
        let isMuted = mutedIDs.contains(card.id)
        let effectiveChance = (draft.settings.talkativenessOverrides[card.id] ?? card.talkativeness).formatted(.percent)
        let statusText = isMuted
            ? String(format: RoleplayGroupText.mutedStatusFormat, effectiveChance)
            : String(format: RoleplayGroupText.chanceStatusFormat, effectiveChance)

        #if os(watchOS)
        let avatarSize: CGFloat = 22
        #else
        let avatarSize: CGFloat = 28
        #endif

        return NavigationLink {
            RoleplayGroupMemberSettingsView(
                contextID: sessionID ?? draft.id,
                card: card,
                isMuted: Binding(
                    get: { mutedIDs.contains(card.id) },
                    set: { setMuted($0, for: card.id) }
                ),
                talkativenessOverride: Binding(
                    get: { draft.settings.talkativenessOverrides[card.id] },
                    set: { draft.settings.talkativenessOverrides[card.id] = $0 }
                ),
                canMoveUp: draft.characterIDs.first != card.id,
                canMoveDown: draft.characterIDs.last != card.id,
                onMoveUp: { move(card.id, by: -1) },
                onMoveDown: { move(card.id, by: 1) },
                onRemove: { removeMember(card.id) },
                wrap: wrap
            )
        } label: {
            HStack {
                ChatAvatarImage(fileName: card.avatarFileName, size: avatarSize)
                VStack(alignment: .leading, spacing: 2) {
                    Text(card.name)
                        .lineLimit(1)
                    Text(statusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if isMuted {
                    Image(systemName: "speaker.slash.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(RoleplayGroupText.mutedBadge)
                }
            }
        }
        #if os(iOS)
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button {
                setMuted(!isMuted, for: card.id)
            } label: {
                Label(
                    RoleplayGroupText.muted,
                    systemImage: isMuted ? "speaker.wave.2.fill" : "speaker.slash.fill"
                )
            }
            .tint(isMuted ? .green : .orange)
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                removeMember(card.id)
            } label: {
                Label(NSLocalizedString("移除", comment: ""), systemImage: "trash")
            }
        }
        #elseif os(macOS)
        .contextMenu {
            Button {
                setMuted(!isMuted, for: card.id)
            } label: {
                Label(
                    RoleplayGroupText.muted,
                    systemImage: isMuted ? "speaker.wave.2" : "speaker.slash"
                )
            }
            Button(RoleplayGroupText.up) { move(card.id, by: -1) }
                .disabled(draft.characterIDs.first == card.id)
            Button(RoleplayGroupText.down) { move(card.id, by: 1) }
                .disabled(draft.characterIDs.last == card.id)
            Divider()
            Button(NSLocalizedString("移除", comment: ""), role: .destructive) {
                removeMember(card.id)
            }
        }
        #endif
    }

    func setMuted(_ muted: Bool, for id: UUID) {
        if muted {
            if mutedIDs.insert(id).inserted {
                draft.settings.disabledCharacterIDs.append(id)
            }
        } else {
            mutedIDs.remove(id)
            draft.settings.disabledCharacterIDs.removeAll { $0 == id }
        }
    }

    func toggleMemberSelection(_ id: UUID) {
        if memberIDs.contains(id) {
            removeMember(id)
        } else if memberIDs.insert(id).inserted {
            draft.characterIDs.append(id)
        }
    }

    func removeMember(_ id: UUID) {
        memberIDs.remove(id)
        mutedIDs.remove(id)
        draft.characterIDs.removeAll { $0 == id }
        draft.settings.disabledCharacterIDs.removeAll { $0 == id }
        draft.settings.talkativenessOverrides[id] = nil
    }

    func applyPreset(_ group: RoleplayGroup) {
        draft = group
        sourceID = group.id
        memberIDs = Set(group.characterIDs)
        mutedIDs = Set(group.settings.disabledCharacterIDs)
        savedPresetBanner = false
    }

    private func move(_ id: UUID, by distance: Int) {
        guard let i = draft.characterIDs.firstIndex(of: id), draft.characterIDs.indices.contains(i + distance) else { return }
        draft.characterIDs.swapAt(i, i + distance)
    }

    private func load() async {
        guard !loaded else { return }
        let session = sessionID, initial = initialBinding, group = originalGroup
        let result = await Task.detached {
            let store = RoleplayStore.shared
            let cards = store.loadCharacters()
            let presets = store.loadGroups()
            let original = session.flatMap(store.binding(sessionID:))
            let binding = initial ?? original
            return (
                cards,
                Dictionary(cards.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }),
                presets,
                original,
                [""] + presets.map { $0.id.uuidString },
                Set(binding?.characterIDs ?? group?.characterIDs ?? []),
                Set(binding?.groupSettings.disabledCharacterIDs ?? group?.settings.disabledCharacterIDs ?? [])
            )
        }.value
        guard !Task.isCancelled else { return }
        cards = result.0
        cardsByID = result.1
        presets = result.2
        originalBinding = result.3
        presetIDs = result.4
        memberIDs = result.5
        mutedIDs = result.6
        if let binding = initialBinding ?? originalBinding {
            draft.characterIDs = binding.characterIDs
            draft.settings = binding.groupSettings
            sourceID = binding.groupID
            draft.name = presets.first { $0.id == binding.groupID }?.name ?? ""
        }
        loaded = true
    }

    private func save(copy: Bool) {
        error = nil
        var group = draft
        let trimmedName = group.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedName.isEmpty {
            group.name = RoleplayGroupText.suggestedGroupName(ids: group.characterIDs, cardsByID: cardsByID)
        } else {
            group.name = trimmedName
        }

        let original = originalGroup
        let bound = originalBinding
        var binding = initialBinding ?? bound ?? SessionRoleplayBinding(sessionID: sessionID ?? UUID())
        binding.characterIDs = group.characterIDs
        binding.groupSettings = group.settings
        binding.groupID = group.characterIDs.isEmpty ? nil : sourceID

        if !copy, let applyDraft {
            applyDraft(binding)
            dismiss()
            return
        }

        let savedBinding = binding
        let session = sessionID
        let savedGroup = group
        busy = true
        Task {
            defer { busy = false }
            do {
                if copy {
                    let created = try await Task.detached { () -> RoleplayGroup in
                        var newGroup = savedGroup
                        newGroup.id = UUID()
                        newGroup.createdAt = Date()
                        try ChatService.shared.saveRoleplayGroup(newGroup, replacing: nil)
                        return newGroup
                    }.value
                    draft.name = created.name
                    sourceID = created.id
                    presets.append(created)
                    presetIDs = [""] + presets.map { $0.id.uuidString }
                    savedPresetBanner = true
                } else {
                    try await Task.detached {
                        let service = ChatService.shared
                        if session != nil {
                            try service.saveRoleplayBindingDraft(savedBinding, replacing: bound)
                        } else {
                            try service.saveRoleplayGroup(savedGroup, replacing: original)
                        }
                    }.value
                    dismiss()
                }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

#if os(watchOS)
private struct RoleplayGroupPresetPickerView: View {
    @Environment(\.dismiss) private var dismiss
    let presets: [RoleplayGroup]
    let selectedGroupID: UUID?
    let onSelect: (RoleplayGroup?) -> Void
    let wrap: RoleplayGroupPageWrapper

    var body: some View {
        wrap(AnyView(List {
            Button {
                onSelect(nil)
                dismiss()
            } label: {
                HStack {
                    Text(RoleplayGroupText.customSetup)
                    Spacer()
                    if selectedGroupID == nil {
                        Image(systemName: "checkmark")
                            .foregroundStyle(Color.accentColor)
                    }
                }
            }
            .buttonStyle(.plain)

            Section(RoleplayGroupText.library) {
                ForEach(presets) { group in
                    Button {
                        onSelect(group)
                        dismiss()
                    } label: {
                        HStack {
                            RoleplayGroupAvatar(groupID: group.id)
                            Text(group.name)
                                .lineLimit(1)
                            Spacer()
                            if selectedGroupID == group.id {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .navigationTitle(RoleplayGroupText.apply)
        .guideSettingsPageContext(
            id: "watch-roleplay-group-preset-picker",
            title: RoleplayGroupText.apply,
            documents: [.init(id: "roleplay", title: "Roleplay")],
            settings: [
                .readOnly("preset_count", label: RoleplayGroupText.library, value: { .int(presets.count) })
            ]
        )))
    }
}
#endif
