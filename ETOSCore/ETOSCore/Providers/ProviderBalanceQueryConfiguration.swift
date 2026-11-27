import Foundation
import CoreFoundation

public enum ProviderBalanceHTTPMethod: String, Codable, Hashable, CaseIterable, Sendable {
    case get = "GET"
    case post = "POST"
}

public struct ProviderBalanceQueryConfiguration: Codable, Hashable, Sendable {
    public var isEnabled = false
    public var httpMethod: ProviderBalanceHTTPMethod = .get
    public var urlTemplate = ""
    public var inheritsProviderAuthentication = true
    public var customCredential = ""
    public var headers: [String: String] = [:]
    public var requestBody = ""
    public var balanceFieldPath = ""
    public var deductedFieldPath = ""
    public var unitDivisor = 1.0
    public var currencyCode = ""
    public var currencyFieldPath = ""
    public var autoRefreshAfterReply = true

    public init() {}

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try fields.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        httpMethod = try fields.decodeIfPresent(ProviderBalanceHTTPMethod.self, forKey: .httpMethod) ?? .get
        urlTemplate = try fields.decodeIfPresent(String.self, forKey: .urlTemplate) ?? ""
        inheritsProviderAuthentication = try fields.decodeIfPresent(Bool.self, forKey: .inheritsProviderAuthentication) ?? true
        customCredential = try fields.decodeIfPresent(String.self, forKey: .customCredential) ?? ""
        headers = try fields.decodeIfPresent([String: String].self, forKey: .headers) ?? [:]
        requestBody = try fields.decodeIfPresent(String.self, forKey: .requestBody) ?? ""
        balanceFieldPath = try fields.decodeIfPresent(String.self, forKey: .balanceFieldPath) ?? ""
        deductedFieldPath = try fields.decodeIfPresent(String.self, forKey: .deductedFieldPath) ?? ""
        unitDivisor = try fields.decodeIfPresent(Double.self, forKey: .unitDivisor) ?? 1
        currencyCode = try fields.decodeIfPresent(String.self, forKey: .currencyCode) ?? ""
        currencyFieldPath = try fields.decodeIfPresent(String.self, forKey: .currencyFieldPath) ?? ""
        autoRefreshAfterReply = try fields.decodeIfPresent(Bool.self, forKey: .autoRefreshAfterReply) ?? true
    }

    var storedValue: Self? { self == Self() ? nil : self }

    func validateExtraction() throws {
        guard unitDivisor.isFinite, unitDivisor > 0 else { throw ProviderBalanceError.divisor }
        guard !balanceFieldPath.isEmpty else { throw ProviderBalanceError.path }
        for path in [balanceFieldPath, deductedFieldPath, currencyFieldPath] where !path.isEmpty {
            guard (try? ProviderResponseFieldMappings.normalizePath(path)) != nil else { throw ProviderBalanceError.path }
        }
    }

    /// 以根路径开头的地址使用提供商的源站；只在 URL 中编码密钥，头和正文保留原文。
    func request(baseURL: String, apiKey: String?) throws -> URLRequest {
        let credential = customCredential.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = credential.isEmpty ? (apiKey ?? "") : credential
        var base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.last == "/" { base.removeLast() }
        var origin = URLComponents(string: base)
        origin?.path = ""
        origin?.query = nil
        origin?.fragment = nil
        origin?.user = nil
        origin?.password = nil

        func expand(_ template: String, url: Bool = false) throws -> String {
            if template.contains("{{apiKey}}"), key.isEmpty { throw ProviderBalanceError.credential }
            let urlKey = url ? key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) : key
            return template.replacingOccurrences(of: "{{origin}}", with: origin?.string ?? "")
                .replacingOccurrences(of: "{{baseURL}}", with: base)
                .replacingOccurrences(of: "{{apiKey}}", with: urlKey ?? "")
        }

        var address = urlTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        if address.hasPrefix("/"), !address.hasPrefix("//") { address = "{{origin}}" + address }
        let expanded = try expand(address, url: true)
        guard !expanded.contains("{"), !expanded.contains("}"),
              let parts = URLComponents(string: expanded),
              ["https", "http"].contains(parts.scheme?.lowercased() ?? ""),
              parts.host?.isEmpty == false, parts.port.map({ (1...65535).contains($0) }) ?? true,
              parts.user == nil, parts.password == nil,
              parts.fragment == nil, let url = parts.url else { throw ProviderBalanceError.url }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = httpMethod.rawValue
        var names = Set<String>()
        let token = CharacterSet(charactersIn: "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ!#$%&'*+-.^_\u{60}|~")
        for (name, template) in headers {
            let value = try expand(template)
            guard !name.isEmpty, name.unicodeScalars.allSatisfy(token.contains),
                  value.rangeOfCharacter(from: .newlines) == nil,
                  names.insert(name.lowercased()).inserted else { throw ProviderBalanceError.headers }
            request.setValue(value, forHTTPHeaderField: name)
        }
        if inheritsProviderAuthentication, !names.contains("authorization") {
            guard !key.isEmpty else { throw ProviderBalanceError.credential }
            guard key.rangeOfCharacter(from: .newlines) == nil else { throw ProviderBalanceError.headers }
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        if httpMethod == .post, !requestBody.isEmpty {
            request.httpBody = Data(try expand(requestBody).utf8)
            if !names.contains("content-type") { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        }
        return request
    }

    func extract(from json: Any) throws -> (amount: Double, currency: String) {
        try validateExtraction()
        let root = ProviderResponsePathResolver.Node(value: json)
        func value(_ path: String) throws -> Any? {
            let normalized = try ProviderResponseFieldMappings.normalizePath(path)
            return root.select(normalized.split(separator: ".")[...]).first?.value
        }
        func numeric(_ path: String) throws -> Double {
            guard let node = try value(path) else { throw ProviderBalanceError.missing(path) }
            let amount: Double?
            if let number = node as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
                amount = number.doubleValue
            } else if let string = node as? String {
                amount = Double(string.trimmingCharacters(in: .whitespacesAndNewlines))
            } else {
                amount = nil
            }
            guard let amount, amount.isFinite else { throw ProviderBalanceError.numeric(path) }
            return amount
        }
        let balance = try numeric(balanceFieldPath)
        let deduction = deductedFieldPath.isEmpty ? 0 : try numeric(deductedFieldPath)
        let amount = (balance - deduction) / unitDivisor
        guard amount.isFinite else { throw ProviderBalanceError.numeric(balanceFieldPath) }
        let dynamic = currencyFieldPath.isEmpty ? nil : try (value(currencyFieldPath) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (amount, dynamic.flatMap { $0.isEmpty ? nil : $0 } ?? currencyCode)
    }
}

