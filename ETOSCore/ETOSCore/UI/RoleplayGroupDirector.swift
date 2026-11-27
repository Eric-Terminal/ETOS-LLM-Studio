import SwiftUI
import Combine

enum RoleplayGroupMentionMatcher {
    nonisolated static func match(in input: String, members: [RoleplayCharacter]) -> [RoleplayCharacter] {
        guard !members.isEmpty, let at = activeMentionIndex(in: input) else { return [] }
        let query = String(input[input.index(after: at)...])
        guard !query.contains(where: \.isNewline), query.last?.isWhitespace != true else { return [] }
        return members.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
    }

    nonisolated static func activeMentionIndex(in input: String) -> String.Index? {
        guard let at = input.lastIndex(of: "@") else { return nil }
        if at > input.startIndex {
            let previous = input[input.index(before: at)]
            // 前一个字符若是字母、数字或下划线（如邮箱地址 user@domain.com），不触发角色提及。
            if previous.isLetter || previous.isNumber || previous == "_" {
                return nil
            }
        }
        return at
    }
}

#if !os(watchOS)
public struct RoleplayGroupDirectorMenu<LabelView: View>: View {
    @ObservedObject private var avatars = ChatAvatarModel.shared
    @ObservedObject private var appLock = AppLockManager.shared
    @Environment(\.scenePhase) private var phase

    private let sessionID: UUID
    @Binding private var text: String
    private let isEditing: Bool
    private let onOpenSettings: () -> Void
    private let label: (Bool) -> LabelView

    @State private var state = RoleplayGroupTurnState()

    public init(
        sessionID: UUID,
        text: Binding<String>,
        isEditing: Bool = false,
        onOpenSettings: @escaping () -> Void,
        @ViewBuilder label: @escaping (Bool) -> LabelView
    ) {
        self.sessionID = sessionID
        self._text = text
        self.isEditing = isEditing
        self.onOpenSettings = onOpenSettings
        self.label = label
    }

    public var body: some View {
        if let group = avatars.groupSessions[sessionID] {
            Menu {
                Section(RoleplayGroupText.force) {
                    ForEach(group.members) { member in
                        let isMuted = group.muted.contains(member.id)
                        Button {
                            Task {
                                await ChatService.shared.continueRoleplayGroup(
                                    sessionID: sessionID,
                                    forcedCharacterID: member.id
                                )
                            }
                        } label: {
                            Label(
                                member.name,
                                systemImage: isMuted ? "speaker.slash" : "person.wave.2"
                            )
                        }
                        .disabled(state.isGenerating)
                    }
                }

                Section {
                    Button {
                        Task { await ChatService.shared.continueRoleplayGroup(sessionID: sessionID) }
                    } label: {
                        Label(RoleplayGroupText.next, systemImage: "play.fill")
                    }
                    .disabled(state.isGenerating)

                    Button {
                        if state.autoModeEnabled {
                            ChatService.shared.stopRoleplayAutoMode(sessionID: sessionID)
                        } else if phase == .active, appLock.state != .locked {
                            Task { await ChatService.shared.startRoleplayAutoMode(sessionID: sessionID) }
                        }
                    } label: {
                        Label(
                            state.autoModeEnabled ? RoleplayGroupText.pauseAutoMode : RoleplayGroupText.autoMode,
                            systemImage: state.autoModeEnabled ? "pause.circle" : "play.circle"
                        )
                    }
                    .disabled(!state.autoModeEnabled && (isEditing || !text.isEmpty))

                    if state.isGenerating {
                        Button(role: .destructive) {
                            ChatService.shared.stopRoleplayAutoMode(sessionID: sessionID)
                            Task { await ChatService.shared.cancelRequest(for: sessionID) }
                        } label: {
                            Label(NSLocalizedString("停止生成", comment: ""), systemImage: "stop.circle")
                        }
                    }
                }

                if !group.members.isEmpty {
                    Menu {
                        ForEach(group.members) { member in
                            let isMuted = group.muted.contains(member.id)
                            Toggle(
                                isOn: Binding(
                                    get: { isMuted },
                                    set: { _ in
                                        let id = sessionID
                                        Task {
                                            try? await Task.detached {
                                                try ChatService.shared.toggleRoleplayGroupMute(
                                                    sessionID: id,
                                                    characterID: member.id
                                                )
                                            }.value
                                        }
                                    }
                                )
                            ) {
                                Text(member.name)
                            }
                        }
                    } label: {
                        Label(RoleplayGroupText.muteMenu, systemImage: "speaker.slash")
                    }
                }

                Divider()

                Button {
                    onOpenSettings()
                } label: {
                    Label(RoleplayGroupText.settingsEllipsis, systemImage: "slider.horizontal.3")
                }
            } label: {
                label(state.autoModeEnabled)
            }
            .onReceive(ChatService.shared.roleplayGroupTurns.states.receive(on: DispatchQueue.main)) { all in
                state = all[sessionID] ?? .init()
            }
        }
    }
}
#endif

