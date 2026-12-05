import AVFoundation
import Foundation

public struct TTSSystemVoiceOption: Identifiable, Sendable {
    public enum Gender: String, Sendable {
        case male, female, unspecified

        var title: String {
            switch self {
            case .male: NSLocalizedString("tts.voice.male", value: "Male", comment: "男声")
            case .female: NSLocalizedString("tts.voice.female", value: "Female", comment: "女声")
            case .unspecified: NSLocalizedString("tts.voice.unspecified", value: "Gender unspecified", comment: "系统未标注性别")
            }
        }
    }

    public enum Quality: Int, Sendable {
        case standard, enhanced, premium

        var title: String {
            switch self {
            case .standard: NSLocalizedString("tts.voice.standard", value: "Standard", comment: "标准音质")
            case .enhanced: NSLocalizedString("tts.voice.enhanced", value: "Enhanced", comment: "增强音质")
            case .premium: NSLocalizedString("tts.voice.premium", value: "Premium", comment: "优质音质")
            }
        }
    }

    public let identifier: String
    public let name: String
    public let language: String
    public let languageName: String
    public let gender: Gender
    public let quality: Quality
    public var id: String { identifier }

    public let summaryTitle: String
    public let subtitle: String
    public var qualityBadge: String? {
        quality == .standard ? nil : quality.title
    }
    let detail: String

    init(identifier: String, name: String, language: String, languageName: String, gender: Gender, quality: Quality) {
        self.identifier = identifier
        self.name = name
        self.language = language
        self.languageName = languageName
        self.gender = gender
        self.quality = quality
        if gender == .unspecified {
            self.summaryTitle = name
        } else {
            self.summaryTitle = String(
                format: NSLocalizedString("tts.voice.summary", value: "%1$@ · %2$@", comment: "主设置页已选音色摘要，依次为音色名和性别"),
                name,
                gender.title
            )
        }
        self.subtitle = String(
            format: NSLocalizedString("tts.voice.subtitle", value: "%1$@ · %2$@", comment: "音色列表副标题，依次为语言和性别"),
            languageName,
            gender.title
        )
        self.detail = String(format: NSLocalizedString("tts.voice.details", value: "%1$@ · %2$@ · %3$@", comment: "依次为语言、性别和音质"),
                             languageName, gender.title, quality.title)
    }
}

public enum TTSSystemVoiceGenderFilter: String, CaseIterable, Sendable {
    case all, male, female

    var title: String {
        switch self {
        case .all: NSLocalizedString("tts.voice.allGenders", value: "All genders", comment: "不限音色性别")
        case .male: TTSSystemVoiceOption.Gender.male.title
        case .female: TTSSystemVoiceOption.Gender.female.title
        }
    }

    var shortTitle: String {
        switch self {
        case .all: NSLocalizedString("tts.voice.genderAll", value: "All", comment: "分段筛选中的全部音色")
        case .male: TTSSystemVoiceOption.Gender.male.title
        case .female: TTSSystemVoiceOption.Gender.female.title
        }
    }
}

/// 索引在后台一次建好。切换筛选只读取对应数组，所选音色始终按完整目录解析。
public struct TTSSystemVoiceCatalog: Sendable {
    public struct Language: Identifiable, Sendable {
        public let id: String
        public let name: String
    }

    public struct Group: Sendable {
        public fileprivate(set) var voices: [TTSSystemVoiceOption] = []
        var descriptions: [JSONValue] = []
    }

    private struct Filter: Hashable {
        let gender: TTSSystemVoiceGenderFilter
        let language: String
    }

    private var byID: [String: TTSSystemVoiceOption] = [:]
    private var groups: [Filter: Group] = [:]
    public private(set) var languages: [Language] = []
    private(set) var languageIDs: Set<String> = []

