// ============================================================================
// UsageAnalyticsDashboardModels.swift
// ============================================================================
// ETOS LLM Studio
//
// 用量统计仪表盘的公开状态模型与缓存命中率计算。
// ============================================================================

import Foundation

public enum UsageAnalyticsDetailScope: String, CaseIterable, Sendable {
    case day
    case week
    case month
    case allTime

    public var title: String {
        switch self {
        case .day:
            return NSLocalizedString("日", comment: "Usage analytics detail scope")
        case .week:
            return NSLocalizedString("周", comment: "Usage analytics detail scope")
        case .month:
            return NSLocalizedString("月", comment: "Usage analytics detail scope")
        case .allTime:
            return NSLocalizedString("全部", comment: "Usage analytics detail scope")
        }
    }
}

public struct UsageAnalyticsSummaryStats: Hashable, Sendable {
    public var totalTokens: Int
    public var sessionCount: Int
    public var messageCount: Int
    public var activeDays: Int
    public var currentStreak: Int
    public var mostUsedModel: String
    public var mostUsedModelShare: Double

    public init(
        totalTokens: Int = 0,
        sessionCount: Int = 0,
        messageCount: Int = 0,
        activeDays: Int = 0,
        currentStreak: Int = 0,
        mostUsedModel: String = "",
        mostUsedModelShare: Double = 0
    ) {
        self.totalTokens = totalTokens
        self.sessionCount = sessionCount
        self.messageCount = messageCount
        self.activeDays = activeDays
        self.currentStreak = currentStreak
        self.mostUsedModel = mostUsedModel
        self.mostUsedModelShare = mostUsedModelShare
    }
}

public struct UsageAnalyticsOverviewCard: Identifiable, Hashable, Sendable {
    public var id: UsageAnalyticsDetailScope { scope }
    public var scope: UsageAnalyticsDetailScope
    public var title: String
    public var requestCount: Int
    public var totalTokens: Int
    public var costSummary: UsageAnalyticsCostSummary
    public var errorCount: Int
    public var topModelName: String

    public init(
        scope: UsageAnalyticsDetailScope,
        title: String,
        requestCount: Int,
        totalTokens: Int,
        costSummary: UsageAnalyticsCostSummary = .init(),
        errorCount: Int,
        topModelName: String
    ) {
        self.scope = scope
        self.title = title
        self.requestCount = requestCount
        self.totalTokens = totalTokens
        self.costSummary = costSummary
        self.errorCount = errorCount
        self.topModelName = topModelName
    }
}

public struct UsageAnalyticsCostTotal: Identifiable, Hashable, Sendable {
    public var id: String { "total" }
    public var totalCost: Double

    public init(totalCost: Double) {
        self.totalCost = max(0, totalCost)
    }
}

public struct UsageAnalyticsCostSummary: Hashable, Sendable {
    public var totals: [UsageAnalyticsCostTotal]

    public init(totals: [UsageAnalyticsCostTotal] = []) {
        let totalCost = totals.reduce(0) { partial, item in
            partial + max(0, item.totalCost)
        }
        self.totals = totalCost > 0
            ? [UsageAnalyticsCostTotal(totalCost: totalCost)]
            : []
    }

    public var isEmpty: Bool {
        totals.isEmpty
    }

    public func merging(_ other: UsageAnalyticsCostSummary) -> UsageAnalyticsCostSummary {
        UsageAnalyticsCostSummary(totals: totals + other.totals)
    }
}

public struct UsageAnalyticsCalendarDay: Identifiable, Hashable, Sendable {
    public var id: String { dayKey }
    public var dayKey: String
    public var date: Date
    public var dayNumberText: String
    public var requestCount: Int
    public var totalTokens: Int
    public var errorCount: Int
    public var intensity: Int
    public var isInDisplayedMonth: Bool

