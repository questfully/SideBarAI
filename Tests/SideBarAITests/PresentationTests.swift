import Foundation
import SwiftUI
import Testing
@testable import SideBarAI

struct PresentationTests {
    @MainActor @Test
    func menuPercentageIncludesAccountsBeyondTheThreeMeters() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let reset = now.addingTimeInterval(60)
        let readings = [10, 20, 30, 98].map { used in
            let window = UsageWindow(id: "week", label: "Weekly", used: Double(used), limit: 100, unit: .percent,
                                     resetDate: used == 98 ? reset : nil)
            let snapshot = UsageSnapshot(windows: [window], updatedAt: now, sourceLabel: "OMP")
            return ProviderRecord(recordID: String(used), provider: .claude, state: .usage(snapshot))
        }
        let status = MenuBarController.status(for: readings, now: now)
        #expect(status.meters == [10, 20, 30])
        #expect(status.highest == "98%")
        #expect(status.nextReset == reset)
        let afterReset = MenuBarController.status(for: readings, now: reset)
        #expect(afterReset.highest == "30%")
        #expect(afterReset.nextReset == nil)
    }

    @MainActor @Test
    func staleMenuReadingIncludesItsOriginalTime() {
        let readAt = Date(timeIntervalSince1970: 1_800_000_000)
        let window = UsageWindow(id: "week", label: "Weekly", used: 62, limit: 100, unit: .percent, resetDate: nil)
        let snapshot = UsageSnapshot(windows: [window], updatedAt: readAt, sourceLabel: "OMP")
        let record = ProviderRecord(recordID: "one", provider: .claude, state: .usage(snapshot),
                                    staleReason: UsageProblem(kind: .temporary, message: "Offline"))
        let detail = MenuBarController.usage(of: record, now: readAt.addingTimeInterval(3_600))
        #expect(detail.contains("62% used, read \(readAt.formatted(date: .omitted, time: .shortened))"))
    }

    @Test
    func compactTokensRoundUpIntoTheNextSuffix() {
        #expect(UsageNumberFormatter.compactTokenString(999) == "999")
        #expect(UsageNumberFormatter.compactTokenString(999.5) == "1.0K")
        #expect(UsageNumberFormatter.compactTokenString(999_949) == "999.9K")
        #expect(UsageNumberFormatter.compactTokenString(999_960) == "1.0M")
        #expect(UsageNumberFormatter.compactTokenString(999_960_000) == "1.0B")
    }

    @Test
    func meterShowsRealAmountsAndNeverRoundsUpToTheLimit() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func value(_ used: Double, _ limit: Double?, _ unit: UsageUnit) -> String {
            UsageWindow(id: "quota", label: "Quota", used: used, limit: limit, unit: unit, resetDate: nil)
                .valueLabel(at: now)
        }
        #expect(value(11.6, 100, .percent) == "12% used")
        #expect(value(99.6, 100, .percent) == "99% used")
        #expect(value(100, 100, .percent) == "100% used")
        #expect(value(12.4, 50, .currency) == "$12.40 of $50.00")
        #expect(value(0.004, nil, .currency) == "$0.0040")
        #expect(value(258, nil, .requests) == "258 requests")
        #expect(value(400, nil, .tokens) == "400 tokens")
    }

    @Test
    func countdownGivesWayToResetInsteadOfShowingAnOldPercentage() {
        let reset = Date(timeIntervalSince1970: 1_800_000_000)
        let window = UsageWindow(id: "week", label: "Weekly", used: 98, limit: 100, unit: .percent,
                                 resetDate: reset, periodSeconds: 604_800)
        #expect(window.countdown(at: reset.addingTimeInterval(-183_600)) == "Resets in 2d 3h")
        #expect(window.countdown(at: reset.addingTimeInterval(-17_340)) == "Resets in 4h 49m")
        #expect(window.countdown(at: reset.addingTimeInterval(-120)) == "Resets in 2m")
        #expect(window.countdown(at: reset.addingTimeInterval(-10)) == "Resets soon")
        #expect(window.countdown(at: reset) == nil)
        #expect(window.valueLabel(at: reset) == "Reset")
        #expect(window.percentLabel(at: reset.addingTimeInterval(1)) == nil)
    }

    @Test
    func checkedTimeDistinguishesCheckingFromOffline() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let last = now.addingTimeInterval(-1_500)
        #expect(CheckStatus.label(lastChecked: last, refreshing: true, offline: true, now: now) == "Checking…")
        #expect(CheckStatus.label(lastChecked: now, refreshing: false, offline: false, now: now) == "Checked just now")
        #expect(CheckStatus.label(lastChecked: last, refreshing: false, offline: false, now: now) == "Checked 25 min ago")
        #expect(CheckStatus.label(lastChecked: last, refreshing: false, offline: true, now: now) == "Offline, last reading 25 min ago")
        #expect(CheckStatus.label(lastChecked: now, refreshing: false, offline: true, now: now) == "Offline, last reading just now")
        #expect(CheckStatus.label(lastChecked: now.addingTimeInterval(-3600), refreshing: false, offline: false, now: now) == "Checked 1h ago")
        #expect(CheckStatus.label(lastChecked: now.addingTimeInterval(-7500), refreshing: false, offline: true, now: now) == "Offline, last reading 2h ago")
        #expect(CheckStatus.label(lastChecked: now.addingTimeInterval(-259_200), refreshing: false, offline: false, now: now) == "Checked 3d ago")
    }

    @Test
    func savedResetsUseCalendarDaysAndLocalTime() throws {
        let calendar = Calendar(identifier: .gregorian)
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 9)))
        let today = now.addingTimeInterval(3600)
        let tomorrow = try #require(calendar.date(byAdding: .day, value: 1, to: today))
        let later = try #require(calendar.date(byAdding: .day, value: 4, to: today))
        let time = today.formatted(date: .omitted, time: .shortened)
        let day = later.formatted(.dateTime.month(.abbreviated).day())
        let single = SavedResets(count: 1, expiresAt: today)
        #expect(single.readyLabel == "1 limit reset ready")
        #expect(single.expiryLabel(at: now, calendar: calendar) == "Expires today, \(time)")
        #expect(single.expiryLabel(at: today, calendar: calendar) == nil)
        let pair = SavedResets(count: 2, expiresAt: tomorrow)
        #expect(pair.readyLabel == "2 limit resets ready")
        #expect(pair.expiryLabel(at: now, calendar: calendar) == "Expires tomorrow, \(time)")
        let future = SavedResets(count: 3, expiresAt: later)
        #expect(future.expiryLabel(at: now, calendar: calendar) == "Expires \(day), \(time)")
        #expect(single.expiryLabel(at: now, includeTime: false, calendar: calendar) == "Expires today")
        #expect(pair.expiryLabel(at: now, includeTime: false, calendar: calendar) == "Expires tomorrow")
        #expect(future.expiryLabel(at: now, includeTime: false, calendar: calendar) == "Expires \(day)")
    }

    @Test @MainActor
    func tailFitsInsideBubbleEvenAtCorners() {
        let rect = CGRect(x: 12, y: 30, width: 300, height: 186)
        for edge in [Edge.top, .bottom, .leading, .trailing] {
            for position: CGFloat in [-2, 0, 0.5, 1, 3] {
                let path = PeekBubble(tail: PeekTail(edge: edge, position: position)).path(in: rect)
                #expect(path.boundingRect == rect)
                let middle: CGPoint = switch edge {
                case .top: CGPoint(x: rect.midX, y: rect.minY + 1)
                case .bottom: CGPoint(x: rect.midX, y: rect.maxY - 1)
                case .leading: CGPoint(x: rect.minX + 1, y: rect.midY)
                case .trailing: CGPoint(x: rect.maxX - 1, y: rect.midY)
                }
                #expect(path.contains(middle) == (position == 0.5))
            }
        }
    }
}
