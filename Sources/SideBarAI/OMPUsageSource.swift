import CryptoKit
import Foundation

struct OMPAccountIdentity: Equatable, Sendable {
    let provider: String
    let accountID: String?
    let email: String?
    let organizationID: String?
    let projectID: String?

    init(
        provider: String,
        accountID: String? = nil,
        email: String? = nil,
        organizationID: String? = nil,
        projectID: String? = nil
    ) {
        self.provider = provider.trimmingCharacters(in: .whitespacesAndNewlines)
        self.accountID = accountID?.nonBlank
        self.email = email?.nonBlank
        self.organizationID = organizationID?.nonBlank
        self.projectID = projectID?.nonBlank
    }

    var credentialPinHash: String? {
        guard accountID != nil || email != nil else { return nil }

        return sha256Hex([
            provider,
            accountID ?? "",
            email ?? "",
            organizationID ?? "",
            projectID ?? ""
        ].joined(separator: "\u{0}"))
    }
}

/// Identity only: OMP owns credentials, login selection and usage requests.
struct OMPAccount: Equatable, Sendable {
    let provider: Provider
    /// Alert state is stored under this ID, so its format must not change.
    let recordID: String
    let identity: OMPAccountIdentity
    let label: String?
    let planLabel: String?
    let localOwners: Set<String>
    /// OMP can no longer use this login.
    let isDisabled: Bool
}

actor OMPUsageSource {
    private let runner: any UsageCommandRunning
    private let cacheLifetime: TimeInterval
    private var cachedDocument: OMPUsageDocument?
    private var cachedAt: Date?
    private var inFlight: Task<OMPUsageDocument, Error>?

    init(runner: any UsageCommandRunning = ProcessUsageCommandRunner(), cacheLifetime: TimeInterval = 2) {
        self.runner = runner
        self.cacheLifetime = cacheLifetime
    }

    /// Every account OMP reports, with or without quota data.
    func accounts() async throws -> [OMPAccount] {
        try await document().accounts
    }

    /// nil: OMP knows the account but has no quota for it.
    func snapshot(for account: OMPAccount) async throws -> UsageSnapshot? {
        try await document().reports[account.recordID]?.snapshot(for: account)
    }

    /// OMP's login for the same Claude account a Claude Code login uses. Both IDs must match.
    func claudeAccount(accountID: String, organizationID: String?) async throws -> OMPAccount? {
        let matches = try await accounts().filter {
            $0.provider == .claude && $0.identity.accountID == accountID && $0.identity.organizationID == organizationID
        }
        return matches.first { !$0.isDisabled } ?? matches.first
    }

    private func document() async throws -> OMPUsageDocument {
        if let cachedDocument, let cachedAt,
           Date().timeIntervalSince(cachedAt) < cacheLifetime {
            return cachedDocument
        }
        if let inFlight { return try await inFlight.value }
        let runner = runner
        let task = Task<OMPUsageDocument, Error> {
            try OMPUsageDocument(await runner.run(), now: Date())
        }
        inFlight = task
        do {
            let document = try await task.value
            inFlight = nil
            cachedDocument = document
            cachedAt = Date()
            return document
        } catch {
            inFlight = nil
            // A failed command never overwrites the last successful discovery.
            throw error
        }
    }
}

private struct OMPUsageDocument: Sendable {
    private static let disabledLoginLifetime: TimeInterval = 30 * 24 * 60 * 60

    let accounts: [OMPAccount]
    /// The newest report of each account, by record ID.
    let reports: [String: OMPUsageReport]

    init(_ data: Data, now: Date) throws {
        let payload: OMPUsagePayload
        do {
            payload = try JSONDecoder().decode(OMPUsagePayload.self, from: data)
        } catch {
            throw UsageCommandError.invalidOutput
        }

        // The first login of an account wins: newest report, then no report, then disabled.
        var logins: [String: OMPLogin] = [:]
        var reports: [String: OMPUsageReport] = [:]
        func add(_ login: OMPLogin) {
            // An account that signed in again keeps the requests made with its older credential.
            logins[login.recordID, default: login].localOwners.formUnion(login.localOwners)
        }
        for report in payload.reports.sorted(by: { ($0.fetchedAt?.value ?? 0) > ($1.fetchedAt?.value ?? 0) }) {
            let login = try OMPLogin(ompID: report.provider, metadata: report.metadata ?? OMPUsageMetadata())
            add(login)
            if reports[login.recordID] == nil { reports[login.recordID] = report }
        }
        for row in payload.accountsWithoutUsage {
            add(try OMPLogin(ompID: row.provider, metadata: row.metadata))
        }
        for row in payload.disabledCredentials {
            let disabledAt = row.disabledAt ?? now
            // A dead login that cannot be told apart is no reason to lose the working ones.
            guard now.timeIntervalSince(disabledAt) <= Self.disabledLoginLifetime,
                  let login = try? OMPLogin(ompID: row.provider, metadata: row.metadata, isDisabled: true) else { continue }
            add(login)
        }

        var codexOwners: [String: [String]] = [:]
        for login in logins.values where login.provider == .chatgpt {
            if let id = login.identity.accountID { codexOwners[id, default: []].append(login.recordID) }
        }
        for (id, records) in codexOwners where records.count == 1 {
            logins[records[0]]?.localOwners.insert("chatgpt:\(id)")
        }

        self.reports = reports
        accounts = Dictionary(grouping: logins.values) { [$0.provider.rawValue, $0.baseLabel ?? ""] }
            .values
            .flatMap { namesakes in namesakes.map { $0.account(needsWorkspace: namesakes.count > 1) } }
            .sorted { $0.recordID < $1.recordID }
    }
}

