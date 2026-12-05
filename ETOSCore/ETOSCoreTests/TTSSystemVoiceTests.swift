import Foundation
import SwiftUI
import Testing
@testable import ETOSCore

struct TTSSystemVoiceTests {
    @Test("按应用及系统语言、音质和名称排序，性别与语言筛选可组合")
    func catalogOrderingAndFilters() {
        func voice(_ name: String, _ language: String, _ gender: TTSSystemVoiceOption.Gender,
                   _ quality: TTSSystemVoiceOption.Quality) -> TTSSystemVoiceOption {
            .init(identifier: name, name: name, language: language, languageName: language, gender: gender, quality: quality)
        }
        let voices = [
            voice("Z", "zh-CN", .male, .premium), voice("C", "zh-CN", .female, .enhanced),
            voice("B", "zh-CN", .male, .enhanced), voice("A", "zh-CN", .unspecified, .standard),
            voice("E", "en-US", .male, .premium), voice("D", "de-DE", .female, .premium)
        ]
        let catalog = TTSSystemVoiceCatalog(voices: Array(voices.reversed()), preferredLanguages: ["zh-Hans", "en"],
                                            locale: Locale(identifier: "en"))
        #expect(catalog.group(gender: .all, language: "").voices.map(\.id) == ["Z", "B", "C", "A", "E", "D"])
        #expect(catalog.group(gender: .male, language: "").voices.map(\.id) == ["Z", "B", "E"])
        #expect(catalog.group(gender: .female, language: "zh-CN").voices.map(\.id) == ["C"])
        #expect(catalog.group(gender: .male, language: "de-DE").voices.isEmpty)
        #expect(catalog.voice(identifier: "A")?.gender == .unspecified)
        #expect(catalog.voice(identifier: "missing.on.this.device") == nil)
        #expect(catalog.languages.map(\.id) == ["zh-CN", "en-US", "de-DE"])
    }

    @Test("向导在确认后才选择本机音色，撤销时可还原原来保存在另一台设备的标识")
    @MainActor
    func guideSelectionAndUndo() throws {
        let model = TTSSystemVoicePickerModel()
        let voice = TTSSystemVoiceOption(identifier: "local", name: "Local", language: "en-US",
                                         languageName: "English", gender: .male, quality: .enhanced)
        model.apply(TTSSystemVoiceCatalog(voices: [voice], preferredLanguages: ["en"], locale: .current))
        let selection = VoiceSelection()
        let fields = model.guideSettings(identifier: Binding(get: { selection.id }, set: { selection.id = $0 }))
        let snapshot = GuideDeclarativeSettingsSupport.snapshot(settings: fields)
        #expect(snapshot.fields["system_voice_identifier"]?.value == .string("remote"))
        #expect(snapshot.fields["effective_system_voice_identifier"]?.value == .string(""))
        #expect(snapshot.fields["available_system_voices"]?.access == .readOnly)

        let call = InternalToolCall(id: "voice", toolName: GuideDeclarativeSettingsSupport.toolName,
                                    arguments: #"{"system_voice_identifier":"local","system_voice_gender_filter":"male"}"#)
        let proposal = try GuideDeclarativeSettingsSupport.buildProposal(call: call, pageID: "settings-tts",
            pageTitle: "朗读", settings: fields, snapshot: snapshot)
        #expect(selection.id == "remote")
        let applied = try GuideDeclarativeSettingsSupport.execute(proposal: proposal, pageID: "settings-tts",
            pageTitle: "朗读", settings: fields)
        #expect(selection.id == "local")
        let undo = try #require(applied.undoProposal)
        _ = try GuideDeclarativeSettingsSupport.execute(proposal: undo, pageID: "settings-tts", pageTitle: "朗读", settings: fields)
        #expect(selection.id == "remote")
    }

    @Test("缺少系统字段时只接纳已安装的旧标识，显式空串和跨设备标识均优先")
    func legacyAndExplicitSelections() throws {
        let oldJSON = #"{"services":[],"didMigrateLegacyModel":true}"#
        var oldSettings = TTSSettingsSnapshot.defaultValue
        let cloud = TTSServiceStore.loadPayload(from: oldJSON, legacySettings: oldSettings)
        #expect(cloud.payload.systemVoiceIdentifier == nil)
        #expect(!cloud.needsPersistence)
        oldSettings.voice = "installed.legacy.voice"
        let legacy = TTSServiceStore.loadPayload(from: oldJSON, legacySettings: oldSettings,
                                                legacyVoiceIsInstalled: { $0 == "installed.legacy.voice" })
        #expect(legacy.payload.systemVoiceIdentifier == oldSettings.voice)
        #expect(legacy.needsPersistence)
        for identifier in ["", "missing.on.this.device"] {
            var explicit = legacy.payload
            explicit.systemVoiceIdentifier = identifier
            let loaded = TTSServiceStore.loadPayload(from: try TTSConfigurationStore.encode(explicit),
                legacySettings: oldSettings, legacyVoiceIsInstalled: { _ in true })
            #expect(loaded.payload.systemVoiceIdentifier == identifier)
            #expect(!loaded.needsPersistence)
            #expect(TTSSystemVoiceCatalog.installedVoice(identifier: identifier) == nil)
        }
        #expect(TTSSystemVoiceCatalog.installedVoice(identifier: "alloy") == nil)
    }

    @Test("移动端设置写入后，桌面数据库快照与同步包读取同一系统音色")
    @MainActor
    func settingsStoreRoundTrip() async throws {
        let services = TTSServiceStore.shared
        let settings = TTSSettingsStore.shared
        let config = AppConfigStore.shared
        await services.waitForConfiguration()
        await services.flushPendingWrites()
        let original = config.ttsServiceConfiguration
        let legacy = settings.voice
        let key = AppConfigKey.ttsServiceConfiguration

        do {
            for identifier in ["voice.from.another.device", ""] {
                settings.selectSystemVoice(identifier)
                #expect(settings.snapshot.systemVoiceIdentifier == identifier)
                await services.flushPendingWrites()
                let snapshot = try await TTSConfigurationLibrary.shared.snapshot()
                #expect(snapshot.settings.systemVoiceIdentifier == identifier)
                #expect(snapshot.settings.voice == legacy)
                let raw = try #require(config.snapshot()[key.rawValue] as? String)
                let synced = try JSONDecoder().decode(TTSServiceStore.Payload.self, from: Data(raw.utf8))
                #expect(synced.systemVoiceIdentifier == identifier)
                #expect(key.participatesInSync)
            }
            var imported = try JSONDecoder().decode(TTSServiceStore.Payload.self, from: Data(config.ttsServiceConfiguration.utf8))
            imported.systemVoiceIdentifier = "remote.watch.voice"
            config.apply(snapshot: [key.rawValue: try TTSConfigurationStore.encode(imported)])
            await services.waitForConfiguration()
            #expect(settings.snapshot.systemVoiceIdentifier == "remote.watch.voice")
            #expect(settings.voice == legacy)
        } catch {
            config.ttsServiceConfiguration = original
            await services.waitForConfiguration()
            await services.flushPendingWrites()
            throw error
        }
        config.ttsServiceConfiguration = original
        await services.waitForConfiguration()
        await services.flushPendingWrites()
    }
}

@MainActor
private final class VoiceSelection {
    var id = "remote"
}
