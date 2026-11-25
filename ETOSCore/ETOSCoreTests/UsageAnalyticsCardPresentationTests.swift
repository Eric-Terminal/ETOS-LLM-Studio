import Foundation
import Testing
@testable import ETOSCore

@Suite("用量统计卡片预计算与提供商分布测试")
struct UsageAnalyticsCardPresentationTests {
    @Test("紧凑数值格式化遵循 k / M / B 规则并处理边界进位")
    func compactTokenFormattingMatchesSpec() {
        #expect(UsageCompactFormatter.tokens(0) == "0")
        #expect(UsageCompactFormatter.tokens(999) == "999")
        #expect(UsageCompactFormatter.tokens(1_000) == "1.0k")
        #expect(UsageCompactFormatter.tokens(330_100) == "330.1k")
        #expect(UsageCompactFormatter.tokens(999_960) == "1.0M")
        #expect(UsageCompactFormatter.tokens(26_900_000) == "26.9M")
        #expect(UsageCompactFormatter.tokens(121_700_000) == "121.7M")
        #expect(UsageCompactFormatter.tokens(1_250_000_000) == "1.2B")
    }

    @Test("柱状图 Y 轴上限计算对称偶倍刻度")
    func niceAxisCeilingProducesCleanMidpoint() {
        #expect(UsageCompactFormatter.niceAxisCeiling(for: 0) == 10)
        #expect(UsageCompactFormatter.niceAxisCeiling(for: 3) == 4)
        let twentyMillion = UsageCompactFormatter.niceAxisCeiling(for: 19_850_000)
        #expect(twentyMillion == 20_000_000)
        #expect(UsageCompactFormatter.tokens(twentyMillion) == "20.0M")
        #expect(UsageCompactFormatter.tokens(twentyMillion / 2) == "10.0M")
    }

    @Test("未缓存 Token 兼容内含缓存与独立缓存两种口径")
    func nonCachedTokensHandlesBothProviderAccountingModes() {
        let openAIStyle = RequestLogTokenTotals(
            sentTokens: 1_000,
            receivedTokens: 500,
            cacheWriteTokens: 100,
            cacheReadTokens: 600,
            totalTokens: 1_500
        )
        #expect(UsageAnalyticsTokenBreakdown.nonCachedTokens(for: openAIStyle) == 900)

        let claudeSeparateStyle = RequestLogTokenTotals(
            sentTokens: 300,
            receivedTokens: 200,
            cacheWriteTokens: 100,
            cacheReadTokens: 1_200,
            totalTokens: 500
        )
        #expect(UsageAnalyticsTokenBreakdown.resolvedTotalTokens(for: claudeSeparateStyle) == 1_800)
        #expect(UsageAnalyticsTokenBreakdown.nonCachedTokens(for: claudeSeparateStyle) == 600)

        let explicitUncached = RequestLogTokenTotals(sentTokens: 300, cacheWriteTokens: 50, cacheReadTokens: 100, uncachedInputTokens: 300)
        #expect(UsageAnalyticsCacheMetrics.hitRate(for: explicitUncached) == 100.0 / 450.0)
    }

    @Test("121.7M 卡片的每个色段与图例均按独立缓存净额占总量的比例展示")
    func referenceCardTotalsMatchLegendAndBar() {
        let totals = RequestLogTokenTotals(
            sentTokens: 26_900_000, receivedTokens: 560_000,
            cacheWriteTokens: 330_100, cacheReadTokens: 93_909_900
        )
        let breakdown = UsageAnalyticsTokenBreakdown.resolve(for: totals)
        let hero = UsageCompactFormatter.makeHeroPresentation(
            tokenTotals: totals, tokenBreakdown: breakdown, costText: nil, cacheHitRate: nil,
            dailyAverageTokens: nil, activeDayCount: nil, totalDayCount: nil, requestCount: 1
        )
        #expect(hero.compactTotalText == "121.7M")
        #expect(hero.totalTokens == 121_700_000)
        #expect(hero.nonCachedTokens == 27_790_100)
        #expect(hero.legendItems.map(\.tokens) == [26_900_000, 330_100, 93_909_900, 560_000])
        #expect(hero.legendItems.reduce(0) { $0 + $1.tokens } == hero.totalTokens)
        #expect(hero.proportionSegments == hero.legendItems)
        for segment in hero.proportionSegments {
            #expect(segment.proportion == Double(segment.tokens) / Double(hero.totalTokens))
        }
    }

