import Foundation

enum InsightsRange: Int, CaseIterable, Identifiable, Sendable {
    case week = 7
    case twoWeeks = 14
    case month = 30

    var id: Int { rawValue }
    var displayName: String { "\(rawValue) days" }
}

enum InsightsMeasure: String, CaseIterable, Identifiable, Sendable {
    case cost
    case tokens
    case requests

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .cost: "Cost"
        case .tokens: "Tokens"
        case .requests: "Requests"
        }
    }

    func value(of totals: LocalUsageTotals) -> Double {
        switch self {
        case .cost: totals.cost
        case .tokens: totals.tokens
        case .requests: Double(totals.requests)
        }
    }

    /// "≥ $918.20", "10.6B" or "91,204"; "No price" when no request has one.
    func figure(_ totals: LocalUsageTotals) -> String {
        switch self {
        case .cost:
            guard totals.requests == 0 || totals.requests > totals.unpricedRequests else { return "No price" }
            let amount = UsageNumberFormatter.currencyString(totals.cost) ?? "$0.00"
            return totals.unpricedRequests > 0 ? "≥ \(amount)" : amount
        case .tokens:
            return UsageNumberFormatter.compactTokenString(totals.tokens) ?? "0"
        case .requests:
            return Self.grouped(Double(totals.requests))
        }
    }

    /// The figure with its unit, for running text.
    func phrase(_ totals: LocalUsageTotals) -> String {
        switch self {
        case .cost: figure(totals)
        case .tokens: "\(figure(totals)) tokens"
        case .requests: "\(figure(totals)) \(totals.requests == 1 ? "request" : "requests")"
        }
    }

    /// "$100", "$2.5K", "2B".
    func axisLabel(_ value: Double) -> String {
        if self == .cost, value < 100, value != value.rounded() {
            return UsageNumberFormatter.currencyString(value) ?? ""
        }
        let number = UsageNumberFormatter.compactTokenString(value) ?? ""
        return (self == .cost ? "$" : "") + number.replacingOccurrences(of: ".0", with: "")
    }

    /// Top of the chart when there is little or nothing to show, so its axis labels stay distinct.
    var smallestAxis: Double { self == .cost ? 0.04 : 4 }

    static func grouped(_ value: Double) -> String {
        value.formatted(
            FloatingPointFormatStyle<Double>(locale: Locale(identifier: "en_US"))
                .precision(.fractionLength(value < 10 ? 0...1 : 0...0))
        )
    }
}

enum InsightsGrouping: String, CaseIterable, Identifiable, Sendable {
    case model
    case project
    case account
    case tool

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .model: "Model"
        case .project: "Project"
        case .account: "Account"
        case .tool: "Tool"
        }
    }
}

/// The account behind an owner tag.
struct InsightsAccount: Equatable, Sendable {
    let recordID: String
    let name: String
    let planLabel: String?

    static func byOwner(_ records: [ProviderRecord]) -> [String: InsightsAccount] {
        var accounts: [String: InsightsAccount] = [:]
        for record in records {
            let account = InsightsAccount(
                recordID: record.recordID,
                name: [record.provider.displayName, record.displayAccountLabel].compactMap { $0 }.joined(separator: ", "),
                planLabel: record.displayPlanLabel
            )
            for owner in record.localOwners where accounts[owner] == nil { accounts[owner] = account }
        }
        return accounts
    }
}

enum InsightsColor: Equatable, Sendable {
    case provider(Provider, shade: Int)
    case category(Int)
    case other
}

/// Local usage cut to a range and split into groups: everything the Insights window shows.
struct InsightsBreakdown: Equatable, Sendable {
    struct Inputs: Equatable, Sendable {
        var report: LocalUsageReport
        var range = InsightsRange.month
        var measure = InsightsMeasure.cost
        var grouping = InsightsGrouping.model
        /// By owner tag; only grouping by account reads it.
        var accounts: [String: InsightsAccount] = [:]
    }

    struct Group: Equatable, Identifiable, Sendable {
        let id: String
        let name: String
        let color: InsightsColor
        let totals: LocalUsageTotals
        /// Part of the whole range, 0...1, in the chosen measure.
        let share: Double
        /// One per day, in the chosen measure.
        let values: [Double]
    }

