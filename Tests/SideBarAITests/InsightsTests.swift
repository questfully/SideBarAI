import Foundation
import Testing
@testable import SideBarAI

struct InsightsTests {
    private let days = (0..<30).map { Date(timeIntervalSince1970: 1_700_000_000 + Double($0) * 86_400) }

    @Test
    func everyDayOfTheRangeIsPresentAndOlderUsageIsCut() {
        let report = makeReport([
            row(daysAgo: 0, model: "a", cost: 5),
            row(daysAgo: 6, model: "a", cost: 3),
            row(daysAgo: 7, model: "a", cost: 100),
            row(daysAgo: 20, model: "old", cost: 1)
        ])

        let week = InsightsBreakdown(.init(report: report, range: .week))
        #expect(week.days == Array(days.suffix(7)))
        #expect(week.groups.map(\.name) == ["a"])
        #expect(week.groups.first?.values == [3, 0, 0, 0, 0, 0, 5])
        #expect(week.dayTotals.map(\.cost) == [3, 0, 0, 0, 0, 0, 5])
        #expect(week.totals.cost == 8)

        let month = InsightsBreakdown(.init(report: report, range: .month))
        #expect(month.days == days)
        #expect(month.totals.cost == 109)
    }

    @Test
    func groupsAreSortedByTheChosenMeasure() {
        let report = makeReport([
            row(model: "costly", cost: 9, tokens: 1, requests: 2),
            row(model: "long", cost: 5, tokens: 900, requests: 1),
            row(model: "busy", cost: 1, tokens: 50, requests: 70)
        ])
        func names(_ measure: InsightsMeasure) -> [String] {
            InsightsBreakdown(.init(report: report, measure: measure)).groups.map(\.name)
        }
        #expect(names(.cost) == ["costly", "long", "busy"])
        #expect(names(.tokens) == ["long", "busy", "costly"])
        #expect(names(.requests) == ["busy", "costly", "long"])
    }

    @Test
    func groupsBeyondSevenAreDrawnAsOtherWithoutLosingAnything() throws {
        let report = makeReport((1...10).map { row(daysAgo: $0 % 2, project: "p\($0)", cost: Double($0)) })
        let breakdown = InsightsBreakdown(.init(report: report, range: .week, grouping: .project))

        #expect(breakdown.groups.count == 10)
        #expect(breakdown.groups.dropFirst(7).allSatisfy { $0.color == .other })
        #expect(breakdown.groups.prefix(7).allSatisfy { $0.color != .other })
        #expect(breakdown.series.count == 8)
        let other = try #require(breakdown.series.last)
        #expect(other.id == InsightsBreakdown.otherID)
        #expect(other.values == [0, 0, 0, 0, 0, 4, 2])
        #expect(breakdown.series.flatMap(\.values).reduce(0, +) == 55)

        // Selecting one of the small ones takes it out of "Other"; the bars keep their height.
        let selected = try #require(breakdown.groups.last)
        let split = breakdown.series(selecting: selected.id)
        #expect(split.count == 9)
        #expect(split.first { $0.id == selected.id }?.values == [0, 0, 0, 0, 0, 1, 0])
        #expect(split.last?.values == [0, 0, 0, 0, 0, 3, 2])
        #expect(breakdown.series(selecting: breakdown.groups.first?.id) == breakdown.series)
    }

    @Test
    func aGroupKeepsItsColourWhenRangeAndMeasureChange() {
        let report = makeReport([
            row(daysAgo: 20, model: "opus", cost: 100, tokens: 1),
            row(daysAgo: 0, model: "opus", cost: 1, tokens: 1),
            row(daysAgo: 0, model: "sonnet", cost: 50, tokens: 500),
            row(daysAgo: 0, provider: .chatgpt, model: "gpt", cost: 70, tokens: 20)
        ])
        let expected: [String: InsightsColor] = [
            "opus": .provider(.claude, shade: 0),
            "sonnet": .provider(.claude, shade: 1),
            "gpt": .provider(.chatgpt, shade: 0)
        ]
        for range in InsightsRange.allCases {
            for measure in InsightsMeasure.allCases {
                let groups = InsightsBreakdown(.init(report: report, range: range, measure: measure)).groups
                #expect(Dictionary(uniqueKeysWithValues: groups.map { ($0.name, $0.color) }) == expected)
            }
        }
    }

