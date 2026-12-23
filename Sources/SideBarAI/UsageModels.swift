import Foundation

enum UsageUnit: String, Sendable {
    case percent
    case tokens
    case requests
    case currency
    case other

    var displayName: String {
        switch self {
        case .percent:
            "percent"
        case .tokens:
            "tokens"
        case .requests:
            "requests"
        case .currency:
            "cost"
        case .other:
            "usage"
        }
    }
}

struct UsageWindow: Equatable, Identifiable, Sendable {
    let id: String
    let label: String
    let used: Double
    let limit: Double?
    let unit: UsageUnit
    let resetDate: Date?
    let periodSeconds: Double?

    init(
        id: String,
        label: String,
        used: Double,
        limit: Double?,
        unit: UsageUnit,
        resetDate: Date?,
        periodSeconds: Double? = nil
    ) {
        let normalizedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedID = normalizedID.isEmpty ? "usage" : normalizedID
        let normalizedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = resolvedID
        self.label = normalizedLabel.isEmpty ? resolvedID : normalizedLabel
        self.used = used
        self.limit = limit.flatMap { value in
            value.isFinite && value > 0 ? value : nil
        }
        self.unit = unit
        self.resetDate = resetDate.flatMap { value in
            value.timeIntervalSince1970.isFinite ? value : nil
        }
        self.periodSeconds = periodSeconds.flatMap { value in
            value.isFinite && value > 0 ? value : nil
        }
    }

    /// 0...100, nil without a usable limit.
    var percentUsed: Double? {
        guard let limit, used.isFinite, used >= 0 else { return nil }
        let percentage = (used / limit) * 100
        guard percentage.isFinite else { return nil }
        return min(percentage, 100)
    }

    /// "5-hour", "Daily", "Weekly", "Monthly" for the usual periods, else "3-day" or "2-hour"; nil when unknown.
    static func periodLabel(seconds: Double?) -> String? {
        guard let seconds, seconds.isFinite, seconds > 0 else { return nil }
        let hour = 3_600.0
        let day = 24 * hour
        if seconds >= 28 * day * 0.99, seconds <= 31 * day * 1.01 { return "Monthly" }

        func count(of unit: Double) -> Int? {
            let count = (seconds / unit).rounded()
            guard count >= 1, abs(seconds - count * unit) <= seconds * 0.01 else { return nil }
            return Int(exactly: count)
        }
        if let days = count(of: day) {
            switch days {
            case 1: return "Daily"
            case 7: return "Weekly"
            default: return "\(days)-day"
            }
        }
        return count(of: hour).map { "\($0)-hour" }
    }
}

enum UsageNumberFormatter {
    static func roundedIntegerString(_ value: Double) -> String? {
        guard value.isFinite else { return nil }
        let rounded = value.rounded()
        if let integer = Int(exactly: rounded) {
            return String(integer)
        }
        return String(format: "%.0f", value)
    }

    static func truncatedInteger(_ value: Double) -> Int? {
        guard value.isFinite else { return nil }
        return Int(exactly: value.rounded(.towardZero))
    }

    static func compactTokenString(_ value: Double) -> String? {
        guard value.isFinite, value >= 0 else { return nil }

        let divisor: Double
        let suffix: String
        // Pick the suffix from the value as displayed, so 999,960 reads "1.0M", not "1000.0K".
        switch value {
        case 999_950_000...:
            divisor = 1_000_000_000
            suffix = "B"
        case 999_950...:
            divisor = 1_000_000
            suffix = "M"
        case 999.5...:
            divisor = 1_000
            suffix = "K"
        default:
            return roundedIntegerString(value)
        }

        let scaled = value / divisor
        guard scaled.isFinite else { return nil }
        return String(format: "%.1f%@", scaled, suffix)
    }