    struct Series: Equatable, Identifiable, Sendable {
        let id: String
        let color: InsightsColor
        let values: [Double]
    }

    struct Summary: Equatable, Sendable {
        let figure: String
        let caption: String
        let detail: String
    }

    static let chartedGroups = 7
    static let otherID = "other"

    let measure: InsightsMeasure
    let days: [Date]
    let dayTotals: [LocalUsageTotals]
    let totals: LocalUsageTotals
    /// Largest first in the chosen measure.
    let groups: [Group]
    /// The largest groups, then "Other" when there are more.
    let series: [Series]

    init(_ inputs: Inputs) {
        let measure = inputs.measure
        let days = Array(inputs.report.days.suffix(inputs.range.rawValue))
        let positions = Dictionary(uniqueKeysWithValues: zip(days, days.indices))
        var dayTotals = [LocalUsageTotals](repeating: LocalUsageTotals(), count: days.count)
        var totals = LocalUsageTotals()
        var drafts: [String: Draft] = [:]

        for row in inputs.report.rows {
            let label = Label(row, grouping: inputs.grouping, accounts: inputs.accounts)
            let day = positions[row.day]
            drafts[label.id, default: Draft(label: label, dayCount: days.count)]
                .add(row.totals, value: measure.value(of: row.totals), day: day)
            if let day {
                dayTotals[day] += row.totals
                totals += row.totals
            }
        }

        // Colours and names come from the full lookback and one fixed measure, so they survive other choices.
        var colors: [String: InsightsColor] = [:]
        var shades: [Provider: Int] = [:]
        var nameCounts: [String: Int] = [:]
        let lifetimeOrder = drafts.values.sorted {
            Self.precedes(($0.lifetime, $0.label.id), ($1.lifetime, $1.label.id), by: .cost)
        }
        for (rank, draft) in lifetimeOrder.enumerated() {
            nameCounts[draft.label.name, default: 0] += 1
            if let provider = draft.label.colorProvider {
                colors[draft.label.id] = .provider(provider, shade: shades[provider, default: 0])
                shades[provider, default: 0] += 1
            } else {
                colors[draft.label.id] = .category(rank)
            }
        }

        let whole = measure.value(of: totals)
        let groups = drafts.values
            .filter(\.isInRange)
            .sorted { Self.precedes(($0.totals, $0.label.id), ($1.totals, $1.label.id), by: measure) }
            .enumerated()
            .map { rank, draft in
                let label = draft.label
                let isAmbiguous = nameCounts[label.name, default: 0] > 1
                return Group(
                    id: label.id,
                    name: isAmbiguous ? label.detail.map { "\(label.name) (\($0))" } ?? label.name : label.name,
                    color: rank < Self.chartedGroups ? colors[label.id] ?? .other : .other,
                    totals: draft.totals,
                    share: whole > 0 ? measure.value(of: draft.totals) / whole : 0,
                    values: draft.values
                )
            }

        var series = groups.prefix(Self.chartedGroups).map { Series(id: $0.id, color: $0.color, values: $0.values) }
        let rest = groups.dropFirst(Self.chartedGroups)
        if !rest.isEmpty {
            series.append(Series(id: Self.otherID, color: .other, values: Self.sum(rest, dayCount: days.count)))
        }

        self.measure = measure
        self.days = days
        self.dayTotals = dayTotals
        self.totals = totals
        self.groups = groups
        self.series = series
    }

    /// Per calendar day of the range, days without usage included.
    var averagePerDay: Double {
        days.isEmpty ? 0 : measure.value(of: totals) / Double(days.count)
    }

    /// The series to draw. A selected group that is part of "Other" gets its own, so it can be told apart.
    func series(selecting id: String?) -> [Series] {
        let rest = groups.dropFirst(Self.chartedGroups)
        guard let selected = rest.first(where: { $0.id == id }) else { return series }
        return series.dropLast() + [
            Series(id: selected.id, color: .other, values: selected.values),
            Series(
                id: Self.otherID, color: .other,
                values: Self.sum(rest.filter { $0.id != id }, dayCount: days.count)
            )
        ]
    }