    public init(
        dayKey: String,
        date: Date,
        dayNumberText: String,
        requestCount: Int,
        totalTokens: Int,
        errorCount: Int,
        intensity: Int,
        isInDisplayedMonth: Bool
    ) {
        self.dayKey = dayKey
        self.date = date
        self.dayNumberText = dayNumberText
        self.requestCount = requestCount
        self.totalTokens = totalTokens
        self.errorCount = errorCount
        self.intensity = intensity
        self.isInDisplayedMonth = isInDisplayedMonth
    }
}

public struct UsageAnalyticsHeatmapWeek: Identifiable, Hashable, Sendable {
    public var id: String
    public var days: [UsageAnalyticsCalendarDay]

    public init(id: String, days: [UsageAnalyticsCalendarDay]) {
        self.id = id
        self.days = days
    }
}

public struct UsageAnalyticsRankItem: Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var subtitle: String
    public var requestCount: Int
    public var totalTokens: Int
    public var costSummary: UsageAnalyticsCostSummary
    public var errorCount: Int
    public var tokenTotals: RequestLogTokenTotals
    public var cacheHitRate: Double?
    public var tokenShare: Double

    public init(
        id: String,
        title: String,
        subtitle: String = "",
        requestCount: Int,
        totalTokens: Int,
        costSummary: UsageAnalyticsCostSummary = .init(),
        errorCount: Int,
        tokenTotals: RequestLogTokenTotals? = nil,
        cacheHitRate: Double? = nil,
        tokenShare: Double = 0,
        tokenBreakdown: UsageTokenDisjointBreakdown? = nil,
        apiFormatFamily: ProviderAPIFormatFamily? = nil
    ) {
        var resolvedTokenTotals = tokenTotals ?? RequestLogTokenTotals(totalTokens: totalTokens)
        let breakdown = tokenBreakdown ?? UsageAnalyticsTokenBreakdown.resolve(for: resolvedTokenTotals, apiFormatFamily: apiFormatFamily)
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.requestCount = requestCount
        self.totalTokens = breakdown.cacheReadTokens > 0 || breakdown.cacheWriteTokens > 0
            ? breakdown.totalTokens : max(totalTokens, breakdown.totalTokens)
        resolvedTokenTotals.totalTokens = self.totalTokens
        self.costSummary = costSummary
        self.errorCount = errorCount
        self.tokenTotals = resolvedTokenTotals
        self.cacheHitRate = cacheHitRate ?? tokenBreakdown?.cacheHitRate
            ?? UsageAnalyticsCacheMetrics.hitRate(for: resolvedTokenTotals, apiFormatFamily: apiFormatFamily)
        self.tokenShare = max(0, min(tokenShare, 1))
    }
}

public enum UsageAnalyticsCacheMetrics {
    public static func hitRate(for totals: RequestLogTokenTotals, apiFormatFamily: ProviderAPIFormatFamily? = nil) -> Double? {
        let denominator = cacheableInputTokens(for: totals, apiFormatFamily: apiFormatFamily)
        return denominator > 0 ? Double(totals.cacheReadTokens) / Double(denominator) : nil
    }

    public static func hitRate(for items: [UsageDailyModelTotal], apiFormatFamily: ProviderAPIFormatFamily? = nil) -> Double? {
        let read = items.reduce(0) { $0 + $1.tokenTotals.cacheReadTokens }
        let denominator = items.reduce(0) { $0 + cacheableInputTokens(for: $1.tokenTotals, apiFormatFamily: apiFormatFamily) }
        return denominator > 0 ? Double(read) / Double(denominator) : nil
    }

    private static func cacheableInputTokens(for totals: RequestLogTokenTotals, apiFormatFamily: ProviderAPIFormatFamily?) -> Int {
        if usesSeparateCacheTokens(totals: totals, apiFormatFamily: apiFormatFamily) {
            return (totals.uncachedInputTokens ?? totals.sentTokens) + totals.cacheWriteTokens + totals.cacheReadTokens
        }
        if totals.uncachedInputTokens != nil {
            let breakdown = UsageAnalyticsTokenBreakdown.resolve(for: totals, apiFormatFamily: apiFormatFamily)
            return breakdown.inputTokens + breakdown.cacheWriteTokens + breakdown.cacheReadTokens
        }
        return totals.sentTokens + totals.cacheWriteTokens
    }

