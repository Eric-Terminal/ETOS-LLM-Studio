import SwiftUI
import Combine

/// 手表在每个导航目的地注入现有向导入口，手机与桌面沿用各自的宿主。
public struct RoleplayGroupPageWrapper: Sendable {
    private let transform: @MainActor @Sendable (AnyView) -> AnyView

    public static let identity = RoleplayGroupPageWrapper { $0 }

    public init(_ transform: @escaping @MainActor @Sendable (AnyView) -> AnyView) {
        self.transform = transform
    }

    @MainActor
    public func callAsFunction(_ view: AnyView) -> AnyView {
        transform(view)
    }
}

struct RoleplayGroupLibraryRow: Identifiable, Sendable {
    let group: RoleplayGroup
    let subtitle: String
    var id: UUID { group.id }
}

public struct RoleplayGroupLibraryView: View {
    private let wrap: RoleplayGroupPageWrapper
    private let isGuideActive: Bool
    private let showsIntroSection: Bool
    @State private var rows: [RoleplayGroupLibraryRow] = []
    @State private var guideGroupsValue: JSONValue = .array([])
    @State private var revision = UUID()
    @State private var deletion: RoleplayGroup?
    @State private var avatarTargetGroup: RoleplayGroup?
    @State private var error: String?

    public init(
        isGuideActive: Bool = true,
        showsIntroSection: Bool = true,
        wrap: RoleplayGroupPageWrapper = .identity
    ) {
        self.wrap = wrap
        self.isGuideActive = isGuideActive
        self.showsIntroSection = showsIntroSection
    }

    public init(
        isGuideActive: Bool = true,
        showsIntroSection: Bool = true,
        wrap: @escaping @MainActor @Sendable (AnyView) -> AnyView
    ) {
        self.init(isGuideActive: isGuideActive, showsIntroSection: showsIntroSection, wrap: RoleplayGroupPageWrapper(wrap))
    }

