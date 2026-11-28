// ============================================================================
// SettingsView.swift
// ============================================================================
// SettingsView 界面 (iOS)
// - 负责该功能在 iOS 端的交互与展示
// - 遵循项目现有视图结构与状态流
// ============================================================================

import SwiftUI
import Foundation
import ETOSCore

enum SettingsNavigationDestination: Hashable, Identifiable {
    case guide(GuideNavigationDestination)
    case modelManagement
    case dailyPulse
    case dailyPulseCard(runID: UUID, cardID: UUID)
    case feedbackCenter
    case feedbackIssue(issueNumber: Int)
    case achievementJournal
    case updateTimeline

    var id: String {
        switch self {
        case .guide(let target): return "guide-\(target.rawValue)"
        case .modelManagement:
            return "modelManagement"
        case .dailyPulse:
            return "dailyPulse"
        case .dailyPulseCard(let runID, let cardID):
            return "dailyPulseCard-\(runID.uuidString)-\(cardID.uuidString)"
        case .feedbackCenter:
            return "feedbackCenter"
        case .feedbackIssue(let issueNumber):
            return "feedbackIssue-\(issueNumber)"
        case .achievementJournal:
            return "achievementJournal"
        case .updateTimeline:
            return "updateTimeline"
        }
    }
}

private enum CoreSettingsNavigationDestination: Hashable {
    case modelManagement
    case conversation
    case prompts
    case output
    case display
    case sync
}

struct SettingsCoreGridLayout: Equatable {
    private static let compactCardHeight: CGFloat = 100
    private static let wideCardHeight: CGFloat = 140

    let columnCount: Int
    let preferredCardHeight: CGFloat
    let usesListRows: Bool

    static func resolved(
        availableSize: CGSize,
        hasVerticalDivision: Bool,
        usesAccessibilitySize: Bool
    ) -> SettingsCoreGridLayout {
        // 矮窗口不一定宽；活动折痕下改用系统列表行，避免自定义卡片跨过折痕。
        let columns = usesAccessibilitySize || availableSize.width < 340 ? 1
            : (availableSize.width >= 720 ? 3 : 2)
        let height = availableSize.width >= 720 && availableSize.height >= 500
            ? wideCardHeight : compactCardHeight
        return SettingsCoreGridLayout(
            columnCount: columns,
            preferredCardHeight: height,
            usesListRows: hasVerticalDivision
        )
    }
}

struct SettingsView: View {
    private static let portraitCoreSettingsColumns = Array(
        repeating: GridItem(.flexible()),
        count: 2
    )
    private static let singleCoreSettingsColumn = [GridItem(.flexible())]
    private static let landscapeCoreSettingsColumns = Array(
        repeating: GridItem(.flexible()),
        count: 3
    )
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @EnvironmentObject private var viewModel: ChatViewModel
    @ObservedObject private var announcementManager = AnnouncementManager.shared
    @ObservedObject private var pulseManager = DailyPulseManager.shared
    @ObservedObject private var deliveryCoordinator = DailyPulseDeliveryCoordinator.shared
    @ObservedObject private var appConfig = AppConfigStore.shared
    let requestedDestination: SettingsNavigationDestination?
    @State private var coreSettingsDestination: CoreSettingsNavigationDestination?
    @State private var settingsResearchTask: Task<Void, Never>?

    init(requestedDestination: SettingsNavigationDestination? = nil) {
        self.requestedDestination = requestedDestination
    }
    
    var body: some View {
        if let requestedDestination {
            requestedPage(requestedDestination)
        } else {
            settingsRoot
        }
    }

    private var settingsRoot: some View {
        GeometryReader { proxy in
            settingsContent(layout: SettingsCoreGridLayout.resolved(
                availableSize: proxy.size,
                hasVerticalDivision: hasVerticalDivision(in: proxy),
                usesAccessibilitySize: dynamicTypeSize.isAccessibilitySize
            ))
        }
    }

