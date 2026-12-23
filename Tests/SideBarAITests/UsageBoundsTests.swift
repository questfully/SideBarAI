import Foundation
import Testing
@testable import SideBarAI

struct UsageBoundsTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test
    func usageModelsNormalizeWindowIdentityAndRejectUnsafePercentages() {
        let duplicate = window(id: "same", used: 1)
        let snapshot = UsageSnapshot(
            windows: [window(id: " ", used: 1), duplicate, duplicate, duplicate],
            updatedAt: now,
            sourceLabel: "fixture",
            savedResets: SavedResets(count: 0, expiresAt: nil)
        )
        #expect(snapshot.windows.map(\.id) == ["usage", "same", "same-2", "same-3"])
        #expect(snapshot.savedResets == nil)

        let unsafe = window(used: .greatestFiniteMagnitude, limit: .leastNonzeroMagnitude)
        #expect(unsafe.percentUsed == nil)
        #expect(window(used: -1).percentUsed == nil)
        #expect(window(used: 130).percentUsed == 100)
        #expect(window(used: 1, reset: Date(timeIntervalSince1970: .infinity)).resetDate == nil)
        #expect(UsageNumberFormatter.roundedIntegerString(.infinity) == nil)
        #expect(UsageNumberFormatter.roundedIntegerString(.greatestFiniteMagnitude) != nil)
    }

    @Test
    func tightestWindowPrefersHighestThenLongerPeriodThenProviderOrder() {
        func tightest(_ windows: [UsageWindow]) -> String? {
            UsageSnapshot(windows: windows, updatedAt: now, sourceLabel: "fixture").tightestWindow(at: now)?.id
        }
        let short = window(id: "short", used: 60, period: 18_000)
        let long = window(id: "long", used: 60, period: 604_800)
        let longToo = window(id: "long-too", used: 60, period: 604_800)
        #expect(tightest([short, long, longToo]) == "long")
        #expect(tightest([long, window(id: "high", used: 61)]) == "high")
        #expect(tightest([window(used: 50_000, limit: nil)]) == nil)
    }

    @Test
    func expiredLimitOnlyLeadsWhenAllWindowsHaveReset() {
        let full = window(id: "full", used: 100, reset: now)
        let active = window(id: "active", used: 90, reset: now.addingTimeInterval(60))
        let snapshot = UsageSnapshot(windows: [full, active], updatedAt: now.addingTimeInterval(-60), sourceLabel: "fixture")
        #expect(snapshot.tightestWindow(at: now) == active)
        #expect(snapshot.tightestWindow(at: now.addingTimeInterval(60)) == full)
    }

    @Test
    func periodLabelsNameUsualPeriodsAndTolerateSmallDifferences() {
        let day = 86_400.0
        #expect(UsageWindow.periodLabel(seconds: 18_000) == "5-hour")
        #expect(UsageWindow.periodLabel(seconds: 17_900) == "5-hour")
        #expect(UsageWindow.periodLabel(seconds: 7_200) == "2-hour")
        #expect(UsageWindow.periodLabel(seconds: day) == "Daily")
        #expect(UsageWindow.periodLabel(seconds: 3 * day) == "3-day")
        #expect(UsageWindow.periodLabel(seconds: 604_800) == "Weekly")
        #expect(UsageWindow.periodLabel(seconds: 604_860) == "Weekly")
        for days in [28.0, 30, 30.4, 31] {
            #expect(UsageWindow.periodLabel(seconds: days * day) == "Monthly")
        }
        for unknown in [nil, 0, -1, 1_000, .infinity, .greatestFiniteMagnitude] as [Double?] {
            #expect(UsageWindow.periodLabel(seconds: unknown) == nil)
        }
    }

    @Test
    func currencyUsesCentsBelowAThousandAndGroupingAbove() {
        #expect(UsageNumberFormatter.currencyString(0) == "$0.00")
        #expect(UsageNumberFormatter.currencyString(0.0042) == "$0.0042")
        #expect(UsageNumberFormatter.currencyString(12.4) == "$12.40")
        #expect(UsageNumberFormatter.currencyString(99.99) == "$99.99")
        #expect(UsageNumberFormatter.currencyString(99.999) == "$100")
        #expect(UsageNumberFormatter.currencyString(918.4) == "$918")
        #expect(UsageNumberFormatter.currencyString(3_352.7) == "$3,353")
        #expect(UsageNumberFormatter.currencyString(1_234_567) == "$1,234,567")
        #expect(UsageNumberFormatter.currencyString(-1) == nil)
    }

    @Test
    func planLabelsReadAsPlanNames() {
        #expect(AccountPlanLabel.displayName(for: "prolite") == "Pro Lite")
        #expect(AccountPlanLabel.displayName(for: "Max 5x") == "Max 5x")
        #expect(AccountPlanLabel.displayName(for: "max_20x") == "Max 20x")
    }

    @Test
    func presentationOrderIgnoresState() {
        let problem = UsageProblem(kind: .temporary, message: "fixture")
        func records(_ state: ProviderState) -> [ProviderRecord] {
            [
                ProviderRecord(recordID: "x", provider: Provider(rawValue: "zeta-fixture"), state: state),
                ProviderRecord(recordID: "w", provider: Provider(rawValue: "alpha-fixture"), state: .loading),
                ProviderRecord(recordID: "g", provider: .antigravity, state: .unavailable(problem)),
                ProviderRecord(recordID: "c3", provider: .chatgpt, accountLabel: "beta", state: state),
                ProviderRecord(recordID: "c2", provider: .chatgpt, accountLabel: "Alpha", state: .unavailable(problem)),
                ProviderRecord(recordID: "c1", provider: .chatgpt, accountLabel: "alpha", state: state),
                ProviderRecord(recordID: "a", provider: .claude, state: state)
            ]
        }
        let usage = ProviderState.usage(UsageSnapshot(
            windows: [], updatedAt: now, accountLabel: "zz", sourceLabel: "fixture"
        ))
        for state in [ProviderState.loading, .unavailable(problem), usage] {
            let ordered = ProviderRecord.presentationOrder(records(state))
            #expect(ordered.map(\.id) == ["a", "c1", "c2", "c3", "g", "w", "x"])
        }
    }

    @Test
    func consolidationSumsReportedCapacity() throws {
        let resetDate = now.addingTimeInterval(3_600)
        let accounts: [(String, Double, TimeInterval)] = [("one", 20, 0), ("two", 40, 0.5), ("three", 80, 0)]
        let records = accounts.map { id, used, shift in
            record(id, [window(used: used, reset: resetDate.addingTimeInterval(shift), period: 18_000)])
        }

        let merged = ProviderRecord.consolidatedCodexPresentation(records)
        #expect(merged.map(\.id) == ["chatgpt:consolidated"])
        let card = try #require(merged.first)
        #expect(card.displayAccountLabel == "All accounts · 3")
        #expect(card.displayPlanLabel == "Plus")
        #expect(card.localOwners == ["chatgpt:one", "chatgpt:two", "chatgpt:three"])
        let total = try #require(card.state.snapshot?.windows.first)
        #expect(total.used == 140)
        #expect(total.limit == 300)
        #expect(total.label == "5-hour")
        #expect(total.periodSeconds == 18_000)
        #expect(total.resetDate == resetDate)
    }

    @Test
    func consolidationMarksMissingWindowsAndDropsDifferingResets() throws {
        let snapshot = try #require(consolidatedSnapshot([
            record("one", [
                window(used: 20, reset: now, period: 18_000),
                window(id: "weekly", label: "Weekly", used: 50, period: 604_800)
            ]),
            record("two", [
                window(used: 60, reset: now.addingTimeInterval(60), period: 18_000),
                window(id: "tokens", used: 5_000, limit: nil)
            ])
        ]))
        #expect(snapshot.windows.map(\.label) == ["5-hour", "Weekly · 1/2 accounts"])
        #expect(snapshot.windows.map(\.percentUsed) == [40, 50])
        #expect(snapshot.windows.first?.resetDate == nil)
    }

    @Test
    func consolidationSeparatesPeriodsAndIgnoresInvalidOnes() throws {
        let mixed = try #require(consolidatedSnapshot([
            record("one", [window(used: 50, period: .leastNonzeroMagnitude)]),
            record("two", [window(used: 75, period: .greatestFiniteMagnitude)])
        ]))
        #expect(mixed.windows.map(\.periodSeconds) == [.leastNonzeroMagnitude, .greatestFiniteMagnitude])

        let invalid = try #require(consolidatedSnapshot([
            record("one", [window(used: 40, period: .infinity)]),
            record("two", [window(used: 60, period: -1)])
        ]))
        #expect(invalid.windows.map(\.percentUsed) == [50])
        #expect(invalid.windows.first?.periodSeconds == nil)
    }

    @Test
    func consolidationAddsSavedResetsWithoutOverflow() throws {
        let soon = now.addingTimeInterval(60)
        let later = now.addingTimeInterval(600)
        func resets(_ first: SavedResets?, _ second: SavedResets?) -> SavedResets? {
            consolidatedSnapshot([
                record("one", [window(used: 1)], savedResets: first),
                record("two", [window(used: 1)], savedResets: second)
            ])?.savedResets
        }
        #expect(resets(SavedResets(count: 1, expiresAt: later), SavedResets(count: 2, expiresAt: soon))
            == SavedResets(count: 3, expiresAt: soon))
        #expect(resets(nil, SavedResets(count: 2, expiresAt: nil)) == SavedResets(count: 2, expiresAt: nil))
        #expect(resets(nil, nil) == nil)
        let huge = SavedResets(count: .max, expiresAt: nil)
        #expect(resets(huge, huge) == nil)
    }

    @Test
    func singleCodexAccountIsNotConsolidated() {
        let records = [
            ProviderRecord(recordID: "claude", provider: .claude, state: .loading),
            record("one", [window(used: 10)])
        ]
        #expect(ProviderRecord.consolidatedCodexPresentation(records) == records)
    }

    @Test
    func consolidationIsStaleWhenAnyAccountIs() {
        let problem = UsageProblem(kind: .temporary, message: "fixture")
        var stale = record("two", [window(used: 10)])
        stale.staleReason = problem
        let merged = ProviderRecord.consolidatedCodexPresentation([record("one", [window(used: 10)]), stale])
        #expect(merged.first?.staleReason == problem)
        #expect(merged.first?.state.snapshot != nil)
    }

    @Test
    func consolidationWithoutReadingsLoadsOrShowsTheFirstProblem() {
        func state(_ states: [ProviderState]) -> ProviderState? {
            ProviderRecord.consolidatedCodexPresentation(states.enumerated().map { index, state in
                ProviderRecord(recordID: "chatgpt:\(index)", provider: .chatgpt, state: state)
            }).first?.state
        }
        let first = UsageProblem(kind: .signIn, message: "first")
        let second = UsageProblem(kind: .temporary, message: "second")
        #expect(state([.unavailable(first), .loading]) == .loading)
        #expect(state([.unavailable(first), .unavailable(second)]) == .unavailable(first))
    }

    private func consolidatedSnapshot(_ records: [ProviderRecord]) -> UsageSnapshot? {
        ProviderRecord.consolidatedCodexPresentation(records).first?.state.snapshot
    }

    private func record(_ id: String, _ windows: [UsageWindow], savedResets: SavedResets? = nil) -> ProviderRecord {
        ProviderRecord(
            recordID: "chatgpt:\(id)",
            provider: .chatgpt,
            accountLabel: id,
            localOwners: ["chatgpt:\(id)"],
            state: .usage(UsageSnapshot(
                windows: windows,
                updatedAt: now,
                accountLabel: id,
                planLabel: "plus",
                sourceLabel: "OMP",
                savedResets: savedResets
            ))
        )
    }

    private func window(
        id: String = "primary",
        label: String = "5-hour",
        used: Double,
        limit: Double? = 100,
        reset: Date? = nil,
        period: Double? = nil
    ) -> UsageWindow {
        UsageWindow(
            id: id, label: label, used: used, limit: limit, unit: .percent, resetDate: reset, periodSeconds: period
        )
    }
}
