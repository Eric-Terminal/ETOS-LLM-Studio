import AVFoundation
import Combine
import SwiftUI

@MainActor
public final class TTSSystemVoicePickerModel: ObservableObject {
    @Published public private(set) var catalog: TTSSystemVoiceCatalog?
    @Published public var gender = TTSSystemVoiceGenderFilter.all {
        didSet { refreshDisplayedVoices() }
    }
    @Published public var language = "" {
        didSet { refreshDisplayedVoices() }
    }
    @Published public var searchText = "" {
        didSet { refreshDisplayedVoices() }
    }
    @Published public private(set) var displayedVoices: [TTSSystemVoiceOption] = []
    private var previousIdentifier: String?
    private var searchTask: Task<Void, Never>?

    public init() {}

    func apply(_ catalog: TTSSystemVoiceCatalog) {
        if !catalog.languageIDs.contains(language) {
            language = ""
        }
        self.catalog = catalog
        refreshDisplayedVoices()
    }

    fileprivate var group: TTSSystemVoiceCatalog.Group {
        catalog?.group(gender: gender, language: language) ?? .init()
    }

    public var hasActiveFilters: Bool {
        gender != .all || !language.isEmpty || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public func resetFilters() {
        gender = .all
        language = ""
        searchText = ""
    }

    private func refreshDisplayedVoices() {
        searchTask?.cancel()
        let baseVoices = group.voices
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            displayedVoices = baseVoices
            return
        }
        searchTask = Task { [weak self] in
            let matches = await Task.detached(priority: .userInitiated) {
                baseVoices.filter { voice in
                    voice.name.localizedCaseInsensitiveContains(trimmed)
                        || voice.languageName.localizedCaseInsensitiveContains(trimmed)
                        || voice.language.localizedCaseInsensitiveContains(trimmed)
                }
            }.value
            guard !Task.isCancelled else { return }
            self?.displayedVoices = matches
        }
    }

    public static var pageTitle: String {
        NSLocalizedString("tts.voice.system", value: "System voice", comment: "设备内置朗读音色")
    }

    public static var genderLabel: String {
        NSLocalizedString("tts.voice.gender", value: "Gender", comment: "音色性别筛选")
    }

    public static var languageLabel: String {
        NSLocalizedString("tts.voice.language", value: "Language", comment: "音色语言筛选")
    }

    public static var defaultVoiceTitle: String {
        NSLocalizedString("tts.voice.default", value: "Use system default", comment: "跟随系统默认音色")
    }

    public static var notInstalledSummary: String {
        NSLocalizedString(
            "tts.voice.notInstalled",
            value: "Not installed on this device (using default)",
            comment: "跨设备同步但本机未安装的系统音色摘要"
        )
    }

    public static var downloadHint: String {
        #if os(watchOS)
        NSLocalizedString(
            "tts.voice.download.watchOS",
            value: "For more male and female voices, open Settings › Accessibility › Live Speech on your watch and choose a voice to download.",
            comment: "手表下载系统音色"
        )
        #elseif os(macOS)
        NSLocalizedString(
            "tts.voice.download.macOS",
            value: "Download more male and female voices in System Settings › Accessibility › Read & Speak › System voice.",
            comment: "Mac 下载系统音色"
        )
        #else
        NSLocalizedString(
            "tts.voice.download.iOS",
            value: "Download more male and female voices in Settings › Accessibility › Read & Speak (Spoken Content) › Voices.",
            comment: "iPhone 下载系统音色"
        )
        #endif
    }

    public func selectionSummary(for identifier: String) -> (text: String, isMissingOnDevice: Bool) {
        guard let catalog else { return ("", false) }
        if identifier.isEmpty {
            return (Self.defaultVoiceTitle, false)
        }
        if let selected = catalog.voice(identifier: identifier) {
            return (selected.summaryTitle, false)
        }
        return (Self.notInstalledSummary, true)
    }