    private static func usesSeparateCacheTokens(totals: RequestLogTokenTotals, apiFormatFamily: ProviderAPIFormatFamily?) -> Bool {
        if let uncached = totals.uncachedInputTokens {
            return totals.cacheReadTokens > 0 ? totals.sentTokens == uncached : apiFormatFamily == .anthropic
        }
        return apiFormatFamily == .anthropic || totals.cacheReadTokens > totals.sentTokens
    }
}

public struct UsageAnalyticsDetailSnapshot: Hashable, Sendable {
    public var title: String
    public var subtitle: String
    public var requestCount: Int
    public var successCount: Int
    public var failedCount: Int
    public var cancelledCount: Int
    public var tokenTotals: RequestLogTokenTotals
    public var tokenBreakdown: UsageTokenDisjointBreakdown? = nil
    public var costSummary: UsageAnalyticsCostSummary
    public var topModels: [UsageAnalyticsRankItem]
    public var sourceBreakdown: [UsageAnalyticsRankItem]
    public var cacheHitRate: Double?
    public var tokenTrend: UsageAnalyticsTokenTrendSnapshot
    public var providerBreakdown: [UsageAnalyticsRankItem]
    public var nonCachedTokens: Int
    public var dailyAverageTokens: Int
    public var activeDayCount: Int
    public var totalDayCount: Int
    public var dashboardCard: UsageDashboardCardSnapshot

    public init(
        title: String = "",
        subtitle: String = "",
        requestCount: Int = 0,
        successCount: Int = 0,
        failedCount: Int = 0,
        cancelledCount: Int = 0,
        tokenTotals: RequestLogTokenTotals = .init(),
        costSummary: UsageAnalyticsCostSummary = .init(),
        topModels: [UsageAnalyticsRankItem] = [],
        sourceBreakdown: [UsageAnalyticsRankItem] = [],
        cacheHitRate: Double? = nil,
        tokenTrend: UsageAnalyticsTokenTrendSnapshot = .init(),
        providerBreakdown: [UsageAnalyticsRankItem] = [],
        nonCachedTokens: Int = 0,
        dailyAverageTokens: Int = 0,
        activeDayCount: Int = 0,
        totalDayCount: Int = 1,
        dashboardCard: UsageDashboardCardSnapshot = .init()
    ) {
        self.title = title
        self.subtitle = subtitle
        self.requestCount = requestCount
        self.successCount = successCount
        self.failedCount = failedCount
        self.cancelledCount = cancelledCount
        self.tokenTotals = tokenTotals
        self.costSummary = costSummary
        self.topModels = topModels
        self.sourceBreakdown = sourceBreakdown
        self.cacheHitRate = cacheHitRate
        self.tokenTrend = tokenTrend
        self.providerBreakdown = providerBreakdown
        self.nonCachedTokens = nonCachedTokens
        self.dailyAverageTokens = dailyAverageTokens
        self.activeDayCount = activeDayCount
        self.totalDayCount = max(1, totalDayCount)
        self.dashboardCard = dashboardCard
    }
}

public struct UsageAnalyticsTokenTrendPoint: Identifiable, Hashable, Sendable {
    public var id: String { dayKey }
    public var dayKey: String
    public var date: Date
    public var dayLabel: String
    public var requestCount: Int
    public var totalTokens: Int

    public init(
        dayKey: String,
        date: Date,
        dayLabel: String,
        requestCount: Int,
        totalTokens: Int
    ) {
        self.dayKey = dayKey
        self.date = date
        self.dayLabel = dayLabel
        self.requestCount = requestCount
        self.totalTokens = totalTokens
    }
}

public struct UsageAnalyticsModelTokenTrendPoint: Identifiable, Hashable, Sendable {
    public var id: String { "\(modelKey)|\(dayKey)" }
    public var modelKey: String
    public var dayKey: String
    public var totalTokens: Int