    private func hasVerticalDivision(in proxy: GeometryProxy) -> Bool {
        #if canImport(SwiftUI, _version: 8.1)
        if #available(iOS 27.1, *), let division = proxy.reservedRegions(kind: .division).first {
            return division.frame.height > division.frame.width
        }
        #endif
        return false
    }

    private func settingsContent(layout: SettingsCoreGridLayout) -> some View {
        List {
            Section {
                if layout.usesListRows {
                    coreSettingsEntries(layout: layout)
                } else {
                    coreSettingsGrid(layout: layout)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }

            Section(NSLocalizedString("拓展能力", comment: "设置拓展能力分组")) {
                NavigationLink {
                    ToolCenterView()
                        .environmentObject(viewModel)
                } label: {
                    SettingsListIconLabel("工具中心", icon: .toolCenter)
                }

                NavigationLink {
                    DailyPulseView()
                        .environmentObject(viewModel)
                } label: {
                    HStack(spacing: 8) {
                        settingsListIcon(.dailyPulse)
                        Text(NSLocalizedString("每日脉冲", comment: "每日脉冲入口标题"))
                        Spacer()
                        if let status = dailyPulseEntryStatusText {
                            Text(status)
                                .etFont(.caption)
                                .foregroundStyle(pulseManager.hasUnviewedTodayRun ? .blue : .secondary)
                        }
                    }
                }

                NavigationLink {
                    UsageAnalyticsView()
                } label: {
                    SettingsListIconLabel("用量统计", icon: .usageAnalytics)
                }

                NavigationLink {
                    LongTermMemoryFeatureView()
                        .environmentObject(viewModel)
                } label: {
                    SettingsListIconLabel("记忆系统", icon: .memory)
                }

                NavigationLink {
                    MCPIntegrationView()
                } label: {
                    SettingsListIconLabel("MCP 工具集成", icon: .mcp)
                }

                NavigationLink {
                    AgentSkillsView()
                } label: {
                    SettingsListIconLabel("Agent Skills", icon: .agentSkills)
                }

                NavigationLink {
                    ShortcutIntegrationView()
                } label: {
                    SettingsListIconLabel("快捷指令工具集成", icon: .shortcuts)
                }

                NavigationLink {
                    RoleplaySettingsView().environmentObject(viewModel)
                } label: {
                    SettingsListIconLabel("角色扮演与酒馆兼容", icon: .roleplay)
                }

                NavigationLink {
                    WorldbookSettingsView().environmentObject(viewModel)
                } label: {
                    SettingsListIconLabel("世界书", icon: .worldbook)
                }

                NavigationLink {
                    speechPage
                } label: {
                    SettingsListIconLabel("语音输入", icon: .speechInput)
                }

                NavigationLink {
                    LocalLinuxFeatureView(sessionID: viewModel.currentSession?.id)
                } label: {
                    SettingsListIconLabel("本地 Linux", icon: .localLinux)
                }

                NavigationLink {
                    BrowserAgentFeatureView(sessionID: viewModel.currentSession?.id)
                } label: {
                    SettingsListIconLabel("Browser Agent", icon: .browserAgent)
                }

                NavigationLink {
                    ExtendedFeaturesView()
                        .environmentObject(viewModel)
                } label: {
                    SettingsListIconLabel("拓展功能", icon: .extendedFeatures)
                }
            }

            Section(NSLocalizedString("帮助", comment: "设置帮助分组")) {
                NavigationLink {
                    GuideSettingsView()
                        .environmentObject(viewModel)
                } label: {
                    SettingsListIconLabel("使用助手", value: "App Guide", icon: .guide)
                }
            }
            // MARK: - 公告通知 Section
            if announcementManager.shouldShowInSettings {
                Section(NSLocalizedString("系统公告", comment: "系统公告分组")) {
                    ForEach(announcementManager.currentAnnouncements, id: \.uniqueKey) { announcement in
                        NavigationLink {
                            AnnouncementDetailView(
                                announcement: announcement,
                                announcementManager: announcementManager
                            )
                        } label: {
                            HStack {
                                announcementIcon(for: announcement.type)
                                Text(announcement.title)
                                    .lineLimit(2)
                            }
                        }
                    }
                }
            }

            Section(NSLocalizedString("关于", comment: "设置关于分组")) {
                NavigationLink {
                    AboutView()
                } label: {
                    SettingsListIconLabel("关于 ETOS LLM Studio", icon: .about)
                }
            }
        }
        .navigationTitle(NSLocalizedString("设置", comment: "设置页标题"))
        .guidePageContext(
            descriptor: GuidePageDescriptor(
                id: "settings-root",
                title: NSLocalizedString("设置", comment: "设置页向导上下文标题"),
                documents: [GuideDocumentReference(id: "guide-overview", title: "Guide Overview"),
                    GuideDocumentReference(id: "adaptive-layout", title: "Adaptive Layout"),
                    GuideDocumentReference(id: "settings-extended", title: "Extended Features")]
            ),
            isFallback: true,
            snapshot: {
                GuidePageSnapshot(fields: [
                    "provider_count": GuideSnapshotField(
                        label: NSLocalizedString("提供商数量", comment: "设置页向导快照字段"),
                        value: .int(viewModel.providers.count),
                        access: .readOnly
                    ),
                    "selected_model": GuideSnapshotField(
                        label: NSLocalizedString("当前模型", comment: "设置页向导快照字段"),
                        value: .string(viewModel.selectedModel?.model.displayName ?? ""),
                        access: .readOnly
                    )
                ])
            }
        )
        .onAppear {
            scheduleSettingsResearchAchievementIfNeeded()
        }
        .onDisappear {
            cancelSettingsResearchAchievementTask()
        }
        .onChange(of: viewModel.enableMarkdown) { _, isEnabled in
            if !isEnabled, viewModel.enableAdvancedRenderer {
                viewModel.enableAdvancedRenderer = false
            }
        }
        .navigationDestination(item: $coreSettingsDestination) { destination in
            corePage(destination)
        }
    }

    @ViewBuilder
    private func corePage(_ destination: CoreSettingsNavigationDestination) -> some View {
        switch destination {
        case .modelManagement:
            ProviderListView()
                .environmentObject(viewModel)
        case .conversation:
            advancedSettingsView(destination: .conversation)
        case .prompts:
            advancedSettingsView(destination: .prompts)
        case .output:
            advancedSettingsView(destination: .output)
        case .display:
            DisplaySettingsView(
                enableMarkdown: $viewModel.enableMarkdown,
                enableBackground: $viewModel.enableBackground,
                backgroundBlur: $viewModel.backgroundBlur,
                backgroundOpacity: $viewModel.backgroundOpacity,
                enableAutoRotateBackground: $viewModel.enableAutoRotateBackground,
                currentBackgroundImage: $viewModel.currentBackgroundImage,
                backgroundContentMode: $viewModel.backgroundContentMode,
                enableLiquidGlass: $viewModel.enableLiquidGlass,
                enableChatTopBlurFade: $viewModel.enableChatTopBlurFade,
                enableAdvancedRenderer: $viewModel.enableAdvancedRenderer,
                enableAutoReasoningPreview: $viewModel.enableAutoReasoningPreview,
                enableNoBubbleUI: $viewModel.enableNoBubbleUI,
                allBackgrounds: viewModel.backgroundImages
            )
        case .sync:
            DeviceSyncSettingsView()
        }
    }

    @ViewBuilder
    private func requestedPage(_ destination: SettingsNavigationDestination) -> some View {
        switch destination {
        case .guide(let target): guidePage(target)
        case .modelManagement:
            ProviderListView()
                .environmentObject(viewModel)
        case .dailyPulse:
            DailyPulseView()
                .environmentObject(viewModel)
        case .dailyPulseCard(let runID, let cardID):
            DailyPulseView(initialRunID: runID, initialCardID: cardID)
                .environmentObject(viewModel)
        case .feedbackCenter:
            FeedbackCenterView()
        case .feedbackIssue(let issueNumber):
            FeedbackDetailView(issueNumber: issueNumber)
        case .achievementJournal:
            AchievementJournalView()
        case .updateTimeline:
            UpdateTimelineView()
        }
    }

    private var speechPage: some View {
        SpeechInputSettingsView(
            enableSpeechInput: $viewModel.enableSpeechInput,
            selectedSpeechModel: Binding(get: { viewModel.selectedSpeechModel }, set: { viewModel.setSelectedSpeechModel($0) }),
            sendSpeechAsAudio: $viewModel.sendSpeechAsAudio,
            audioRecordingFormat: Binding(
                get: { viewModel.audioRecordingFormat },
                set: { viewModel.audioRecordingFormat = $0 }
            ),
            speechModels: viewModel.speechModels
        )
    }

    @ViewBuilder
    private func guidePage(_ target: GuideNavigationDestination) -> some View {
        switch target {
        case .providerManagement: corePage(.modelManagement)
        case .conversationSettings: corePage(.conversation)
        case .promptSettings: corePage(.prompts)
        case .outputSettings: corePage(.output)
        case .appearanceSettings: corePage(.display)
        case .syncAndBackup: corePage(.sync)
        case .dataImport: ThirdPartyImportView()
        case .roleplayAndTavern: RoleplaySettingsView()
        case .worldbook: WorldbookSettingsView()
        case .memorySystem: LongTermMemoryFeatureView()
        case .dailyPulse: DailyPulseView()
        case .toolCenter: ToolCenterView()
        case .mcpTools: MCPIntegrationView()
        case .shortcutTools: ShortcutIntegrationView()
        case .agentSkills: AgentSkillsView()
        case .speechInput: speechPage
        case .ttsSettings: TTSSettingsView()
        case .localLinux: LocalLinuxFeatureView(sessionID: viewModel.currentSession?.id)
        case .networkProxy: GlobalProxySettingsView()
        case .connectionExceptions: NetworkConnectionSecuritySettingsView()
        case .feedbackCenter: FeedbackCenterView()
        case .feedbackCompose: FeedbackComposeView()
        case .aboutAndLogs: AboutView()
        }
    }

    /// 由外层容器同步提供宽度；键盘和折叠不会沿用进入页面时的旧尺寸等级。
    private func coreSettingsGrid(layout: SettingsCoreGridLayout) -> some View {
        let columns = layout.columnCount == 3
            ? Self.landscapeCoreSettingsColumns
            : (layout.columnCount == 1 ? Self.singleCoreSettingsColumn : Self.portraitCoreSettingsColumns)

        return LazyVGrid(columns: columns) {
            coreSettingsEntries(layout: layout)
        }
    }

    @ViewBuilder
    private func coreSettingsEntries(layout: SettingsCoreGridLayout) -> some View {
        coreSettingsButton(
            titleKey: "模型管理",
            icon: .providerManagement,
            destination: .modelManagement,
            layout: layout
        )
        coreSettingsButton(
            titleKey: "会话",
            icon: .conversationSettings,
            destination: .conversation,
            layout: layout
        )
        coreSettingsButton(
            titleKey: "提示词",
            icon: .promptSettings,
            destination: .prompts,
            layout: layout
        )
        coreSettingsButton(
            titleKey: "输出",
            icon: .outputSettings,
            destination: .output,
            layout: layout
        )
        coreSettingsButton(
            titleKey: "背景与视觉",
            icon: .display,
            destination: .display,
            layout: layout
        )
        coreSettingsButton(
            titleKey: "同步与备份",
            icon: .sync,
            destination: .sync,
            layout: layout
        )
    }

    @ViewBuilder
    private func coreSettingsButton(
        titleKey: String,
        icon: SettingsListIcon,
        destination: CoreSettingsNavigationDestination,
        layout: SettingsCoreGridLayout
    ) -> some View {
        if layout.usesListRows {
            Button {
                coreSettingsDestination = destination
            } label: {
                SettingsListIconLabel(titleKey, icon: icon)
            }
            .tint(.primary)
        } else {
            Button {
                coreSettingsDestination = destination
            } label: {
                SettingsCategoryCard(
                    titleKey,
                    icon: icon,
                    preferredHeight: layout.preferredCardHeight
                )
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - 辅助方法

    @ViewBuilder
    private func settingsListIcon(_ icon: SettingsListIcon) -> some View {
        if appConfig.settingsColorfulIconsEnabled {
            SettingsListIconView(icon: icon)
        } else {
            SettingsListPlainIconView(icon: icon)
        }
    }

    /// 根据公告类型返回对应图标
    @ViewBuilder
    private func announcementIcon(for type: AnnouncementType) -> some View {
        switch type {
        case .info:
            Image(systemName: "info.circle.fill")
                .foregroundColor(.blue)
        case .warning:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.orange)
        case .blocking:
            Image(systemName: "exclamationmark.octagon.fill")
                .foregroundColor(.red)
        @unknown default:
            Image(systemName: "bell.fill")
                .foregroundColor(.gray)
        }
    }

    private func scheduleSettingsResearchAchievementIfNeeded() {
        cancelSettingsResearchAchievementTask()
        guard !AchievementCenter.shared.hasUnlocked(id: .settingsResearcher) else { return }

        let delay = UInt64(AchievementTriggerEvaluator.settingsResearchDuration * 1_000_000_000)
        settingsResearchTask = Task {
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            guard AchievementTriggerEvaluator.shouldUnlockSettingsResearcher(
                elapsedTime: AchievementTriggerEvaluator.settingsResearchDuration
            ) else { return }
            let hasUnlocked = AchievementCenter.shared.hasUnlocked(id: .settingsResearcher)
            guard !hasUnlocked else { return }
            await AchievementCenter.shared.unlock(id: .settingsResearcher)
        }
    }

    private func cancelSettingsResearchAchievementTask() {
        settingsResearchTask?.cancel()
        settingsResearchTask = nil
    }

    private var dailyPulseEntryStatusText: String? {
        if pulseManager.isPreparingTodayPulse {
            return NSLocalizedString("准备中", comment: "每日脉冲准备中状态")
        }
        if pulseManager.hasUnviewedTodayRun {
            return NSLocalizedString("今日待查看", comment: "每日脉冲今日未查看状态")
        }
        if pulseManager.todayRun != nil {
            return NSLocalizedString("今日已生成", comment: "每日脉冲今日已生成状态")
        }
        if pulseManager.tomorrowRun != nil {
            return NSLocalizedString("明日已准备", comment: "每日脉冲明日已准备状态")
        }
        if deliveryCoordinator.reminderEnabled {
            return String(
                format: NSLocalizedString("%d 张卡片", comment: "Daily Pulse configured card count"),
                deliveryCoordinator.deliveryTimes.count
            )
        }
        return nil
    }

    private func advancedSettingsView(
        destination: ModelAdvancedSettingsDestination
    ) -> ModelAdvancedSettingsView {
        ModelAdvancedSettingsView(
            aiTemperature: $viewModel.aiTemperature,
            aiTopP: $viewModel.aiTopP,
            aiTemperatureEnabled: $viewModel.aiTemperatureEnabled,
            aiTopPEnabled: $viewModel.aiTopPEnabled,
            globalSystemPromptEntries: $viewModel.globalSystemPromptEntries,
            selectedGlobalSystemPromptEntryID: $viewModel.selectedGlobalSystemPromptEntryID,
            maxChatHistory: $viewModel.maxChatHistory,
            lazyLoadMessageCount: $viewModel.lazyLoadMessageCount,
            enableStreaming: $viewModel.enableStreaming,
            enableResponseSpeedMetrics: $viewModel.enableResponseSpeedMetrics,
            enableOpenAIStreamIncludeUsage: $viewModel.enableOpenAIStreamIncludeUsage,
            enableAutoSessionNaming: $viewModel.enableAutoSessionNaming,
            enableReasoningSummary: $viewModel.enableReasoningSummary,
            currentSession: $viewModel.currentSession,
            includeSystemTimeInPrompt: $viewModel.includeSystemTimeInPrompt,
            systemTimeInjectionPosition: $viewModel.systemTimeInjectionPosition,
            enablePeriodicTimeLandmark: $viewModel.enablePeriodicTimeLandmark,
            periodicTimeLandmarkIntervalMinutes: $viewModel.periodicTimeLandmarkIntervalMinutes,
            addGlobalSystemPromptEntry: viewModel.addGlobalSystemPromptEntry,
            duplicateGlobalSystemPromptEntry: viewModel.duplicateGlobalSystemPromptEntry,
            selectGlobalSystemPromptEntry: viewModel.selectGlobalSystemPromptEntry,
            updateSelectedGlobalSystemPromptContent: viewModel.updateSelectedGlobalSystemPromptContent,
            updateGlobalSystemPromptEntry: viewModel.updateGlobalSystemPromptEntry,
            deleteGlobalSystemPromptEntry: { viewModel.deleteGlobalSystemPromptEntry(id: $0) },
            destination: destination
        )
    }
}

struct SettingsListIcon {
    let systemName: String
    let backgroundColor: Color
}

extension SettingsListIcon {
    static let chatQuickAction = SettingsListIcon(systemName: "ellipsis.circle", backgroundColor: .indigo)
    static let slashCommands = SettingsListIcon(systemName: "terminal", backgroundColor: .indigo)
    static let providerManagement = SettingsListIcon(systemName: "cube", backgroundColor: .orange)
    static let conversationSettings = SettingsListIcon(systemName: "bubble.left.and.bubble.right", backgroundColor: .indigo)
    static let promptSettings = SettingsListIcon(systemName: "text.quote", backgroundColor: .purple)
    static let outputSettings = SettingsListIcon(systemName: "waveform", backgroundColor: .blue)
    static let toolCenter = SettingsListIcon(systemName: "wrench", backgroundColor: .teal)
    static let dailyPulse = SettingsListIcon(systemName: "sparkles", backgroundColor: .yellow)
    static let usageAnalytics = SettingsListIcon(systemName: "chart.bar", backgroundColor: .cyan)
    static let batch = SettingsListIcon(systemName: "tray.full", backgroundColor: .blue)
    static let memory = SettingsListIcon(systemName: "brain", backgroundColor: .mint)
    static let mcp = SettingsListIcon(systemName: "network", backgroundColor: .blue)
    static let agentSkills = SettingsListIcon(systemName: "star", backgroundColor: .purple)
    static let shortcuts = SettingsListIcon(systemName: "bolt", backgroundColor: .orange)
    static let imageGeneration = SettingsListIcon(systemName: "photo", backgroundColor: .pink)
    static let worldbook = SettingsListIcon(systemName: "book", backgroundColor: .brown)
    static let roleplay = SettingsListIcon(systemName: "theatermasks", backgroundColor: .purple)
    static let speechInput = SettingsListIcon(systemName: "mic", backgroundColor: .red)
    static let extendedFeatures = SettingsListIcon(systemName: "ellipsis", backgroundColor: .indigo)
    static let backgroundGeneration = SettingsListIcon(systemName: "location", backgroundColor: .green)
    static let localModels = SettingsListIcon(systemName: "cpu", backgroundColor: .blue)
    static let localLinux = SettingsListIcon(systemName: "terminal", backgroundColor: .green)
    static let browserAgent = SettingsListIcon(systemName: "safari", backgroundColor: .blue)
    static let guide = SettingsListIcon(systemName: "questionmark.bubble", backgroundColor: .blue)
    static let display = SettingsListIcon(systemName: "sun.max", backgroundColor: .purple)
    static let sync = SettingsListIcon(systemName: "arrow.clockwise", backgroundColor: .green)
    static let security = SettingsListIcon(systemName: "lock", backgroundColor: .red)
    static let about = SettingsListIcon(systemName: "info.circle", backgroundColor: .gray)
    static let achievementJournal = SettingsListIcon(systemName: "star", backgroundColor: .yellow)
    static let feedback = SettingsListIcon(systemName: "bubble", backgroundColor: .blue)
    static let remoteFiles = SettingsListIcon(systemName: "folder", backgroundColor: .gray)
    static let storage = SettingsListIcon(systemName: "archivebox", backgroundColor: .teal)
    static let importData = SettingsListIcon(systemName: "arrow.down", backgroundColor: .green)
    static let conversationMemory = SettingsListIcon(systemName: "person", backgroundColor: .mint)
    static let memoryLibrary = SettingsListIcon(systemName: "folder", backgroundColor: .orange)
}

struct SettingsListIconLabel: View {
    let title: String
    let icon: SettingsListIcon
    @ObservedObject private var appConfig = AppConfigStore.shared

    init(_ titleKey: String, value: String = "", icon: SettingsListIcon) {
        self.title = NSLocalizedString(titleKey, value: value, comment: "设置列表入口标题")
        self.icon = icon
    }

    var body: some View {
        // 原生 Label 为文字提供分隔线对齐锚点，避免线条延伸到图标下方。
        Label {
            Text(title)
        } icon: {
            if appConfig.settingsColorfulIconsEnabled {
                SettingsListIconView(icon: icon)
            } else {
                SettingsListPlainIconView(icon: icon)
            }
        }
    }
}

private struct SettingsCategoryCard: View {
    let title: String
    let icon: SettingsListIcon
    let preferredHeight: CGFloat
    @ObservedObject private var appConfig = AppConfigStore.shared

    init(_ titleKey: String, icon: SettingsListIcon, preferredHeight: CGFloat) {
        self.title = NSLocalizedString(titleKey, comment: "核心设置分类入口标题")
        self.icon = icon
        self.preferredHeight = preferredHeight
    }

    var body: some View {
        VStack(alignment: .leading) {
            categoryIcon
            Spacer()
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .padding()
        // 只限制卡片随宽度增长的目标高度，动态字体仍可按内容继续撑开。
        .frame(maxWidth: .infinity, minHeight: preferredHeight, alignment: .leading)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    @ViewBuilder
    private var categoryIcon: some View {
        if appConfig.settingsColorfulIconsEnabled {
            Image(systemName: icon.systemName)
                .symbolVariant(.fill)
                .font(.title2.weight(.semibold))
                .foregroundStyle(icon.backgroundColor)
                .accessibilityHidden(true)
        } else {
            Image(systemName: icon.systemName)
                .font(.title2.weight(.semibold))
                .foregroundStyle(.primary)
                .accessibilityHidden(true)
        }
    }
}

struct SettingsListPlainIconView: View {
    let icon: SettingsListIcon

    var body: some View {
        Image(systemName: icon.systemName)
            .font(.system(size: 17, weight: .regular))
            .frame(width: 20, height: 20)
            .accessibilityHidden(true)
    }
}

struct SettingsListIconView: View {
    let icon: SettingsListIcon

    var body: some View {
        Circle()
            .fill(icon.backgroundColor)
            .frame(width: 20, height: 20)
            .overlay {
                Image(systemName: icon.systemName)
                    .symbolVariant(.fill)
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(.white)
            }
            .accessibilityHidden(true)
    }
}