    @Test
    func accountsAreNamedAfterTheirLogin() {
        let accounts = InsightsAccount.byOwner([
            ProviderRecord(
                recordID: "claude", provider: .claude, accountLabel: "name@example.com",
                localOwners: ["claude:.claude", "cred:anthropic:1"], state: .loading
            )
        ])
        let report = makeReport([
            row(owner: "claude:.claude", cost: 5),
            row(owner: "cred:anthropic:1", cost: 4),
            row(owner: "claude:.claude-old", cost: 3),
            row(provider: .chatgpt, owner: nil, cost: 1)
        ])
        let groups = InsightsBreakdown(.init(report: report, grouping: .account, accounts: accounts)).groups
        #expect(groups.map(\.name) == [
            "Claude, name@example.com", "Claude, other login", "Codex, login not recorded"
        ])
        #expect(groups.map(\.totals.cost) == [9, 3, 1])
    }

    @Test
    func groupsWithTheSameNameAreToldApart() {
        let copilot = Provider(rawValue: "github-copilot")
        let report = makeReport([
            row(provider: .chatgpt, model: "gpt", cost: 2),
            row(provider: copilot, model: "gpt", cost: 1)
        ])
        let groups = InsightsBreakdown(.init(report: report)).groups
        #expect(groups.map(\.name) == ["gpt (Codex)", "gpt (GitHub Copilot)"])
    }

    @Test
    func theSummaryAveragesOverEveryCalendarDay() {
        let report = makeReport([
            row(daysAgo: 0, cost: 4_000, tokens: 6_000_000_000, requests: 1_000),
            row(daysAgo: 3, cost: 3_000, tokens: 1_000_000_000, requests: 750)
        ])
        let cost = InsightsBreakdown(.init(report: report, range: .week))
        #expect(cost.averagePerDay == 1_000)
        #expect(cost.summary() == .init(
            figure: "$7,000", caption: "Cost in 7 days",
            detail: "7.0B tokens, 1,750 requests, about $1,000 a day"
        ))
        #expect(cost.summary(day: 6).figure == "$4,000")
        #expect(cost.summary(day: 6).detail == "6.0B tokens, 1,000 requests")
        #expect(cost.summary(day: 5).figure == "$0.00")

        let requests = InsightsBreakdown(.init(report: report, range: .week, measure: .requests))
        #expect(requests.summary().detail == "$7,000, 7.0B tokens, about 250 requests a day")
    }

    @Test
    func requestsWithoutAPriceAreCountedInTheRangeOnly() {
        let report = makeReport([
            row(daysAgo: 0, model: "priced", cost: 7, requests: 3),
            row(daysAgo: 0, model: "unpriced", requests: 1_512, unpriced: 1_512),
            row(daysAgo: 20, model: "unpriced", requests: 8, unpriced: 8)
        ])
        let breakdown = InsightsBreakdown(.init(report: report, range: .week))
        #expect(breakdown.unpricedNote == "1,512 requests have no published price and are left out.")
        #expect(breakdown.groups.map { InsightsMeasure.cost.figure($0.totals) } == ["$7.00", "No price"])
        #expect(breakdown.summary().figure == "≥ $7.00")
        #expect(breakdown.summary().detail.hasSuffix("at least $1.00 a day"))
    }

    @Test
    func anEmptyReportHasDaysButNoGroups() {
        let breakdown = InsightsBreakdown(.init(report: makeReport([]), range: .twoWeeks))
        #expect(breakdown.days.count == 14)
        #expect(breakdown.dayTotals.count == 14)
        #expect(breakdown.groups.isEmpty)
        #expect(breakdown.series.isEmpty)
        #expect(breakdown.averagePerDay == 0)
        #expect(breakdown.unpricedNote == nil)
        #expect(breakdown.summary().figure == "$0.00")
        #expect(InsightsBreakdown(.init(report: LocalUsageReport(days: [], rows: []))).averagePerDay == 0)
    }

    @Test
    func axisLabelsAreShort() {
        #expect([0, 100, 2_500].map(InsightsMeasure.cost.axisLabel) == ["$0", "$100", "$2.5K"])
        #expect(InsightsMeasure.cost.axisLabel(0.5) == "$0.50")
        #expect(InsightsMeasure.tokens.axisLabel(2_000_000_000) == "2B")
    }

    private func makeReport(_ rows: [LocalUsageRow]) -> LocalUsageReport {
        LocalUsageReport(days: days, rows: rows)
    }

    private func row(
        daysAgo: Int = 0,
        provider: Provider = .claude,
        owner: String? = nil,
        model: String = "model",
        project: String = "project",
        cost: Double = 0,
        tokens: Double = 0,
        requests: Int = 1,
        unpriced: Int = 0
    ) -> LocalUsageRow {
        LocalUsageRow(
            day: days[days.count - 1 - daysAgo],
            source: .claudeCode,
            provider: provider,
            owner: owner,
            model: model,
            project: project,
            totals: LocalUsageTotals(requests: requests, tokens: tokens, cost: cost, unpricedRequests: unpriced)
        )
    }
}