    public init(modelKey: String, dayKey: String, totalTokens: Int) {
        self.modelKey = modelKey
        self.dayKey = dayKey
        self.totalTokens = totalTokens
    }
}

public struct UsageAnalyticsModelTokenSeries: Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var subtitle: String
    public var totalTokens: Int
    public var costSummary: UsageAnalyticsCostSummary
    public var tokenShare: Double
    public var points: [UsageAnalyticsModelTokenTrendPoint]

    public init(
        id: String,
        title: String,
        subtitle: String,
        totalTokens: Int,
        costSummary: UsageAnalyticsCostSummary = .init(),
        tokenShare: Double,
        points: [UsageAnalyticsModelTokenTrendPoint]
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.totalTokens = totalTokens
        self.costSummary = costSummary
        self.tokenShare = max(0, min(tokenShare, 1))
        self.points = points
    }
}

public enum UsageAnalyticsTokenTrendGranularity: String, Hashable, Sendable {
    case hour
    case day
}

public struct UsageAnalyticsTokenTrendSnapshot: Hashable, Sendable {
    public var rangeTitle: String
    public var granularity: UsageAnalyticsTokenTrendGranularity
    public var totalTokens: Int
    public var maxDailyTokens: Int
    public var dailyPoints: [UsageAnalyticsTokenTrendPoint]
    public var modelSeries: [UsageAnalyticsModelTokenSeries]

    public init(
        rangeTitle: String = "",
        granularity: UsageAnalyticsTokenTrendGranularity = .day,
        totalTokens: Int = 0,
        maxDailyTokens: Int = 0,
        dailyPoints: [UsageAnalyticsTokenTrendPoint] = [],
        modelSeries: [UsageAnalyticsModelTokenSeries] = []
    ) {
        self.rangeTitle = rangeTitle
        self.granularity = granularity
        self.totalTokens = totalTokens
        self.maxDailyTokens = maxDailyTokens
        self.dailyPoints = dailyPoints
        self.modelSeries = modelSeries
    }
}

public struct UsageAnalyticsDashboardState: Sendable {
    public var isLoading: Bool
    public var isEmpty: Bool
    public var selectedScope: UsageAnalyticsDetailScope
    public var selectedDayKey: String
    public var displayedMonthTitle: String
    public var weekdaySymbols: [String]
    public var overviewCards: [UsageAnalyticsOverviewCard]
    public var heatmapWeeks: [UsageAnalyticsHeatmapWeek]
    public var monthDays: [UsageAnalyticsCalendarDay?]
    public var summaryStats: UsageAnalyticsSummaryStats
    public var detail: UsageAnalyticsDetailSnapshot

    public var activeOverviewCard: UsageAnalyticsOverviewCard? {
        overviewCards.first(where: { $0.scope == selectedScope }) ?? overviewCards.first
    }

    public init(
        isLoading: Bool,
        isEmpty: Bool,
        selectedScope: UsageAnalyticsDetailScope,
        selectedDayKey: String,
        displayedMonthTitle: String,
        weekdaySymbols: [String],
        overviewCards: [UsageAnalyticsOverviewCard],
        heatmapWeeks: [UsageAnalyticsHeatmapWeek],
        monthDays: [UsageAnalyticsCalendarDay?],
        summaryStats: UsageAnalyticsSummaryStats = .init(),
        detail: UsageAnalyticsDetailSnapshot
    ) {
        self.isLoading = isLoading
        self.isEmpty = isEmpty
        self.selectedScope = selectedScope
        self.selectedDayKey = selectedDayKey
        self.displayedMonthTitle = displayedMonthTitle
        self.weekdaySymbols = weekdaySymbols
        self.overviewCards = overviewCards
        self.heatmapWeeks = heatmapWeeks
        self.monthDays = monthDays
        self.summaryStats = summaryStats
        self.detail = detail
    }
}
