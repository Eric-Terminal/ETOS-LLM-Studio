import Combine
import SwiftUI

@MainActor
public final class ChatAvatarModel: ObservableObject {
    public static let shared = ChatAvatarModel()
    @Published var configuration = ChatAvatarConfiguration()
    @Published private var ordinary = ChatAvatarPair()
    @Published private var sessions: [UUID: ChatAvatarPair] = [:]
    @Published private var ordinaryNames = ChatAvatarNames()
    @Published private var sessionNames: [UUID: ChatAvatarNames] = [:]
    @Published var groupSessions: [UUID: RoleplayGroupDisplay] = [:]
    @Published var groupPresets: [UUID: RoleplayGroupDisplay] = [:]
    @Published var speakerCards: [UUID: RoleplayCharacter] = [:]
    @Published var errorMessage: String?
    private var pendingWrite: Task<Void, Never>?
    private var pendingVisibility: [Bool: (id: UUID, visible: Bool)] = [:]
    private var pendingLayout: (id: UUID, value: ChatAvatarLayout)?
    private var observations = Set<AnyCancellable>()
    private var revision = UUID()

    private init() {
        for name in [ChatAvatarStore.didChange, .globalSystemPromptStoreDidChange,
                     RoleplayStore.didChangeNotification, AppConfigStore.persistentStoreDidLoadNotification, .snapshotRestoreDidFinish] {
            NotificationCenter.default.publisher(for: name)
                .filter { notification in
                    notification.name != RoleplayStore.didChangeNotification
                    || notification.userInfo?[RoleplayStore.changeKindUserInfoKey] as? String != RoleplayStore.variablesChangeKind
                }
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.reload() }
                .store(in: &observations)
        }
        reload()
    }

    public func reload() {
        let token = UUID()
        revision = token
        Task { [weak self] in
            let result = await Task.detached {
                let configuration = ChatAvatarStore.shared.load()
                let prompts = GlobalSystemPromptStore.load()
                let promptID = prompts.selectedEntryID
                let prompt = prompts.entries.first { $0.id == promptID }
                let store = RoleplayStore.shared
                let library = store.queue.sync { store.loadLibraryUnlocked() }
                let characters = Dictionary(uniqueKeysWithValues: library.characters.map { ($0.id, $0) })
                let personas = Dictionary(uniqueKeysWithValues: library.personas.map { ($0.id, $0) })
                let ordinary = ChatAvatarPair.resolve(configuration: configuration, promptID: promptID, character: nil, persona: nil)
                var sessions: [UUID: ChatAvatarPair] = [:]
                var names: [UUID: ChatAvatarNames] = [:]
                let presets = Dictionary(library.groups.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                let groupPresets = presets.mapValues { group in
                    RoleplayGroupDisplay(ids: group.characterIDs, cards: characters, settings: group.settings, avatar: group.avatarFileName)
                }
                var groupSessions: [UUID: RoleplayGroupDisplay] = [:]
                for binding in library.bindings {
                    if binding.isGroupChat {
                        groupSessions[binding.sessionID] = RoleplayGroupDisplay(ids: binding.characterIDs, cards: characters,
                            settings: binding.groupSettings, avatar: binding.groupID.flatMap { presets[$0]?.avatarFileName })
                    }
                    // 与酒馆运行时一致：至少一个有效角色才启用酒馆身份。
                    guard let character = binding.characterIDs.compactMap({ characters[$0] }).first else { continue }
                    sessions[binding.sessionID] = .resolve(configuration: configuration, promptID: promptID,
                        character: character, persona: binding.personaID.flatMap { personas[$0] })
                    names[binding.sessionID] = .resolve(prompt: prompt, character: character,
                        persona: binding.personaID.flatMap { personas[$0] })
                }
                return (configuration, ordinary, sessions,
                        ChatAvatarNames.resolve(prompt: prompt, character: nil, persona: nil), names, characters, groupSessions, groupPresets)
            }.value
            guard let self, self.revision == token else { return }
            var configuration = result.0
            if let pending = self.pendingVisibility[true] { configuration.showAssistant = pending.visible }
            if let pending = self.pendingVisibility[false] { configuration.showUser = pending.visible }
            if let pending = self.pendingLayout { configuration.layout = pending.value }
            self.configuration = configuration
            self.ordinary = result.1
            self.sessions = result.2
            self.ordinaryNames = result.3
            self.sessionNames = result.4
            self.speakerCards = result.5
            self.groupSessions = result.6
            self.groupPresets = result.7
        }
    }

    func setVisibility(assistant: Bool, visible: Bool) {
        let id = UUID()
        pendingVisibility[assistant] = (id, visible)
        if assistant { configuration.showAssistant = visible } else { configuration.showUser = visible }
        let previous = pendingWrite
        pendingWrite = Task { [weak self] in
            await previous?.value
            do {
                try await Task.detached {
                    try ChatAvatarStore.shared.setVisibility(assistant: assistant, visible: visible)
                }.value
            } catch {
                self?.errorMessage = error.localizedDescription
            }
            if self?.pendingVisibility[assistant]?.id == id { self?.pendingVisibility[assistant] = nil }
            self?.reload()
        }
    }

    public func isVisible(role: MessageRole) -> Bool {
        configuration.isVisible(role: role)
    }

    public var layout: ChatAvatarLayout { configuration.layout }

    public func isGroupSession(_ sessionID: UUID?) -> Bool {
        guard let sessionID else { return false }
        return groupSessions[sessionID] != nil
    }

    /// 仅在群聊会话中展示多角色发言人标识；单聊会话完全遵循用户原有的头像开关与侧边/顶部布局。
    public func showsRoleplaySpeaker(_ message: ChatMessage, sessionID: UUID?) -> Bool {
        message.role == .assistant && isGroupSession(sessionID)
    }

    public func showsSideAvatar(role: MessageRole) -> Bool {
        isVisible(role: role) && layout.position == .side
    }

    public func showsHeader(role: MessageRole) -> Bool {
        isVisible(role: role) && layout.position == .above
    }

    func setLayout(_ layout: ChatAvatarLayout) {
        let id = UUID()
        pendingLayout = (id, layout)
        configuration.layout = layout
        let previous = pendingWrite
        pendingWrite = Task { [weak self] in
            // 与开关写入共用队列；快速调节间距时，旧通知不能覆盖尚未保存的最新值。
            await previous?.value
            do {
                try await Task.detached { try ChatAvatarStore.shared.setLayout(layout) }.value
            } catch {
                self?.errorMessage = error.localizedDescription
            }
            if self?.pendingLayout?.id == id { self?.pendingLayout = nil }
            self?.reload()
        }
    }

    func displayName(role: MessageRole, sessionID: UUID?, message: ChatMessage? = nil) -> String {
        let names = sessionID.flatMap { sessionNames[$0] } ?? ordinaryNames
        if role == .user {
            return names.user ?? NSLocalizedString("avatar.me", value: "Me", comment: "")
        }
        if role == .assistant {
            if let characterID = message?.roleplayCharacterID,
               let cardName = speakerCards[characterID]?.name, !cardName.isEmpty {
                return cardName
            }
            if let snapshot = message?.roleplayCharacterNameSnapshot, !snapshot.isEmpty {
                return snapshot
            }
        }
        return names.assistant ?? NSLocalizedString("avatar.ai", value: "AI", comment: "")
    }

    func fileName(role: MessageRole, sessionID: UUID?, message: ChatMessage? = nil) -> String? {
        let pair = sessionID.flatMap { sessions[$0] } ?? ordinary
        if role == .user {
            return pair.user
        }
        if role == .assistant,
           let characterID = message?.roleplayCharacterID,
           let cardAvatar = speakerCards[characterID]?.avatarFileName {
            return cardAvatar
        }
        return pair.assistant
    }
}

