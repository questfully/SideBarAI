import Foundation
import Testing
@testable import SideBarAI

@Suite(.serialized)
@MainActor
struct StoreRegressionTests {
    private let failure = ProviderState.unavailable(UsageProblem(kind: .other, message: "fixture"))
    private let timedOut = ProviderFailure.omp(UsageCommandError.timedOut)
    private let alertStateKey = "SideBarAI.quotaAlertState"

    @Test
    func refreshPublishesIndependentlyAndKeepsPreviousReadings() async throws {
        let (settings, suite) = try makeSettings()
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let slow = ControlledAdapter(provider: .antigravity)
        let reading = ProviderState.usage(snapshot(used: 25))
        let store = UsageStore(
            adapters: [StubAdapter(provider: .chatgpt, recordID: "fast", state: reading), slow],
            settings: settings
        )
        defer { store.shutdown() }

        await waitUntil { store.state(of: "fast") == reading }
        #expect(store.state(of: "fast") == reading)
        #expect(store.state(of: "antigravity") == .loading)
        #expect(store.isRefreshing)
        #expect(store.lastChecked == nil)
        await slow.complete(0, with: reading)
        await waitForRefresh(store)
        #expect(!store.isRefreshing)

        store.refresh()
        #expect(store.state(of: "fast") == reading)
        #expect(store.state(of: "antigravity") == reading)
        await slow.complete(1, with: failure)
        await waitForRefresh(store)
        #expect(store.state(of: "antigravity") == failure)

        store.refresh()
        #expect(store.state(of: "antigravity") == failure)
        await slow.complete(2, with: reading)
        await waitForRefresh(store)
    }

    @Test
    func canceledRefreshCannotOverwriteNewerResults() async throws {
        let (settings, suite) = try makeSettings()
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let adapter = ControlledAdapter(provider: .chatgpt)
        let store = UsageStore(adapters: [adapter], settings: settings)
        defer { store.shutdown() }
        await waitUntil { await adapter.callCount == 1 }
        #expect(await adapter.callCount == 1)
        store.refresh()
        let reading = ProviderState.usage(snapshot(used: 50))
        await adapter.complete(1, with: reading)
        await waitForRefresh(store)
        #expect(store.state(of: "chatgpt") == reading)
        let completed = store.lastChecked
        await adapter.complete(0, with: failure)
        await settle()
        #expect(store.state(of: "chatgpt") == reading)
        #expect(store.lastChecked == completed)
        #expect(!store.isRefreshing)
    }

    @Test
    func repeatedRecordIDsAreToldApartAndFixedAdaptersKeepTheirs() async throws {
        let (settings, suite) = try makeSettings()
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let store = UsageStore(
            adapters: [
                StubAdapter(provider: .claude, recordID: "same", state: failure),
                StubAdapter(provider: .claude, recordID: "same", state: failure)
            ],
            discover: { [failure] in [StubAdapter(provider: .chatgpt, recordID: "same", state: failure)] },
            settings: settings
        )
        defer { store.shutdown() }
        await waitForRefresh(store)

        #expect(store.records.map(\.recordID) == ["same#3", "same", "same#2"])
        #expect(store.records.map(\.provider) == [.chatgpt, .claude, .claude])
        #expect(store.records.allSatisfy { !$0.state.isLoading })
    }

    @Test
    func disablingDuringAuthorizationCannotBeUndoneByLateGrant() async throws {
        let (settings, suite) = try makeSettings(alertsEnabled: nil)
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let delivery = BlockingAuthorizationDelivery()
        let store = UsageStore(adapters: [], settings: settings, alertDelivery: delivery)
        defer { store.shutdown() }

        await waitUntil { delivery.authorizationStarted }
        #expect(store.isRequestingAlertPermission)
        await store.setAlertsEnabled(false)
        delivery.resolveAuthorization(true)
        await settle()

        #expect(!settings.alertsEnabled)
        #expect(settings.hasDecidedAlerts)
        #expect(!store.isRequestingAlertPermission)
    }

