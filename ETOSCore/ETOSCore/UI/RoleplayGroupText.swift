import Foundation

public enum RoleplayGroupText {
    public static var restoreCollage: String { NSLocalizedString("roleplay.group.restoreCollage", value: "Restore member collage", comment: "恢复成员头像拼贴") }
    public static var library: String { NSLocalizedString("roleplay.group.library", value: "Groups", comment: "群组库") }
    public static var group: String { NSLocalizedString("roleplay.group.group", value: "Group chat", comment: "群聊") }
    public static var newGroup: String { NSLocalizedString("roleplay.group.newGroup", value: "New group", comment: "新建群组") }
    public static var members: String { NSLocalizedString("roleplay.group.members", value: "Group members", comment: "登场角色") }
    public static var start: String { NSLocalizedString("roleplay.group.start", value: "Start group chat", comment: "开启群聊") }
    public static var apply: String { NSLocalizedString("roleplay.group.apply", value: "Use a saved group", comment: "套用群组预设") }
    public static var saveAs: String { NSLocalizedString("roleplay.group.saveAs", value: "Save as group", comment: "另存为群组预设") }
    public static var strategy: String { NSLocalizedString("roleplay.group.strategy", value: "Speaking order", comment: "发言顺序") }
    public static var natural: String { NSLocalizedString("roleplay.group.natural", value: "Natural", comment: "自然发言") }
    public static var list: String { NSLocalizedString("roleplay.group.list", value: "Member order", comment: "按成员顺序") }
    public static var manual: String { NSLocalizedString("roleplay.group.manual", value: "Manual", comment: "手动点名") }
    public static var pooled: String { NSLocalizedString("roleplay.group.pooled", value: "Pooled", comment: "轮流抽选") }
    public static var mode: String { NSLocalizedString("roleplay.group.mode", value: "Character cards", comment: "角色卡组合") }
    public static var swap: String { NSLocalizedString("roleplay.group.swap", value: "Speaker only", comment: "仅当前角色") }
    public static var append: String { NSLocalizedString("roleplay.group.append", value: "Combine active members", comment: "合并启用成员") }
    public static var all: String { NSLocalizedString("roleplay.group.all", value: "Combine all members", comment: "合并所有成员") }
    public static var names: String { NSLocalizedString("roleplay.group.names", value: "Names in history", comment: "历史消息署名") }
    public static var noNames: String { NSLocalizedString("roleplay.group.noNames", value: "No names", comment: "不署名") }
    public static var speakerNames: String { NSLocalizedString("roleplay.group.speakerNames", value: "Characters only", comment: "仅角色") }
    public static var everyone: String { NSLocalizedString("roleplay.group.everyone", value: "User and characters", comment: "用户和角色") }
    public static var selfReplies: String { NSLocalizedString("roleplay.group.selfReplies", value: "Allow self replies", comment: "允许连续发言") }
    public static var hideMuted: String { NSLocalizedString("roleplay.group.hideMuted", value: "Hide muted avatars in collage", comment: "拼贴隐藏禁言成员") }
    public static var seed: String { NSLocalizedString("roleplay.group.seed", value: "Insert member greetings", comment: "插入成员开场白") }
    public static var delay: String { NSLocalizedString("roleplay.group.delay", value: "Auto delay (seconds)", comment: "自动发言间隔（秒）") }
    public static var prefix: String { NSLocalizedString("roleplay.group.prefix", value: "Field prefix", comment: "字段前缀") }
    public static var suffix: String { NSLocalizedString("roleplay.group.suffix", value: "Field suffix", comment: "字段后缀") }
    public static var scenario: String { NSLocalizedString("roleplay.group.scenario", value: "Scenario override", comment: "场景覆盖") }
    public static var examples: String { NSLocalizedString("roleplay.group.examples", value: "Example dialogue override", comment: "示例对话覆盖") }
    public static var opening: String { NSLocalizedString("roleplay.group.opening", value: "History opening prompt", comment: "历史起始提示词") }
    public static var nudge: String { NSLocalizedString("roleplay.group.nudge", value: "Speaker instruction", comment: "发言人提示词") }
    public static var muted: String { NSLocalizedString("roleplay.group.muted", value: "Mute", comment: "禁言") }
    public static var chance: String { NSLocalizedString("roleplay.group.chance", value: "Talkativeness", comment: "发言积极度") }
    public static var greetings: String { NSLocalizedString("roleplay.group.greetings", value: "Group-only greetings", comment: "群聊专属开场白") }
    public static var depthPrompt: String { NSLocalizedString("roleplay.group.depthPrompt", value: "Depth prompt", comment: "深度提示词") }
    public static var depth: String { NSLocalizedString("roleplay.group.depth", value: "Insertion depth", comment: "插入深度") }
    public static var next: String { NSLocalizedString("roleplay.group.next", value: "Continue one round", comment: "继续下一轮") }
    public static var force: String { NSLocalizedString("roleplay.group.force", value: "Choose next speaker", comment: "指定发言") }
    public static var autoMode: String { NSLocalizedString("roleplay.group.autoMode", value: "Auto mode", comment: "自动连续对话") }
    public static var queue: String { NSLocalizedString("roleplay.group.queue", value: "Speaking queue", comment: "等待发言") }
    public static var speaking: String { NSLocalizedString("roleplay.group.speaking", value: "Speaking", comment: "正在发言") }
    public static var up: String { NSLocalizedString("roleplay.group.up", value: "Move up", comment: "上移") }
    public static var down: String { NSLocalizedString("roleplay.group.down", value: "Move down", comment: "下移") }
    public static var cardChance: String { NSLocalizedString("roleplay.group.cardChance", value: "Use card talkativeness", comment: "使用角色卡积极度") }
    public static var help: String { NSLocalizedString("roleplay.group.help", value: "Add characters in speaking order and save the group to start a chat. Use the composer to choose a speaker, mute members or continue a round.", comment: "群组介绍说明") }