    public var body: some View {
        wrap(AnyView(List {
            if showsIntroSection {
                Section {
                    VStack(alignment: .leading) {
                        Label(RoleplayGroupText.library, systemImage: "person.3")
                            .font(.headline)
                        Text(RoleplayGroupText.help)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section {
                NavigationLink {
                    RoleplayGroupEditorView(group: nil, wrap: wrap)
                } label: {
                    Label(RoleplayGroupText.newGroup, systemImage: "plus")
                }
            }

            if let error {
                Section {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }

            Section(String(format: RoleplayGroupText.libraryCountFormat, rows.count)) {
                if rows.isEmpty {
                    #if os(watchOS)
                    Text(RoleplayGroupText.emptyLibrary)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    #else
                    ContentUnavailableView {
                        Label(RoleplayGroupText.emptyLibrary, systemImage: "person.3")
                    } description: {
                        Text(RoleplayGroupText.emptyLibraryHint)
                    }
                    #endif
                } else {
                    ForEach(rows) { row in
                        groupRow(row)
                    }
                }
            }
        }
        .navigationTitle(RoleplayGroupText.library)
        .task(id: revision) {
            let loaded = await Task.detached { () -> ([RoleplayGroupLibraryRow], JSONValue) in
                let service = ChatService.shared
                let characters = service.loadRoleplayCharacters()
                let cardsByID = Dictionary(uniqueKeysWithValues: characters.map { ($0.id, $0) })
                let sorted = service.loadRoleplayGroups().sorted { lhs, rhs in
                    if lhs.isFavorite != rhs.isFavorite {
                        return lhs.isFavorite && !rhs.isFavorite
                    }
                    return lhs.updatedAt > rhs.updatedAt
                }
                let preparedRows = sorted.map { group in
                    RoleplayGroupLibraryRow(
                        group: group,
                        subtitle: RoleplayGroupText.memberSummary(ids: group.characterIDs, cardsByID: cardsByID)
                    )
                }
                let guideValue = JSONValue.array(sorted.map { group in
                    .dictionary([
                        "id": .string(group.id.uuidString),
                        "name": .string(group.name),
                        "favorite": .bool(group.isFavorite),
                        "member_count": .int(group.characterIDs.count)
                    ])
                })
                return (preparedRows, guideValue)
            }.value
            if !Task.isCancelled {
                rows = loaded.0
                guideGroupsValue = loaded.1
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: RoleplayStore.didChangeNotification).receive(on: DispatchQueue.main)) { note in
            if note.userInfo?[RoleplayStore.changeKindUserInfoKey] as? String != RoleplayStore.variablesChangeKind {
                revision = UUID()
            }
        }
        #if !os(watchOS)
        .sheet(item: $avatarTargetGroup) { group in
            NavigationStack {
                wrap(AnyView(
                    ChatAvatarEditorView(target: .group(group.id))
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(NSLocalizedString("关闭", comment: "")) {
                                    avatarTargetGroup = nil
                                }
                            }
                        }
                ))
            }
            #if os(macOS)
            .frame(minWidth: 420, minHeight: 320)
            #endif
        }
        #endif
        .confirmationDialog(
            NSLocalizedString("删除", comment: ""),
            isPresented: Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } }),
            presenting: deletion
        ) { group in
            Button(NSLocalizedString("删除", comment: ""), role: .destructive) {
                deletion = nil
                perform { try ChatService.shared.deleteRoleplayGroup(group) }
            }
        } message: { Text($0.name) }
        .guideSettingsPageContext(
            id: "roleplay-group-library",
            title: RoleplayGroupText.library,
            documents: [.init(id: "roleplay", title: "Roleplay")],
            isActive: isGuideActive,
            settings: [
                .readOnly("groups", label: RoleplayGroupText.library, value: { guideGroupsValue })
            ]
        )))
    }

    @ViewBuilder
    private func groupRow(_ row: RoleplayGroupLibraryRow) -> some View {
        #if os(watchOS)
        NavigationLink {
            RoleplayGroupWatchDetailView(group: row.group, subtitle: row.subtitle, wrap: wrap)
        } label: {
            groupRowLabel(row)
        }
        #elseif os(macOS)
        HStack {
            NavigationLink {
                RoleplayGroupEditorView(group: row.group, wrap: wrap)
            } label: {
                groupRowLabel(row)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button(RoleplayGroupText.start) {
                startGroupSession(row.group)
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .disabled(row.group.characterIDs.isEmpty)
        }
        .contextMenu {
            groupContextMenu(row.group)
        }
        #else
        NavigationLink {
            RoleplayGroupEditorView(group: row.group, wrap: wrap)
        } label: {
            groupRowLabel(row)
        }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button {
                startGroupSession(row.group)
            } label: {
                Label(RoleplayGroupText.start, systemImage: "bubble.left.and.bubble.right.fill")
            }
            .tint(.accentColor)
            .disabled(row.group.characterIDs.isEmpty)

            Button {
                toggleFavorite(row.group)
            } label: {
                Label(
                    row.group.isFavorite ? RoleplayGroupText.unfavorite : NSLocalizedString("收藏", comment: ""),
                    systemImage: row.group.isFavorite ? "star.slash" : "star.fill"
                )
            }
            .tint(.orange)
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                deletion = row.group
            } label: {
                Label(NSLocalizedString("删除", comment: ""), systemImage: "trash")
            }
        }
        .contextMenu {
            groupContextMenu(row.group)
        }
        #endif
    }

    private func groupRowLabel(_ row: RoleplayGroupLibraryRow) -> some View {
        HStack {
            RoleplayGroupAvatar(groupID: row.group.id)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(row.group.name)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if row.group.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.caption2)
                            .foregroundStyle(.yellow)
                    }
                }
                Text(row.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    #if !os(watchOS)
    @ViewBuilder
    private func groupContextMenu(_ group: RoleplayGroup) -> some View {
        Button {
            startGroupSession(group)
        } label: {
            Label(RoleplayGroupText.start, systemImage: "bubble.left.and.bubble.right")
        }
        .disabled(group.characterIDs.isEmpty)

        Button {
            toggleFavorite(group)
        } label: {
            Label(
                group.isFavorite ? RoleplayGroupText.unfavorite : NSLocalizedString("收藏", comment: ""),
                systemImage: group.isFavorite ? "star.slash" : "star"
            )
        }

        Button {
            avatarTargetGroup = group
        } label: {
            Label(NSLocalizedString("avatar.set", value: "Set Avatar", comment: ""), systemImage: "person.crop.circle")
        }

        Divider()

        Button(role: .destructive) {
            deletion = group
        } label: {
            Label(NSLocalizedString("删除", comment: ""), systemImage: "trash")
        }
    }
    #endif

    private func startGroupSession(_ group: RoleplayGroup) {
        error = nil
        perform { _ = try await ChatService.shared.createRoleplayGroupSession(group) }
    }

    private func toggleFavorite(_ group: RoleplayGroup) {
        error = nil
        perform {
            var updated = group
            updated.isFavorite.toggle()
            try ChatService.shared.saveRoleplayGroup(updated, replacing: group)
        }
    }

    private func perform(_ action: @escaping @Sendable () async throws -> Void) {
        Task {
            do {
                try await Task.detached {
                    try await action()
                }.value
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

#if os(watchOS)
private struct RoleplayGroupWatchDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var group: RoleplayGroup
    @State private var subtitle: String
    @State private var confirmingDeletion = false
    @State private var error: String?
    let wrap: RoleplayGroupPageWrapper

    init(group: RoleplayGroup, subtitle: String, wrap: RoleplayGroupPageWrapper) {
        _group = State(initialValue: group)
        _subtitle = State(initialValue: subtitle)
        self.wrap = wrap
    }

    var body: some View {
        wrap(AnyView(List {
            Section {
                HStack {
                    RoleplayGroupAvatar(groupID: group.id)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(group.name)
                            .font(.headline)
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section {
                Button {
                    error = nil
                    let current = group
                    Task {
                        do {
                            _ = try await Task.detached {
                                try await ChatService.shared.createRoleplayGroupSession(current)
                            }.value
                        } catch {
                            self.error = error.localizedDescription
                        }
                    }
                } label: {
                    Label(RoleplayGroupText.start, systemImage: "bubble.left.and.bubble.right")
                }
                .disabled(group.characterIDs.isEmpty)

                NavigationLink {
                    wrap(AnyView(ChatAvatarEditorView(target: .group(group.id))))
                } label: {
                    Label(NSLocalizedString("avatar.set", value: "Set Avatar", comment: ""), systemImage: "person.crop.circle")
                }

                NavigationLink {
                    RoleplayGroupEditorView(group: group, wrap: wrap)
                } label: {
                    Label(NSLocalizedString("编辑", comment: ""), systemImage: "pencil")
                }

                Toggle(NSLocalizedString("收藏", comment: ""), isOn: Binding(
                    get: { group.isFavorite },
                    set: { isFavorite in
                        let previous = group
                        var updated = group
                        updated.isFavorite = isFavorite
                        Task {
                            do {
                                try await Task.detached {
                                    try ChatService.shared.saveRoleplayGroup(updated, replacing: previous)
                                }.value
                                reload()
                            } catch {
                                self.error = error.localizedDescription
                            }
                        }
                    }
                ))
            }

            Section {
                Button(role: .destructive) {
                    confirmingDeletion = true
                } label: {
                    Label(NSLocalizedString("删除", comment: ""), systemImage: "trash")
                }
            }

            if let error {
                Section {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
        }
        .navigationTitle(group.name)
        .onReceive(NotificationCenter.default.publisher(for: RoleplayStore.didChangeNotification).receive(on: DispatchQueue.main)) { note in
            if note.userInfo?[RoleplayStore.changeKindUserInfoKey] as? String != RoleplayStore.variablesChangeKind {
                reload()
            }
        }
        .confirmationDialog(
            NSLocalizedString("删除", comment: ""),
            isPresented: $confirmingDeletion,
            titleVisibility: .visible
        ) {
            Button(NSLocalizedString("删除", comment: ""), role: .destructive) {
                let target = group
                Task {
                    do {
                        try await Task.detached {
                            try ChatService.shared.deleteRoleplayGroup(target)
                        }.value
                        dismiss()
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
            }
        } message: {
            Text(group.name)
        }
        .guideSettingsPageContext(
            id: GuidePageID(rawValue: "watch-roleplay-group-\(group.id)"),
            title: group.name,
            documents: [.init(id: "roleplay", title: "Roleplay")],
            settings: [
                .readOnly("id", label: RoleplayGroupText.group, value: { .string(group.id.uuidString) }),
                .readOnly("name", label: NSLocalizedString("名称", comment: ""), value: { .string(group.name) }),
                .readOnly("favorite", label: NSLocalizedString("收藏", comment: ""), value: { .bool(group.isFavorite) }),
                .readOnly("member_count", label: RoleplayGroupText.members, value: { .int(group.characterIDs.count) })
            ]
        )))
    }

    private func reload() {
        let targetID = group.id
        Task {
            let loaded = await Task.detached { () -> (RoleplayGroup, String)? in
                let service = ChatService.shared
                guard let latest = service.loadRoleplayGroups().first(where: { $0.id == targetID }) else { return nil }
                let cardsByID = Dictionary(uniqueKeysWithValues: service.loadRoleplayCharacters().map { ($0.id, $0) })
                return (latest, RoleplayGroupText.memberSummary(ids: latest.characterIDs, cardsByID: cardsByID))
            }.value
            if let loaded {
                group = loaded.0
                subtitle = loaded.1
            }
        }
    }
}
#endif