private struct OMPLogin {
    let provider: Provider
    let recordID: String
    let identity: OMPAccountIdentity
    let metadata: OMPUsageMetadata
    let isDisabled: Bool
    var localOwners: Set<String>

    init(ompID: String, metadata: OMPUsageMetadata, isDisabled: Bool = false) throws {
        let ompID = ompID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let provider = Provider(ompID: ompID)
        let identity = metadata.identity(ompID: ompID, email: metadata.email?.lowercased())
        // A workspace ID alone cannot distinguish its different members.
        let isIdentified = identity.accountID != nil || identity.email != nil
        // Losing a Codex account, or giving it another ID, would look like a logout.
        if provider == .chatgpt, !isIdentified || metadata.hasMalformedIdentity {
            throw UsageCommandError.invalidOutput
        }

        if isIdentified {
            // Length prefixes keep identity components unambiguous, including unusual strings.
            let components = [identity.provider, identity.accountID ?? "", identity.email ?? "",
                              identity.organizationID ?? "", identity.projectID ?? ""]
            recordID = "\(provider.rawValue):omp-" + sha256Hex(components.map { "\($0.utf8.count):\($0)" }.joined())
        } else if let credentialID = metadata.credentialID {
            recordID = "\(provider.rawValue):omp-\(credentialID)"
        } else {
            recordID = "\(provider.rawValue):omp"
        }

        var owners = Set<String>()
        // OMP hashes the e-mail as it was stored, not lowercased.
        if let pin = metadata.identity(ompID: ompID, email: metadata.email).credentialPinHash {
            owners.insert("pin:\(pin)")
        }
        if let credentialID = metadata.credentialID { owners.insert("cred:\(ompID):\(credentialID)") }

        self.provider = provider
        self.identity = identity
        self.metadata = metadata
        self.isDisabled = isDisabled
        localOwners = owners
    }

    var baseLabel: String? { identity.email ?? identity.accountID }

    func account(needsWorkspace: Bool) -> OMPAccount {
        let workspace = needsWorkspace
            ? [metadata.organizationName?.nonBlank ?? identity.organizationID, identity.projectID]
            : []
        return OMPAccount(
            provider: provider,
            recordID: recordID,
            identity: identity,
            label: baseLabel.map { ([$0] + workspace.compactMap { $0 }).joined(separator: " · ") },
            planLabel: metadata.plan,
            localOwners: localOwners,
            isDisabled: isDisabled
        )
    }
}

private struct OMPUsagePayload: Decodable {
    let reports: [OMPUsageReport]
    let accountsWithoutUsage: [OMPAccountRow]
    let disabledCredentials: [OMPAccountRow]

    private enum CodingKeys: String, CodingKey {
        case reports, accountsWithoutUsage, disabledCredentials
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Losing an invalid account row would look like a logout to the live store.
        // Limits within a valid report remain independently salvageable.
        reports = try container.decode([OMPUsageReport].self, forKey: .reports)
        accountsWithoutUsage = try container.decodeIfPresent([OMPAccountRow].self, forKey: .accountsWithoutUsage) ?? []
        disabledCredentials = (try? container.decode(
            LossyDecodableArray<OMPAccountRow>.self, forKey: .disabledCredentials
        ))?.values ?? []
    }
}

/// An account without a report: signed in but without quota, or disabled.
private struct OMPAccountRow: Decodable {
    let provider: String
    let metadata: OMPUsageMetadata
    let disabledAt: Date?

