import Foundation
import Testing
@testable import SideBarAI

@Suite(.serialized)
@MainActor
struct UsageStoreTests {
    @Test
    func providerPercentIsDerivedOnlyFromAnExplicitLimit() {
        let measured = UsageWindow(
            id: "primary",
            label: "Primary",
            used: 25,
            limit: 100,
            unit: .percent,
            resetDate: nil,
            providerReportedPercentage: true
        )
        let unbounded = UsageWindow(
            id: "tokens",
            label: "Tokens",
            used: 25_000,
            limit: nil,
            unit: .tokens,
            resetDate: nil,
            providerReportedPercentage: false
        )

        #expect(measured.percentUsed == 25)
        #expect(unbounded.percentUsed == nil)
    }

    @Test
    func storeAppliesAuthenticatedAdapterSnapshots() async {
        let updatedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let snapshot = UsageSnapshot(
            windows: [
                UsageWindow(
                    id: "weekly",
                    label: "Weekly",
                    used: 41,
                    limit: 100,
                    unit: .percent,
                    resetDate: updatedAt.addingTimeInterval(3_600),
                    providerReportedPercentage: true
                )
            ],
            updatedAt: updatedAt,
            accountLabel: "test-account",
            planLabel: "test-plan",
            sourceLabel: "fixture"
        )
        let adapters = Provider.allCases.map {
            StubAdapter(provider: $0, state: .usage(snapshot))
        }
        let store = UsageStore(adapters: adapters)

        await settle()

        #expect(store.records.count == Provider.allCases.count)
        #expect(store.record(for: .claude)?.state == .usage(snapshot))
        #expect(store.record(for: .chatgpt)?.state == .usage(snapshot))
        #expect(store.record(for: .antigravity)?.state == .usage(snapshot))
    }

    @Test
    func missingCredentialsRemainUnavailableInsteadOfBecomingZero() async {
        let adapters = Provider.allCases.map {
            StubAdapter(provider: $0, state: .unavailable(message: "No credentials"))
        }
        let store = UsageStore(adapters: adapters)

        await settle()

        for record in store.records {
            guard case let .unavailable(message) = record.state else {
                Issue.record("Expected \(record.provider) to remain unavailable")
                continue
            }
            #expect(message == "No credentials")
        }
    }

    @Test
    func manualRefreshPublishesProgressAndCompletion() async {
        let adapters = Provider.allCases.map {
            StubAdapter(provider: $0, state: .unavailable(message: "No credentials"))
        }
        let store = UsageStore(adapters: adapters)

        await settle()
        #expect(!store.isRefreshing)
        #expect(store.lastRefreshAttempt != nil)
        #expect(store.lastRefreshCompleted != nil)

        store.refresh()
        #expect(store.isRefreshing)

        await settle()
        #expect(!store.isRefreshing)
        #expect(store.lastRefreshCompleted != nil)
    }

    @Test
    func automaticRefreshRunsAtConfiguredInterval() async {
        #expect(UsageStore.automaticRefreshInterval == .seconds(5 * 60))

        let counter = FetchCounter()
        let adapters = Provider.allCases.map {
            CountingAdapter(
                provider: $0,
                counter: counter,
                state: .unavailable(message: "No credentials")
            )
        }
        let store = UsageStore(
            adapters: adapters,
            refreshInterval: .milliseconds(50)
        )
        defer { store.shutdown() }

        let expectedFetches = Provider.allCases.count * 2
        for _ in 0..<100 {
            if await counter.value() >= expectedFetches {
                break
            }
            try? await Task.sleep(for: .milliseconds(10))
        }

        let fetchCount = await counter.value()
        #expect(fetchCount >= expectedFetches)
    }

