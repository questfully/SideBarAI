import Foundation
import Observation

@MainActor
@Observable
final class UsageStore {
    let settings: AppSettings
    /// Set its `onOpen` to react to a clicked alert.
    let alertDelivery: any QuotaAlertDelivering

    /// Enabled providers only.
    private(set) var records: [ProviderRecord] = []
    /// nil until the first scan, or when switched off.
    private(set) var localUsage: LocalUsageReport?
    private(set) var history: WindowHistory
    private(set) var isRefreshing = false
    private(set) var lastChecked: Date?
    private(set) var isRequestingAlertPermission = false
    private(set) var alertMessage: String?
    private(set) var claudeKeychainEnabled: Bool
    private(set) var claudeKeychainAuthorized: Bool
    private(set) var claudeKeychainMessage: String?

    private let fixed: [Entry]
    private let discover: (@Sendable () async throws -> [any UsageProviderAdapter])?
    private let localUsageIndex: LocalUsageIndex?

    @ObservationIgnored
    private var discovered: [Entry] = []

    @ObservationIgnored
    private var refreshTask: Task<Void, Never>?

    @ObservationIgnored
    private var refreshGeneration = 0

    @ObservationIgnored
    private var lastCheckStarted: Date?

    @ObservationIgnored
    private var nextCheckTask: Task<Void, Never>?

    @ObservationIgnored
    private var isPaused = false

    @ObservationIgnored
    private var isShutDown = false

    @ObservationIgnored
    private var localUsageTask: Task<Void, Never>?

    @ObservationIgnored
    private var localUsageErasure: Task<Void, Never>?

    @ObservationIgnored
    private var alertEvaluator: QuotaAlertEvaluator

    @ObservationIgnored
    private var alertPermissionTask: Task<Void, Never>?

    @ObservationIgnored
    private var alertPermissionGeneration = 0

    @ObservationIgnored
    private var alertDeliveryTask: Task<Void, Never>?

    /// A check finished while alerts were still being delivered.
    @ObservationIgnored
    private var hasUncheckedReadings = false

    init(
        adapters: [any UsageProviderAdapter],
        discover: (@Sendable () async throws -> [any UsageProviderAdapter])? = nil,
        localUsageIndex: LocalUsageIndex? = nil,
        settings: AppSettings,
        alertDelivery: any QuotaAlertDelivering = UnavailableQuotaAlertDelivery()
    ) {
        self.settings = settings
        self.alertDelivery = alertDelivery
        self.discover = discover
        self.localUsageIndex = localUsageIndex
        fixed = Self.entries(for: adapters)
        history = WindowHistory(defaults: settings.defaults)
        alertEvaluator = QuotaAlertEvaluator(defaults: settings.defaults)
        let claude = adapters.compactMap { $0 as? ClaudeUsageAdapter }
        claudeKeychainEnabled = claude.first?.keychainAccessEnabled ?? false
        claudeKeychainAuthorized = !claude.isEmpty && claude.allSatisfy(\.keychainAccessAuthorizedForRun)

        if !settings.countsLocalUsage { setCountsLocalUsage(false) }
        refresh()
        if !settings.hasDecidedAlerts {
            alertPermissionTask = Task { [weak self] in
                guard !Task.isCancelled else { return }
                await self?.setAlertsEnabled(true)
            }
        }
    }

    static func live(settings: AppSettings) -> UsageStore {
        let adapters = DefaultUsageAdapters.make()
        return UsageStore(
            adapters: adapters.fixed,
            discover: adapters.discover,
            localUsageIndex: .live(),
            settings: settings,
            alertDelivery: DefaultQuotaAlertDelivery.make()
        )
    }

    var accounts: [ProviderRecord] {
        ProviderRecord.presentationOrder(records)
    }

    var shownRecords: [ProviderRecord] {
        let shown = accounts.filter { settings.isShown($0) }
        return settings.consolidateCodex ? ProviderRecord.consolidatedCodexPresentation(shown) : shown
    }

    var readings: [ProviderRecord] {
        shownRecords.filter { $0.state.problem == nil }
    }

    var problems: [ProviderRecord] {
        let single = accounts.filter(needsAttention)
        // The merged Codex card has a problem of its own when none of its accounts reports a usable limit.
        return single + shownRecords.filter { record in
            needsAttention(record) && !single.contains { $0.provider == record.provider }
        }
    }

    private func needsAttention(_ record: ProviderRecord) -> Bool {
        guard let problem = record.state.problem else { return false }
        return problem.kind != .notInstalled && settings.isShown(record)
    }

    func localUsage(for record: ProviderRecord) -> LocalUsageReport? {
        guard let report = localUsage?.owned(by: record.localOwners), !report.rows.isEmpty else { return nil }
        return report
    }