    static func currencyString(_ value: Double) -> String? {
        guard value.isFinite, value >= 0 else { return nil }
        if value > 0, value < 0.01 {
            return String(format: "$%.4f", value)
        }
        // Cents only add noise from $100. Values that would print as $100.00 already count as that.
        guard value >= 99.995 else { return String(format: "$%.2f", value) }
        let format = FloatingPointFormatStyle<Double>(locale: Locale(identifier: "en_US"))
            .precision(.fractionLength(0))
        return "$" + value.formatted(format)
    }
}

/// Limit resets the account has banked and can spend now.
struct SavedResets: Equatable, Sendable {
    let count: Int
    /// The soonest expiry among them.
    let expiresAt: Date?
}

struct UsageSnapshot: Equatable, Sendable {
    let windows: [UsageWindow]
    let updatedAt: Date
    let accountLabel: String?
    let planLabel: String?
    let sourceLabel: String
    let savedResets: SavedResets?

    init(
        windows: [UsageWindow],
        updatedAt: Date,
        accountLabel: String? = nil,
        planLabel: String? = nil,
        sourceLabel: String,
        savedResets: SavedResets? = nil
    ) {
        self.windows = Self.uniquelyIdentified(windows)
        self.updatedAt = updatedAt
        self.accountLabel = accountLabel
        self.planLabel = planLabel
        self.sourceLabel = sourceLabel
        self.savedResets = savedResets.flatMap { $0.count > 0 ? $0 : nil }
    }

    /// Prefer windows still running, falling back to all of them once every window has reset.
    func tightestWindow(at now: Date = Date()) -> UsageWindow? {
        var tightest: (window: UsageWindow, rank: (Int, Double, Double))?
        for window in windows {
            guard let percent = window.percentUsed else { continue }
            let active = window.resetDate.map { $0 > now } ?? true
            let rank = (active ? 1 : 0, percent, window.periodSeconds ?? 0)
            if let current = tightest, current.rank >= rank { continue }
            tightest = (window, rank)
        }
        return tightest?.window
    }

    private static func uniquelyIdentified(_ windows: [UsageWindow]) -> [UsageWindow] {
        var usedIDs = Set<String>()
        return windows.map { window in
            guard !usedIDs.insert(window.id).inserted else { return window }
            var suffix = 2
            while !usedIDs.insert("\(window.id)-\(suffix)").inserted { suffix += 1 }
            return UsageWindow(
                id: "\(window.id)-\(suffix)",
                label: window.label,
                used: window.used,
                limit: window.limit,
                unit: window.unit,
                resetDate: window.resetDate,
                periodSeconds: window.periodSeconds
            )
        }
    }
}

struct UsageProblem: Equatable, Sendable {
    enum Kind: Sendable {
        /// The CLI is missing: offered in Settings, never on the dashboard.
        case notInstalled
        /// Needs a login; `command` starts it.
        case signIn
        /// Needs Keychain approval in Settings.
        case keychain
        /// Network, timeout, rate limit or server error: the last reading stays.
        case temporary
        case other
    }

    let kind: Kind
    /// One or two plain sentences.
    let message: String
    /// Shell command that fixes it, ready to copy.
    var command: String? = nil
}

enum ProviderState: Equatable, Sendable {
    case loading
    case usage(UsageSnapshot)
    case unavailable(UsageProblem)

    var isLoading: Bool {
        if case .loading = self { return true }
        return false
    }

    var snapshot: UsageSnapshot? {
        if case let .usage(snapshot) = self { return snapshot }
        return nil
    }

    var problem: UsageProblem? {
        if case let .unavailable(problem) = self { return problem }
        return nil
    }
}

struct ProviderRecord: Equatable, Identifiable, Sendable {
    let recordID: String
    let provider: Provider
    let accountLabel: String?
    let planLabel: String?
    let localOwners: Set<String>
    var state: ProviderState
    /// Set while `state` still shows the last good reading because the newest check failed.
    var staleReason: UsageProblem?

    var id: String { recordID }

