import Foundation
import Testing
@testable import SideBarAI

struct UsagePaceTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let week = 604_800.0

    @Test
    func tooEarlyGivesElapsedButNoForecast() throws {
        let justStarted = window(used: 40, elapsed: 0.04)
        let pace = try #require(UsagePace(justStarted, readAt: now))
        #expect(abs(pace.elapsed - 0.04) < 0.0001)
        #expect(pace.projected == nil)
        #expect(pace.runsOutAt == nil)
        #expect(justStarted.forecastLabel(readAt: now, now: now) == nil)
        #expect(justStarted.forecastDetail(readAt: now, now: now) == nil)

        #expect(window(used: 0.5, elapsed: 0.5).forecastLabel(readAt: now, now: now) == nil)
    }

    @Test
    func onTrackShowsUseAtReset() throws {
        let steady = window(used: 32, elapsed: 0.5)
        let pace = try #require(UsagePace(steady, readAt: now))
        let projected = try #require(pace.projected)
        #expect(abs(projected - 64) < 0.001)
        #expect(pace.runsOutAt == nil)
        #expect(steady.forecastLabel(readAt: now, now: now) == "About 64% by reset")
        #expect(steady.forecastDetail(readAt: now, now: now)
            == "At the average pace since this window began, about 64% will be used when it resets.")
    }

    @Test
    func forecastCountsDownWithinADayAndNamesTheDayBeyond() throws {
        // Half a week in, 80% used: the rest lasts a quarter of the time so far.
        let soon = window(used: 80, elapsed: 0.5)
        let runsOutAt = try #require(UsagePace(soon, readAt: now)?.runsOutAt)
        #expect(abs(runsOutAt.timeIntervalSince(now) - 75_600) < 1)
        #expect(soon.forecastLabel(readAt: now, now: now) == "Runs out in 21h")
        #expect(soon.forecastDetail(readAt: now, now: now)
            == "At the average pace since this window began, it runs out 2d 15h before it resets.")

        let later = window(used: 70, elapsed: 0.5)
        let moment = now.addingTimeInterval(129_600).formatted(.dateTime.weekday(.abbreviated).hour())
        #expect(later.forecastLabel(readAt: now, now: now) == "Runs out \(moment)")
    }

    @Test
    func oldReadingCountsDownToItsOriginalForecastUntilReset() throws {
        let fast = window(used: 80, elapsed: 0.5)
        let later = now.addingTimeInterval(3_600)
        #expect(fast.forecastLabel(readAt: now, now: later) == "Runs out in 20h")
        let exhausted = now.addingTimeInterval(75_600)
        #expect(fast.forecastLabel(readAt: now, now: exhausted) == "Probably used up")
        #expect(fast.forecastDetail(readAt: now, now: exhausted)?.contains("probably used up") == true)
        let reset = try #require(fast.resetDate)
        #expect(fast.forecastLabel(readAt: now, now: reset) == nil)
        #expect(fast.forecastDetail(readAt: now, now: reset) == nil)
    }

    @Test
    func projectionNeedsMoreThanOnePercentOfThePeriodToWarn() throws {
        let even = window(used: 50, elapsed: 0.495)
        let close = try #require(UsagePace(even, readAt: now))
        #expect((close.projected ?? 0) > 100)
        #expect(close.runsOutAt == nil)
        #expect(even.forecastLabel(readAt: now, now: now) == "About 100% by reset")
        #expect(UsagePace(window(used: 50, elapsed: 0.494), readAt: now)?.runsOutAt != nil)
    }

    @Test
    func usedUpQuotaHasNoRunOutMoment() throws {
        let usedUp = window(used: 100, elapsed: 0.5)
        let pace = try #require(UsagePace(usedUp, readAt: now))
        #expect(pace.runsOutAt == nil)
        #expect(usedUp.forecastLabel(readAt: now, now: now) == "Limit reached")
        #expect(usedUp.forecastDetail(readAt: now, now: now) == "This limit is used up. It resets in 3d 12h.")
    }

    @Test
    func pastResetOrMissingPeriodHasNoPace() {
        let past = window(used: 100, elapsed: 1.1)
        #expect(UsagePace(past, readAt: now) == nil)
        #expect(past.forecastLabel(readAt: now, now: now) == nil)

        let noPeriod = UsageWindow(
            id: "w", label: "Weekly", used: 50, limit: 100, unit: .percent, resetDate: now.addingTimeInterval(60)
        )
        #expect(UsagePace(noPeriod, readAt: now) == nil)
        #expect(noPeriod.forecastLabel(readAt: now, now: now) == nil)
    }

    @Test
    func durationsUseTheTwoLargestUnits() {
        #expect(UsageDuration.label(seconds: 273_600) == "3d 4h")
        #expect(UsageDuration.label(seconds: 7_800) == "2h 10m")
        #expect(UsageDuration.label(seconds: 720) == "12m")
        #expect(UsageDuration.label(seconds: 86_400) == "1d")
        #expect(UsageDuration.label(seconds: 20) == "under 1m")
        #expect(UsageDuration.label(seconds: .infinity) == "a long time")
    }

    private func window(used: Double, elapsed: Double) -> UsageWindow {
        UsageWindow(
            id: "weekly", label: "Weekly", used: used, limit: 100, unit: .percent,
            resetDate: now.addingTimeInterval(week * (1 - elapsed)), periodSeconds: week
        )
    }
}