    /// The whole range, or one day of it.
    func summary(day: Int? = nil) -> Summary {
        let shown = day.map { dayTotals[$0] } ?? totals
        var details = InsightsMeasure.allCases
            .filter { $0 != measure && !($0 == .cost && Self.hasNoPrice(shown)) }
            .map { $0.phrase(shown) }
        if day == nil, shown.requests > 0, !(measure == .cost && Self.hasNoPrice(shown)) {
            details.append(averagePhrase)
        }
        return Summary(
            figure: measure.figure(shown),
            caption: day.map { "\(measure.displayName) on \(Self.dayLabel(days[$0]))" }
                ?? "\(measure.displayName) in \(days.count) days",
            detail: details.joined(separator: ", ")
        )
    }

    /// nil when every request has a price.
    var unpricedNote: String? {
        switch totals.unpricedRequests {
        case 0: nil
        case 1: "1 request has no published price and is left out."
        default: "\(InsightsMeasure.grouped(Double(totals.unpricedRequests))) requests have no published price and are left out."
        }
    }

    static func dayLabel(_ day: Date) -> String {
        day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    }

    private var averagePhrase: String {
        let average = averagePerDay
        switch measure {
        case .cost:
            let amount = UsageNumberFormatter.currencyString(average) ?? "$0.00"
            return "\(totals.unpricedRequests > 0 ? "at least" : "about") \(amount) a day"
        case .tokens:
            return "about \(UsageNumberFormatter.compactTokenString(average) ?? "0") tokens a day"
        case .requests:
            return "about \(InsightsMeasure.grouped(average)) requests a day"
        }
    }

    private static func hasNoPrice(_ totals: LocalUsageTotals) -> Bool {
        totals.requests > 0 && totals.requests <= totals.unpricedRequests
    }

    private static func sum(_ groups: some Sequence<Group>, dayCount: Int) -> [Double] {
        groups.reduce(into: [Double](repeating: 0, count: dayCount)) { sums, group in
            for day in sums.indices { sums[day] += group.values[day] }
        }
    }

    /// Larger first; the other measures and then the ID break ties, so the order never flickers.
    private static func precedes(
        _ lhs: (totals: LocalUsageTotals, id: String),
        _ rhs: (totals: LocalUsageTotals, id: String),
        by measure: InsightsMeasure
    ) -> Bool {
        let left = (measure.value(of: lhs.totals), lhs.totals.cost, lhs.totals.tokens, lhs.totals.requests)
        let right = (measure.value(of: rhs.totals), rhs.totals.cost, rhs.totals.tokens, rhs.totals.requests)
        return left == right ? lhs.id < rhs.id : left > right
    }

    private struct Label {
        let id: String
        let name: String
        /// Tells groups with the same name apart.
        var detail: String?
        /// Set when the group belongs to one provider and takes a shade of its colour.
        var colorProvider: Provider?

        init(_ row: LocalUsageRow, grouping: InsightsGrouping, accounts: [String: InsightsAccount]) {
            let provider = row.provider
            let key: String
            switch grouping {
            case .model:
                key = "\(provider.rawValue)/\(row.model)"
                name = row.model
                detail = provider.displayName
                colorProvider = provider
            case .project:
                key = row.project
                name = row.project
            case .account:
                if let owner = row.owner, let account = accounts[owner] {
                    key = "known/\(account.recordID)"
                    name = account.name
                    detail = account.planLabel
                } else if row.owner != nil {
                    key = "other/\(provider.rawValue)"
                    name = "\(provider.displayName), other login"
                } else {
                    key = "none/\(provider.rawValue)"
                    name = "\(provider.displayName), login not recorded"
                }
            case .tool:
                key = row.source.rawValue
                name = row.source.displayName
            }
            // The prefix keeps a selection from carrying over to another grouping.
            id = "\(grouping.rawValue)/\(key)"
        }
    }

    private struct Draft {
        let label: Label
        var lifetime = LocalUsageTotals()
        var totals = LocalUsageTotals()
        var values: [Double]
        var isInRange = false

        init(label: Label, dayCount: Int) {
            self.label = label
            values = [Double](repeating: 0, count: dayCount)
        }

        mutating func add(_ added: LocalUsageTotals, value: Double, day: Int?) {
            lifetime += added
            guard let day else { return }
            totals += added
            values[day] += value
            isInRange = true
        }
    }
}
