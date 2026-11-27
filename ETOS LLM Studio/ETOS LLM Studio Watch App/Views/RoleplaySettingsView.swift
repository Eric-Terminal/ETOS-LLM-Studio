// ============================================================================
// RoleplaySettingsView.swift
// ============================================================================
// ETOS LLM Studio
//
// watchOS 端角色卡、Persona 与当前会话绑定管理。
// ============================================================================

import ETOSCore
import Foundation
import SwiftUI

struct RoleplaySettingsView: View {
    @ObservedObject var viewModel: ChatViewModel

    @State private var options = RoleplaySessionBindingOptions()
    @State private var revision = UUID()
    @State private var pendingWrite: Task<Void, Never>?
    private var characters: [RoleplayCharacter] { options.characters }
    private var personas: [PersonaProfile] { options.personas }
    @State private var selectedCharacterID: UUID?
    @State private var selectedPersonaID: UUID?
    @State private var selectedGreetingIndex = 0
    private var greetingOptions: [RoleplaySessionBindingOptions.Greeting] { selectedCharacterID.flatMap { options.greetings[$0] } ?? [] }
    private var selectedGreetingPreview: String? { selectedCharacterID.flatMap { options.previews[$0]?[selectedGreetingIndex] } }
    @State private var htmlRenderingEnabled = true
    @State private var helperScriptsEnabled = true