    private enum CodingKeys: String, CodingKey {
        case provider, id, disabledAtMs
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        provider = try container.decode(String.self, forKey: .provider)
        var metadata = try OMPUsageMetadata(from: decoder)
        // Disabled rows are credentials themselves, so theirs is plain `id`.
        if metadata.credentialID == nil { metadata.credentialID = container.wholeNumber(forKey: .id) }
        self.metadata = metadata
        disabledAt = UsageDateParser.epoch((try? container.decode(FlexibleDouble.self, forKey: .disabledAtMs))?.value)
    }
}

private struct OMPUsageMetadata: Sendable {
    var accountID: String?
    var email: String?
    var organizationID: String?
    var projectID: String?
    var organizationName: String?
    var plan: String?
    var credentialID: Int?
    /// An identity field was there but could not be read.
    var hasMalformedIdentity = false

    func identity(ompID: String, email: String?) -> OMPAccountIdentity {
        OMPAccountIdentity(
            provider: ompID,
            accountID: accountID,
            email: email,
            organizationID: organizationID,
            projectID: projectID
        )
    }
}

extension OMPUsageMetadata: Decodable {
    private enum CodingKeys: String, CodingKey {
        case accountId, email, orgId, projectId, orgName, planType, subscriptionPlan, credentialId
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        var isMalformed = false
        func identityField(_ key: CodingKeys) -> String? {
            do {
                return try container.decodeIfPresent(String.self, forKey: key)
            } catch {
                isMalformed = true
                return nil
            }
        }
        accountID = identityField(.accountId)
        email = identityField(.email)
        organizationID = identityField(.orgId)
        projectID = identityField(.projectId)
        organizationName = try? container.decode(String.self, forKey: .orgName)
        plan = (try? container.decode(String.self, forKey: .planType))?.nonBlank
            ?? (try? container.decode(String.self, forKey: .subscriptionPlan))?.nonBlank
        credentialID = container.wholeNumber(forKey: .credentialId)
        hasMalformedIdentity = isMalformed
    }
}

private struct OMPUsageReport: Decodable, Sendable {
    let provider: String
    let fetchedAt: FlexibleDouble?
    let limits: [OMPUsageLimit]
    let metadata: OMPUsageMetadata?
    let resetCredits: OMPResetCredits?

    private enum CodingKeys: String, CodingKey {
        case provider, fetchedAt, limits, metadata, resetCredits
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        provider = try container.decode(String.self, forKey: .provider)
        fetchedAt = try? container.decode(FlexibleDouble.self, forKey: .fetchedAt)
        limits = (try? container.decode(LossyDecodableArray<OMPUsageLimit>.self, forKey: .limits))?.values ?? []
        metadata = try? container.decode(OMPUsageMetadata.self, forKey: .metadata)
        resetCredits = try? container.decode(OMPResetCredits.self, forKey: .resetCredits)
    }

    func snapshot(for account: OMPAccount) -> UsageSnapshot? {
        let labels = limits.compactMap { $0.usageWindow()?.label }
        let windows = limits.compactMap { limit -> UsageWindow? in
            guard let window = limit.usageWindow() else { return nil }
            // Some providers report one window per model or product; only OMP's own label tells them apart.
            let isShared = labels.filter { $0 == window.label }.count > 1
            return isShared ? limit.usageWindow(label: limit.ownLabel) : window
        }
        guard !windows.isEmpty else { return nil }

        return UsageSnapshot(
            windows: windows,
            updatedAt: UsageDateParser.epoch(fetchedAt?.value) ?? Date(),
            accountLabel: account.label,
            planLabel: account.planLabel,
            sourceLabel: "OMP",
            savedResets: resetCredits?.savedResets
        )
    }
}

private struct OMPResetCredits: Decodable, Sendable {
    struct Credit: Decodable, Sendable {
        let usable: Bool?
        let status: String?
        let remainingCount: FlexibleDouble?
        let expiresAt: String?
    }

    let count: Int
    let credits: [Credit]

    private enum CodingKeys: String, CodingKey {
        case redeemableCount, availableCount, credits
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        count = container.wholeNumber(forKey: .redeemableCount) ?? container.wholeNumber(forKey: .availableCount) ?? 0
        credits = (try? container.decode(LossyDecodableArray<Credit>.self, forKey: .credits))?.values ?? []
    }

    var savedResets: SavedResets? {
        guard count > 0 else { return nil }
        let usable = credits.filter { $0.usable == true }
        let spendable = usable.isEmpty
            ? credits.filter { $0.status == "available" && ($0.remainingCount?.value ?? 0) > 0 }
            : usable
        return SavedResets(count: count, expiresAt: spendable.compactMap { UsageDateParser.iso8601($0.expiresAt) }.min())
    }
}