    public static var libraryCountFormat: String { NSLocalizedString("roleplay.group.libraryCount", value: "Groups (%d)", comment: "群组数量标题") }
    public static var emptyLibrary: String { NSLocalizedString("roleplay.group.emptyLibrary", value: "No Groups", comment: "暂无群组") }
    public static var emptyLibraryHint: String { NSLocalizedString("roleplay.group.emptyLibraryHint", value: "Combine multiple character cards and save speaking rules to start multi-character chats anytime.", comment: "空群组库说明") }
    public static var noMembers: String { NSLocalizedString("roleplay.group.noMembers", value: "No characters added", comment: "尚未添加角色") }
    public static var memberSummaryFormat: String { NSLocalizedString("roleplay.group.memberSummary", value: "%d characters · %@", comment: "成员数量与名称预览") }
    public static var memberCountOnlyFormat: String { NSLocalizedString("roleplay.group.memberCountOnly", value: "%d characters", comment: "仅成员数量") }
    public static var addMembers: String { NSLocalizedString("roleplay.group.addMembers", value: "Add Characters…", comment: "添加角色入口") }
    public static var selectMembersTitle: String { NSLocalizedString("roleplay.group.selectMembersTitle", value: "Select Characters", comment: "选择登场角色标题") }
    public static var noCardsAvailable: String { NSLocalizedString("roleplay.group.noCardsAvailable", value: "No character cards available. Import or create a card first.", comment: "无可用角色卡提示") }
    public static var memberSettingsTitle: String { NSLocalizedString("roleplay.group.memberSettingsTitle", value: "Member Settings", comment: "成员本场设置标题") }
    public static var mutedBadge: String { NSLocalizedString("roleplay.group.mutedBadge", value: "Muted", comment: "已禁言标记") }
    public static var mutedStatusFormat: String { NSLocalizedString("roleplay.group.mutedStatusFormat", value: "Muted · %@ talkativeness", comment: "已禁言与积极度副标题") }
    public static var chanceStatusFormat: String { NSLocalizedString("roleplay.group.chanceStatusFormat", value: "%@ talkativeness", comment: "积极度副标题") }
    public static var mutedFooter: String { NSLocalizedString("roleplay.group.mutedFooter", value: "Muted characters will not reply automatically and only speak when manually chosen.", comment: "禁言说明") }
    public static var orderSection: String { NSLocalizedString("roleplay.group.orderSection", value: "Speaking Order", comment: "发言次序分组") }
    public static var removeFromGroup: String { NSLocalizedString("roleplay.group.removeFromGroup", value: "Remove from Group", comment: "移出本场群聊") }
    public static var membersFooter: String { NSLocalizedString("roleplay.group.membersFooter", value: "List order controls sequential replies and greeting order. Select a character to adjust mute or talkativeness.", comment: "成员列表页脚") }
    public static var strategyNaturalFooter: String { NSLocalizedString("roleplay.group.strategyNaturalFooter", value: "Prioritizes characters mentioned in messages, then selects active members by talkativeness.", comment: "自然发言说明") }
    public static var strategyListFooter: String { NSLocalizedString("roleplay.group.strategyListFooter", value: "All unmuted characters reply in list order after each message.", comment: "按成员顺序说明") }
    public static var strategyManualFooter: String { NSLocalizedString("roleplay.group.strategyManualFooter", value: "Messages do not trigger automatic replies. Choose a speaker or continue a round from the composer menu.", comment: "手动点名说明") }
    public static var strategyPooledFooter: String { NSLocalizedString("roleplay.group.strategyPooledFooter", value: "Picks characters who have not spoken yet in the current cycle before resetting.", comment: "轮流抽选说明") }
    public static var displayAndOpeningSection: String { NSLocalizedString("roleplay.group.displayAndOpeningSection", value: "Opening & Display", comment: "开场与显示分组") }
    public static var advancedPrompts: String { NSLocalizedString("roleplay.group.advancedPrompts", value: "Advanced Prompts & Overrides", comment: "高级提示词与场景覆盖") }
    public static var joinFormatSection: String { NSLocalizedString("roleplay.group.joinFormatSection", value: "Multi-Card Join Formatting", comment: "多卡拼接格式分组") }
    public static var joinSwapHint: String { NSLocalizedString("roleplay.group.joinSwapHint", value: "Join prefixes and suffixes apply when Character Cards is set to combine members.", comment: "仅当前角色模式拼接提示") }
    public static var joinMacrosFooter: String { NSLocalizedString("roleplay.group.joinMacrosFooter", value: "Use <FIELDNAME> for the field title and {{char}} for that card's character name.", comment: "拼接宏说明") }
    public static var overrideFooter: String { NSLocalizedString("roleplay.group.overrideFooter", value: "Overrides individual card scenarios or example dialogues when filled. Leave empty to keep card defaults.", comment: "覆盖字段说明") }
    public static var namesFooter: String { NSLocalizedString("roleplay.group.namesFooter", value: "Controls whether speaker names are prefixed in model requests without altering saved chat messages.", comment: "历史署名说明") }
    public static var promptsSection: String { NSLocalizedString("roleplay.group.promptsSection", value: "Group Guidance Prompts", comment: "群聊引导提示词分组") }
    public static var restoreDefaultPrompts: String { NSLocalizedString("roleplay.group.restoreDefaultPrompts", value: "Restore Default Prompts", comment: "恢复默认提示词") }
    public static var defaultNameTwoFormat: String { NSLocalizedString("roleplay.group.defaultNameTwo", value: "%@, %@", comment: "双人默认群名格式") }
    public static var defaultNameMoreFormat: String { NSLocalizedString("roleplay.group.defaultNameMore", value: "%@, %@, etc.", comment: "多人默认群名格式") }
    public static var savedPresetNotice: String { NSLocalizedString("roleplay.group.savedPresetNotice", value: "Saved to Groups", comment: "已另存到群组库提示") }
    public static var customSetup: String { NSLocalizedString("roleplay.group.customSetup", value: "Custom (No Preset)", comment: "不使用预设") }
    public static var setupSessionGroup: String { NSLocalizedString("roleplay.group.setupSessionGroup", value: "Set Up Group Chat…", comment: "配置多人角色群聊入口") }
    public static var expandToGroup: String { NSLocalizedString("roleplay.group.expandToGroup", value: "Add Characters for Group Chat…", comment: "从单人添加更多角色开启群聊") }
    public static var exitGroupMode: String { NSLocalizedString("roleplay.group.exitGroupMode", value: "Exit Group Chat (Single Character)", comment: "退出群聊切回单人") }
    public static var pauseAutoMode: String { NSLocalizedString("roleplay.group.pauseAutoMode", value: "Pause Auto Mode", comment: "暂停自动连续对话") }
    public static var muteMenu: String { NSLocalizedString("roleplay.group.muteMenu", value: "Mute Members", comment: "成员禁言子菜单") }
    public static var settingsEllipsis: String { NSLocalizedString("roleplay.group.settingsEllipsis", value: "Group Chat Settings…", comment: "群聊设置入口") }
    public static var statusReplyingNextFormat: String { NSLocalizedString("roleplay.group.statusReplyingNext", value: "%@ replying · Next: %@", comment: "正在回复与下一位") }
    public static var statusReplyingFormat: String { NSLocalizedString("roleplay.group.statusReplying", value: "%@ is replying…", comment: "正在回复") }
    public static var statusQueueFormat: String { NSLocalizedString("roleplay.group.statusQueue", value: "Up next: %@", comment: "等待发言队列") }
    public static var statusAutoActive: String { NSLocalizedString("roleplay.group.statusAutoActive", value: "Auto mode active", comment: "自动连续对话开启中") }
    public static var pauseButton: String { NSLocalizedString("roleplay.group.pauseButton", value: "Pause", comment: "暂停按钮") }
    public static var stopButton: String { NSLocalizedString("roleplay.group.stopButton", value: "Stop", comment: "停止按钮") }
    public static var greetingItemTitleFormat: String { NSLocalizedString("roleplay.group.greetingItemTitle", value: "Group Greeting %d", comment: "群聊开场白序号标题") }
    public static var emptyGreetingPreview: String { NSLocalizedString("roleplay.group.emptyGreetingPreview", value: "Tap to enter greeting", comment: "空开场白占位") }
    public static var greetingsFooter: String { NSLocalizedString("roleplay.group.greetingsFooter", value: "New group chats randomly pick from these greetings first, falling back to regular greetings when empty.", comment: "群聊专属开场白说明") }
    public static var depthFooter: String { NSLocalizedString("roleplay.group.depthFooter", value: "Depth 0 inserts right after the latest message; larger values move earlier in history. Ignored when prompt is empty.", comment: "深度提示词说明") }
    public static var unfavorite: String { NSLocalizedString("roleplay.group.unfavorite", value: "Unfavorite", comment: "取消收藏") }
    public static var nameSeparator: String { NSLocalizedString("roleplay.group.nameSeparator", value: ", ", comment: "角色名列表分隔符") }

    public static func memberSummary(ids: [UUID], cardsByID: [UUID: RoleplayCharacter]) -> String {
        guard !ids.isEmpty else { return noMembers }
        let names = ids.compactMap { cardsByID[$0]?.name }.filter { !$0.isEmpty }
        guard !names.isEmpty else {
            return String(format: memberCountOnlyFormat, ids.count)
        }
        let preview = names.prefix(4).joined(separator: nameSeparator)
        let displayNames = names.count > 4 ? "\(preview)…" : preview
        return String(format: memberSummaryFormat, ids.count, displayNames)
    }

    public static func suggestedGroupName(ids: [UUID], cardsByID: [UUID: RoleplayCharacter]) -> String {
        let names = ids.compactMap { cardsByID[$0]?.name.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        switch names.count {
        case 0: return group
        case 1: return names[0]
        case 2: return String(format: defaultNameTwoFormat, names[0], names[1])
        default: return String(format: defaultNameMoreFormat, names[0], names[1])
        }
    }
}
