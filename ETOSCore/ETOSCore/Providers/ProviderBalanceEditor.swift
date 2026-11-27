import Foundation
import Combine

struct ProviderBalanceDraft: Equatable, Sendable {
    var query: ProviderBalanceQueryConfiguration
    var divisor: String
    var headerLines: String

    init(_ query: ProviderBalanceQueryConfiguration) {
        self.query = query
        divisor = String(query.unitDivisor)
        headerLines = Self.lines(query.headers)
    }

    static func lines(_ headers: [String: String]) -> String {
        headers.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "\n")
    }

    func parsedHeaders() throws -> [String: String] {
        var headers: [String: String] = [:]
        var names = Set<String>()
        for line in headerLines.split(whereSeparator: \.isNewline) {
            guard let colon = line.firstIndex(of: ":") else { throw ProviderBalanceError.headers }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, names.insert(name.lowercased()).inserted else { throw ProviderBalanceError.headers }
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return headers
    }

    func configuration() throws -> ProviderBalanceQueryConfiguration {
        var value = query
        value.headers = try parsedHeaders()
        guard let number = Double(divisor), number.isFinite, number > 0 else { throw ProviderBalanceError.divisor }
        value.unitDivisor = number
        return value
    }
}

@MainActor
public final class ProviderBalanceEditor: ObservableObject {
    @Published var draft: ProviderBalanceDraft {
        didSet {
            revision = UUID()
            pending.removeAll()
            testResult = nil
            revalidate()
        }
    }
    @Published public private(set) var validationError: String?
    @Published public private(set) var canSave = false
    private var validatedQuery: ProviderBalanceQueryConfiguration?
    @Published public private(set) var hasUnsavedChanges = false
    @Published private(set) var testResult: ProviderBalanceResult?
    @Published private(set) var testing = false
    let providerID: UUID
    private let original: ProviderBalanceDraft
    private var baseURL: String
    private(set) var revision = UUID()
    var pending: [UUID: (proposal: GuideActionProposal, target: ProviderBalanceDraft, snapshot: GuidePageSnapshot)] = [:]

    public init(provider: Provider) {
        let initial = ProviderBalanceDraft(provider.balanceQuery ?? .init())
        draft = initial
        original = initial
        baseURL = provider.baseURL
        providerID = provider.id
        revalidate()
    }

    public var isEnabled: Bool { draft.query.isEnabled }

    /// 向导自身的窗口可暂时遮住表单，只有真正关闭配置页才销毁票据。
    public func didCloseForm() {
        pending.removeAll()
        testResult = nil
    }

    public func updateBaseURL(_ address: String) {
        guard address != baseURL else { return }
        baseURL = address
        revision = UUID()
        pending.removeAll()
        testResult = nil
        revalidate()
    }

    public func apply(to provider: inout Provider) {
        guard !LocalModelProviderBridge.isLocalProvider(provider), canSave else { return }
        provider.balanceQuery = validatedQuery
    }

    private func revalidate() {
        hasUnsavedChanges = draft != original
        do {
            let query = try draft.configuration()
            if query.isEnabled {
                try query.validateExtraction()
                // 这里只校验配置结构，真实凭据由当前请求或提供商草稿决定。
                _ = try query.request(baseURL: baseURL, apiKey: "validation")
            }
            validatedQuery = query.storedValue
            validationError = nil
            canSave = true
        } catch {
            validatedQuery = nil
            validationError = error.localizedDescription
            canSave = false
        }
    }

    func sendTest(provider: Provider) async {
        guard !testing else { return }
        let initialRevision = revision
        testing = true
        defer { testing = false }
        let candidate = draft
        do {
            let query = try await Task.detached {
                var query = candidate.query
                query.headers = try candidate.parsedHeaders()
                query.unitDivisor = Double(candidate.divisor) ?? 0
                return query
            }.value
            let result = await ProviderBalanceService.shared.test(query, provider: provider)
            if initialRevision == revision, !Task.isCancelled { testResult = result }
        } catch {
            testResult = ProviderBalanceResult(errorMessage: error.localizedDescription)
        }
    }
}