    @Test
    func failedDeliveryIsRetriedAndOnlySuccessPersistsDeduplication() async throws {
        let (settings, suite) = try makeSettings(alertsEnabled: true)
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let delivery = SequencedAlertDelivery(results: [false, true])
        let store = UsageStore(
            adapters: [StubAdapter(provider: .claude, state: .usage(snapshot(used: 76)))],
            settings: settings,
            alertDelivery: delivery
        )
        defer { store.shutdown() }

        await waitUntil { delivery.alerts.count == 1 }
        await settle()
        #expect(delivery.results == [true])
        #expect(settings.defaults.data(forKey: alertStateKey) == nil)

        store.refresh()
        await waitForRefresh(store)
        await waitUntil { settings.defaults.data(forKey: alertStateKey) != nil }

        #expect(delivery.alerts.map(\.threshold) == [75, 75])
        #expect(settings.defaults.data(forKey: alertStateKey) != nil)
        var evaluator = QuotaAlertEvaluator(defaults: settings.defaults)
        #expect(evaluator.alerts(for: store.records, rules: AlertRules()).isEmpty)
    }

    @Test
    func hiddenAccountsDoNotSendAlerts() async throws {
        let (settings, suite) = try makeSettings(alertsEnabled: true, seed: ["SideBarAI.hiddenAccounts": ["chatgpt:one"]])
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let delivery = SequencedAlertDelivery(results: [])
        let store = UsageStore(adapters: [
            codex("one", label: "Hidden", state: .usage(snapshot(used: 95))),
            codex("two", label: "Shown", state: .usage(snapshot(used: 76)))
        ], settings: settings, alertDelivery: delivery)
        defer { store.shutdown() }
        await waitUntil { !delivery.alerts.isEmpty }
        #expect(delivery.alerts.map(\.threshold) == [75])
    }

    @Test
    func readingsThatArriveDuringABatchAreCheckedAfterIt() async throws {
        let (settings, suite) = try makeSettings(alertsEnabled: true)
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let delivery = BlockingAlertDelivery()
        let adapter = ChangingAdapter(provider: .claude, state: .usage(snapshot(used: 76)))
        let store = UsageStore(adapters: [adapter], settings: settings, alertDelivery: delivery)
        defer { store.shutdown() }
        await waitUntil { delivery.alerts.count == 1 }
        await adapter.answer(.usage(snapshot(used: 95)))
        store.refresh()
        await waitForRefresh(store)
        #expect(settings.defaults.data(forKey: alertStateKey) == nil)
        #expect(delivery.alerts.map(\.threshold) == [75])
        delivery.resolvePending(true)
        await waitUntil { delivery.alerts.count == 2 }
        #expect(delivery.alerts.map(\.threshold) == [75, 90])
    }

    @Test
    func disablingCancelsPendingDeliveryAndAllowsRetryAfterReenable() async throws {
        let (settings, suite) = try makeSettings(alertsEnabled: true)
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let delivery = BlockingAlertDelivery()
        let store = UsageStore(
            adapters: [StubAdapter(provider: .antigravity, state: .usage(snapshot(used: 76)))],
            settings: settings,
            alertDelivery: delivery
        )
        defer { store.shutdown() }

        await waitUntil { delivery.alerts.count == 1 }
        await store.setAlertsEnabled(false)
        delivery.resolvePending(true)
        await settle()

        #expect(!settings.alertsEnabled)
        #expect(settings.defaults.data(forKey: alertStateKey) == nil)

        await store.setAlertsEnabled(true)
        await waitUntil { settings.defaults.data(forKey: alertStateKey) != nil }
        #expect(store.alertMessage == nil)
        #expect(delivery.alerts.map(\.threshold) == [75, 75])
        #expect(settings.defaults.data(forKey: alertStateKey) != nil)
    }

    @Test
    func activeCyclesSurviveRetentionAndCapacityPruning() throws {
        let (settings, suite) = try makeSettings()
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let oldDate = Date(timeIntervalSince1970: 0)
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let records = (0..<257).map { index in
            ProviderRecord(
                recordID: "account-\(index)",
                provider: .chatgpt,
                state: .usage(snapshot(used: 76, resetDate: oldDate))
            )
        }
        var evaluator = QuotaAlertEvaluator(defaults: settings.defaults)
        let initialAlerts = evaluator.alerts(for: records, rules: AlertRules(), now: oldDate)
        #expect(initialAlerts.count == records.count)
        for alert in initialAlerts {
            evaluator.recordDeliverySuccess(alert, now: oldDate)
        }

        var reloadedEvaluator = QuotaAlertEvaluator(defaults: settings.defaults)
        #expect(reloadedEvaluator.alerts(for: records, rules: AlertRules(), now: now).isEmpty)
    }

