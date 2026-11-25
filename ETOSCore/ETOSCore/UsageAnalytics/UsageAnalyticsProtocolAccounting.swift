import Foundation

/// 事件中的提供商名称可能早于一次改名，模型也可能覆盖提供商的默认协议。
struct UsageAnalyticsFormatLookup {
    private struct Formats {
        let provider: ProviderAPIFormatFamily
        var models: [String: ProviderAPIFormatFamily] = [:]
    }

    private var byID: [UUID: Formats] = [:]
    private var byName: [String: Formats] = [:]

    init(providers: [Provider]) {
        for provider in providers {
            var formats = Formats(provider: .init(apiFormat: provider.apiFormat))
            for model in provider.models {
                formats.models[Self.key(model.modelName)] = .init(
                    apiFormat: model.effectiveAPIFormat(providerAPIFormat: provider.apiFormat)
                )
            }
            byID[provider.id] = formats
            byName[Self.key(provider.name)] = formats
        }
    }

    func family(providerID: UUID?, providerName: String, modelID: String) -> ProviderAPIFormatFamily? {
        guard let formats = providerID.flatMap({ byID[$0] }) ?? byName[Self.key(providerName)] else { return nil }
        return formats.models[Self.key(modelID)] ?? formats.provider
    }

    func family(for event: UsageAnalyticsEvent) -> ProviderAPIFormatFamily? {
        family(providerID: event.providerID, providerName: event.providerName, modelID: event.modelID)
    }

    private static func key(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
