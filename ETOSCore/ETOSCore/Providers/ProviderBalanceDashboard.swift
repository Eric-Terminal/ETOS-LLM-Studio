import Combine
import SwiftUI
import GRDB

struct ProviderBalanceRow: Identifiable, Sendable {
    let id: UUID
    let name: String
    let amount: String?
    let fetched: String?
    let succeeded: String?
    let error: String?
    let refreshing: Bool
}

struct ProviderBalancePresentation: Sendable {
    var rows: [ProviderBalanceRow] = []
    var guide: JSONValue = .array([])
    var error: String?
}

extension ProviderBalanceService {
    func refreshDisplayed(_ id: UUID?) async {
        for provider in displayedProviders ?? [] where id == nil || provider.id == id {
            await refresh(provider)
        }
    }

    func dashboard(reloadProviders: Bool) -> ProviderBalancePresentation {
        if reloadProviders || displayedProviders == nil {
            displayedProviders = ConfigLoader.loadProviders().compactMap { provider in
                guard provider.balanceQuery?.isEnabled == true, !LocalModelProviderBridge.isLocalProvider(provider) else { return nil }
                var source = provider
                source.models = []
                return source
            }
        }
        guard let snapshots = Persistence.withConfigDatabaseRead({ try ProviderBalanceSnapshot.fetchAll($0) }) else {
            return ProviderBalancePresentation(error: ProviderBalanceError.storage.localizedDescription)
        }
        let byID = Dictionary(uniqueKeysWithValues: snapshots.map { ($0.providerID, $0) })
        var state = ProviderBalancePresentation()
        var summary: [JSONValue] = []
        for provider in displayedProviders ?? [] {
            let snapshot = byID[provider.id.uuidString]
            let error = storageErrors[provider.id] ?? snapshot?.errorMessage
            func date(_ timestamp: Double?) -> String? {
                timestamp.map { Date(timeIntervalSince1970: $0).formatted(date: .abbreviated, time: .shortened) }
            }
            state.rows.append(ProviderBalanceRow(id: provider.id, name: provider.name,
                amount: snapshot?.amount.map { ProviderBalanceAmount.format($0, currency: snapshot?.currency) },
                fetched: date(snapshot?.fetchedAt), succeeded: date(snapshot?.lastSucceededAt), error: error,
                refreshing: refreshing.contains(provider.id)))
            // 错误正文可能回显上游地址或请求信息；向导只得到错误状态。
            let safeCurrency = snapshot?.currency.flatMap { code -> String? in
                guard !code.isEmpty, code.utf8.count <= 12,
                      code.unicodeScalars.allSatisfy({ CharacterSet.letters.contains($0) || $0.properties.generalCategory == .currencySymbol }),
                      code != provider.balanceQuery?.customCredential, !provider.apiKeys.contains(code),
                      provider.balanceQuery?.headers.values.contains(code) != true else { return nil }
                return code
            }
            summary.append(.dictionary([
                "provider_name": .string(provider.name), "amount": snapshot?.amount.map(JSONValue.double) ?? .null,
                "currency": safeCurrency.map(JSONValue.string) ?? .null,
                "fetched_at": snapshot.map { .double($0.fetchedAt) } ?? .null,
                "last_succeeded_at": snapshot?.lastSucceededAt.map(JSONValue.double) ?? .null, "has_error": .bool(error != nil)
            ]))
        }
        state.guide = .array(summary)
        return state
    }
}

@MainActor
public final class ProviderBalanceDashboard: ObservableObject {
    @Published private(set) var presentation = ProviderBalancePresentation()
    @Published private(set) var refreshingAll = false
    public var guideSetting: GuidePageSetting {
        .readOnly("provider_balances", label: NSLocalizedString("Provider balances", comment: ""), value: { [weak self] in
            self?.presentation.guide ?? .array([])
        })
    }
    private var needsProviders = true
    private var loadTask: Task<Void, Never>?

    public init() {}

    func reload(configurationChanged: Bool) {
        if configurationChanged { needsProviders = true }
        loadTask?.cancel()
        let reloadProviders = needsProviders
        loadTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let prepared = await ProviderBalanceService.shared.dashboard(reloadProviders: reloadProviders)
            guard !Task.isCancelled else { return }
            self?.needsProviders = false
            self?.presentation = prepared
        }
    }

    func suspend() {
        loadTask?.cancel()
        needsProviders = true
        presentation = ProviderBalancePresentation()
    }

    func refresh(_ id: UUID) {
        Task { await ProviderBalanceService.shared.refreshDisplayed(id) }
    }

    func refreshAll() {
        guard !refreshingAll else { return }
        refreshingAll = true
        Task { [weak self] in
            await ProviderBalanceService.shared.refreshDisplayed(nil)
            self?.refreshingAll = false
        }
    }
}

public extension View {
    @MainActor
    func providerBalanceUpdates(_ model: ProviderBalanceDashboard, active: Bool = true) -> some View {
        self
            .onAppear { if active { model.reload(configurationChanged: true) } }
            .onDisappear { model.suspend() }
            .onChange(of: active) { _, active in
                if active { model.reload(configurationChanged: true) } else { model.suspend() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .providerConfigurationDidChange)
                .merge(with: NotificationCenter.default.publisher(for: .snapshotRestoreDidFinish))
                .receive(on: DispatchQueue.main)) { _ in
                if active { model.reload(configurationChanged: true) }
            }
            .onReceive(NotificationCenter.default.publisher(for: ProviderBalanceService.didChange).receive(on: DispatchQueue.main)) { _ in
                if active { model.reload(configurationChanged: false) }
            }
    }
}