    public func guideSettings(identifier: Binding<String>) -> [GuidePageSetting] {
        guard catalog != nil else { return [] }
        // 用目录索引校验提案，避免在每次页面刷新时重建包含数百个音色的工具 schema。
        return [
            .json("system_voice_identifier", label: Self.pageTitle, schema: .dictionary(["type": .string("string")]),
                  get: { .string(identifier.wrappedValue) },
                  normalize: { value in
                      guard case .string(let id) = value,
                            id.isEmpty || self.catalog?.voice(identifier: id) != nil || id == self.previousIdentifier
                      else { throw GuideError.invalidToolArguments }
                      return value
                  }, set: {
                      guard case .string(let id) = $0 else { throw GuideError.invalidToolArguments }
                      // 撤销确认过的修改时也要还原另一台设备保存的、此处尚未安装的音色。
                      self.previousIdentifier = identifier.wrappedValue
                      identifier.wrappedValue = id
                  }),
            .readOnly("effective_system_voice_identifier",
                      label: NSLocalizedString("tts.voice.effective", value: "Voice on this device", comment: "本机实际可用的系统音色"),
                      value: { .string(self.catalog?.voice(identifier: identifier.wrappedValue)?.id ?? "") }),
            .string("system_voice_gender_filter", label: Self.genderLabel,
                    allowedValues: TTSSystemVoiceGenderFilter.allCases.map(\.rawValue), get: { self.gender.rawValue },
                    set: { if let filter = TTSSystemVoiceGenderFilter(rawValue: $0) { self.gender = filter } }),
            .json("system_voice_language_filter", label: Self.languageLabel, schema: .dictionary(["type": .string("string")]),
                  get: { .string(self.language) }, normalize: { value in
                      guard case .string(let code) = value, code.isEmpty || self.catalog?.languageIDs.contains(code) == true
                      else { throw GuideError.invalidToolArguments }
                      return value
                  }, set: { if case .string(let code) = $0 { self.language = code } }),
            .readOnly("available_system_voices", label: Self.pageTitle, value: { .array(self.group.descriptions) })
        ]
    }
}

private struct TTSSystemVoiceCatalogLoaderModifier: ViewModifier {
    @ObservedObject var model: TTSSystemVoicePickerModel
    let appLanguage: String
    @State private var revision = 0

    func body(content: Content) -> some View {
        content
            .task(id: "\(appLanguage)-\(revision)") {
                let catalog = await TTSSystemVoiceCatalog.load(appLanguage: appLanguage)
                guard !Task.isCancelled else { return }
                model.apply(catalog)
            }
            .onReceive(NotificationCenter.default.publisher(for: AVSpeechSynthesizer.availableVoicesDidChangeNotification)) { _ in
                revision += 1
            }
    }
}

public extension View {
    /// 在后台加载并监听设备已安装的系统语音目录，供主设置页与二级选择页共享。
    func ttsSystemVoiceCatalogLoader(model: TTSSystemVoicePickerModel, appLanguage: String) -> some View {
        modifier(TTSSystemVoiceCatalogLoaderModifier(model: model, appLanguage: appLanguage))
    }
}

/// 主设置页保持极简：只展示系统音色二级入口与一键试听/停止按钮，不在主表单内平铺展开长列表。
public struct TTSSystemVoiceSection<Destination: View>: View {
    @ObservedObject private var model: TTSSystemVoicePickerModel
    @Binding private var identifier: String
    private let appLanguage: String
    private let isSpeaking: Bool
    private let onTogglePreview: () -> Void
    private let destination: (() -> Destination)?
    private let onOpenPicker: (() -> Void)?

    public init(
        model: TTSSystemVoicePickerModel,
        identifier: Binding<String>,
        appLanguage: String,
        isSpeaking: Bool,
        onTogglePreview: @escaping () -> Void,
        @ViewBuilder destination: @escaping () -> Destination
    ) {
        self.model = model
        _identifier = identifier
        self.appLanguage = appLanguage
        self.isSpeaking = isSpeaking
        self.onTogglePreview = onTogglePreview
        self.destination = destination
        self.onOpenPicker = nil
    }

    public init(
        model: TTSSystemVoicePickerModel,
        identifier: Binding<String>,
        appLanguage: String,
        isSpeaking: Bool,
        onTogglePreview: @escaping () -> Void,
        onOpenPicker: @escaping () -> Void
    ) where Destination == EmptyView {
        self.model = model
        _identifier = identifier
        self.appLanguage = appLanguage
        self.isSpeaking = isSpeaking
        self.onTogglePreview = onTogglePreview
        self.destination = nil
        self.onOpenPicker = onOpenPicker
    }