    func setProviderEnabled(_ enabled: Bool, for provider: Provider) {
        if enabled {
            settings.disabledProviders.remove(provider)
        } else {
            settings.disabledProviders.insert(provider)
            discovered.removeAll { $0.adapter.provider == provider }
        }
        refresh()
    }

    func refresh() {
        guard !isShutDown else { return }
        refreshTask?.cancel()
        nextCheckTask?.cancel()
        refreshGeneration &+= 1
        let generation = refreshGeneration
        isRefreshing = true
        lastCheckStarted = Date()
        rebuildRecords()
        scanLocalUsage()

        let entries = fixed.filter { isEnabled($0.adapter.provider) }
        let discover = self.discover
        refreshTask = Task { [weak self] in
            guard !Task.isCancelled, let self else { return }
            await withTaskGroup(of: CheckResult.self) { group in
                for entry in entries {
                    group.addTask { await entry.check() }
                }
                // Listing OMP's accounts can be slow, so it must not hold up the others.
                if let discover {
                    group.addTask { await CheckResult(discovering: discover) }
                }

                for await result in group {
                    // Adapters can ignore cancellation; never apply what an older check still returns.
                    guard self.refreshGeneration == generation else {
                        group.cancelAll()
                        return
                    }
                    switch result {
                    case let .fetched(entry, state):
                        self.apply(state, from: entry)
                        self.synchronizeClaudeKeychain()
                    case let .discovered(adapters):
                        self.replaceDiscovered(with: adapters)
                        for entry in self.discovered {
                            group.addTask { await entry.check() }
                        }
                    case let .discoveryFailed(problem):
                        self.discoveryFailed(problem)
                    case .discoveryCancelled:
                        break
                    }
                }
            }

            guard self.refreshGeneration == generation else { return }
            self.finishRefresh()
        }
    }

    private func finishRefresh() {
        isRefreshing = false
        lastChecked = Date()
        // The merged Codex card exists only when shown, so sample it here too.
        let codex = records.filter { $0.provider == .chatgpt && settings.isShown($0) }
        history.record(records + (codex.count > 1 ? ProviderRecord.consolidatedCodexPresentation(codex) : []))
        deliverAlerts()
        scheduleNextCheck()
    }

    private func isEnabled(_ provider: Provider) -> Bool {
        !settings.disabledProviders.contains(provider)
    }

    /// One record per adapter in use; each keeps what it already showed.
    /// `codexPlaceholder` is the new state of the record that stands in while OMP reports no Codex account.
    private func rebuildRecords(codexPlaceholder: ProviderState? = nil) {
        let previous = Dictionary(uniqueKeysWithValues: records.map { ($0.recordID, $0) })
        records = (discovered + fixed)
            .filter { isEnabled($0.adapter.provider) }
            .map { $0.record(continuing: previous[$0.recordID]) }

        guard discover != nil, isEnabled(.chatgpt), !records.contains(where: { $0.provider == .chatgpt }) else { return }
        let placeholderID = Provider.chatgpt.rawValue
        let state = codexPlaceholder ?? previous[placeholderID]?.state ?? .loading
        records.insert(ProviderRecord(recordID: placeholderID, provider: .chatgpt, state: state), at: 0)
    }

    private func replaceDiscovered(with adapters: [any UsageProviderAdapter]) {
        discovered = Self.entries(
            for: adapters.filter { isEnabled($0.provider) },
            avoiding: Set(fixed.map(\.recordID))
        )
        rebuildRecords(codexPlaceholder: .unavailable(UsageProblem(
            kind: .notInstalled,
            message: "No Codex account yet. Open omp and run /login.",
            command: "omp"
        )))
    }

    private func discoveryFailed(_ problem: UsageProblem) {
        let knownIDs = Set(discovered.map(\.recordID))
        for index in records.indices where knownIDs.contains(records[index].recordID) {
            records[index].fail(with: problem, keepingReading: true)
        }
        // The Codex stand-in comes first, and must not wait forever for an account that was never listed.
        if discovered.isEmpty || records.first?.state.isLoading == true {
            rebuildRecords(codexPlaceholder: .unavailable(problem))
        }
    }

    private func apply(_ state: ProviderState, from entry: Entry) {
        guard !state.isLoading, let index = records.firstIndex(where: { $0.recordID == entry.recordID }) else { return }
        // An adapter can learn its account while fetching, so read its labels again.
        var record = entry.record(continuing: records[index])
        if let problem = state.problem {
            record.fail(with: problem, keepingReading: problem.kind == .temporary)
        } else {
            record.state = state
            record.staleReason = nil
        }
        records[index] = record
    }

    func setRefreshSchedule(_ schedule: RefreshSchedule) {
        settings.refreshSchedule = schedule
        scheduleNextCheck()
    }

    /// Display asleep: stop checking.
    func pause() {
        isPaused = true
        nextCheckTask?.cancel()
    }