    @Test
    func quotaCycleIdentityIncludesProviderAndSafeResetDates() throws {
        let (settings, suite) = try makeSettings()
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let records = [Provider.claude, .antigravity].map {
            ProviderRecord(recordID: "shared", provider: $0, state: .usage(snapshot(used: 76, resetDate: now)))
        }
        var evaluator = QuotaAlertEvaluator(defaults: settings.defaults)
        let alerts = evaluator.alerts(for: records, rules: AlertRules(), now: now)
        #expect(alerts.count == 2)
        #expect(Set(alerts.map(\.identifier)).count == 2)

        let invalidRecord = ProviderRecord(
            recordID: "invalid-reset",
            provider: .claude,
            state: .usage(snapshot(used: 76, resetDate: Date(timeIntervalSince1970: .infinity)))
        )
        #expect(!evaluator.alerts(for: [invalidRecord], rules: AlertRules(), now: now).isEmpty)
    }

    @Test
    func discoveredAccountsAndLabelsRefreshOnTheSameStore() async throws {
        let (settings, suite) = try makeSettings()
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let first = ProviderState.usage(snapshot(used: 25))
        let second = ProviderState.usage(snapshot(used: 60))
        let claude = ControlledAdapter(provider: .claude)
        let discovery = MutableDiscovery([
            codex("one", label: "Work", state: first),
            codex("two", label: "Personal", state: second)
        ])
        let store = UsageStore(adapters: [claude], discover: { await discovery.adapters }, settings: settings)
        defer { store.shutdown() }
        #expect(store.records.map(\.recordID) == ["chatgpt", "claude"])
        #expect(store.state(of: "chatgpt") == .loading)
        await claude.complete(0, with: first)
        await waitForRefresh(store)
        #expect(store.records.map(\.recordID) == ["chatgpt:one", "chatgpt:two", "claude"])
        #expect(store.records.first?.accountLabel == "Work")

        // Identity survives reordering and renaming.
        discovery.adapters = [
            codex("two", label: "Renamed", state: second),
            codex("three", label: "New", state: first),
            codex("one", label: "Work", state: first)
        ]
        store.refresh()
        let reordered = ["chatgpt:two", "chatgpt:three", "chatgpt:one", "claude"]
        await waitUntil { store.records.map(\.recordID) == reordered }
        #expect(store.records.map(\.recordID) == reordered)
        #expect(store.state(of: "chatgpt:two") == second)
        #expect(store.state(of: "chatgpt:one") == first)
        #expect(store.state(of: "claude") == first)
        #expect(store.records.first?.accountLabel == "Renamed")
        await claude.complete(1, with: second)
        await waitForRefresh(store)
        #expect(store.state(of: "claude") == second)

        discovery.adapters = [codex("three", label: "New", state: first)]
        store.refresh()
        await claude.complete(2, with: first)
        await waitForRefresh(store)
        #expect(store.records.map(\.recordID) == ["chatgpt:three", "claude"])
        #expect(await claude.callCount == 3)

        discovery.adapters = []
        store.refresh()
        await claude.complete(3, with: first)
        await waitForRefresh(store)
        #expect(store.records.map(\.recordID) == ["chatgpt", "claude"])
        #expect(store.state(of: "chatgpt")?.problem?.kind == .notInstalled)
        #expect(store.state(of: "chatgpt")?.problem?.command == "omp")
        #expect(store.problems.isEmpty)
        #expect(store.accounts.count == 2)
    }

    @Test
    func discoveryCoversEveryProviderExceptDisabledOnes() async throws {
        let (settings, suite) = try makeSettings()
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let copilot = Provider(ompID: "github-copilot")
        let reading = ProviderState.usage(snapshot(used: 25))
        let extra = ChangingAdapter(provider: copilot, state: reading)
        let store = UsageStore(
            adapters: [],
            discover: { [codex("one", label: "Work", state: reading), extra] },
            settings: settings
        )
        defer { store.shutdown() }
        await waitForRefresh(store)
        #expect(store.records.map(\.provider) == [.chatgpt, copilot])
        #expect(store.state(of: copilot.rawValue) == reading)

        store.setProviderEnabled(false, for: copilot)
        #expect(store.records.map(\.provider) == [.chatgpt])
        await waitForRefresh(store)
        #expect(store.records.map(\.provider) == [.chatgpt])
        #expect(await extra.fetchCount == 1)

        store.setProviderEnabled(false, for: .chatgpt)
        await waitForRefresh(store)
        #expect(store.records.isEmpty)
    }