public struct RoleplayGroupDirector: View {
    @ObservedObject private var avatars = ChatAvatarModel.shared
    @ObservedObject private var appLock = AppLockManager.shared
    private let wrap: RoleplayGroupPageWrapper
    private let onVisibilityChange: ((Bool) -> Void)?
    @Environment(\.scenePhase) private var phase

    private let sessionID: UUID
    private let isEditing: Bool
    @Binding private var text: String

    @State private var state = RoleplayGroupTurnState()
    @State private var suggestions: [RoleplayCharacter] = []
    @State private var showingControls = false
    @State private var autoStartTask: Task<Void, Never>?
    @State private var queueText = ""
    @State private var error: String?

    public init(
        sessionID: UUID,
        text: Binding<String>,
        isEditing: Bool = false,
        onVisibilityChange: ((Bool) -> Void)? = nil,
        wrap: RoleplayGroupPageWrapper = .identity
    ) {
        self.sessionID = sessionID
        self.isEditing = isEditing
        self.onVisibilityChange = onVisibilityChange
        self.wrap = wrap
        _text = text
    }

    public init(
        sessionID: UUID,
        text: Binding<String>,
        isEditing: Bool = false,
        onVisibilityChange: ((Bool) -> Void)? = nil,
        wrap: @escaping @MainActor @Sendable (AnyView) -> AnyView
    ) {
        self.init(
            sessionID: sessionID,
            text: text,
            isEditing: isEditing,
            onVisibilityChange: onVisibilityChange,
            wrap: RoleplayGroupPageWrapper(wrap)
        )
    }

    private func stopAutoMode() {
        autoStartTask?.cancel()
        ChatService.shared.stopRoleplayAutoMode(sessionID: sessionID)
    }

    private var hasActiveStatus: Bool {
        state.isGenerating || !state.waitingCharacterIDs.isEmpty || state.autoModeEnabled
    }

    private var isVisibleOverlay: Bool {
        #if os(watchOS)
        return avatars.groupSessions[sessionID] != nil
        #else
        return avatars.groupSessions[sessionID] != nil && (hasActiveStatus || !suggestions.isEmpty)
        #endif
    }

    private var statusSummaryText: String? {
        let currentName = state.currentCharacterID.flatMap { avatars.speakerCards[$0]?.name }
        if let currentName, !currentName.isEmpty {
            if !queueText.isEmpty {
                return String(format: RoleplayGroupText.statusReplyingNextFormat, currentName, queueText)
            }
            return String(format: RoleplayGroupText.statusReplyingFormat, currentName)
        }
        if !queueText.isEmpty {
            return String(format: RoleplayGroupText.statusQueueFormat, queueText)
        }
        if state.autoModeEnabled {
            return RoleplayGroupText.statusAutoActive
        }
        return nil
    }