/// 每行只查已准备好的字典；图片加载器在后台合并同一头像的请求与缓存。
public struct ChatMessageAvatar: View {
    @ObservedObject private var model = ChatAvatarModel.shared
    let role: MessageRole
    let sessionID: UUID?
    let message: ChatMessage?
    let showsImage: Bool

    public init(role: MessageRole, sessionID: UUID?, message: ChatMessage? = nil, showsImage: Bool = true) {
        self.role = role
        self.sessionID = sessionID
        self.message = message
        self.showsImage = showsImage
    }

    public var body: some View {
        if model.isVisible(role: role) {
            if showsImage {
                ChatAvatarImage(
                    fileName: model.fileName(role: role, sessionID: sessionID, message: message),
                    isUser: role == .user
                )
                .accessibilityHidden(true)
            } else {
                // 续写只保留横向占位，不加载图片，也不抬高短工具消息的高度。
                Color.clear.frame(width: ChatAvatarImage.diameter, height: 0)
                    .accessibilityHidden(true)
            }
        }
    }
}

public struct ChatAvatarImage: View {
    let fileName: String?
    let isUser: Bool
    let size: CGFloat
    @State private var image: PreparedDisplayImage?
    @Environment(\.displayScale) private var scale
    #if os(watchOS)
    public static let diameter: CGFloat = 24
    #else
    public static let diameter: CGFloat = 32
    #endif

    public init(fileName: String?, isUser: Bool = false, size: CGFloat = Self.diameter) {
        self.fileName = fileName
        self.isUser = isUser
        self.size = size
    }

    public var body: some View {
        Group {
            if let image {
                #if canImport(UIKit)
                Image(uiImage: image.image).resizable().scaledToFill()
                #else
                Image(nsImage: image.image).resizable().scaledToFill()
                #endif
            } else {
                ZStack {
                    Circle().fill(Color.secondary.opacity(0.12))
                    Image(systemName: isUser ? "person.fill" : "sparkles")
                        .font(.system(size: size * 0.48, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .task(id: "\(fileName ?? "")|\(size)|\(scale)") {
            image = nil
            guard let fileName else { return }
            let prepared = await DisplayImageLoader.shared.attachment(named: fileName,
                target: DisplayImageTarget(size: CGSize(width: size, height: size), scale: scale))
            guard !Task.isCancelled else { return }
            image = prepared
        }
    }
}
