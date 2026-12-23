import Foundation
import Testing
@testable import SideBarAI

private let start = Date(timeIntervalSince1970: 1_800_000_000)
private let period = 18_000.0

struct WindowHistoryTests {
    @Test
    func keepsSpacedSamplesAndPersistsThem() throws {
        try withDefaults { defaults in
            var history = WindowHistory(defaults: defaults)
            // Five hours give a sample every two minutes; anything closer replaces the newest one.
            for (seconds, used) in [(0.0, 10.0), (60, 20), (90, 30)] {
                history.record(used, at: start.addingTimeInterval(seconds))
            }
            #expect(percents(history) == [10, 30])

            history.record(40, at: start.addingTimeInterval(240))
            history.record(50, at: start.addingTimeInterval(300))
            #expect(percents(history) == [10, 40, 50])
            #expect(percents(WindowHistory(defaults: defaults)) == [10, 40, 50])
        }
    }

    @Test
    func samplesCarryTheTimeOfTheReading() throws {
        try withDefaults { defaults in
            var history = WindowHistory(defaults: defaults)
            let read = start.addingTimeInterval(100)
            for delay in [0.0, 300, 600] {
                history.record([.fixture(used: 10, readAt: read)], now: read.addingTimeInterval(delay))
            }
            #expect(history.samples(recordID: "claude", window: .fixture(used: 10)).map(\.date) == [read])
        }
    }

    @Test
    func anOlderReadingLeavesTheHistoryAlone() throws {
        try withDefaults { defaults in
            var history = WindowHistory(defaults: defaults)
            history.record(50, at: start)
            history.record(60, at: start.addingTimeInterval(500))
            // OMP's reading from before that, much lower than the last one.
            history.record(
                [.fixture(used: 52, readAt: start.addingTimeInterval(300))], now: start.addingTimeInterval(800)
            )
            #expect(percents(history) == [50, 60])
        }
    }

    @Test
    func resetDateJitterKeepsTheCycle() throws {
        try withDefaults { defaults in
            var history = WindowHistory(defaults: defaults)
            for (index, shift) in [0.0, 30, -30, 600].enumerated() {
                history.record(10 + Double(index), at: start.addingTimeInterval(Double(index) * 200), resetShift: shift)
            }
            #expect(percents(history) == [10, 11, 12, 13])
        }
    }

    @Test
    func laterResetOrDropStartsANewCycle() throws {
        try withDefaults { defaults in
            var history = WindowHistory(defaults: defaults)
            history.record(50, at: start)
            history.record(46, at: start.addingTimeInterval(200))
            #expect(percents(history) == [50, 46])

            history.record(41, at: start.addingTimeInterval(400))
            #expect(percents(history) == [41])

            let next = UsageWindow.fixture(used: 42, resetShift: period)
            #expect(history.samples(recordID: "claude", window: next).isEmpty)
            history.record(42, at: start.addingTimeInterval(600), resetShift: period)
            #expect(history.samples(recordID: "claude", window: next).map(\.percent) == [42])
            #expect(percents(history).isEmpty)
        }
    }

    @Test
    func skipsStaleReadingsAndWindowsWithoutACycle() throws {
        try withDefaults { defaults in
            var history = WindowHistory(defaults: defaults)
            var stale = ProviderRecord.fixture(used: 10, readAt: start)
            stale.staleReason = UsageProblem(kind: .temporary, message: "fixture")
            history.record([stale], now: start)
            #expect(percents(history).isEmpty)

            let noReset = UsageWindow(
                id: "five-hour", label: "5-hour", used: 10, limit: 100, unit: .percent,
                resetDate: nil, periodSeconds: period
            )
            history.record([.fixture(noReset, readAt: start)], now: start)
            #expect(history.samples(recordID: "claude", window: noReset).isEmpty)
            #expect(defaults.data(forKey: "SideBarAI.windowHistory") == nil)
        }
    }

    @Test
    func activeMonthlySeriesSurvivesMoreThanEightDaysAway() throws {
        try withDefaults { defaults in
            let month = 30.0 * 86_400
            let monthly = UsageWindow(
                id: "month", label: "Monthly", used: 25, limit: 100, unit: .percent,
                resetDate: start.addingTimeInterval(month), periodSeconds: month
            )
            var history = WindowHistory(defaults: defaults)
            history.record([.fixture(monthly, readAt: start)], now: start)
            var reopened = WindowHistory(defaults: defaults)
            reopened.record([], now: start.addingTimeInterval(10 * 86_400))
            #expect(reopened.samples(recordID: "claude", window: monthly).map(\.percent) == [25])
        }
    }

    @Test
    func dropsOldSeriesAndFutureSamples() throws {
        try withDefaults { defaults in
            var history = WindowHistory(defaults: defaults)
            history.record(10, at: start)
            history.record(20, at: start.addingTimeInterval(1_000))
            // The clock went back.
            history.record(12, at: start.addingTimeInterval(500))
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
        history.samples(recordID: "claude", window: .fixture(used: 100)).map(\.percent)
    }
}

private extension WindowHistory {
    /// A reading that is recorded the moment it was made.
    mutating func record(_ used: Double, at date: Date, resetShift: TimeInterval = 0) {
        record([.fixture(used: used, resetShift: resetShift, readAt: date)], now: date)
    }
}

private extension UsageWindow {
    static func fixture(used: Double, resetShift: TimeInterval = 0) -> UsageWindow {
        UsageWindow(
            id: "five-hour", label: "5-hour", used: used, limit: 100, unit: .percent,
            resetDate: start.addingTimeInterval(period + resetShift), periodSeconds: period
        )
    }
}

private extension ProviderRecord {
    static func fixture(used: Double, resetShift: TimeInterval = 0, readAt: Date) -> ProviderRecord {
        fixture(.fixture(used: used, resetShift: resetShift), readAt: readAt)
    }

    static func fixture(_ window: UsageWindow, readAt: Date) -> ProviderRecord {
        ProviderRecord(
            recordID: "claude",
            provider: .claude,
            state: .usage(UsageSnapshot(windows: [window], updatedAt: readAt, sourceLabel: "fixture"))
        )
    }
}