    public var body: some View {
        if let group = avatars.groupSessions[sessionID] {
            Group {
                #if os(watchOS)
                watchDirectorBar(group: group)
                #else
                if hasActiveStatus || !suggestions.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        if let summary = statusSummaryText {
                            statusCapsuleBar(summary: summary)
                        }
                        if !suggestions.isEmpty {
                            mentionSuggestionsStrip
                        }
                    }
                }
                #endif
            }
            .task(id: text) {
                #if !os(watchOS)
                let input = text
                let members = group.members
                let result = await Task.detached {
                    RoleplayGroupMentionMatcher.match(in: input, members: members)
                }.value
                if !Task.isCancelled {
                    suggestions = result
                }
                #endif
            }
            .onReceive(ChatService.shared.roleplayGroupTurns.states.receive(on: DispatchQueue.main)) { all in
                state = all[sessionID] ?? .init()
            }
            .task(id: state.waitingCharacterIDs) {
                let ids = state.waitingCharacterIDs
                let cards = avatars.speakerCards
                let separator = RoleplayGroupText.nameSeparator
                let names = await Task.detached {
                    ids.compactMap { cards[$0]?.name }.joined(separator: separator)
                }.value
                if !Task.isCancelled {
                    queueText = names
                }
            }
            .onChange(of: isVisibleOverlay, initial: true) { _, visible in
                onVisibilityChange?(visible)
            }
            .onChange(of: text) { _, _ in stopAutoMode() }
            .onChange(of: isEditing) { _, editing in if editing { stopAutoMode() } }
            .onChange(of: phase) { _, currentPhase in if currentPhase != .active { stopAutoMode() } }
            .onChange(of: appLock.state) { _, lock in if lock == .locked { stopAutoMode() } }
            .onDisappear {
                onVisibilityChange?(false)
                stopAutoMode()
            }
            #if os(watchOS)
            .sheet(isPresented: $showingControls) {
                watchDirectorSheet(group: group)
            }
            #endif
        }
    }

    #if !os(watchOS)
    private func statusCapsuleBar(summary: String) -> some View {
        HStack(spacing: 8) {
            if state.isGenerating {
                ProgressView()
                    .controlSize(.mini)
            } else if state.autoModeEnabled {
                Image(systemName: "play.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            }

            Text(summary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer(minLength: 4)

            if state.isGenerating {
                Button(RoleplayGroupText.stopButton) {
                    stopAutoMode()
                    Task { await ChatService.shared.cancelRequest(for: sessionID) }
                }
                .buttonStyle(.borderless)
                .font(.caption.weight(.medium))
                .foregroundStyle(.red)
            } else if state.autoModeEnabled {
                Button(RoleplayGroupText.pauseButton) {
                    stopAutoMode()
                }
                .buttonStyle(.borderless)
                .font(.caption.weight(.medium))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay {
            Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5)
        }
    }

    private var mentionSuggestionsStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(suggestions) { card in
                    Button {
                        guard let at = RoleplayGroupMentionMatcher.activeMentionIndex(in: text) else { return }
                        text.replaceSubrange(at..., with: "@\(card.name) ")
                    } label: {
                        HStack(spacing: 6) {
                            ChatAvatarImage(fileName: card.avatarFileName, size: 20)
                            Text("@\(card.name)")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                        }
                        .padding(.leading, 4)
                        .padding(.trailing, 10)
                        .padding(.vertical, 4)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay {
                            Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
    #else
    private func watchDirectorBar(group: RoleplayGroupDisplay) -> some View {
        Button {
            showingControls = true
        } label: {
            HStack(spacing: 6) {
                if state.isGenerating {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: state.autoModeEnabled ? "person.2.wave.2.fill" : "person.2.wave.2")
                        .font(.caption)
                        .foregroundStyle(state.autoModeEnabled ? Color.accentColor : Color.secondary)
                }

                Text(statusSummaryText ?? RoleplayGroupText.group)
                    .font(.caption)
                    .foregroundStyle(statusSummaryText == nil ? .primary : .secondary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                if statusSummaryText == nil {
                    Text("\(group.members.count)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay {
                Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func watchDirectorSheet(group: RoleplayGroupDisplay) -> some View {
        NavigationStack {
            wrap(AnyView(List {
                Section {
                    if let summary = statusSummaryText {
                        Text(summary)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    Button {
                        showingControls = false
                        Task { await ChatService.shared.continueRoleplayGroup(sessionID: sessionID) }
                    } label: {
                        Label(RoleplayGroupText.next, systemImage: "play.fill")
                    }
                    .disabled(state.isGenerating)

                    Toggle(
                        RoleplayGroupText.autoMode,
                        isOn: Binding(
                            get: { state.autoModeEnabled },
                            set: { enabled in
                                if enabled, phase == .active, appLock.state != .locked {
                                    autoStartTask = Task { await ChatService.shared.startRoleplayAutoMode(sessionID: sessionID) }
                                } else {
                                    stopAutoMode()
                                }
                            }
                        )
                    )
                    .disabled(!state.autoModeEnabled && (isEditing || !text.isEmpty))

                    if state.isGenerating {
                        Button(role: .destructive) {
                            stopAutoMode()
                            Task { await ChatService.shared.cancelRequest(for: sessionID) }
                        } label: {
                            Label(RoleplayGroupText.stopButton, systemImage: "stop.fill")
                        }
                    }
                }

                Section(RoleplayGroupText.force) {
                    ForEach(group.members) { member in
                        Button {
                            showingControls = false
                            Task {
                                await ChatService.shared.continueRoleplayGroup(
                                    sessionID: sessionID,
                                    forcedCharacterID: member.id
                                )
                            }
                        } label: {
                            HStack {
                                ChatAvatarImage(fileName: member.avatarFileName, size: 20)
                                Text(member.name)
                                    .lineLimit(1)
                                Spacer()
                                if group.muted.contains(member.id) {
                                    Image(systemName: "speaker.slash.fill")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .disabled(state.isGenerating)
                    }
                }

                Section(RoleplayGroupText.muteMenu) {
                    ForEach(group.members) { member in
                        Toggle(
                            member.name,
                            isOn: Binding(
                                get: { group.muted.contains(member.id) },
                                set: { _ in
                                    Task {
                                        do {
                                            let id = sessionID
                                            try await Task.detached {
                                                try ChatService.shared.toggleRoleplayGroupMute(sessionID: id, characterID: member.id)
                                            }.value
                                        } catch {
                                            self.error = error.localizedDescription
                                        }
                                    }
                                }
                            )
                        )
                    }
                }

                Section {
                    NavigationLink {
                        RoleplayGroupEditorView(sessionID: sessionID, wrap: wrap)
                    } label: {
                        Label(RoleplayGroupText.settingsEllipsis, systemImage: "slider.horizontal.3")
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
            .navigationTitle(RoleplayGroupText.group)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(NSLocalizedString("关闭", comment: "")) {
                        showingControls = false
                    }
                }
            }
            .guideSettingsPageContext(
                id: GuidePageID(rawValue: "roleplay-group-director-\(sessionID)"),
                title: RoleplayGroupText.group,
                documents: [.init(id: "roleplay", title: "Roleplay")],
                settings: [
                    .readOnly("members", label: RoleplayGroupText.members, value: {
                        guard let current = avatars.groupSessions[sessionID] else { return .array([]) }
                        return .array(current.members.map {
                            .dictionary([
                                "id": .string($0.id.uuidString),
                                "name": .string($0.name),
                                "muted": .bool(current.muted.contains($0.id))
                            ])
                        })
                    }),
                    .readOnly("auto_mode", label: RoleplayGroupText.autoMode, value: { .bool(state.autoModeEnabled) }),
                    .readOnly("speaker", label: RoleplayGroupText.speaking, value: { state.currentCharacterID.map { .string($0.uuidString) } ?? .null }),
                    .readOnly("queue", label: RoleplayGroupText.queue, value: { .array(state.waitingCharacterIDs.map { .string($0.uuidString) }) })
                ]
            )))
        }
    }
    #endif
}