private struct OMPUsageLimit: Decodable, Sendable {
    struct Scope: Decodable, Sendable {
        let windowId: String?
    }

    struct Window: Decodable, Sendable {
        let id: String?
        let label: String?
        let durationMs: FlexibleDouble?
        let resetsAt: FlexibleDouble?
    }

    let id: String?
    let label: String?
    let scope: Scope?
    let window: Window?
    let amount: OMPUsageAmount?

    /// nil when the amount is unusable or the row is only a placeholder.
    func usageWindow(label customLabel: String? = nil) -> UsageWindow? {
        guard let reading = amount?.reading else { return nil }
        let periodSeconds = window?.durationMs.flatMap { $0.value > 0 ? $0.value / 1_000 : nil }
        let resetDate = UsageDateParser.epoch(window?.resetsAt?.value)
        if window?.durationMs?.value == 0, resetDate == nil, reading.used == 0 { return nil }

        return UsageWindow(
            id: id?.nonBlank ?? window?.id?.nonBlank ?? scope?.windowId?.nonBlank ?? label?.nonBlank ?? "usage",
            label: customLabel ?? displayLabel(periodSeconds: periodSeconds),
            used: reading.used,
            limit: reading.limit,
            unit: reading.unit,
            resetDate: resetDate,
            periodSeconds: periodSeconds
        )
    }

    /// OMP's label without the provider name the card already shows.
    var ownLabel: String {
        let text = label?.nonBlank ?? window?.label?.nonBlank ?? id?.nonBlank ?? "Usage"
        return text.hasPrefix("Claude ") ? String(text.dropFirst("Claude ".count)) : text
    }

    private func displayLabel(periodSeconds: Double?) -> String {
        guard let period = UsageWindow.periodLabel(seconds: periodSeconds) else { return Self.sentenceCase(ownLabel) }
        // "Claude 7 Day (Fable)" names a model, "Grok Build (Weekly)" only repeats the period.
        guard ownLabel.hasSuffix(")"), let open = ownLabel.lastIndex(of: "("),
              let name = String(ownLabel[open...].dropFirst().dropLast()).nonBlank,
              name.caseInsensitiveCompare(period) != .orderedSame else {
            return period
        }
        return "\(period) · \(name)"
    }

    /// Lowercases later words, but not ones with capitals inside, such as "AI".
    private static func sentenceCase(_ text: String) -> String {
        let lowered = text.split(separator: " ").map { word in
            word.dropFirst().contains(where: \.isUppercase) ? String(word) : word.lowercased()
        }.joined(separator: " ")
        return text.prefix(1).uppercased() + lowered.dropFirst()
    }
}

private struct OMPUsageAmount: Decodable, Sendable {
    let used: FlexibleDouble?
    let limit: FlexibleDouble?
    let usedFraction: FlexibleDouble?
    let unit: String?

    var reading: (used: Double, limit: Double?, unit: UsageUnit)? {
        let used = self.used.flatMap { $0.value >= 0 ? $0.value : nil }
        let limit = self.limit?.value
        if let limit, limit <= 0 { return nil }
        let unit = self.unit?.nonBlank?.lowercased()

        if let used {
            if unit == "usd" { return (used, limit, .currency) }
            if let limit, unit == "tokens" { return (used, limit, .tokens) }
            if let limit, unit == "requests" { return (used, limit, .requests) }
        }
        guard let percent = self.percent(used: used, limit: limit, isPercentage: unit == "percent"),
              percent.isFinite else {
            return nil
        }
        return (percent, 100, .percent)
    }

    private func percent(used: Double?, limit: Double?, isPercentage: Bool) -> Double? {
        if let fraction = usedFraction?.value, (0...1).contains(fraction) { return fraction * 100 }
        guard let used else { return nil }
        guard let limit else { return isPercentage ? used : nil }
        // With a limit of 1, a percentage arrives either as a fraction or already scaled.
        if isPercentage, limit == 1, used > 1 { return used }
        return used * 100 / limit
    }
}

private struct LossyDecodable<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}

private struct LossyDecodableArray<Value: Decodable>: Decodable {
    let values: [Value]

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var values: [Value] = []
        while !container.isAtEnd {
            if let value = try container.decode(LossyDecodable<Value>.self).value {
                values.append(value)
            }
        }
        self.values = values
    }
}

private extension KeyedDecodingContainer {
    func wholeNumber(forKey key: Key) -> Int? {
        (try? decode(FlexibleDouble.self, forKey: key)).flatMap { Int(exactly: $0.value) }
    }
}

private extension String {
    /// Trimmed, or nil when nothing is left.
    var nonBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

private func sha256Hex(_ text: String) -> String {
    SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", Int($0)) }.joined()
}