    init(
        recordID: String,
        provider: Provider,
        accountLabel: String? = nil,
        planLabel: String? = nil,
        localOwners: Set<String> = [],
        state: ProviderState,
        staleReason: UsageProblem? = nil
    ) {
        self.recordID = recordID
        self.provider = provider
        self.accountLabel = accountLabel
        self.planLabel = planLabel
        self.localOwners = localOwners
        self.state = state
        self.staleReason = staleReason
    }

    var displayAccountLabel: String? {
        Self.nonEmpty(state.snapshot?.accountLabel) ?? Self.nonEmpty(accountLabel)
    }

    var displayPlanLabel: String? {
        AccountPlanLabel.displayName(for: state.snapshot?.planLabel)
            ?? AccountPlanLabel.displayName(for: planLabel)
    }

    /// Built-in providers first, then the others by name. Uses nothing from `state`, so cards do not jump.
    static func presentationOrder(_ records: [ProviderRecord]) -> [ProviderRecord] {
        records.sorted { lhs, rhs in
            if lhs.provider != rhs.provider {
                let lhsRank = Provider.builtIn.firstIndex(of: lhs.provider) ?? Provider.builtIn.count
                let rhsRank = Provider.builtIn.firstIndex(of: rhs.provider) ?? Provider.builtIn.count
                if lhsRank != rhsRank { return lhsRank < rhsRank }
                return precedes(
                    (lhs.provider.displayName, lhs.provider.rawValue),
                    (rhs.provider.displayName, rhs.provider.rawValue)
                )
            }
            return precedes((lhs.accountLabel ?? "", lhs.recordID), (rhs.accountLabel ?? "", rhs.recordID))
        }
    }

    static func consolidatedCodexPresentation(_ records: [ProviderRecord]) -> [ProviderRecord] {
        let codexRecords = records.filter { $0.provider == .chatgpt }
        guard codexRecords.count > 1 else { return presentationOrder(records) }
        let otherRecords = records.filter { $0.provider != .chatgpt }
        return presentationOrder(otherRecords + [CodexUsageAggregation.record(from: codexRecords)])
    }

