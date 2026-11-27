import SwiftUI

struct RoleplayGroupDisplay: Sendable {
    let members: [RoleplayCharacter]
    let muted: Set<UUID>
    let avatar: String?
    let tiles: [String?]
    init(ids: [UUID], cards: [UUID: RoleplayCharacter], settings: RoleplayGroupSettings, avatar: String?) {
        let ordered = ids.compactMap { cards[$0] }
        let disabled = Set(settings.disabledCharacterIDs)
        members = ordered
        muted = disabled
        self.avatar = avatar
        tiles = ordered.lazy.filter { !settings.hideMutedAvatars || !disabled.contains($0.id) }.prefix(4).map(\.avatarFileName)
    }
}

public struct RoleplayGroupAvatar: View {
    @ObservedObject private var model = ChatAvatarModel.shared
    private let id: UUID
    private let isSession: Bool
    private let size: CGFloat

    public init(sessionID: UUID, size: CGFloat = ChatAvatarImage.diameter) {
        self.id = sessionID
        self.isSession = true
        self.size = size
    }

    public init(groupID: UUID, size: CGFloat = ChatAvatarImage.diameter) {
        self.id = groupID
        self.isSession = false
        self.size = size
    }

    public var body: some View {
        // 非群聊会话返回零占位 EmptyView，不破坏普通会话列表行的对齐。
        if let group = isSession ? model.groupSessions[id] : model.groupPresets[id] {
            avatarContent(for: group)
                .frame(width: size, height: size)
                .clipShape(Circle())
                .overlay {
                    Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                }
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func avatarContent(for group: RoleplayGroupDisplay) -> some View {
        if let avatar = group.avatar {
            ChatAvatarImage(fileName: avatar, size: size)
        } else if group.tiles.isEmpty {
            ZStack {
                Circle().fill(Color.secondary.opacity(0.14))
                Image(systemName: "person.2.fill")
                    .font(.system(size: size * 0.42, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        } else if group.tiles.count == 1 {
            ChatAvatarImage(fileName: group.tiles[0], size: size)
        } else {
            let gap: CGFloat = 1
            let half = max(1, (size - gap) / 2)
            ZStack {
                Color.secondary.opacity(0.1)
                if group.tiles.count == 2 {
                    HStack(spacing: gap) {
                        RoleplayGroupAvatarTile(fileName: group.tiles[0], width: half, height: size)
                        RoleplayGroupAvatarTile(fileName: group.tiles[1], width: half, height: size)
                    }
                } else if group.tiles.count == 3 {
                    // 3 人采用左 1 右 2 紧凑对称拼贴，填满圆形区域不留死角缺口。
                    HStack(spacing: gap) {
                        RoleplayGroupAvatarTile(fileName: group.tiles[0], width: half, height: size)
                        VStack(spacing: gap) {
                            RoleplayGroupAvatarTile(fileName: group.tiles[1], width: half, height: half)
                            RoleplayGroupAvatarTile(fileName: group.tiles[2], width: half, height: half)
                        }
                    }
                } else {
                    VStack(spacing: gap) {
                        HStack(spacing: gap) {
                            RoleplayGroupAvatarTile(fileName: group.tiles[0], width: half, height: half)
                            RoleplayGroupAvatarTile(fileName: group.tiles[1], width: half, height: half)
                        }
                        HStack(spacing: gap) {
                            RoleplayGroupAvatarTile(fileName: group.tiles[2], width: half, height: half)
                            RoleplayGroupAvatarTile(fileName: group.tiles[3], width: half, height: half)
                        }
                    }
                }
            }
        }
    }
}

private struct RoleplayGroupAvatarTile: View {
    let fileName: String?
    let width: CGFloat
    let height: CGFloat
    @State private var image: PreparedDisplayImage?
    @Environment(\.displayScale) private var scale

    var body: some View {
        Group {
            if let image {
                #if canImport(UIKit)
                Image(uiImage: image.image).resizable().scaledToFill()
                #else
                Image(nsImage: image.image).resizable().scaledToFill()
                #endif
            } else {
                ZStack {
                    Color.secondary.opacity(0.15)
                    Image(systemName: "person.fill")
                        .font(.system(size: min(width, height) * 0.48, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: width, height: height)
        .clipped()
        .task(id: "\(fileName ?? "")|\(width)x\(height)|\(scale)") {
            image = nil
            guard let fileName else { return }
            let side = max(width, height)
            let prepared = await DisplayImageLoader.shared.attachment(
                named: fileName,
                target: DisplayImageTarget(size: CGSize(width: side, height: side), scale: scale)
            )
            guard !Task.isCancelled else { return }
            image = prepared
        }
    }
}

public struct RoleplaySpeakerBadge: View {
    @ObservedObject private var model = ChatAvatarModel.shared
    let message: ChatMessage
    let sessionID: UUID?
    let showsCompactAvatar: Bool

    #if os(watchOS)
    private static let compactAvatarSize: CGFloat = 16
    #else
    private static let compactAvatarSize: CGFloat = 18
    #endif

    public init(_ message: ChatMessage, sessionID: UUID? = nil, showsCompactAvatar: Bool = true) {
        self.message = message
        self.sessionID = sessionID
        self.showsCompactAvatar = showsCompactAvatar
    }

    public var body: some View {
        let speakerName = model.displayName(role: .assistant, sessionID: sessionID, message: message)
        if showsCompactAvatar {
            HStack(spacing: 6) {
                ChatAvatarImage(
                    fileName: model.fileName(role: .assistant, sessionID: sessionID, message: message),
                    size: Self.compactAvatarSize
                )
                .accessibilityHidden(true)
                Text(speakerName)
                    .font(.caption)
                    .fontWeight(.medium)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        } else {
            Text(speakerName)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}
