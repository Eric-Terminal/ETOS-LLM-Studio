import Foundation

enum ProviderBalanceAmount {
    static func format(_ amount: Double, currency: String?) -> String {
        let number = amount.formatted(.number.precision(.significantDigits(1...15)))
        guard let currency, !currency.isEmpty else { return number }
        return String(format: NSLocalizedString("%1$@ %2$@", comment: ""), number, currency)
    }
}

public struct ProviderBalanceResult: Sendable {
    public var statusCode: Int?
    public var amount: Double?
    public var currency: String?
    public var errorMessage: String?
    public var preview = ""
    var formattedAmount: String?
}

private final class BalanceSessionDelegate: NetworkSecuritySessionDelegate, @unchecked Sendable {
    /// 重定向可能把自定义头或 POST 正文里的独立令牌带到别的地址。
    override func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                             newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

public actor ProviderBalanceService {
    public static let shared = ProviderBalanceService()
    static let didChange = Notification.Name("com.ETOS.providerBalance.didChange")
    var displayedProviders: [Provider]?
    private(set) var refreshing: Set<UUID> = []
    private(set) var storageErrors: [UUID: String] = [:]

    /// 测试请求独立于开关、提取路径和缓存，便于先查看原始结构再填写路径。
    public func test(_ query: ProviderBalanceQueryConfiguration, provider: Provider, apiKey: String? = nil) async -> ProviderBalanceResult {
        await perform(query, provider: provider, apiKey: apiKey, includingPreview: true)
    }

    private func perform(_ query: ProviderBalanceQueryConfiguration, provider: Provider, apiKey: String?, includingPreview: Bool) async -> ProviderBalanceResult {
        var result = ProviderBalanceResult()
        do {
            guard !LocalModelProviderBridge.isLocalProvider(provider) else { throw ProviderBalanceError.local }
            let key = apiKey ?? provider.apiKeys.first
            let request = try query.request(baseURL: provider.baseURL, apiKey: key)
            let proxy = NetworkProxySettings.resolvedConfiguration(for: provider)
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 20
            config.timeoutIntervalForResource = 20
            config.httpShouldSetCookies = false
            config.connectionProxyDictionary = proxy.flatMap(NetworkProxySettings.makeConnectionProxyDictionary)
            let session = NetworkSessionConfiguration.makeSession(from: config, minimumRequestTimeout: 20)
            defer { session.invalidateAndCancel() }
            let authenticated = NetworkProxySettings.applyProxyAuthorizationHeader(to: request, configuration: proxy)
            try await NetworkConnectionSecurity.shared.authorizeHTTP(request.url)
            let (bytes, response) = try await session.bytes(for: authenticated, delegate: BalanceSessionDelegate())
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            result.statusCode = code
            var data = Data()
            let limit = (200...299).contains(code) ? 1_048_576 : 8192
            let headerValues = request.allHTTPHeaderFields ?? [:]
            let secrets = provider.apiKeys + [query.customCredential] + headerValues.values.filter { $0.count >= 8 }
            for try await byte in bytes {
                if data.count == limit {
                    if (200...299).contains(code) {
                        if includingPreview { result.preview = Self.preview(String(decoding: data.prefix(8192), as: UTF8.self), secrets: secrets, truncated: true) }
                        throw ProviderBalanceError.oversized
                    }
                    break
                }
                data.append(byte)
            }

            result = Self.interpret(data, status: code, query: query, secrets: secrets, includingPreview: includingPreview)
        } catch {
            result.errorMessage = error.localizedDescription
        }
        return result
    }

    static func interpret(_ data: Data, status: Int, query: ProviderBalanceQueryConfiguration, secrets: [String] = [], includingPreview: Bool = true) -> ProviderBalanceResult {
        let json = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
        var result = ProviderBalanceResult(statusCode: status)
        if includingPreview || !(200...299).contains(status) {
            var text = String(decoding: data.prefix(8192), as: UTF8.self)
            if includingPreview, data.count <= 32_768, let json,
               let pretty = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .fragmentsAllowed]) {
                text = String(decoding: pretty, as: UTF8.self)
            }
            result.preview = Self.preview(text, secrets: secrets, truncated: data.count > 32_768)
        }
        do {
            guard (200...299).contains(status) else { throw ProviderBalanceError.http(status, String(result.preview.prefix(240))) }
            guard let json else { throw ProviderBalanceError.json }
            let balance = try query.extract(from: json)
            result.amount = balance.amount
            result.currency = balance.currency
            if includingPreview { result.formattedAmount = ProviderBalanceAmount.format(balance.amount, currency: balance.currency) }
        } catch {
            result.errorMessage = error.localizedDescription
        }
        return result
    }

    private static func preview(_ text: String, secrets: [String], truncated: Bool) -> String {
        var safe = text
        for secret in secrets where !secret.isEmpty {
            safe = safe.replacingOccurrences(of: secret, with: GuideSnapshotField.hiddenValue)
        }
        return String(safe.prefix(4096)) + (truncated || safe.count > 4096 ? "…" : "")
    }

    func refresh(_ provider: Provider, automatic: Bool = false, apiKey: String? = nil) async {
        guard !LocalModelProviderBridge.isLocalProvider(provider), let query = provider.balanceQuery, query.isEnabled,
              !automatic || query.autoRefreshAfterReply, !refreshing.contains(provider.id) else { return }
        let shouldFetch = Persistence.withConfigDatabaseRead { db in
            try ProviderBalanceStore.shouldRefresh(provider, automatic: automatic, at: Date(), in: db)
        }
        guard let shouldFetch else {
            storageErrors[provider.id] = ProviderBalanceError.storage.localizedDescription
            notify()
            return
        }
        guard shouldFetch else { return }
        refreshing.insert(provider.id)
        notify()
        let result: ProviderBalanceResult
        do {
            try query.validateExtraction()
            result = await perform(query, provider: provider, apiKey: apiKey, includingPreview: false)
        } catch {
            result = ProviderBalanceResult(errorMessage: error.localizedDescription)
        }
        let saved = Persistence.withConfigDatabaseWrite { db in
            try ProviderBalanceStore.update(result, for: provider, at: Date(), in: db)
            return true
        }
        storageErrors[provider.id] = saved == true ? nil : ProviderBalanceError.storage.localizedDescription
        refreshing.remove(provider.id)
        notify()
    }

    private func notify() {
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }
}