    private static func precedes(_ lhs: (name: String, id: String), _ rhs: (name: String, id: String)) -> Bool {
        let order = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
        return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

private enum CodexUsageAggregation {
    private struct WindowKey: Hashable {
        let id: String
        let unit: UsageUnit
        let periodSeconds: Double?
        let fallbackLabel: String?
    }

    /// Expects at least two records.
    static func record(from records: [ProviderRecord]) -> ProviderRecord {
        let accountLabel = "All accounts · \(records.count)"
        let planLabel = commonPlanLabel(records)
        let snapshots = records.compactMap(\.state.snapshot)
        let windows = aggregateWindows(from: snapshots, totalAccounts: records.count)

        let state: ProviderState
        if !windows.isEmpty {
            state = .usage(UsageSnapshot(
                windows: windows,
                updatedAt: snapshots.map(\.updatedAt).max() ?? Date(),
                accountLabel: accountLabel,
                planLabel: planLabel,
                sourceLabel: "OMP",
                savedResets: summedResets(snapshots.compactMap(\.savedResets))
            ))
        } else if records.contains(where: \.state.isLoading) {
            state = .loading
        } else {
            state = .unavailable(records.lazy.compactMap(\.state.problem).first ?? UsageProblem(
                kind: .other,
                message: "None of these accounts reported a usable limit."
            ))
        }

        return ProviderRecord(
            recordID: "chatgpt:consolidated",
            provider: .chatgpt,
            accountLabel: accountLabel,
            planLabel: planLabel,
            localOwners: records.reduce(into: []) { $0.formUnion($1.localOwners) },
            state: state,
            staleReason: records.lazy.compactMap(\.staleReason).first
        )
    }

    private static func aggregateWindows(
        from snapshots: [UsageSnapshot],
        totalAccounts: Int
    ) -> [UsageWindow] {
        var grouped: [WindowKey: [UsageWindow]] = [:]
        var order: [WindowKey] = []

        for window in snapshots.flatMap(\.windows) {
            guard window.limit != nil, window.used.isFinite, window.used >= 0 else { continue }
            let key = WindowKey(
                id: window.id,
                unit: window.unit,
                periodSeconds: window.periodSeconds,
                fallbackLabel: window.periodSeconds == nil ? window.label.lowercased() : nil
            )
            if grouped[key] == nil {
                order.append(key)
            }
            grouped[key, default: []].append(window)
        }

        return order.compactMap { key -> UsageWindow? in
            guard let windows = grouped[key], let first = windows.first else { return nil }
            let totalUsed = windows.reduce(0) { $0 + $1.used }
            let totalLimit = windows.compactMap(\.limit).reduce(0, +)
            guard totalUsed.isFinite, totalLimit.isFinite else { return nil }

            return UsageWindow(
                id: key.id,
                label: windows.count == totalAccounts
                    ? first.label
                    : "\(first.label) · \(windows.count)/\(totalAccounts) accounts",
                used: totalUsed,
                limit: totalLimit,
                unit: key.unit,
                resetDate: commonResetDate(windows),
                periodSeconds: key.periodSeconds
            )
        }
    }

    private static func commonResetDate(_ windows: [UsageWindow]) -> Date? {
        let dates = windows.compactMap(\.resetDate)
        guard dates.count == windows.count,
              let first = dates.first,
              dates.dropFirst().allSatisfy({ abs($0.timeIntervalSince(first)) < 1 }) else {
            return nil
        }
        return first
    }

    private static func commonPlanLabel(_ records: [ProviderRecord]) -> String? {
        let labels = records.compactMap(\.displayPlanLabel)
        guard labels.count == records.count, let first = records.first else { return nil }
        return Set(labels).count == 1 ? first.state.snapshot?.planLabel ?? first.planLabel : "multiple_plans"
    }

    private static func summedResets(_ resets: [SavedResets]) -> SavedResets? {
        var total = 0
        for reset in resets {
            let (next, overflow) = total.addingReportingOverflow(reset.count)
            guard !overflow else { return nil }
            total = next
        }
        return SavedResets(count: total, expiresAt: resets.compactMap(\.expiresAt).min())
    }
}

enum AccountPlanLabel {
    static func displayName(for rawValue: String?) -> String? {
        guard let rawValue else { return nil }
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let normalized = trimmed
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        switch normalized {
        case "free", "chatgpt_free", "chatgptfree":
            return "Free"
        case "go", "chatgpt_go", "chatgptgo":
            return "Go"
        case "plus", "chatgpt_plus", "chatgptplus":
            return "Plus"
        case "pro", "chatgpt_pro", "chatgptpro":
            return "Pro"
        case "prolite", "pro_lite", "chatgpt_prolite":
            return "Pro Lite"
        case "team", "chatgpt_team":
            return "Team"
        case "business", "chatgpt_business":
            return "Business"
        case "enterprise", "chatgpt_enterprise":
            return "Enterprise"
        case "edu", "education", "chatgpt_edu":
            return "Edu"
        default:
            return trimmed
                .replacingOccurrences(of: "_", with: " ")
                .replacingOccurrences(of: "-", with: " ")
                .split(separator: " ")
                .map { $0.prefix(1).uppercased() + $0.dropFirst().lowercased() }
                .joined(separator: " ")
        }
    }
}

protocol UsageProviderAdapter: Sendable {
    var provider: Provider { get }
    var recordID: String { get }
    var accountLabel: String? { get }
    var planLabel: String? { get }
    /// `LocalUsageRow.owner` values that belong to this account.
    var localOwners: Set<String> { get }
    /// Returns `.loading` when cancelled.
    func fetch() async -> ProviderState
}

extension UsageProviderAdapter {
    var recordID: String { provider.rawValue }
    var accountLabel: String? { nil }
    var planLabel: String? { nil }
    var localOwners: Set<String> { [] }
}