public struct ProviderBalanceSection: View {
    @ObservedObject private var model: ProviderBalanceDashboard

    #if os(macOS)
    private let macColumns = [
        GridItem(.flexible(), spacing: 12, alignment: .top),
        GridItem(.flexible(), spacing: 12, alignment: .top)
    ]
    #endif

    public init(model: ProviderBalanceDashboard) { self.model = model }

    private var hasVisibleContent: Bool {
        model.presentation.error != nil || !model.presentation.rows.isEmpty
    }

    public var body: some View {
        if hasVisibleContent {
            #if os(watchOS)
            watchSection
            #else
            standardSection
            #endif
        }
    }

    // MARK: - watchOS 扁平列表分组（严守单行防粘连规范）

    #if os(watchOS)
    private var watchSection: some View {
        Section(NSLocalizedString("Provider balances", comment: "")) {
            if let error = model.presentation.error {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(.red)
            }
            ForEach(model.presentation.rows) { row in
                watchBalanceRow(row)
            }
            if !model.presentation.rows.isEmpty {
                Button {
                    model.refreshAll()
                } label: {
                    HStack {
                        Label(NSLocalizedString("Refresh all balances", comment: ""), systemImage: "arrow.clockwise")
                        if model.refreshingAll {
                            Spacer()
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                }
                .disabled(model.refreshingAll)
            }
        }
    }

    private func watchBalanceRow(_ row: ProviderBalanceRow) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center) {
                Text(verbatim: row.name)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Button {
                    model.refresh(row.id)
                } label: {
                    ZStack {
                        if row.refreshing {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 22, height: 22)
                }
                // 剥夺父容器整行点击串联，仅响应右侧刷新图标区域。
                .buttonStyle(.plain)
                .disabled(row.refreshing)
                .accessibilityLabel(
                    String(
                        format: NSLocalizedString(
                            "balance.refreshProviderAccessibility",
                            value: "Refresh %@",
                            comment: ""
                        ),
                        row.name
                    )
                )
            }

            if let amount = row.amount {
                Text(verbatim: amount)
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(.primary)
            } else if row.error == nil {
                Text(NSLocalizedString("No balance fetched yet", comment: ""))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let error = row.error {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(.red)
            }

            if row.error != nil, let succeeded = row.succeeded {
                Text(String(format: NSLocalizedString("Last successful balance: %@", comment: ""), succeeded))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if let fetched = row.fetched {
                Text(String(format: NSLocalizedString("Last checked %@", comment: ""), fetched))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
    #endif

    // MARK: - iOS 与 macOS 卡片看板体系

    #if !os(watchOS)
    private var sectionHeaderFont: Font {
        #if os(macOS)
        return .headline
        #else
        return .title3.weight(.semibold)
        #endif
    }

    private var sectionSpacing: CGFloat {
        #if os(macOS)
        return 10
        #else
        return 12
        #endif
    }

    private var standardSection: some View {
        VStack(alignment: .leading, spacing: sectionSpacing) {
            HStack(alignment: .center) {
                Text(NSLocalizedString("Provider balances", comment: ""))
                    .font(sectionHeaderFont)
                Spacer()
                if !model.presentation.rows.isEmpty {
                    refreshAllButton
                }
            }

            if let error = model.presentation.error {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .usageCardSurface(cornerRadius: 16)
            }

            #if os(macOS)
            if model.presentation.rows.count > 1 {
                LazyVGrid(columns: macColumns, spacing: 12) {
                    ForEach(model.presentation.rows) { row in
                        balanceCard(row)
                    }
                }
            } else {
                ForEach(model.presentation.rows) { row in
                    balanceCard(row)
                }
            }
            #else
            VStack(spacing: 10) {
                ForEach(model.presentation.rows) { row in
                    balanceCard(row)
                }
            }
            #endif
        }
    }

    private var refreshAllButton: some View {
        Button {
            model.refreshAll()
        } label: {
            HStack(spacing: 5) {
                ZStack {
                    if model.refreshingAll {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                    }
                }
                .frame(width: 14, height: 14)

                Text(NSLocalizedString("Refresh all balances", comment: ""))
                    .font(.footnote.weight(.medium))
            }
        }
        .buttonStyle(.borderless)
        .disabled(model.refreshingAll)
    }

    private func balanceCard(_ row: ProviderBalanceRow) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center) {
                Text(verbatim: row.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer()

                Button {
                    model.refresh(row.id)
                } label: {
                    ZStack {
                        if row.refreshing {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(row.refreshing)
                .accessibilityLabel(
                    String(
                        format: NSLocalizedString(
                            "balance.refreshProviderAccessibility",
                            value: "Refresh %@",
                            comment: ""
                        ),
                        row.name
                    )
                )
            }

            if let amount = row.amount {
                Text(verbatim: amount)
                    .font(.title2.weight(.bold).monospacedDigit())
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .textSelection(.enabled)
            } else if row.error == nil {
                Text(NSLocalizedString("No balance fetched yet", comment: ""))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            if let error = row.error {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if row.error != nil, let succeeded = row.succeeded {
                Text(String(format: NSLocalizedString("Last successful balance: %@", comment: ""), succeeded))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let fetched = row.fetched {
                Text(String(format: NSLocalizedString("Last checked %@", comment: ""), fetched))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 84, alignment: .topLeading)
        .padding(14)
        .usageCardSurface(cornerRadius: 16)
    }
    #endif
}