    @Test
    func scheduledRefreshRediscoversAccounts() async throws {
        let (settings, suite) = try makeSettings()
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let discovery = MutableDiscovery([codex("one", label: "Original", state: failure)])
        let store = UsageStore(adapters: [], discover: { await discovery.adapters }, settings: settings)
        defer { store.shutdown() }
        await waitForRefresh(store)
        discovery.adapters = [codex("two", label: "Replacement", state: failure)]
        store.scheduleNextCheck(now: Date().addingTimeInterval(3_600))
        await waitUntil { store.records.map(\.recordID) == ["chatgpt:two"] }
        #expect(store.records.map(\.recordID) == ["chatgpt:two"])
        #expect(store.records.first?.accountLabel == "Replacement")
    }

    @Test
    func rediscoveryDiscardsDelayedResultsFromRemovedAndReplacedAdapters() async throws {
        let (settings, suite) = try makeSettings()
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let removed = ControlledAdapter(provider: .chatgpt, recordID: "removed")
        let replaced = ControlledAdapter(provider: .chatgpt, recordID: "retained")
        let discovery = MutableDiscovery([removed, replaced])
        let store = UsageStore(adapters: [], discover: { await discovery.adapters }, settings: settings)
        defer { store.shutdown() }
        await waitUntil {
            let calls = (await removed.callCount, await replaced.callCount)
            return calls == (1, 1)
        }
        let reading = ProviderState.usage(snapshot(used: 35))
        discovery.adapters = [StubAdapter(provider: .chatgpt, recordID: "retained", state: reading)]
        store.refresh()
        await waitForRefresh(store)
        #expect(store.records.map(\.recordID) == ["retained"])
        #expect(store.state(of: "retained") == reading)
        let completed = store.lastChecked
        await removed.complete(0, with: failure)
        await replaced.complete(0, with: failure)
        await settle()
        #expect(store.records.map(\.recordID) == ["retained"])
        #expect(store.state(of: "retained") == reading)
        #expect(store.lastChecked == completed)
        #expect(!store.isRefreshing)
    }

    @Test
    func adaptersStayFixedWithoutDiscovery() async throws {
        let (settings, suite) = try makeSettings()
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let store = UsageStore(
            adapters: [StubAdapter(provider: .claude, recordID: "injected", state: failure)],
            settings: settings
        )
        defer { store.shutdown() }
        await waitForRefresh(store)
        store.refresh()
        await waitForRefresh(store)
        #expect(store.records.map(\.recordID) == ["injected"])
        #expect(store.state(of: "injected") == failure)
    }

