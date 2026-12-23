import Foundation

/// Readings of each quota window in the cycle that is running now, kept so a card can draw how it filled up.
struct WindowHistory {
    struct Sample: Codable, Equatable, Sendable {
        let date: Date
        let percent: Double
    }

    private struct Series: Codable, Equatable {
        var resetDate: Date
        var samples: [Sample]

        /// A later reset or a clear drop starts a new cycle; small shifts of the reported reset date are jitter.
        func continues(percent: Double, resetDate: Date, period: Double) -> Bool {
            guard resetDate.timeIntervalSince(self.resetDate) <= period / 10 else { return false }
            guard let last = samples.last else { return true }
            return last.percent - percent < 5
        }
    }

    private static let defaultsKey = "SideBarAI.windowHistory"
    private static let retention: TimeInterval = 8 * 24 * 60 * 60
    private static let samplesPerPeriod = 150.0

    private let defaults: UserDefaults
    private var series: [String: Series]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        // Written by 1.0, which kept one peak per card.
        defaults.removeObject(forKey: "SideBarAI.usageHistory")
        series = defaults.data(forKey: Self.defaultsKey)
            .flatMap { try? JSONDecoder().decode([String: Series].self, from: $0) } ?? [:]
    }

    /// Readings since this window last reset, oldest first.
    func samples(recordID: String, window: UsageWindow) -> [Sample] {
        guard let percent = window.percentUsed,
              let resetDate = window.resetDate,
              let period = window.periodSeconds,
              let stored = series[Self.key(recordID, window)],
              stored.resetDate.timeIntervalSince(resetDate) <= period / 10,
              stored.continues(percent: percent, resetDate: resetDate, period: period) else { return [] }
        return stored.samples
    }

    mutating func record(_ records: [ProviderRecord], now: Date = Date()) {
        let previous = series
        let cutoff = now.addingTimeInterval(-Self.retention)
        // Dropping future-dated samples keeps each series ordered after a clock change.
        series = series.compactMapValues { stored in
            var stored = stored
            stored.samples.removeAll { $0.date > now }
            guard let last = stored.samples.last, stored.resetDate > now || last.date >= cutoff else { return nil }
            return stored
        }

        for record in records where record.staleReason == nil {
            guard let snapshot = record.state.snapshot else { continue }
            let readAt = min(snapshot.updatedAt, now)
            for window in snapshot.windows {
                guard let percent = window.percentUsed,
                      let resetDate = window.resetDate,
                      let period = window.periodSeconds else { continue }
                let key = Self.key(record.recordID, window)
                var samples: [Sample] = []
                if let stored = series[key] {
                    // OMP can return a reading older than the last one, or the same one again.
                    if let last = stored.samples.last, last.date > readAt { continue }
                    if stored.continues(percent: percent, resetDate: resetDate, period: period) {
                        samples = stored.samples.filter { $0.date < readAt }
                    }
                }
                // The newest sample is provisional until it is far enough past the one before it,
                // so frequent checks cannot grow the stored series.
                if samples.count >= 2,
                   samples[samples.count - 1].date.timeIntervalSince(samples[samples.count - 2].date)
                    < period / Self.samplesPerPeriod {
                    samples.removeLast()
                }
                samples.append(Sample(date: readAt, percent: percent))
                series[key] = Series(resetDate: resetDate, samples: samples)
            }
        }

        guard series != previous, let data = try? JSONEncoder().encode(series) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }

    private static func key(_ recordID: String, _ window: UsageWindow) -> String {
        "\(recordID)\u{1F}\(window.id)"
    }
}
