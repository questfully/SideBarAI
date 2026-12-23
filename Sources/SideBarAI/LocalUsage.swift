import Foundation

/// A tool whose local session logs are counted.
enum LocalUsageSource: String, CaseIterable, Codable, Sendable {
    case omp
    case claudeCode
    case codex

    var displayName: String {
        switch self {
        case .omp: "OMP"
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        }
    }
}

struct LocalUsageTotals: Equatable, Sendable {
    var requests = 0
    /// As recorded, cached input included.
    var tokens = 0.0
    /// USD at published API rates, priced requests only.
    var cost = 0.0
    var unpricedRequests = 0

    static func += (lhs: inout LocalUsageTotals, rhs: LocalUsageTotals) {
        lhs.requests += rhs.requests
        lhs.tokens += rhs.tokens
        lhs.cost += rhs.cost
        lhs.unpricedRequests += rhs.unpricedRequests
    }

    /// "≥" when some requests have no price; nil when none has one.
    var costLabel: String? {
        guard requests > unpricedRequests, let amount = UsageNumberFormatter.currencyString(cost) else { return nil }
        return "\(unpricedRequests > 0 ? "≥" : "≈") \(amount)"
    }

    var tokenLabel: String {
        "\(UsageNumberFormatter.compactTokenString(tokens) ?? "0") tokens"
    }
}

struct LocalUsageRow: Equatable, Sendable {
    /// Start of a calendar day.
    let day: Date
    let source: LocalUsageSource
    let provider: Provider
    /// nil: the log does not say which account.
    let owner: String?
    let model: String
    /// Last folder name of the working directory.
    let project: String
    let totals: LocalUsageTotals
}

struct LocalUsageReport: Equatable, Sendable {
    /// Calendar days, today included.
    static let lookbackDays = 30

    /// Every day of the lookback, oldest first, today last.
    let days: [Date]
    let rows: [LocalUsageRow]

    func owned(by owners: Set<String>) -> LocalUsageReport {
        LocalUsageReport(days: days, rows: rows.filter { row in row.owner.map(owners.contains) ?? false })
    }

    /// `lastDays: 1` is today.
    func totals(lastDays: Int = LocalUsageReport.lookbackDays) -> LocalUsageTotals {
        rows(lastDays: lastDays).reduce(into: LocalUsageTotals()) { $0 += $1.totals }
    }

    func totals<Key: Hashable>(
        lastDays: Int = LocalUsageReport.lookbackDays,
        by key: (LocalUsageRow) -> Key
    ) -> [Key: LocalUsageTotals] {
        rows(lastDays: lastDays).reduce(into: [:]) { $0[key($1), default: LocalUsageTotals()] += $1.totals }
    }

    private func rows(lastDays: Int) -> [LocalUsageRow] {
        guard let start = days.suffix(max(lastDays, 0)).first else { return [] }
        return rows.filter { $0.day >= start }
    }
}