    @Test
    func hiddenProvidersAreFilteredAndPersisted() async {
        let suiteName = "SideBarAITests.HiddenProviders.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Expected test defaults suite")
            return
        }
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }

        let adapters = Provider.allCases.map {
            StubAdapter(provider: $0, state: .unavailable(message: "No credentials"))
        }
        let store = UsageStore(adapters: adapters, defaults: defaults)
        await settle()

        store.setProviderVisible(false, for: .antigravity)

        #expect(!store.isProviderVisible(.antigravity))
        #expect(store.visibleRecords.count == Provider.allCases.count - 1)
        #expect(!store.visibleRecords.contains(where: { $0.provider == .antigravity }))

        let reloadedStore = UsageStore(adapters: adapters, defaults: defaults)
        #expect(!reloadedStore.isProviderVisible(.antigravity))
        #expect(reloadedStore.visibleRecords.allSatisfy { $0.provider != .antigravity })

        reloadedStore.setProviderVisible(true, for: .antigravity)
        #expect(reloadedStore.isProviderVisible(.antigravity))
        #expect(reloadedStore.visibleRecords.count == Provider.allCases.count)

        store.shutdown()
        reloadedStore.shutdown()
    }

    @Test
    func accountPresentationKeepsEveryRecordAndPutsActiveAccountFirst() {
        let records = [
            ProviderRecord(
                recordID: "claude",
                provider: .claude,
                accountLabel: "Claude Code",
                state: .authenticated(accountLabel: "Claude Code")
            ),
            ProviderRecord(
                recordID: "chatgpt:second",
                provider: .chatgpt,
                accountLabel: "second@example.com",
                state: .authenticated(accountLabel: "second@example.com")
            ),
            ProviderRecord(
                recordID: "chatgpt:active",
                provider: .chatgpt,
                accountLabel: "active@example.com",
                planLabel: "pro",
                isActive: true,
                state: .authenticated(accountLabel: "active@example.com")
            ),
            ProviderRecord(
                recordID: "chatgpt:first",
                provider: .chatgpt,
                accountLabel: "first@example.com",
                state: .authenticated(accountLabel: "first@example.com")
            )
        ]

        let ordered = ProviderRecord.presentationOrder(records)
        #expect(ordered.map(\.id) == [
            "claude",
            "chatgpt:active",
            "chatgpt:first",
            "chatgpt:second"
        ])
        #expect(Set(ordered.map(\.id)) == Set(records.map(\.id)))
        #expect(ordered.first(where: { $0.id == "chatgpt:active" })?.displayPlanLabel == "Pro")
    }
    @Test
    func providersRequiringSetupArePresentedAfterConfiguredProviders() {
        let records = [
            ProviderRecord(
                recordID: "claude",
                provider: .claude,
                state: .unavailable(message: "No credentials")
            ),
            ProviderRecord(
                recordID: "chatgpt",
                provider: .chatgpt,
                state: .usage(UsageSnapshot(
                    windows: [],
                    updatedAt: Date(),
                    accountLabel: "owner@example.com",
                    planLabel: "plus",
                    sourceLabel: "Codex"
                ))
            ),
            ProviderRecord(
                recordID: "antigravity",
                provider: .antigravity,
                state: .authenticated(accountLabel: "owner@example.com")
            )
        ]

        #expect(ProviderRecord.presentationOrder(records).map(\.id) == [
            "chatgpt",
            "antigravity",
            "claude"
        ])
    }
    @Test
    func compactRailPreservesCodexAccountsAndFiltersInactiveProviders() {
        let records = [
            ProviderRecord(
                recordID: "claude",
                provider: .claude,
                state: .unavailable(message: "No credentials")
            ),
            ProviderRecord(
                recordID: "chatgpt:unavailable",
                provider: .chatgpt,
                accountLabel: "unavailable@example.com",
                state: .unavailable(message: "Usage unavailable")
            ),
            ProviderRecord(
                recordID: "chatgpt:active",
                provider: .chatgpt,
                accountLabel: "active@example.com",
                isActive: true,
                state: .usage(UsageSnapshot(
                    windows: [],
                    updatedAt: Date(),
                    accountLabel: "active@example.com",
                    planLabel: "pro",
                    sourceLabel: "Codex"
                ))
            ),
            ProviderRecord(
                recordID: "antigravity",
                provider: .antigravity,
                state: .authenticated(accountLabel: "antigravity@example.com")
            )
        ]

        let compactRecords = ProviderRecord.compactRailOrder(records)
        #expect(compactRecords.map(\.id) == ["chatgpt:active", "antigravity", "chatgpt:unavailable"])
        #expect(!compactRecords.contains { $0.provider == .claude })
    }
    @Test
    func syncStatusRequiresCompleteVisibleUsage() {
        let snapshot = UsageSnapshot(
            windows: [],
            updatedAt: Date(),
            accountLabel: "owner@example.com",
            planLabel: "plus",
            sourceLabel: "Codex"
        )
        let usage = ProviderRecord(
            recordID: "chatgpt",
            provider: .chatgpt,
            state: .usage(snapshot)
        )
        let setup = ProviderRecord(
            recordID: "claude",
            provider: .claude,
            state: .unavailable(message: "No credentials")
        )
        let transientError = ProviderRecord(
            recordID: "antigravity:error",
            provider: .antigravity,
            hasUsableCredentials: true,
            state: .unavailable(message: "HTTP 503")
        )
        let disabled = ProviderRecord(
            recordID: "claude:disabled",
            provider: .claude,
            isEnabled: false,
            hasUsableCredentials: true,
            state: .unavailable(message: "Disabled in Settings.")
        )

        #expect(ProviderRecord.syncStatus(for: [usage, setup], isRefreshing: false) == .partial)
        #expect(ProviderRecord.syncStatus(for: [usage], isRefreshing: false) == .synced)
        #expect(ProviderRecord.syncStatus(for: [setup], isRefreshing: false) == .setup)
        #expect(ProviderRecord.syncStatus(for: [usage], isRefreshing: true) == .checking)
        #expect(!transientError.requiresSetup)
        #expect(disabled.requiresSetup)
        #expect(ProviderRecord.presentationOrder([setup, transientError]).map(\.id) == [
            "antigravity:error",
            "claude"
        ])
    }
    @Test
    func consolidatedCodexUsageUsesTotalReportedCapacity() {
        let resetDate = Date(timeIntervalSince1970: 1_800_000_000)
        let makeRecord = { (id: String, account: String, used: Double, plan: String) in
            ProviderRecord(
                recordID: id,
                provider: .chatgpt,
                accountLabel: account,
                planLabel: plan,
                state: .usage(UsageSnapshot(
                    windows: [UsageWindow(
                        id: "primary",
                        label: "5-hour window",
                        used: used,
                        limit: 100,
                        unit: .percent,
                        resetDate: resetDate,
                        providerReportedPercentage: true,
                        periodSeconds: 18_000
                    )],
                    updatedAt: resetDate,
                    accountLabel: account,
                    planLabel: plan,
                    sourceLabel: "Codex"
                ))
            )
        }
        let records = [
            makeRecord("chatgpt:one", "one@example.com", 20, "plus"),
            makeRecord("chatgpt:two", "two@example.com", 40, "plus"),
            makeRecord("chatgpt:three", "three@example.com", 80, "plus")
        ]

        let consolidated = ProviderRecord.consolidatedCodexPresentation(records)
        #expect(consolidated.count == 1)
        guard case let .usage(snapshot) = consolidated.first?.state,
              let window = snapshot.windows.first else {
            Issue.record("Expected consolidated Codex usage")
            return
        }

        #expect(snapshot.accountLabel == "All Codex accounts · 3")
        #expect(snapshot.planLabel == "plus")
        #expect(window.used == 140)
        #expect(window.limit == 300)
        #expect(abs((window.percentUsed ?? -1) - (140.0 / 300.0 * 100)) < 0.001)
        #expect(window.periodSeconds == 18_000)
        #expect(window.resetDate == resetDate)
    }

    @Test
    func consolidatedCodexUsageExcludesMissingWindowsFromDenominator() {
        let makeWindow = { (id: String, label: String, used: Double, limit: Double, period: Double?) in
            UsageWindow(
                id: id,
                label: label,
                used: used,
                limit: limit,
                unit: .percent,
                resetDate: nil,
                providerReportedPercentage: true,
                periodSeconds: period
            )
        }
        let makeRecord = { (id: String, windows: [UsageWindow]) in
            ProviderRecord(
                recordID: id,
                provider: .chatgpt,
                state: .usage(UsageSnapshot(
                    windows: windows,
                    updatedAt: Date(timeIntervalSince1970: 1_800_000_000),
                    accountLabel: id,
                    planLabel: "pro",
                    sourceLabel: "Codex"
                ))
            )
        }
        let records = [
            makeRecord("chatgpt:one", [
                makeWindow("primary", "5-hour window", 20, 100, 18_000),
                makeWindow("secondary", "7-day window", 50, 100, 604_800)
            ]),
            makeRecord("chatgpt:two", [makeWindow("primary", "5-hour window", 60, 100, 18_000)]),
            makeRecord("chatgpt:three", [makeWindow("primary", "5-hour window", 0, 100, 18_000)])
        ]

        let consolidated = ProviderRecord.consolidatedCodexPresentation(records)
        guard case let .usage(snapshot) = consolidated.first?.state,
              let primary = snapshot.windows.first(where: { $0.id == "primary" }),
              let secondary = snapshot.windows.first(where: { $0.id == "secondary" }) else {
            Issue.record("Expected reported Codex windows")
            return
        }

        #expect(abs((primary.percentUsed ?? -1) - (80.0 / 300.0 * 100)) < 0.001)
        #expect(primary.label == "5-hour window")
        #expect(secondary.percentUsed == 50)
        #expect(secondary.label == "7-day window · 1/3 accounts")
    }

    @Test
    func consolidatedCodexUsageSeparatesMixedWindowPeriods() {
        let makeRecord = { (id: String, used: Double, label: String, period: Double) in
            ProviderRecord(
                recordID: id,
                provider: .chatgpt,
                state: .usage(UsageSnapshot(
                    windows: [UsageWindow(
                        id: "primary",
                        label: label,
                        used: used,
                        limit: 100,
                        unit: .percent,
                        resetDate: nil,
                        providerReportedPercentage: true,
                        periodSeconds: period
                    )],
                    updatedAt: Date(timeIntervalSince1970: 1_800_000_000),
                    accountLabel: id,
                    planLabel: "plus",
                    sourceLabel: "Codex"
                ))
            )
        }
        let records = [
            makeRecord("chatgpt:one", 50, "5-hour window", 18_000),
            makeRecord("chatgpt:two", 25, "5-hour window", 18_000),
            makeRecord("chatgpt:three", 75, "7-day window", 604_800)
        ]

        let consolidated = ProviderRecord.consolidatedCodexPresentation(records)
        guard case let .usage(snapshot) = consolidated.first?.state else {
            Issue.record("Expected consolidated Codex usage with mixed periods")
            return
        }
        #expect(snapshot.windows.count == 2)
        #expect(snapshot.windows.first(where: { $0.periodSeconds == 18_000 })?.percentUsed == 37.5)
        #expect(snapshot.windows.first(where: { $0.periodSeconds == 604_800 })?.percentUsed == 75)
        #expect(snapshot.windows.first(where: { $0.periodSeconds == 604_800 })?.label == "7-day window · 1/3 accounts")
    }

    @Test
    func consolidatedCodexUsageFallsBackForInvalidWindowPeriods() {
        let makeRecord = { (id: String, used: Double, period: Double) in
            ProviderRecord(
                recordID: id,
                provider: .chatgpt,
                state: .usage(UsageSnapshot(
                    windows: [UsageWindow(
                        id: "primary",
                        label: "5-hour window",
                        used: used,
                        limit: 100,
                        unit: .percent,
                        resetDate: nil,
                        providerReportedPercentage: true,
                        periodSeconds: period
                    )],
                    updatedAt: Date(timeIntervalSince1970: 1_800_000_000),
                    accountLabel: id,
                    planLabel: "plus",
                    sourceLabel: "Codex"
                ))
            )
        }
        let records = [
            makeRecord("chatgpt:one", 40, .infinity),
            makeRecord("chatgpt:two", 60, -1)
        ]

        let consolidated = ProviderRecord.consolidatedCodexPresentation(records)
        guard case let .usage(snapshot) = consolidated.first?.state,
              let window = snapshot.windows.first else {
            Issue.record("Expected consolidated Codex usage with invalid periods")
            return
        }
        #expect(window.periodSeconds == nil)
        #expect(window.label == "5-hour window")
        #expect(window.percentUsed == 50)
    }

    @Test
    func consolidateCodexUsageSettingPersistsAndChangesPresentation() async {
        let suiteName = "SideBarAITests.ConsolidateCodex.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Expected test defaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let snapshot = UsageSnapshot(
            windows: [UsageWindow(
                id: "primary",
                label: "5-hour window",
                used: 25,
                limit: 100,
                unit: .percent,
                resetDate: nil,
                providerReportedPercentage: true,
                periodSeconds: 18_000
            )],
            updatedAt: Date(timeIntervalSince1970: 1_800_000_000),
            accountLabel: nil,
            planLabel: "plus",
            sourceLabel: "Codex"
        )
        let adapters: [any UsageProviderAdapter] = [
            StubAdapter(provider: .chatgpt, recordID: "chatgpt:one", accountLabel: "one", isActive: true, planLabel: "plus", state: .usage(snapshot)),
            StubAdapter(provider: .chatgpt, recordID: "chatgpt:two", accountLabel: "two", planLabel: "plus", state: .usage(snapshot)),
            StubAdapter(provider: .chatgpt, recordID: "chatgpt:three", accountLabel: "three", planLabel: "plus", state: .usage(snapshot))
        ]
        let store = UsageStore(adapters: adapters, defaults: defaults, refreshInterval: nil)
        defer { store.shutdown() }
        await settle()

        #expect(!store.consolidateCodexUsage)
        #expect(store.records(for: .chatgpt).count == 3)
        #expect(store.presentationRecords.count == 3)

        store.setConsolidateCodexUsage(true)
        #expect(store.consolidateCodexUsage)
        #expect(store.records(for: .chatgpt).count == 3)
        #expect(store.presentationRecords.count == 1)
        #expect(store.presentationRecords.first?.id == "chatgpt:consolidated")
        #expect(defaults.bool(forKey: "SideBarAI.consolidateCodexUsage"))

        let reloadedStore = UsageStore(adapters: adapters, defaults: defaults, refreshInterval: nil)
        defer { reloadedStore.shutdown() }
        #expect(reloadedStore.consolidateCodexUsage)
        #expect(reloadedStore.presentationRecords.count == 1)
    }

    @Test
    func accountPlanLabelsNormalizeKnownCodexTiers() {
        #expect(AccountPlanLabel.displayName(for: "free") == "Free")
        #expect(AccountPlanLabel.displayName(for: "chatgpt_go") == "Go")
        #expect(AccountPlanLabel.displayName(for: "PLUS") == "Plus")
        #expect(AccountPlanLabel.displayName(for: "chatgpt-pro") == "Pro")
        #expect(AccountPlanLabel.displayName(for: "enterprise") == "Enterprise")
        #expect(AccountPlanLabel.displayName(for: "custom_tier") == "Custom Tier")
        #expect(AccountPlanLabel.displayName(for: "  ") == nil)

        let unavailableRecord = ProviderRecord(
            recordID: "chatgpt:plus",
            provider: .chatgpt,
            planLabel: "plus",
            state: .unavailable(message: "Usage unavailable")
        )
        #expect(unavailableRecord.displayPlanLabel == "Plus")

        let noPlanRecord = ProviderRecord(
            recordID: "chatgpt:unknown",
            provider: .chatgpt,
            state: .unavailable(message: "Usage unavailable")
        )
        #expect(noPlanRecord.planStatusLabel == "Plan unavailable")
    }
}