    init(voices: [TTSSystemVoiceOption], preferredLanguages: [String], locale: Locale) {
        // 语言偏好既可能是 zh-Hans，也可能是 zh-CN，先对齐语种，再比较地区。
        let preferences = preferredLanguages.map { Locale.Language(identifier: $0) }
        var ranks: [String: (preference: Int, variant: Int, family: String)] = [:]
        for voice in voices where ranks[voice.language] == nil {
            let language = Locale.Language(identifier: voice.language)
            let index = preferences.firstIndex { $0.languageCode == language.languageCode } ?? Int.max
            let exact = preferences.firstIndex { $0.maximalIdentifier == language.maximalIdentifier } ?? Int.max
            let code = language.languageCode?.identifier ?? voice.language
            ranks[voice.language] = (index, exact, locale.localizedString(forLanguageCode: code) ?? code)
        }
        let sorted = voices.sorted { lhs, rhs in
            let left = ranks[lhs.language]!
            let right = ranks[rhs.language]!
            if left.preference != right.preference { return left.preference < right.preference }
            if left.variant != right.variant { return left.variant < right.variant }
            if left.family != right.family {
                let order = left.family.compare(right.family, options: .caseInsensitive, locale: locale)
                return order == .orderedSame ? left.family < right.family : order == .orderedAscending
            }
            if lhs.quality != rhs.quality { return lhs.quality.rawValue > rhs.quality.rawValue }
            let order = lhs.name.compare(rhs.name, options: [.caseInsensitive, .numeric], locale: locale)
            return order == .orderedSame ? lhs.identifier < rhs.identifier : order == .orderedAscending
        }
        for voice in sorted {
            guard byID[voice.identifier] == nil else { continue }
            byID[voice.identifier] = voice
            if languageIDs.insert(voice.language).inserted {
                languages.append(Language(id: voice.language, name: voice.languageName))
            }
            let description = JSONValue.dictionary([
                "identifier": .string(voice.identifier), "name": .string(voice.name),
                "language": .string(voice.language), "gender": .string(voice.gender.rawValue),
                "quality": .string(voice.quality.title)
            ])
            for gender in TTSSystemVoiceGenderFilter.allCases where gender == .all || gender.rawValue == voice.gender.rawValue {
                for language in ["", voice.language] {
                    let filter = Filter(gender: gender, language: language)
                    groups[filter, default: Group()].voices.append(voice)
                    groups[filter, default: Group()].descriptions.append(description)
                }
            }
        }
    }

    public func group(gender: TTSSystemVoiceGenderFilter, language: String) -> Group {
        groups[Filter(gender: gender, language: language)] ?? Group()
    }

    public func voice(identifier: String) -> TTSSystemVoiceOption? { byID[identifier] }

    static func installedVoice(identifier: String) -> AVSpeechSynthesisVoice? {
        guard !identifier.isEmpty, identifier != "alloy" else { return nil }
        return AVSpeechSynthesisVoice(identifier: identifier)
    }

    public static func load(appLanguage: String) async -> Self {
        await Task.detached(priority: .userInitiated) {
            let preference = AppLanguagePreference.resolved(rawValue: appLanguage)
            let locale = Locale(identifier: preference.localeIdentifier)
            let preferred = [preference.localizationIdentifier].compactMap { $0 } + Locale.preferredLanguages
            let voices = AVSpeechSynthesisVoice.speechVoices().map { voice in
                let gender: TTSSystemVoiceOption.Gender
                switch voice.gender {
                case .male: gender = .male
                case .female: gender = .female
                default: gender = .unspecified
                }
                let quality: TTSSystemVoiceOption.Quality
                switch voice.quality {
                case .enhanced: quality = .enhanced
                case .premium: quality = .premium
                default: quality = .standard
                }
                return TTSSystemVoiceOption(identifier: voice.identifier, name: voice.name, language: voice.language,
                    languageName: locale.localizedString(forIdentifier: voice.language) ?? voice.language,
                    gender: gender, quality: quality)
            }
            return Self(voices: voices, preferredLanguages: preferred, locale: locale)
        }.value
    }
}