    public var body: some View {
        Section {
            if let destination {
                NavigationLink(destination: destination) {
                    entryLabel
                }
            } else if let onOpenPicker {
                Button(action: onOpenPicker) {
                    HStack {
                        entryLabel
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Button(action: onTogglePreview) {
                Label(
                    isSpeaking
                        ? NSLocalizedString("停止试听", value: "Stop Preview", comment: "停止系统音色试听")
                        : NSLocalizedString("tts.voice.preview", value: "Preview system voice", comment: "使用当前系统音色试听"),
                    systemImage: isSpeaking ? "stop.circle" : "speaker.wave.2"
                )
            }
        } header: {
            Text(TTSSystemVoicePickerModel.pageTitle)
        } footer: {
            Text(TTSSystemVoicePickerModel.downloadHint)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .ttsSystemVoiceCatalogLoader(model: model, appLanguage: appLanguage)
    }

    @ViewBuilder
    private var entryLabel: some View {
        let summary = model.selectionSummary(for: identifier)
        #if os(watchOS)
        VStack(alignment: .leading) {
            Text(TTSSystemVoicePickerModel.pageTitle)
            if model.catalog == nil {
                ProgressView()
            } else {
                Text(summary.text)
                    .font(.caption)
                    .foregroundStyle(summary.isMissingOnDevice ? .orange : .secondary)
                    .lineLimit(2)
            }
        }
        #else
        HStack {
            Text(TTSSystemVoicePickerModel.pageTitle)
                .foregroundStyle(.primary)
            Spacer()
            if model.catalog == nil {
                ProgressView()
                    .controlSize(.small)
            } else {
                Text(summary.text)
                    .font(.subheadline)
                    .foregroundStyle(summary.isMissingOnDevice ? .orange : .secondary)
                    .multilineTextAlignment(.trailing)
                    .lineLimit(2)
            }
        }
        #endif
    }
}

/// 独立的系统音色选择面板：支持性别与语言筛选、搜索定位和连续试听对比，点选音色不会强制关闭页面。
public struct TTSSystemVoicePickerView: View {
    @ObservedObject private var model: TTSSystemVoicePickerModel
    @Binding private var identifier: String
    private let appLanguage: String
    private let isSpeaking: Bool
    private let onTogglePreview: () -> Void

    public init(
        model: TTSSystemVoicePickerModel,
        identifier: Binding<String>,
        appLanguage: String,
        isSpeaking: Bool,
        onTogglePreview: @escaping () -> Void
    ) {
        self.model = model
        _identifier = identifier
        self.appLanguage = appLanguage
        self.isSpeaking = isSpeaking
        self.onTogglePreview = onTogglePreview
    }

    public var body: some View {
        List {
            if let catalog = model.catalog {
                filterSection(catalog: catalog)
                if !identifier.isEmpty, catalog.voice(identifier: identifier) == nil {
                    missingVoiceSection
                }
                voiceListSection
            } else {
                Section {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                }
            }
        }
        .navigationTitle(TTSSystemVoicePickerModel.pageTitle)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(
            text: $model.searchText,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: Text(NSLocalizedString("tts.voice.search", value: "Search voice or language", comment: "搜索系统音色或语言"))
        )
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                previewToolbarButton
            }
        }
        #elseif os(macOS)
        .searchable(
            text: $model.searchText,
            prompt: Text(NSLocalizedString("tts.voice.search", value: "Search voice or language", comment: "搜索系统音色或语言"))
        )
        #endif
        .ttsSystemVoiceCatalogLoader(model: model, appLanguage: appLanguage)
    }

    private func filterSection(catalog: TTSSystemVoiceCatalog) -> some View {
        Section {
            #if os(watchOS)
            Picker(TTSSystemVoicePickerModel.genderLabel, selection: $model.gender) {
                ForEach(TTSSystemVoiceGenderFilter.allCases, id: \.self) { filter in
                    Text(filter.title).tag(filter)
                }
            }
            #else
            Picker(TTSSystemVoicePickerModel.genderLabel, selection: $model.gender) {
                ForEach(TTSSystemVoiceGenderFilter.allCases, id: \.self) { filter in
                    Text(filter.shortTitle).tag(filter)
                }
            }
            .pickerStyle(.segmented)
            #endif

            Picker(TTSSystemVoicePickerModel.languageLabel, selection: $model.language) {
                Text(NSLocalizedString("tts.voice.allLanguages", value: "All languages", comment: "不限音色语言"))
                    .tag("")
                ForEach(catalog.languages) { item in
                    Text(item.name).tag(item.id)
                }
            }

            #if os(watchOS)
            Button(action: onTogglePreview) {
                Label(
                    isSpeaking
                        ? NSLocalizedString("停止试听", value: "Stop Preview", comment: "停止系统音色试听")
                        : NSLocalizedString("tts.voice.preview", value: "Preview system voice", comment: "使用当前系统音色试听"),
                    systemImage: isSpeaking ? "stop.circle" : "speaker.wave.2"
                )
            }
            #endif
        } footer: {
            Text(NSLocalizedString(
                "tts.voice.pickerHint",
                value: "Select any voice and tap Preview to compare sounds without leaving this page.",
                comment: "音色选择页连续试听说明"
            ))
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
    }

    private var missingVoiceSection: some View {
        Section {
            Label {
                Text(NSLocalizedString(
                    "tts.voice.notInstalledDetail",
                    value: "The saved voice isn’t installed on this device. Playback falls back to the system default until you choose another voice.",
                    comment: "跨设备同步未安装音色的详情提示"
                ))
                .font(.footnote)
                .foregroundStyle(.secondary)
            } icon: {
                Image(systemName: "info.circle")
                    .foregroundStyle(.orange)
            }
        }
    }

    private var voiceListSection: some View {
        let isSearching = !model.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return Section {
            if !isSearching {
                voiceRow(
                    id: "",
                    name: TTSSystemVoicePickerModel.defaultVoiceTitle,
                    qualityBadge: nil,
                    subtitle: NSLocalizedString(
                        "tts.voice.defaultSubtitle",
                        value: "Follows the default voice in system settings",
                        comment: "跟随系统默认音色副标题"
                    ),
                    isSelected: identifier.isEmpty
                )
            }

            ForEach(model.displayedVoices) { voice in
                voiceRow(
                    id: voice.id,
                    name: voice.name,
                    qualityBadge: voice.qualityBadge,
                    subtitle: voice.subtitle,
                    isSelected: identifier == voice.id
                )
            }

            if model.displayedVoices.isEmpty {
                Text(NSLocalizedString("tts.voice.noMatches", value: "No installed voices match these filters.", comment: "音色筛选空状态"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if model.hasActiveFilters {
                    Button {
                        model.resetFilters()
                    } label: {
                        Label(
                            NSLocalizedString("tts.voice.resetFilters", value: "Reset filters", comment: "清空音色筛选条件"),
                            systemImage: "arrow.counterclockwise"
                        )
                    }
                }
            }
        } header: {
            Text(NSLocalizedString("tts.voice.availableVoices", value: "Installed voices", comment: "已安装音色列表分组标题"))
        } footer: {
            Text(TTSSystemVoicePickerModel.downloadHint)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func voiceRow(
        id: String,
        name: String,
        qualityBadge: String?,
        subtitle: String,
        isSelected: Bool
    ) -> some View {
        Button {
            identifier = id
        } label: {
            HStack {
                VStack(alignment: .leading) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(name)
                            .foregroundStyle(.primary)
                        if let qualityBadge {
                            Text(qualityBadge)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .fontWeight(.semibold)
                        .foregroundStyle(.tint)
                }
            }
            .contentShape(Rectangle())
        }
        #if os(macOS)
        .buttonStyle(.plain)
        #endif
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    #if os(iOS)
    private var previewToolbarButton: some View {
        Button(action: onTogglePreview) {
            Label(
                isSpeaking
                    ? NSLocalizedString("停止试听", value: "Stop Preview", comment: "停止系统音色试听")
                    : NSLocalizedString("tts.voice.previewShort", value: "Preview", comment: "工具栏试听按钮短标题"),
                systemImage: isSpeaking ? "stop.circle" : "speaker.wave.2"
            )
        }
    }
    #endif
}