    /// Awake: check now if a check is overdue.
    func resume(now: Date = Date()) {
        isPaused = false
        scheduleNextCheck(now: now)
    }

    /// Network is back: check now if anything failed temporarily.
    func retryAfterReconnect(now: Date = Date()) {
        guard !isPaused, !isRefreshing, settings.refreshSchedule != .manual,
              let lastCheckStarted, now.timeIntervalSince(lastCheckStarted) >= 10,
              records.contains(where: { $0.staleReason != nil || $0.state.problem?.kind == .temporary }) else { return }
        refresh()
    }

    /// nil when only the user starts checks.
    static func nextCheck(
        lastCheckStarted: Date, lastChecked: Date, interval: TimeInterval?, records: [ProviderRecord]
    ) -> Date? {
        guard let interval else { return nil }
        // An early response can predate a reset that passed while other providers were still checking.
        let nextReset = records
            .flatMap { $0.state.snapshot?.windows ?? [] }
            .compactMap(\.resetDate)
            .filter { $0 > lastCheckStarted }
            .min()
        let regular = lastChecked.addingTimeInterval(interval)
        let due = nextReset.map { min(regular, $0.addingTimeInterval(5)) } ?? regular
        return max(due, lastChecked.addingTimeInterval(60))
    }

    /// Replaces the pending check; an overdue one starts right away. A running refresh calls this when it is done.
    func scheduleNextCheck(now: Date = Date()) {
        nextCheckTask?.cancel()
        guard !isPaused, !isShutDown, !isRefreshing, let lastCheckStarted, let lastChecked,
              let due = Self.nextCheck(
                  lastCheckStarted: lastCheckStarted, lastChecked: lastChecked,
                  interval: settings.refreshSchedule.interval, records: records
              ) else { return }
        let wait = max(0, due.timeIntervalSince(now))
        nextCheckTask = Task { [weak self] in
            // The tolerance lets macOS group wake-ups.
            try? await Task.sleep(for: .seconds(wait), tolerance: .seconds(wait / 10))
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }

    func setCountsLocalUsage(_ enabled: Bool) {
        settings.countsLocalUsage = enabled
        if enabled {
            scanLocalUsage()
            return
        }
        localUsageTask?.cancel()
        localUsageTask = nil
        localUsage = nil
        if let localUsageIndex {
            localUsageErasure = Task { await localUsageIndex.erase() }
        }
    }

    private func scanLocalUsage() {
        guard settings.countsLocalUsage, !isShutDown, localUsageTask == nil, let localUsageIndex else { return }
        let erasure = localUsageErasure
        localUsageTask = Task { [weak self] in
            // Erasing stops a running scan, so one that was just asked for has to go first.
            await erasure?.value
            guard !Task.isCancelled else { return }
            let report = await localUsageIndex.report()
            guard !Task.isCancelled, let self else { return }
            self.localUsage = report
            self.localUsageTask = nil
        }
    }

    func setAlertsEnabled(_ enabled: Bool) async {
        guard !isShutDown else { return }
        guard enabled else {
            cancelAlerts()
            settings.alertsEnabled = false
            alertMessage = nil
            return
        }

        guard !isRequestingAlertPermission else { return }
        alertPermissionGeneration &+= 1
        let generation = alertPermissionGeneration
        isRequestingAlertPermission = true
        alertMessage = nil
        let granted = await alertDelivery.requestAuthorization()
        // Switched off, or shut down, while macOS was asking.
        guard generation == alertPermissionGeneration else { return }

        isRequestingAlertPermission = false
        settings.alertsEnabled = granted
        if granted {
            deliverAlerts()
        } else {
            alertMessage = "Notifications are turned off for SideBarAI. Allow them in System Settings."
        }
    }

    private func cancelAlerts() {
        alertPermissionGeneration &+= 1
        alertPermissionTask?.cancel()
        isRequestingAlertPermission = false
        alertDeliveryTask?.cancel()
        alertDeliveryTask = nil
        alertEvaluator.cancelPendingDeliveries()
    }

    private func deliverAlerts() {
        guard settings.alertsEnabled else { return }
        guard alertDeliveryTask == nil else {
            hasUncheckedReadings = true
            return
        }
        hasUncheckedReadings = false
        let shown = records.filter { settings.isShown($0) }
        let alerts = alertEvaluator.alerts(for: shown, rules: settings.alertRules)
        guard !alerts.isEmpty else { return }
        alertDeliveryTask = Task { [weak self] in
            for alert in alerts {
                guard let self, !Task.isCancelled else { return }
                let delivered = await self.alertDelivery.deliver(alert)
                guard !Task.isCancelled else { return }
                if delivered {
                    self.alertEvaluator.recordDeliverySuccess(alert)
                } else {
                    self.alertEvaluator.recordDeliveryFailure(alert)
                }
            }
            guard let self else { return }
            self.alertDeliveryTask = nil
            if self.hasUncheckedReadings { self.deliverAlerts() }
        }
    }

    private var claudeAdapters: [ClaudeUsageAdapter] {
        fixed.compactMap { $0.adapter as? ClaudeUsageAdapter }
    }

    func authorizeClaudeKeychain() {
        let adapters = claudeAdapters
        guard !adapters.isEmpty else { return }

        // Each Claude login is its own Keychain item, so each may prompt once.
        let failed = adapters.filter { !$0.authorizeKeychainAccess() }
        claudeKeychainAuthorized = failed.isEmpty
        if failed.isEmpty {
            claudeKeychainMessage = "SideBarAI can now read your Claude login."
        } else {
            let failure = failed.first?.keychainAuthorizationFailure
                ?? "Keychain access was not allowed. Try again and choose Allow."
            claudeKeychainMessage = adapters.count > 1
                ? "\(failed.map { $0.accountLabel ?? "default" }.joined(separator: ", ")): \(failure)"
                : failure
        }
        if failed.count < adapters.count {
            claudeKeychainEnabled = true
            refresh()
        }
    }

    func disableClaudeKeychain() {
        claudeAdapters.forEach { $0.disableKeychainAccess() }
        claudeKeychainEnabled = false
        claudeKeychainAuthorized = false
        claudeKeychainMessage = "SideBarAI no longer reads your Claude login from Keychain."
        refresh()
    }

    private func synchronizeClaudeKeychain() {
        let adapters = claudeAdapters
        let authorized = !adapters.isEmpty && adapters.allSatisfy(\.keychainAccessAuthorizedForRun)
        guard authorized != claudeKeychainAuthorized else { return }

        claudeKeychainAuthorized = authorized
        if authorized {
            claudeKeychainMessage = nil
        } else if claudeKeychainEnabled {
            claudeKeychainMessage = "SideBarAI can no longer read your Claude login. Choose Use Keychain to allow it again."
        }
    }

    /// Stops all work. Before quitting, also wait for `saveLocalUsage()`.
    func shutdown() {
        guard !isShutDown else { return }
        isShutDown = true
        refreshGeneration &+= 1
        refreshTask?.cancel()
        isRefreshing = false
        nextCheckTask?.cancel()
        localUsageTask?.cancel()
        cancelAlerts()
    }

    func saveLocalUsage() async {
        await localUsageErasure?.value
        guard settings.countsLocalUsage else { return }
        await localUsageIndex?.save()
    }

    /// Gives every adapter its own record ID, adding "#2" and so on to repeated ones.
    private static func entries(
        for adapters: [any UsageProviderAdapter],
        avoiding reservedIDs: Set<String> = []
    ) -> [Entry] {
        var usedIDs = reservedIDs
        return adapters.map { adapter in
            let base = adapter.recordID.isEmpty ? adapter.provider.rawValue : adapter.recordID
            var recordID = base
            var suffix = 2
            while !usedIDs.insert(recordID).inserted {
                recordID = "\(base)#\(suffix)"
                suffix += 1
            }
            return Entry(adapter: adapter, recordID: recordID)
        }
    }

    private struct Entry: Sendable {
        let adapter: any UsageProviderAdapter
        let recordID: String

        func check() async -> CheckResult {
            .fetched(self, await adapter.fetch())
        }

        func record(continuing previous: ProviderRecord?) -> ProviderRecord {
            ProviderRecord(
                recordID: recordID,
                provider: adapter.provider,
                accountLabel: adapter.accountLabel,
                planLabel: adapter.planLabel,
                localOwners: adapter.localOwners,
                state: previous?.state ?? .loading,
                staleReason: previous?.staleReason
            )
        }
    }

    private enum CheckResult: Sendable {
        case fetched(Entry, ProviderState)
        case discovered([any UsageProviderAdapter])
        case discoveryFailed(UsageProblem)
        case discoveryCancelled

        init(discovering discover: @Sendable () async throws -> [any UsageProviderAdapter]) async {
            do {
                self = .discovered(try await discover())
            } catch is CancellationError {
                self = .discoveryCancelled
            } catch {
                self = .discoveryFailed(ProviderFailure.omp(error))
            }
        }
    }
}

private extension ProviderRecord {
    /// A kept reading is marked stale, and goes once every window in it has reset.
    mutating func fail(with problem: UsageProblem, keepingReading: Bool, now: Date = Date()) {
        if keepingReading, let snapshot = state.snapshot,
           snapshot.windows.contains(where: { $0.resetDate.map { $0 > now } ?? true }) {
            staleReason = problem
        } else {
            state = .unavailable(problem)
            staleReason = nil
        }
    }
}
