import Foundation
import Testing
@testable import SideBarAI

struct WindowHistoryTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let period = 18_000.0

    @Test
    func keepsSpacedSamplesAndPersistsThem() throws {
        try withDefaults { defaults in
            var history = WindowHistory(defaults: defaults)
            // Five hours give a sample every two minutes; anything closer replaces the newest one.
            for (seconds, used) in [(0.0, 10.0), (60, 20), (90, 30)] {
                history.record([record(used: used)], now: start.addingTimeInterval(seconds))
            }
            #expect(percents(history) == [10, 30])

            history.record([record(used: 40)], now: start.addingTimeInterval(240))
            history.record([record(used: 50)], now: start.addingTimeInterval(300))
            #expect(percents(history) == [10, 40, 50])
            #expect(percents(WindowHistory(defaults: defaults)) == [10, 40, 50])
        }
    }

    @Test
    func resetDateJitterKeepsTheCycle() throws {
        try withDefaults { defaults in
            var history = WindowHistory(defaults: defaults)
            for (index, shift) in [0.0, 30, -30, 600].enumerated() {
                history.record(
                    [record(used: 10 + Double(index), resetShift: shift)],
                    now: start.addingTimeInterval(Double(index) * 200)
                )
            }
            #expect(percents(history) == [10, 11, 12, 13])
        }
    }

    @Test
    func laterResetOrDropStartsANewCycle() throws {
        try withDefaults { defaults in
            var history = WindowHistory(defaults: defaults)
            history.record([record(used: 50)], now: start)
            history.record([record(used: 46)], now: start.addingTimeInterval(200))
            #expect(percents(history) == [50, 46])

            history.record([record(used: 41)], now: start.addingTimeInterval(400))
            #expect(percents(history) == [41])

            let next = window(used: 42, resetShift: period)
            #expect(history.samples(recordID: "claude", window: next).isEmpty)
            history.record([record(used: 42, resetShift: period)], now: start.addingTimeInterval(600))
            #expect(history.samples(recordID: "claude", window: next).map(\.percent) == [42])
            #expect(percents(history).isEmpty)
        }
    }

    @Test
    func skipsStaleReadingsAndWindowsWithoutACycle() throws {
        try withDefaults { defaults in
            var history = WindowHistory(defaults: defaults)
            var stale = record(used: 10)
            stale.staleReason = UsageProblem(kind: .temporary, message: "fixture")
            history.record([stale], now: start)
            #expect(percents(history).isEmpty)

            let noReset = UsageWindow(
                id: "five-hour", label: "5-hour", used: 10, limit: 100, unit: .percent,
                resetDate: nil, periodSeconds: period
            )
            history.record([record(noReset)], now: start)
            #expect(history.samples(recordID: "claude", window: noReset).isEmpty)
            #expect(defaults.data(forKey: "SideBarAI.windowHistory") == nil)
        }
    }

    @Test
    func dropsOldSeriesAndFutureSamples() throws {
        try withDefaults { defaults in
            var history = WindowHistory(defaults: defaults)
            history.record([record(used: 10)], now: start)
            history.record([record(used: 20)], now: start.addingTimeInterval(1_000))
            // The clock went back.
            history.record([record(used: 12)], now: start.addingTimeInterval(500))
            #expect(percents(history) == [10, 12])

            history.record([], now: start.addingTimeInterval(9 * 86_400))
            #expect(percents(history).isEmpty)
        }
    }

    @Test
    func removesTheHistoryOfTheFirstVersion() throws {
        try withDefaults { defaults in
            defaults.set(Data("{}".utf8), forKey: "SideBarAI.usageHistory")
            _ = WindowHistory(defaults: defaults)
            #expect(defaults.object(forKey: "SideBarAI.usageHistory") == nil)
        }
    }

    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let suiteName = "SideBarAITests.WindowHistory.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        try body(defaults)
    }

    private func percents(_ history: WindowHistory) -> [Double] {
        history.samples(recordID: "claude", window: window(used: 100)).map(\.percent)
    }

    private func window(used: Double, resetShift: TimeInterval = 0) -> UsageWindow {
        UsageWindow(
            id: "five-hour", label: "5-hour", used: used, limit: 100, unit: .percent,
            resetDate: start.addingTimeInterval(period + resetShift), periodSeconds: period
        )
    }

    private func record(used: Double, resetShift: TimeInterval = 0) -> ProviderRecord {
        record(window(used: used, resetShift: resetShift))
    }

    private func record(_ window: UsageWindow) -> ProviderRecord {
        ProviderRecord(
            recordID: "claude",
            provider: .claude,
            state: .usage(UsageSnapshot(windows: [window], updatedAt: start, sourceLabel: "fixture"))
        )
    }
}