    var body: some View {
        List {
            Section {
                Text(NSLocalizedString("导入酒馆角色卡，在当前会话绑定角色、用户身份和世界书。", comment: "Watch roleplay intro"))
                    .etFont(.footnote)
                    .foregroundStyle(.secondary)
            }

            if viewModel.currentSession != nil {
                Section(NSLocalizedString("当前会话", comment: "Roleplay current session section")) {
                    if options.binding?.isGroupChat == true, let sessionID = viewModel.currentSession?.id {
                        NavigationLink {
                            RoleplayGroupEditorView(sessionID: sessionID, wrap: { AnyView($0.watchGuideEntry()) })
                        } label: {
                            HStack {
                                RoleplayGroupAvatar(sessionID: sessionID)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(options.presetGroupName ?? RoleplayGroupText.group)
                                    Text(options.groupMemberSummary)
                                        .etFont(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }

                        Picker(NSLocalizedString("用户身份", comment: "Roleplay persona"), selection: selectedPersonaBinding) {
                            Text(NSLocalizedString("默认用户", comment: "Default user persona")).tag(UUID?.none)
                            ForEach(personas) { persona in
                                Text(persona.name).tag(Optional(persona.id))
                            }
                        }

                        Button {
                            exitGroupMode()
                        } label: {
                            Label(RoleplayGroupText.exitGroupMode, systemImage: "person.fill")
                        }
                    } else {
                        Picker(NSLocalizedString("角色卡", comment: "Roleplay character card"), selection: selectedCharacterBinding) {
                            Text(NSLocalizedString("未绑定", comment: "Not bound")).tag(UUID?.none)
                            ForEach(characters) { character in
                                Text(character.name).tag(Optional(character.id))
                            }
                        }

                        Picker(NSLocalizedString("用户身份", comment: "Roleplay persona"), selection: selectedPersonaBinding) {
                            Text(NSLocalizedString("默认用户", comment: "Default user persona")).tag(UUID?.none)
                            ForEach(personas) { persona in
                                Text(persona.name).tag(Optional(persona.id))
                            }
                        }

                        if let sessionID = viewModel.currentSession?.id {
                            NavigationLink {
                                RoleplayGroupEditorView(sessionID: sessionID, wrap: { AnyView($0.watchGuideEntry()) })
                            } label: {
                                Label(
                                    selectedCharacterID == nil ? RoleplayGroupText.setupSessionGroup : RoleplayGroupText.expandToGroup,
                                    systemImage: "person.2.badge.plus"
                                )
                            }
                        }
                    }

                    Toggle(NSLocalizedString("自动渲染 HTML", comment: "Auto-render roleplay HTML"), isOn: Binding(get: { htmlRenderingEnabled }, set: { htmlRenderingEnabled = $0; persist() }))

                    Toggle(NSLocalizedString("启用助手脚本", comment: "Enable roleplay helper scripts"), isOn: Binding(get: { helperScriptsEnabled }, set: { helperScriptsEnabled = $0; persist() }))
                }

                Section {
                    Toggle(
                        NSLocalizedString("屏蔽记忆", comment: "Block memory for current session"),
                        isOn: Binding(
                            get: { viewModel.currentSession?.memoryContextIsolationEnabled ?? false },
                            set: { updateContextIsolation(\.memoryContextIsolationEnabled, isEnabled: $0) }
                        )
                    )

                    Toggle(
                        NSLocalizedString("屏蔽工具", comment: "Block tools for current session"),
                        isOn: Binding(
                            get: { viewModel.currentSession?.toolContextIsolationEnabled ?? false },
                            set: { updateContextIsolation(\.toolContextIsolationEnabled, isEnabled: $0) }
                        )
                    )

                    Toggle(
                        NSLocalizedString("屏蔽全局系统提示词", comment: "Block global system prompt for current session"),
                        isOn: Binding(
                            get: { viewModel.currentSession?.globalSystemPromptIsolationEnabled ?? false },
                            set: { updateContextIsolation(\.globalSystemPromptIsolationEnabled, isEnabled: $0) }
                        )
                    )

                    Text(NSLocalizedString("分别控制当前会话是否发送记忆、工具和全局系统提示词。角色卡、会话提示词与世界书不受影响。", comment: "Independent session context isolation description"))
                        .etFont(.footnote)
                        .foregroundStyle(.secondary)
                }

                if options.binding?.isGroupChat != true, !greetingOptions.isEmpty {
                    Section(NSLocalizedString("开场白", comment: "Roleplay greeting section")) {
                        Picker(
                            NSLocalizedString("候选开场白", comment: "Alternate greeting picker"),
                            selection: selectedGreetingBinding
                        ) {
                            ForEach(greetingOptions) { option in
                                Text(String(
                                    format: NSLocalizedString("开场白 %d", comment: "Greeting number"),
                                    option.number
                                ))
                                .tag(option.index)
                            }
                        }
                        if let selectedGreetingPreview {
                            Text(selectedGreetingPreview)
                                .etFont(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(4)
                        }
                    }
                }
            }

            Section {
                NavigationLink {
                    WatchRoleplayCharacterLibraryView()
                } label: {
                    Label(NSLocalizedString("角色卡", comment: "Roleplay character cards title"), systemImage: "person.crop.rectangle.stack")
                }

                NavigationLink {
                    RoleplayGroupLibraryView(wrap: { AnyView($0.watchGuideEntry()) })
                } label: {
                    Label(RoleplayGroupText.library, systemImage: "person.3")
                }

                NavigationLink {
                    WatchPersonaLibraryView()
                } label: {
                    Label(NSLocalizedString("用户身份", comment: "Roleplay personas title"), systemImage: "person.text.rectangle")
                }
            }

            Section {
                if let sessionID = viewModel.currentSession?.id {
                    NavigationLink {
                        RoleplayDataSettingsView(sessionID: sessionID)
                    } label: {
                        Label(NSLocalizedString("宏与变量", comment: "Roleplay macros and variables"), systemImage: "curlybraces.square")
                    }
                }

                NavigationLink {
                    WorldbookSettingsView(viewModel: viewModel)
                } label: {
                    Label(NSLocalizedString("管理与绑定世界书", comment: "Manage roleplay lorebooks"), systemImage: "books.vertical")
                }
            }
        }
        .navigationTitle(NSLocalizedString("酒馆兼容", comment: "Watch roleplay compatibility title"))
        .task(id: revision) { await loadOptions() }
        .onChange(of: viewModel.currentSession?.id) { _, _ in revision = UUID() }
        .onReceive(NotificationCenter.default.publisher(for: RoleplayStore.didChangeNotification)) { note in
            if note.userInfo?[RoleplayStore.changeKindUserInfoKey] as? String == RoleplayStore.libraryChangeKind { revision = UUID() }
        }
        .guideSettingsPageContext(
            id: "watch-settings-roleplay",
            title: NSLocalizedString("酒馆兼容", comment: "角色扮演向导标题"),
            documents: [GuideDocumentReference(id: "roleplay", title: "Roleplay")],
            settings: guideSettings
        )
        .watchGuideEntry()
    }

    private var guideSettings: [GuidePageSetting] {
        guard let session = viewModel.currentSession else {
            return [.readOnly("has_current_session", label: NSLocalizedString("存在当前会话", comment: "角色扮演向导字段"), value: { .bool(false) })]
        }
        return [
            .readOnly("session_id", label: NSLocalizedString("会话 ID", comment: "角色扮演向导字段"), value: { .string(session.id.uuidString) }),
            .readOnly("group_id", label: RoleplayGroupText.group, value: { options.binding?.groupID.map { .string($0.uuidString) } ?? .null }),
            .readOnly("members", label: RoleplayGroupText.members, value: { .array((options.binding?.characterIDs ?? []).map { .string($0.uuidString) }) }),
            .string("character_id", label: NSLocalizedString("绑定角色卡", comment: "角色扮演向导字段"), allowedValues: options.characterIDs, get: { selectedCharacterID?.uuidString ?? "" }, set: { rawValue in
                selectedCharacterBinding.wrappedValue = UUID(uuidString: rawValue)
            }),
            .string("persona_id", label: NSLocalizedString("绑定用户身份", comment: "角色扮演向导字段"), allowedValues: options.personaIDs, get: { selectedPersonaID?.uuidString ?? "" }, set: { rawValue in
                selectedPersonaBinding.wrappedValue = UUID(uuidString: rawValue)
            }),
            .integer("greeting_index", label: NSLocalizedString("开场白索引", comment: "角色扮演向导字段"), range: 0...(greetingOptions.last?.index ?? 0), get: { selectedGreetingIndex }, set: { selectedGreetingBinding.wrappedValue = $0 }),
            .bool("html_rendering_enabled", label: NSLocalizedString("自动渲染 HTML", comment: "角色扮演向导字段"), get: { htmlRenderingEnabled }, set: { htmlRenderingEnabled = $0; persist() }),
            .bool("helper_scripts_enabled", label: NSLocalizedString("启用助手脚本", comment: "角色扮演向导字段"), get: { helperScriptsEnabled }, set: { helperScriptsEnabled = $0; persist() }),
            .bool("isolate_memory", label: NSLocalizedString("屏蔽记忆", comment: "角色扮演向导字段"), get: { viewModel.currentSession?.memoryContextIsolationEnabled ?? false }, set: { updateContextIsolation(\.memoryContextIsolationEnabled, isEnabled: $0) }),
            .bool("isolate_tools", label: NSLocalizedString("屏蔽工具", comment: "角色扮演向导字段"), get: { viewModel.currentSession?.toolContextIsolationEnabled ?? false }, set: { updateContextIsolation(\.toolContextIsolationEnabled, isEnabled: $0) }),
            .bool("isolate_global_system_prompt", label: NSLocalizedString("屏蔽全局系统提示词", comment: "角色扮演向导字段"), get: { viewModel.currentSession?.globalSystemPromptIsolationEnabled ?? false }, set: { updateContextIsolation(\.globalSystemPromptIsolationEnabled, isEnabled: $0) }),
            .readOnly("available_characters", label: NSLocalizedString("可用角色卡", comment: "角色扮演向导字段"), value: {
                .array(characters.map { .dictionary(["id": .string($0.id.uuidString), "name": .string($0.name)]) })
            }),
            .readOnly("available_personas", label: NSLocalizedString("可用用户身份", comment: "角色扮演向导字段"), value: {
                .array(personas.map { .dictionary(["id": .string($0.id.uuidString), "name": .string($0.name)]) })
            }),
            .readOnly("available_greetings", label: NSLocalizedString("可用开场白", comment: "角色扮演向导字段"), value: {
                .array(greetingOptions.map { .dictionary(["index": .int($0.index), "preview": .string($0.text)]) })
            })
        ]
    }



    private var selectedCharacterBinding: Binding<UUID?> {
        Binding(
            get: { selectedCharacterID },
            set: { characterID in
                selectedCharacterID = characterID
                selectedGreetingIndex = greetingOptions.first?.index ?? 0
                persist(seedGreeting: true)
            }
        )
    }

    private var selectedPersonaBinding: Binding<UUID?> {
        Binding(
            get: { selectedPersonaID },
            set: { personaID in
                selectedPersonaID = personaID
                persist()
            }
        )
    }

    private var selectedGreetingBinding: Binding<Int> {
        Binding(
            get: { selectedGreetingIndex },
            set: { greetingIndex in
                selectedGreetingIndex = greetingIndex
                persist(seedGreeting: true)
            }
        )
    }

    private func loadOptions() async {
        let id = viewModel.currentSession?.id
        await pendingWrite?.value
        let next = await Task.detached(priority: .utility) { RoleplaySessionBindingOptions.load(sessionID: id) }.value
        guard !Task.isCancelled, viewModel.currentSession?.id == id else { return }
        options = next
        selectedCharacterID = next.binding?.characterIDs.first
        selectedPersonaID = next.binding == nil ? next.preferredPersonaID : next.binding?.personaID
        let index = next.binding?.selectedGreetingIndex ?? 0
        selectedGreetingIndex = selectedCharacterID.flatMap { next.previews[$0]?[index] } == nil ? greetingOptions.first?.index ?? 0 : index
        htmlRenderingEnabled = next.binding?.htmlRenderingEnabled ?? true
        helperScriptsEnabled = next.binding?.helperScriptsEnabled ?? true
    }

    private func persist(seedGreeting: Bool = false) {
        guard let id = viewModel.currentSession?.id else { return }
        let previous = pendingWrite, character = selectedCharacterID, persona = selectedPersonaID
        let index = selectedGreetingIndex, html = htmlRenderingEnabled, scripts = helperScriptsEnabled
        pendingWrite = Task.detached {
            await previous?.value
            ChatService.shared.updateRoleplaySelection(sessionID: id, characterID: character, personaID: persona,
                                                      greetingIndex: index, html: html, scripts: scripts, seed: seedGreeting)
        }
    }

    private func exitGroupMode() {
        guard let id = viewModel.currentSession?.id else { return }
        let previous = pendingWrite
        pendingWrite = Task.detached {
            await previous?.value
            ChatService.shared.exitRoleplayGroupMode(sessionID: id)
        }
    }

    private func updateContextIsolation(
        _ keyPath: WritableKeyPath<ChatSession, Bool>,
        isEnabled: Bool
    ) {
        guard var session = viewModel.currentSession else { return }
        session[keyPath: keyPath] = isEnabled
        viewModel.currentSession = session
        ChatService.shared.updateWorldbookSessionSettings(
            sessionID: session.id,
            worldbookIDs: session.lorebookIDs,
            memoryContextIsolationEnabled: session.memoryContextIsolationEnabled,
            toolContextIsolationEnabled: session.toolContextIsolationEnabled,
            globalSystemPromptIsolationEnabled: session.globalSystemPromptIsolationEnabled
        )
    }
}

private struct WatchRoleplayCharacterLibraryView: View {
    @State private var characters: [RoleplayCharacter] = []
    @State private var importURLText = ""
    @State private var isImporting = false
    @State private var importError: String?

    var body: some View {
        List {
            Section {
                NavigationLink {
                    WatchRoleplayCharacterProfileEditorView(
                        character: RoleplayCharacter(
                            name: "",
                            sourceSpec: "chara_card_v2",
                            sourceSpecVersion: "2.0"
                        ),
                        isCreating: true
                    )
                } label: {
                    Label(NSLocalizedString("新增角色卡", comment: "Add character card"), systemImage: "person.badge.plus")
                }
            }

            Section(NSLocalizedString("导入", comment: "Import section")) {
                TextField(
                    NSLocalizedString("角色卡链接", comment: "Roleplay card URL field"),
                    text: $importURLText.watchKeyboardNewlineBinding()
                )

                Button {
                    importCardFromURL()
                } label: {
                    Label(
                        NSLocalizedString("从 URL 导入角色卡", comment: "Import roleplay card from URL"),
                        systemImage: "link.badge.plus"
                    )
                }
                .disabled(isImporting)

                if isImporting {
                    ProgressView()
                }
            }

            if let importError {
                Section(NSLocalizedString("导入错误", comment: "Import error section")) {
                    Text(importError)
                        .etFont(.footnote)
                        .foregroundStyle(.red)
                }
            }

            Section(NSLocalizedString("角色卡", comment: "Roleplay character cards section")) {
                if characters.isEmpty {
                    Text(NSLocalizedString("暂无角色卡。", comment: "No roleplay characters"))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(characters) { character in
                        NavigationLink {
                            WatchRoleplayCharacterDetailView(character: character)
                        } label: {
                            VStack(alignment: .leading) {
                                Text(character.name)
                                Text(String(
                                    format: NSLocalizedString("正则 %d · 脚本 %d", comment: "Watch roleplay card counts"),
                                    character.regexRules.count,
                                    character.helperScripts.count
                                ))
                                .etFont(.caption2)
                                .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onDelete { offsets in
                        for index in offsets {
                            ChatService.shared.deleteRoleplayCharacter(id: characters[index].id)
                        }
                        reload()
                    }
                }
            }
        }
        .navigationTitle(NSLocalizedString("角色卡", comment: "Roleplay character cards title"))
        .task { reload() }
        .onReceive(NotificationCenter.default.publisher(for: RoleplayStore.didChangeNotification)) { _ in
            reload()
        }
    }

    private func reload() {
        Task {
            characters = await Task.detached(priority: .utility) {
                ChatService.shared.loadRoleplayCharacters().sorted { $0.updatedAt > $1.updatedAt }
            }.value
        }
    }

    private func importCardFromURL() {
        let trimmed = importURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            importError = NSLocalizedString("链接不能为空。", comment: "URL cannot be empty")
            return
        }
        guard let url = URL(string: trimmed) else {
            importError = NSLocalizedString("链接格式无效，请输入完整 URL。", comment: "Invalid URL format")
            return
        }
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            importError = NSLocalizedString("仅支持 http/https 链接。", comment: "Only http or https is supported")
            return
        }

        importError = nil
        isImporting = true
        Task {
            do {
                var request = URLRequest(url: url)
                request.timeoutInterval = 45
                let (downloadedURL, response) = try await SyncPackageUploadService.downloadTemporaryFile(request: request)
                defer { try? FileManager.default.removeItem(at: downloadedURL) }
                if let httpResponse = response as? HTTPURLResponse, !(200...299).contains(httpResponse.statusCode) {
                    throw URLError(.badServerResponse)
                }
                let data = try await Task.detached(priority: .userInitiated) {
                    try Data(contentsOf: downloadedURL)
                }.value
                let fileName = suggestedCardFileName(from: url, response: response)
                _ = try await Task.detached(priority: .userInitiated) {
                    try ChatService.shared.importRoleplayCard(data: data, fileName: fileName)
                }.value
                importURLText = ""
                importError = nil
                isImporting = false
                reload()
            } catch {
                importError = error.localizedDescription
                isImporting = false
            }
        }
    }

    private func suggestedCardFileName(from url: URL, response: URLResponse) -> String {
        let suggested = response.suggestedFilename?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let pathName = url.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        let fileName = suggested.isEmpty ? pathName : suggested
        let lowercased = fileName.lowercased()
        if lowercased.hasSuffix(".json") || lowercased.hasSuffix(".png") || lowercased.hasSuffix(".charx") {
            return fileName
        }
        if let httpResponse = response as? HTTPURLResponse,
           let contentType = httpResponse.value(forHTTPHeaderField: "Content-Type")?.lowercased() {
            if contentType.contains("png") { return "\(fileName.isEmpty ? "character-card" : fileName).png" }
            if contentType.contains("zip") { return "\(fileName.isEmpty ? "character-card" : fileName).charx" }
        }
        return "\(fileName.isEmpty ? "character-card" : fileName).json"
    }
}

private struct WatchPersonaLibraryView: View {
    @State private var personas: [PersonaProfile] = []
    @State private var isAddingPersona = false

    var body: some View {
        List {
            Section {
                Button {
                    isAddingPersona = true
                } label: {
                    Label(NSLocalizedString("新增用户身份", comment: "Add persona"), systemImage: "person.badge.plus")
                }
            }

            Section(NSLocalizedString("用户身份", comment: "Roleplay personas section")) {
                if personas.isEmpty {
                    Text(NSLocalizedString("暂无用户身份。", comment: "No personas"))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(personas) { persona in
                        NavigationLink(persona.name) {
                            ChatAvatarEditorView(target: .persona(persona.id)).watchGuideEntry()
                        }
                    }
                    .onDelete { offsets in
                        for index in offsets {
                            ChatService.shared.deletePersonaProfile(id: personas[index].id)
                        }
                        reload()
                    }
                }
            }
        }
        .navigationTitle(NSLocalizedString("用户身份", comment: "Roleplay personas title"))
        .guideSettingsPageContext(id: "watch-roleplay-personas", title: NSLocalizedString("用户身份", comment: ""),
            documents: [GuideDocumentReference(id: "chat-avatars", title: "Chat Avatars")], settings: [
                .readOnly("persona_count", label: NSLocalizedString("用户身份", comment: ""), value: { .int(personas.count) })
            ])
        .watchGuideEntry()
        .sheet(isPresented: $isAddingPersona) {
            WatchPersonaEditorView { persona, avatarData in
                Task {
                    _ = await Task.detached(priority: .utility) {
                        ChatService.shared.savePersonaProfile(persona, avatarData: avatarData)
                    }.value
                    isAddingPersona = false
                    reload()
                }
            }
        }
        .task { reload() }
        .onReceive(NotificationCenter.default.publisher(for: RoleplayStore.didChangeNotification)) { _ in
            reload()
        }
    }

    private func reload() {
        Task {
            personas = await Task.detached(priority: .utility) {
                ChatService.shared.loadPersonaProfiles().sorted { $0.updatedAt > $1.updatedAt }
            }.value
        }
    }
}

private struct WatchRoleplayCharacterDetailView: View {
    @State private var character: RoleplayCharacter
    @State private var isCreatingEmbeddedWorldbook = false

    init(character: RoleplayCharacter) {
        self._character = State(initialValue: character)
    }

    var body: some View {
        List {
            Section {
                Text(character.name)
                    .etFont(.headline)
                NavigationLink(NSLocalizedString("avatar.set", value: "Set Avatar", comment: "")) {
                    ChatAvatarEditorView(target: .character(character.id)).watchGuideEntry()
                }
                if !character.creator.isEmpty {
                    Text(character.creator)
                        .etFont(.caption)
                        .foregroundStyle(.secondary)
                }
                NavigationLink {
                    WatchRoleplayCharacterProfileEditorView(character: character)
                } label: {
                    Label(NSLocalizedString("查看与编辑完整资料", comment: "View and edit complete character profile"), systemImage: "pencil")
                }
            }
            RoleplayCharacterGroupDetail(card: character)
            Section(NSLocalizedString("角色定义", comment: "Character definition section")) {
                if !character.description.isEmpty {
                    Text(character.description)
                        .etFont(.footnote)
                        .lineLimit(4)
                }
                if !character.firstMessage.isEmpty {
                    Text(character.firstMessage)
                        .etFont(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                }
            }
            Section(NSLocalizedString("内容", comment: "Character content")) {
                NavigationLink {
                    WatchRoleplayRegexRulesView(characterID: character.id)
                } label: {
                    contentRow(NSLocalizedString("角色正则", comment: "Character regex"), count: character.regexRules.count)
                }
                NavigationLink {
                    WatchRoleplayHelperScriptsView(characterID: character.id)
                } label: {
                    contentRow(NSLocalizedString("助手脚本", comment: "Helper scripts"), count: character.helperScripts.count)
                }
                if let worldbookID = character.embeddedWorldbookID {
                    NavigationLink {
                        WatchWorldbookDetailView(worldbookID: worldbookID)
                    } label: {
                        Label(NSLocalizedString("内嵌世界书", comment: "Embedded lorebook"), systemImage: "books.vertical")
                    }
                } else {
                    Button {
                        createEmbeddedWorldbook()
                    } label: {
                        Label(NSLocalizedString("创建内嵌世界书", comment: "Create embedded lorebook"), systemImage: "books.vertical.fill")
                    }
                    .disabled(isCreatingEmbeddedWorldbook)
                }
                contentRow(NSLocalizedString("初始变量", comment: "Character initial variables"), count: character.initialVariables.count)
                contentRow(NSLocalizedString("可选开场白", comment: "Available greetings"), count: availableGreetingCount)
                contentRow(NSLocalizedString("资源文件", comment: "Character asset files"), count: character.assets?.count ?? 0)
                contentRow(NSLocalizedString("扩展字段", comment: "Character extension fields"), count: character.extensions.count)
            }
            Section(NSLocalizedString("兼容性报告", comment: "Roleplay compatibility report")) {
                ForEach(character.compatibilityReport.items) { item in
                    HStack {
                        Text(item.localizedTitle)
                        Spacer()
                        Image(systemName: item.status == .unsupported ? "xmark.circle" : "checkmark.circle")
                    }
                }
            }
        }
        .navigationTitle(character.name)
        .guideSettingsPageContext(id: GuidePageID(rawValue: "watch-roleplay-character-\(character.id)"),
            title: character.name, documents: [GuideDocumentReference(id: "chat-avatars", title: "Chat Avatars"), GuideDocumentReference(id: "roleplay", title: "Roleplay")], settings: [
                RoleplayCharacterGroupDetail.guide(character),
                .readOnly("name", label: NSLocalizedString("名称", comment: ""), value: { .string(character.name) }),
                .readOnly("has_avatar", label: NSLocalizedString("头像", comment: ""), value: { .bool(character.avatarFileName != nil) })
            ])
        .watchGuideEntry()
        .onReceive(NotificationCenter.default.publisher(for: RoleplayStore.didChangeNotification)) { _ in
            reload()
        }
    }

    private func contentRow(_ title: String, count: Int) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text("\(count)")
                .foregroundStyle(.secondary)
        }
    }

    private var availableGreetingCount: Int {
        character.alternateGreetings.count + (character.firstMessage.isEmpty ? 0 : 1)
    }

    private func reload() {
        let characterID = character.id
        Task {
            if let updated = await Task.detached(priority: .utility, operation: {
                ChatService.shared.loadRoleplayCharacters().first { $0.id == characterID }
            }).value {
                character = updated
            }
        }
    }

    private func createEmbeddedWorldbook() {
        guard !isCreatingEmbeddedWorldbook else { return }
        isCreatingEmbeddedWorldbook = true
        let characterID = character.id
        let worldbookName = String(
            format: NSLocalizedString("%@ 的世界书", comment: "Default embedded lorebook name"),
            character.name
        )
        Task {
            await Task.detached(priority: .utility) {
                let worldbook = Worldbook(name: worldbookName, entries: [])
                ChatService.shared.saveWorldbook(worldbook)
                guard var updated = ChatService.shared.loadRoleplayCharacters().first(where: { $0.id == characterID }) else { return }
                updated.embeddedWorldbookID = worldbook.id
                ChatService.shared.saveRoleplayCharacter(updated)
            }.value
            isCreatingEmbeddedWorldbook = false
            reload()
        }
    }
}

private struct WatchPersonaEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var description = ""
    @State private var avatarData: Data?
    @State private var avatarURLText = ""
    @State private var isImportingAvatar = false
    @State private var avatarError: String?
    let onSave: (PersonaProfile, Data?) -> Void

    var body: some View {
        NavigationStack {
            Form {
                TextField(NSLocalizedString("名称", comment: "Name"), text: $name)
                TextField(NSLocalizedString("角色扮演资料", comment: "Persona roleplay profile"), text: $description)
                TextField(
                    NSLocalizedString("头像链接", comment: "Persona avatar URL field"),
                    text: $avatarURLText.watchKeyboardNewlineBinding()
                )
                Button {
                    loadAvatarFromURL()
                } label: {
                    Label(
                        NSLocalizedString("从 URL 载入头像", comment: "Load persona avatar from URL"),
                        systemImage: "person.crop.circle.badge.plus"
                    )
                }
                .disabled(isImportingAvatar)
                if isImportingAvatar {
                    ProgressView()
                }
                if avatarData != nil {
                    Label(NSLocalizedString("已选择新头像", comment: "New persona avatar selected"), systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                }
                if let avatarError {
                    Text(avatarError)
                        .etFont(.footnote)
                        .foregroundStyle(.red)
                }
                Button(NSLocalizedString("保存", comment: "Save")) {
                    onSave(PersonaProfile(name: name, description: description), avatarData)
                    dismiss()
                }
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .navigationTitle(NSLocalizedString("新增用户身份", comment: "Add persona"))
        }
    }

    private func loadAvatarFromURL() {
        let trimmed = avatarURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            avatarError = NSLocalizedString("链接不能为空。", comment: "URL cannot be empty")
            return
        }
        guard let url = URL(string: trimmed) else {
            avatarError = NSLocalizedString("链接格式无效，请输入完整 URL。", comment: "Invalid URL format")
            return
        }
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            avatarError = NSLocalizedString("仅支持 http/https 链接。", comment: "Only http or https is supported")
            return
        }

        avatarError = nil
        isImportingAvatar = true
        Task {
            do {
                var request = URLRequest(url: url)
                request.timeoutInterval = 45
                let (data, response) = try await NetworkSessionConfiguration.shared.securedData(for: request)
                if let httpResponse = response as? HTTPURLResponse, !(200...299).contains(httpResponse.statusCode) {
                    throw URLError(.badServerResponse)
                }
                avatarData = data
                avatarURLText = ""
                isImportingAvatar = false
            } catch {
                avatarError = error.localizedDescription
                isImportingAvatar = false
            }
        }
    }
}