    @Test
    func rediscoveryKeepsClaudeKeychainAuthorizationCache() async throws {
        // Claude is disabled so this test never contacts its usage endpoint.
        let (settings, suite) = try makeSettings(seed: ["SideBarAI.disabledProviders": ["claude"]])
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let claude = ClaudeUsageAdapter(
            credentials: LocalCredentialReader(homeDirectoryURL: home), defaults: settings.defaults,
            keychainReader: { _ in Data(#"{"claudeAiOauth":{"accessToken":"fixture-only"}}"#.utf8) }
        )
        let discovery = MutableDiscovery([codex("one", label: "One", state: failure)])
        let store = UsageStore(adapters: [claude], discover: { await discovery.adapters }, settings: settings)
        defer { store.shutdown() }
        await waitForRefresh(store)
        store.authorizeClaudeKeychain()
        await waitForRefresh(store)
        #expect(store.claudeKeychainEnabled)
        #expect(store.claudeKeychainAuthorized)
        #expect(claude.keychainAccessAuthorizedForRun)
        discovery.adapters = [codex("two", label: "Two", state: failure)]
        store.refresh()
        await waitForRefresh(store)
        #expect(store.claudeKeychainAuthorized)
        #expect(claude.keychainAccessAuthorizedForRun)
        #expect(store.records.map(\.recordID) == ["chatgpt:two"])
        store.disableClaudeKeychain()
        #expect(!claude.keychainAccessAuthorizedForRun)
        #expect(!store.claudeKeychainEnabled)
        #expect(!store.claudeKeychainAuthorized)
        await waitForRefresh(store)
    }

    @Test
    func discoveryFailureKeepsReadingsAsStaleAndRecoversWithoutBlockingOtherProviders() async throws {
        let (settings, suite) = try makeSettings()
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let discovery = ControlledDiscovery()
        let reading = ProviderState.usage(snapshot(used: 35))
        let store = UsageStore(
            adapters: [StubAdapter(provider: .claude, state: reading)],
            discover: { try await discovery.discover() },
            settings: settings
        )
        defer { store.shutdown() }
        await waitUntil { discovery.callCount == 1 && store.state(of: "claude") == reading }
        #expect(store.state(of: "claude") == reading)
        #expect(store.isRefreshing)
        discovery.complete(0, with: .success([
            codex("one", label: "Known", state: reading),
            codex("two", label: "No reading", state: failure)
        ]))
        await waitForRefresh(store)

        store.refresh()
        await waitUntil { discovery.callCount == 2 }
        #expect(store.state(of: "chatgpt:one") == reading)
        discovery.complete(1, with: .failure(UsageCommandError.timedOut))
        await waitForRefresh(store)
        #expect(store.records.map(\.recordID) == ["chatgpt:one", "chatgpt:two", "claude"])
        #expect(store.records[0].accountLabel == "Known")
        #expect(store.records[0].state == reading)
        #expect(store.records[0].staleReason == timedOut)
        #expect(store.records[1].state == .unavailable(timedOut))
        #expect(store.records[2].state == reading)
        #expect(store.records[2].staleReason == nil)

        store.refresh()
        await waitUntil { discovery.callCount == 3 }
        discovery.complete(2, with: .success([codex("one", label: "Renamed", state: reading)]))
        await waitForRefresh(store)
        #expect(store.records.map(\.recordID) == ["chatgpt:one", "claude"])
        #expect(store.records[0].accountLabel == "Renamed")
        #expect(store.records[0].state == reading)
        #expect(store.records[0].staleReason == nil)
    }

    @Test
    func discoveryFailureWithoutAccountsIsNotSuccessfulEmptySetup() async throws {
        let (settings, suite) = try makeSettings()
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let discovery = ControlledDiscovery()
        let store = UsageStore(adapters: [], discover: { try await discovery.discover() }, settings: settings)
        defer { store.shutdown() }
        await waitUntil { discovery.callCount == 1 }
        discovery.complete(0, with: .failure(UsageCommandError.timedOut))
        await waitForRefresh(store)
        #expect(store.records.map(\.recordID) == ["chatgpt"])
        #expect(store.state(of: "chatgpt") == .unavailable(timedOut))
        store.refresh()
        await waitUntil { discovery.callCount == 2 }
        discovery.complete(1, with: .success([]))
        await waitForRefresh(store)
        #expect(store.records.map(\.recordID) == ["chatgpt"])
        #expect(store.state(of: "chatgpt")?.problem?.kind == .notInstalled)
    }

    @Test
    func staleDiscoverySuccessOrFailureCannotResurrectRemovedAccounts() async throws {
        for staleFails in [false, true] {
            let (settings, suite) = try makeSettings()
            defer { settings.defaults.removePersistentDomain(forName: suite) }
            let discovery = ControlledDiscovery()
            let store = UsageStore(adapters: [], discover: { try await discovery.discover() }, settings: settings)
            defer { store.shutdown() }
            await waitUntil { discovery.callCount == 1 }
            store.refresh()
            await waitUntil { discovery.callCount == 2 }
            discovery.complete(1, with: .success([]))
            await waitForRefresh(store)
            let records = store.records
            let completed = store.lastChecked
            if staleFails {
                discovery.complete(0, with: .failure(UsageCommandError.timedOut))
            } else {
                discovery.complete(0, with: .success([codex("removed", label: "Obsolete", state: failure)]))
            }
            await settle()
            #expect(store.records == records)
            #expect(store.lastChecked == completed)
            #expect(!store.isRefreshing)
        }
    }

    @Test
    func canceledGenerationDoesNotStartDiscovery() async throws {
        let (settings, suite) = try makeSettings()
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let discovery = ControlledDiscovery()
        let store = UsageStore(adapters: [], discover: { try await discovery.discover() }, settings: settings)
        defer { store.shutdown() }
        // All calls occur on MainActor without yielding; only the final task may discover.
        store.refresh()
        store.refresh()
        await waitUntil { discovery.callCount == 1 }
        discovery.complete(0, with: .success([]))
        await waitForRefresh(store)
        #expect(discovery.callCount == 1)
    }

    @Test
    func shutdownDiscardsPendingDiscovery() async throws {
        let (settings, suite) = try makeSettings()
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let discovery = ControlledDiscovery()
        let store = UsageStore(adapters: [], discover: { try await discovery.discover() }, settings: settings)
        await waitUntil { discovery.callCount == 1 }
        store.shutdown()
        let records = store.records
        discovery.complete(0, with: .success([codex("late", label: "Late", state: failure)]))
        await settle()
        #expect(store.records == records)
        #expect(store.lastChecked == nil)
        #expect(!store.isRefreshing)
    }

    private func snapshot(used: Double, resetDate: Date? = nil) -> UsageSnapshot {
        UsageSnapshot(
            windows: [UsageWindow(
                id: "primary", label: "Primary", used: used, limit: 100, unit: .percent, resetDate: resetDate
            )],
            updatedAt: Date(timeIntervalSince1970: 1_800_000_000),
            sourceLabel: "fixture"
        )
    }
}

private func codex(_ key: String, label: String, state: ProviderState) -> StubAdapter {
    StubAdapter(provider: .chatgpt, recordID: "chatgpt:\(key)", accountLabel: label, state: state)
}

private extension UsageStore {
    func state(of recordID: String) -> ProviderState? {
        records.first { $0.recordID == recordID }?.state
    }
}

@MainActor
private final class MutableDiscovery {
    var adapters: [any UsageProviderAdapter]

    init(_ adapters: [any UsageProviderAdapter]) { self.adapters = adapters }
}

@MainActor
private final class ControlledDiscovery {
    private var continuations: [Int: CheckedContinuation<[any UsageProviderAdapter], any Error>] = [:]
    private(set) var callCount = 0

    func discover() async throws -> [any UsageProviderAdapter] {
        let index = callCount
        callCount += 1
        return try await withCheckedThrowingContinuation { continuations[index] = $0 }
    }

    func complete(_ index: Int, with result: Result<[any UsageProviderAdapter], any Error>) {
        continuations.removeValue(forKey: index)?.resume(with: result)
    }
}

/// Every fetch waits for the test to complete it, and ignores cancellation.
private actor ControlledAdapter: UsageProviderAdapter {
    nonisolated let provider: Provider
    nonisolated let recordID: String
    private(set) var callCount = 0
    private var pending: [Int: CheckedContinuation<ProviderState, Never>] = [:]
    private var completed: [Int: ProviderState] = [:]

    init(provider: Provider, recordID: String? = nil) {
        self.provider = provider
        self.recordID = recordID ?? provider.rawValue
    }

    func fetch() async -> ProviderState {
        let call = callCount
        callCount += 1
        if let state = completed.removeValue(forKey: call) { return state }
        return await withCheckedContinuation { pending[call] = $0 }
    }

    func complete(_ call: Int, with state: ProviderState) {
        if let continuation = pending.removeValue(forKey: call) {
            continuation.resume(returning: state)
        } else {
            completed[call] = state
        }
    }
}

@MainActor
private final class BlockingAuthorizationDelivery: QuotaAlertDelivering {
    var onOpen: (() -> Void)?
    private(set) var authorizationStarted = false
    private var continuation: CheckedContinuation<Bool, Never>?

    func requestAuthorization() async -> Bool {
        authorizationStarted = true
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func resolveAuthorization(_ granted: Bool) {
        continuation?.resume(returning: granted)
        continuation = nil
    }

    func deliver(_ alert: QuotaAlert) async -> Bool {
        true
    }
}

@MainActor
private final class SequencedAlertDelivery: QuotaAlertDelivering {
    var onOpen: (() -> Void)?
    private(set) var results: [Bool]
    private(set) var alerts: [QuotaAlert] = []

    init(results: [Bool]) {
        self.results = results
    }

    func requestAuthorization() async -> Bool {
        true
    }

    func deliver(_ alert: QuotaAlert) async -> Bool {
        alerts.append(alert)
        return results.isEmpty ? true : results.removeFirst()
    }
}

@MainActor
private final class BlockingAlertDelivery: QuotaAlertDelivering {
    var onOpen: (() -> Void)?
    private(set) var alerts: [QuotaAlert] = []
    private var continuation: CheckedContinuation<Bool, Never>?

    func requestAuthorization() async -> Bool {
        true
    }

    func deliver(_ alert: QuotaAlert) async -> Bool {
        alerts.append(alert)
        guard alerts.count == 1 else { return true }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func resolvePending(_ delivered: Bool) {
        continuation?.resume(returning: delivered)
        continuation = nil
    }
}
