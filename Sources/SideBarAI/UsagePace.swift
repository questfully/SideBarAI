import Foundation

/// Whether a quota lasts until it resets, if use continues at the average rate since the window began.
struct UsagePace: Equatable, Sendable {
    /// Share of the window already over, 0...1.
    let elapsed: Double
    /// Percent used at reset; nil while it is too early to tell.
    let projected: Double?
    /// The moment the quota would be used up, if more than 1% of the period early.
    let runsOutAt: Date?

    /// nil without a period, a reset still ahead and a percentage.
    init?(_ window: UsageWindow, readAt: Date) {
        guard let percent = window.percentUsed,
              let period = window.periodSeconds,
              let resetDate = window.resetDate else { return nil }
        let remaining = resetDate.timeIntervalSince(readAt)
        guard remaining > 0 else { return nil }

        elapsed = min(max(1 - remaining / period, 0), 1)
        guard elapsed >= 0.05, percent >= 1 else {
            projected = nil
            runsOutAt = nil
            return
        }
        projected = percent / elapsed
        let fractionAtLimit = elapsed * 100 / percent
        runsOutAt = fractionAtLimit < 0.99 && percent < 100
            ? resetDate.addingTimeInterval((fractionAtLimit - 1) * period)
            : nil
    }
}

extension UsageWindow {
    /// "Limit reached", "Runs out in 2h 10m" (within a day), "Runs out Sat 2 PM", "About 64% by reset"; nil when it is too early to tell.
    func forecastLabel(readAt: Date, now: Date = Date()) -> String? {
        if let resetDate, resetDate <= now { return nil }
        if percentUsed == 100 { return "Limit reached" }
        guard let pace = UsagePace(self, readAt: readAt), let projected = pace.projected else { return nil }
        guard let runsOutAt = pace.runsOutAt else { return "About \(Int(min(projected, 100).rounded()))% by reset" }
        let seconds = runsOutAt.timeIntervalSince(now)
        if seconds <= 0 { return "Probably used up" }
        return seconds < 24 * 60 * 60
            ? "Runs out in \(UsageDuration.label(seconds: seconds))"
            : "Runs out \(UsageDuration.moment(runsOutAt, now: now, exact: false))"
    }

    /// The sentence behind the label, for tooltips: "At the average pace since this window began, it runs out 14h before it resets."
    func forecastDetail(readAt: Date, now: Date = Date()) -> String? {
        if let resetDate, resetDate <= now { return nil }
        if percentUsed == 100 {
            guard let resetDate else { return "This limit is used up." }
            return "This limit is used up. It resets in \(UsageDuration.label(seconds: resetDate.timeIntervalSince(now)))."
        }
        guard let pace = UsagePace(self, readAt: readAt), let projected = pace.projected else { return nil }
        let opening = "At the average pace since this window began,"
        guard let runsOutAt = pace.runsOutAt, let resetDate else {
            return "\(opening) about \(Int(min(projected, 100).rounded()))% will be used when it resets."
        }
        if runsOutAt <= now {
            return "\(opening) this limit is probably used up. It resets in \(UsageDuration.label(seconds: resetDate.timeIntervalSince(now)))."
        }
        let early = UsageDuration.label(seconds: resetDate.timeIntervalSince(runsOutAt))
        return "\(opening) it runs out \(early) before it resets."
    }
}

enum UsageDuration {
    /// "3d 4h", "2h 10m", "12m".
    static func label(seconds: TimeInterval) -> String {
        guard let minutes = UsageNumberFormatter.truncatedInteger(seconds.rounded() / 60) else { return "a long time" }
        let hours = minutes / 60
        if hours >= 24 { return joined(hours / 24, "d", hours % 24, "h") }
        if hours > 0 { return joined(hours, "h", minutes % 60, "m") }
        return minutes > 0 ? "\(minutes)m" : "under 1m"
    }

    /// "Sat 2 PM", with minutes when `exact`. From a week ahead the weekday is ambiguous, so the date takes its place.
    static func moment(_ date: Date, now: Date, exact: Bool) -> String {
        let isFar = date.timeIntervalSince(now) >= 7 * 24 * 60 * 60
        // To the nearest minute: a reset reported as 3:59:59 is one at 4:00.
        let date = Date(timeIntervalSince1970: (date.timeIntervalSince1970 / 60).rounded() * 60)
        let day: Date.FormatStyle = isFar ? .dateTime.month(.abbreviated).day() : .dateTime.weekday(.abbreviated)
        if exact { return date.formatted(day.hour().minute()) }
        return date.formatted(isFar ? day : day.hour())
    }

    private static func joined(_ major: Int, _ majorUnit: String, _ minor: Int, _ minorUnit: String) -> String {
        minor == 0 ? "\(major)\(majorUnit)" : "\(major)\(majorUnit) \(minor)\(minorUnit)"
    }
}