enum ProviderBalanceError: LocalizedError {
    case url, credential, divisor, headers, path, json, local, storage, oversized
    case missing(String), numeric(String), http(Int, String)

    var errorDescription: String? {
        switch self {
        case .url: return NSLocalizedString("Enter a valid HTTP or HTTPS balance URL.", comment: "")
        case .credential: return NSLocalizedString("This request requires a query token or a provider API key.", comment: "")
        case .divisor: return NSLocalizedString("Enter a finite divisor greater than zero.", comment: "")
        case .headers: return NSLocalizedString("Check header names, duplicate headers and line breaks.", comment: "")
        case .path: return NSLocalizedString("Enter a balance path and use valid JSON paths for all fields.", comment: "")
        case .json: return NSLocalizedString("The balance endpoint did not return valid JSON.", comment: "")
        case .local: return NSLocalizedString("Balance queries are unavailable for local providers.", comment: "")
        case .storage: return NSLocalizedString("The balance snapshot database is unavailable.", comment: "")
        case .oversized: return NSLocalizedString("The balance response exceeds 1 MB.", comment: "")
        case .missing(let path): return String(format: NSLocalizedString("JSON path not found: %@", comment: ""), path)
        case .numeric(let path): return String(format: NSLocalizedString("Expected a finite number at %@.", comment: ""), path)
        case .http(let status, let detail): return String(format: NSLocalizedString("Balance request returned HTTP %d. %@", comment: ""), status, detail)
        }
    }
}