    @Test("显式未命中量优先于协议配置，内含的缓存写入只扣一次")
    func explicitMissesTakePrecedenceOverConfiguredFormat() {
        var totals = RequestLogTokenTotals(
            sentTokens: 100_000, receivedTokens: 1_000, cacheReadTokens: 80_000, uncachedInputTokens: 20_000
        )
        let breakdown = UsageAnalyticsTokenBreakdown.resolve(for: totals, apiFormatFamily: .anthropic)
        #expect(breakdown.inputTokens == 20_000)
        #expect(breakdown.totalTokens == 101_000)
        #expect(UsageAnalyticsCacheMetrics.hitRate(for: totals, apiFormatFamily: .anthropic) == 0.8)

        totals.cacheWriteTokens = 5_000
        let withWrite = UsageAnalyticsTokenBreakdown.resolve(for: totals, apiFormatFamily: .anthropic)
        #expect(withWrite.inputTokens == 15_000)
        #expect(withWrite.cacheWriteTokens == 5_000)
        #expect(withWrite.totalTokens == 101_000)
        #expect(UsageAnalyticsCacheMetrics.hitRate(for: totals, apiFormatFamily: .anthropic) == 0.8)
    }

    @Test("DeepSeek 看板从输入扣除缓存读取并从输出扣除思考")
    func deepSeekDashboardUsesNetSegments() {
        let card = UsageCompactFormatter.makeDashboardCardSnapshot(
            scope: .day, selectedDayKey: "2026-11-22", todayDayKey: "2026-11-22", selectedDayShortTitle: "",
            detail: .init(tokenTotals: .init(
                sentTokens: 100_000, receivedTokens: 1_000, thinkingTokens: 400, cacheReadTokens: 80_000, totalTokens: 101_000
            ))
        )
        let hero = card.hero
        #expect(hero.legendItems.map(\.category) == [.input, .cacheWrite, .cacheRead, .output, .thinking])
        #expect(hero.legendItems.map(\.tokens) == [20_000, 0, 80_000, 600, 400])
        #expect(hero.proportionSegments.map(\.tokens) == [20_000, 80_000, 600, 400])
        #expect(hero.legendItems.reduce(0) { $0 + $1.tokens } == hero.totalTokens)
        #expect(hero.totalTokens == 101_000)
        #expect(hero.nonCachedTokens == 21_000)
    }

    @Test("Hero 卡片在无思考 Token 时保持 2x2 四项图例，有思考时自动纳入")
    func heroLegendAdaptsToThinkingTokens() {
        let standard = UsageCompactFormatter.makeHeroPresentation(
            tokenTotals: .init(sentTokens: 1_000, receivedTokens: 200, cacheWriteTokens: 50, cacheReadTokens: 800, totalTokens: 1_200),
            costText: "0.25",
            cacheHitRate: 0.75,
            dailyAverageTokens: 1_200,
            activeDayCount: 1,
            totalDayCount: 1,
            requestCount: 4,
            locale: Locale(identifier: "en_US")
        )
        #expect(standard.legendItems.count == 4)
        #expect(!standard.legendItems.contains { $0.category == .thinking })
        #expect(standard.hasCacheHitRate)

        let withThinking = UsageCompactFormatter.makeHeroPresentation(
            tokenTotals: .init(sentTokens: 1_000, receivedTokens: 200, thinkingTokens: 350, totalTokens: 1_200),
            costText: nil,
            cacheHitRate: nil,
            dailyAverageTokens: nil,
            activeDayCount: nil,
            totalDayCount: nil,
            requestCount: 2,
            locale: Locale(identifier: "en_US")
        )
        #expect(withThinking.legendItems.count == 5)
        #expect(withThinking.legendItems.last?.category == .thinking)
        #expect(withThinking.totalTokens == 1_550)
    }

    @Test("长期跨度柱状图自动分桶聚合至最多 28 根柱子")
    func longAllTimeSeriesBucketsCleanly() {
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        let dailyPoints = (0..<120).map { offset in
            UsageAnalyticsTokenTrendPoint(
                dayKey: "day-\(offset)",
                date: baseDate.addingTimeInterval(Double(offset) * 86_400),
                dayLabel: "\(offset)",
                requestCount: 1,
                totalTokens: 1_000
            )
        }
        let detail = UsageAnalyticsDetailSnapshot(
            requestCount: 120,
            tokenTotals: .init(sentTokens: 100_000, receivedTokens: 20_000, totalTokens: 120_000),
            tokenTrend: .init(
                rangeTitle: "0 - 119",
                granularity: .day,
                totalTokens: 120_000,
                maxDailyTokens: 1_000,
                dailyPoints: dailyPoints
            ),
            nonCachedTokens: 120_000,
            dailyAverageTokens: 1_000,
            activeDayCount: 120,
            totalDayCount: 120
        )
        let card = UsageCompactFormatter.makeDashboardCardSnapshot(
            scope: .allTime,
            selectedDayKey: "day-119",
            todayDayKey: "day-119",
            selectedDayShortTitle: "11/20",
            detail: detail,
            locale: Locale(identifier: "en_US")
        )
        #expect(card.barChart.points.count <= 28)
        #expect(card.barChart.points.reduce(0) { $0 + $1.tokens } == 120_000)
    }
}
