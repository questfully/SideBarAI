import Foundation
import Testing
@testable import SideBarAI

@Suite(.serialized)
@MainActor
struct UsageStoreTests {
    private let offline = UsageProblem(kind: .temporary, message: "Offline")
    private let signedOut = UsageProblem(kind: .signIn, message: "Signed out", command: "claude")
    /// Far enough ahead that any scheduled check is overdue.
    private var muchLater: Date { Date().addingTimeInterval(2 * 60 * 60) }

    @Test
    func readingsAndProblemsAreShownApart() async throws {
        let (settings, suite) = try makeSettings()
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let notInstalled = UsageProblem(kind: .notInstalled, message: "Not installed")
        let store = UsageStore(adapters: [
            StubAdapter(provider: .antigravity, state: .unavailable(notInstalled)),
            StubAdapter(provider: .chatgpt, state: .usage(reading(used: 41))),
            StubAdapter(provider: .claude, state: .unavailable(signedOut))
        ], settings: settings)
        defer { store.shutdown() }
        #expect(store.isRefreshing)
        #expect(store.lastChecked == nil)
        #expect(store.readings.count == 3)

        await waitForRefresh(store)

        #expect(store.lastChecked != nil)
        #expect(store.accounts.map(\.provider) == [.claude, .chatgpt, .antigravity])
        #expect(store.readings.map(\.provider) == [.chatgpt])
        #expect(store.readings.first?.state.snapshot?.tightestWindow()?.percentUsed == 41)
        #expect(store.problems.map(\.provider) == [.claude])
        #expect(store.problems.first?.state.problem == signedOut)
    }

    @Test
    func temporaryFailureKeepsTheReadingUntilRecoveryOrARealProblem() async throws {
        let (settings, suite) = try makeSettings()
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let first = ProviderState.usage(reading(used: 20))
        let second = ProviderState.usage(reading(used: 30))
        let adapter = ChangingAdapter(provider: .claude, state: first)
        let store = UsageStore(adapters: [adapter], settings: settings)
        defer { store.shutdown() }
        await waitForRefresh(store)

        await check(store, adapter, answering: .unavailable(offline))
        #expect(store.records.first?.state == first)
        #expect(store.records.first?.staleReason == offline)
        #expect(store.readings.count == 1)
        #expect(store.problems.isEmpty)

        await check(store, adapter, answering: second)
        #expect(store.records.first?.state == second)
        #expect(store.records.first?.staleReason == nil)

        await check(store, adapter, answering: .unavailable(offline))
        await check(store, adapter, answering: .unavailable(signedOut))
        #expect(store.records.first?.state == .unavailable(signedOut))
        #expect(store.records.first?.staleReason == nil)
    }

    @Test
    func staleReadingEndsWithItsLastWindow() async throws {
        let (settings, suite) = try makeSettings()
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let past = Date().addingTimeInterval(-60)
        let half = ProviderState.usage(reading(used: 20, resetDates: [past, Date().addingTimeInterval(3_600)]))
        let adapter = ChangingAdapter(provider: .claude, state: half)
        let store = UsageStore(adapters: [adapter], settings: settings)
        defer { store.shutdown() }
        await waitForRefresh(store)
        await check(store, adapter, answering: .unavailable(offline))
        #expect(store.records.first?.state == half)

        await check(store, adapter, answering: .usage(reading(used: 20, resetDates: [past, past])))
        await check(store, adapter, answering: .unavailable(offline))
        #expect(store.records.first?.state == .unavailable(offline))
        #expect(store.records.first?.staleReason == nil)
    }

    @Test
    func cancelledFetchChangesNothing() async throws {
        let (settings, suite) = try makeSettings()
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let state = ProviderState.usage(reading(used: 20))
        let adapter = ChangingAdapter(provider: .claude, state: state)
        let store = UsageStore(adapters: [adapter], settings: settings)
        defer { store.shutdown() }
        await waitForRefresh(store)
        await check(store, adapter, answering: .loading)
        #expect(store.records.first?.state == state)
        #expect(store.records.first?.staleReason == nil)
    }

    @Test
    func disabledProviderHasNoRecordAndIsNotFetched() async throws {
        let (settings, suite) = try makeSettings(seed: ["SideBarAI.disabledProviders": ["gemini"]])
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let claude = ChangingAdapter(provider: .claude, state: .usage(reading(used: 20)))
        let antigravity = ChangingAdapter(provider: .antigravity, state: .usage(reading(used: 30)))
        let store = UsageStore(adapters: [claude, antigravity], settings: settings)
        defer { store.shutdown() }
        await waitForRefresh(store)
        #expect(store.records.map(\.provider) == [.claude])
        #expect(await antigravity.fetchCount == 0)

        store.setProviderEnabled(true, for: .antigravity)
        await waitForRefresh(store)
        #expect(store.records.map(\.provider) == [.claude, .antigravity])
        #expect(await antigravity.fetchCount == 1)

        store.setProviderEnabled(false, for: .claude)
        #expect(store.records.map(\.provider) == [.antigravity])
        await waitForRefresh(store)
        #expect(await claude.fetchCount == 2)
    }

    @Test
    func hiddenAccountsStayListedInSettingsOnly() async throws {
        let (settings, suite) = try makeSettings()
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let store = UsageStore(adapters: [
            StubAdapter(provider: .claude, state: .usage(reading(used: 20))),
            StubAdapter(provider: .antigravity, state: .unavailable(signedOut))
        ], settings: settings)
        defer { store.shutdown() }
        await waitForRefresh(store)

        for record in store.accounts {
            settings.setShown(false, for: record, among: store.accounts)
        }
        #expect(store.accounts.count == 2)
        #expect(store.shownRecords.isEmpty)
        #expect(store.readings.isEmpty)
        #expect(store.problems.isEmpty)
    }

    @Test
    func codexAccountsMergeOnlyWhenAskedAndOnlyShownOnesCount() async throws {
        let (settings, suite) = try makeSettings()
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let names: [String] = ["one", "two", "three"]
        let store = UsageStore(adapters: names.enumerated().map { index, name in
            StubAdapter(
                provider: .chatgpt, recordID: "chatgpt:\(name)", accountLabel: name,
                state: .usage(reading(used: Double(index) * 30))
            )
        }, settings: settings)
        defer { store.shutdown() }
        await waitForRefresh(store)
        #expect(store.shownRecords.count == 3)

        settings.consolidateCodex = true
        #expect(store.accounts.count == 3)
        #expect(store.shownRecords.map(\.id) == ["chatgpt:consolidated"])
        #expect(store.shownRecords.first?.state.snapshot?.tightestWindow()?.percentUsed == 30)

        let first = try #require(store.accounts.first { $0.id == "chatgpt:one" })
        settings.setShown(false, for: first, among: store.accounts)
        #expect(store.shownRecords.first?.state.snapshot?.tightestWindow()?.percentUsed == 45)
    }

    @Test
    func mergedCodexWithoutAnyLimitIsListedAsOneProblem() async throws {
        let (settings, suite) = try makeSettings()
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        settings.consolidateCodex = true
        let spent = UsageWindow(id: "extra", label: "Extra usage", used: 12, limit: nil, unit: .currency, resetDate: nil)
        let store = UsageStore(adapters: ["work", "home"].map {
            StubAdapter(provider: .chatgpt, recordID: $0, state: .usage(
                UsageSnapshot(windows: [spent], updatedAt: Date(), sourceLabel: "OMP")
            ))
        }, settings: settings)
        defer { store.shutdown() }
        await waitForRefresh(store)
        #expect(store.readings.isEmpty)
        let problem = try #require(store.problems.first)
        #expect(store.problems.map(\.id) == ["chatgpt:consolidated"])
        settings.setShown(false, for: problem, among: store.accounts)
        #expect(store.problems.isEmpty)
    }

    @Test
    func mergedCodexStillListsAndHidesAnIndividualLoginProblem() async throws {
        let (settings, suite) = try makeSettings()
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        settings.consolidateCodex = true
        let store = UsageStore(adapters: [
            StubAdapter(provider: .chatgpt, recordID: "work", state: .usage(reading(used: 25))),
            StubAdapter(provider: .chatgpt, recordID: "home", state: .unavailable(signedOut))
        ], settings: settings)
        defer { store.shutdown() }
        await waitForRefresh(store)
        #expect(store.readings.map(\.id) == ["chatgpt:consolidated"])
        let problem = try #require(store.problems.first)
        #expect(problem.id == "home")
        settings.setShown(false, for: problem, among: store.accounts)
        #expect(store.problems.isEmpty)
        #expect(store.readings.map(\.id) == ["work"])
    }

    @Test
    func nextCheckFollowsIntervalUpcomingResetAndFloor() {
        let checked = Date(timeIntervalSince1970: 1_800_000_000)
        func seconds(interval: TimeInterval?, resets: [TimeInterval]) -> TimeInterval? {
            let record = ProviderRecord(
                recordID: "claude", provider: .claude,
                state: .usage(reading(used: 20, resetDates: resets.map { checked.addingTimeInterval($0) }))
            )
            return UsageStore.nextCheck(
                lastCheckStarted: checked.addingTimeInterval(-5), lastChecked: checked, interval: interval, records: [record]
            )?.timeIntervalSince(checked)
        }

        #expect(seconds(interval: 300, resets: []) == 300)
        #expect(seconds(interval: 300, resets: [900, 200]) == 205)
        #expect(seconds(interval: 300, resets: [900]) == 300)
        #expect(seconds(interval: 300, resets: [-10]) == 300)
        #expect(seconds(interval: 300, resets: [-2, 200]) == 60)
        #expect(seconds(interval: 300, resets: [10]) == 60)
        #expect(seconds(interval: nil, resets: [200]) == nil)
    }

    @Test
    func pausedStoreDoesNotCheckAndResumeCatchesUp() async throws {
        let (settings, suite) = try makeSettings()
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let adapter = ChangingAdapter(provider: .claude, state: .usage(reading(used: 20)))
        let store = UsageStore(adapters: [adapter], settings: settings)
        defer { store.shutdown() }
        await waitForRefresh(store)

        store.pause()
        store.scheduleNextCheck(now: muchLater)
        try await Task.sleep(for: .milliseconds(50))
        #expect(await adapter.fetchCount == 1)

        store.refresh()
        await waitForRefresh(store)
        #expect(await adapter.fetchCount == 2)

        store.resume()
        try await Task.sleep(for: .milliseconds(50))
        #expect(await adapter.fetchCount == 2)

        store.pause()
        store.resume(now: muchLater)
        await waitUntil { await adapter.fetchCount == 3 }
        #expect(await adapter.fetchCount == 3)
    }

    @Test
    func manualScheduleNeverChecksByItself() async throws {
        let (settings, suite) = try makeSettings()
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let adapter = ChangingAdapter(provider: .claude, state: .unavailable(offline))
        let store = UsageStore(adapters: [adapter], settings: settings)
        defer { store.shutdown() }
        await waitForRefresh(store)

        store.setRefreshSchedule(.manual)
        store.scheduleNextCheck(now: muchLater)
        store.resume(now: muchLater)
        store.retryAfterReconnect(now: muchLater)
        try await Task.sleep(for: .milliseconds(50))
        #expect(settings.refreshSchedule == .manual)
        #expect(await adapter.fetchCount == 1)
    }

    @Test
    func reconnectChecksOnlyWhenSomethingFailedTemporarily() async throws {
        let (settings, suite) = try makeSettings()
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let adapter = ChangingAdapter(provider: .claude, state: .usage(reading(used: 20)))
        let store = UsageStore(adapters: [adapter], settings: settings)
        defer { store.shutdown() }
        await waitForRefresh(store)
        store.retryAfterReconnect(now: muchLater)
        #expect(!store.isRefreshing)

        await check(store, adapter, answering: .unavailable(offline))
        store.retryAfterReconnect()
        #expect(!store.isRefreshing)
        store.pause()
        store.retryAfterReconnect(now: muchLater)
        #expect(!store.isRefreshing)
        store.resume()
        store.retryAfterReconnect(now: muchLater)
        #expect(store.isRefreshing)

        await check(store, adapter, answering: .unavailable(signedOut))
        store.retryAfterReconnect(now: muchLater)
        #expect(!store.isRefreshing)
    }

    @Test
    func quotaResultsDoNotWaitForTheLocalScan() async throws {
        let (settings, suite) = try makeSettings()
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let index = LocalUsageIndex(roots: [], cacheURL: nil)
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let (started, startedContinuation) = AsyncStream<Void>.makeStream()
        Task { await index.occupy(until: release, started: startedContinuation) }
        for await _ in started {}

        let state = ProviderState.usage(reading(used: 20))
        let store = UsageStore(
            adapters: [StubAdapter(provider: .claude, state: state)],
            localUsageIndex: index,
            settings: settings
        )
        defer { store.shutdown() }
        await waitForRefresh(store)
        #expect(!store.isRefreshing)
        #expect(store.records.first?.state == state)
        #expect(store.localUsage == nil)

        release.signal()
        await waitUntil { store.localUsage != nil }
        #expect(store.localUsage?.days.count == LocalUsageReport.lookbackDays)
    }

    @Test
    func launchFinishesErasingCacheWhenCountingIsOff() async throws {
        let (settings, suite) = try makeSettings(seed: ["SideBarAI.countsLocalUsage": false])
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let cache = home.appendingPathComponent("usage.plist")
        try write("interrupted", to: cache)
        let index = LocalUsageIndex(roots: [], cacheURL: cache)
        let store = UsageStore(adapters: [], localUsageIndex: index, settings: settings)
        defer { store.shutdown() }
        await store.saveLocalUsage()
        #expect(!FileManager.default.fileExists(atPath: cache.path))
        #expect(store.localUsage == nil)
    }

    @Test
    func localUsageBelongsToItsAccountAndIsErasedWhenSwitchedOff() async throws {
        let (settings, suite) = try makeSettings()
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let logs = home.appendingPathComponent("projects")
        let cache = home.appendingPathComponent("cache/usage.plist")
        let line = #"{"type":"assistant","timestamp":"\#(Date().ISO8601Format())","cwd":"/work/demo","#
            + #""message":{"id":"one","model":"claude-opus-4-5","usage":{"input_tokens":10,"output_tokens":5}}}"#
        try write(line + "\n", to: logs.appendingPathComponent("demo/session.jsonl"))
        let store = UsageStore(
            adapters: [
                StubAdapter(
                    provider: .claude, localOwners: ["claude:.claude"], state: .usage(reading(used: 20))
                ),
                StubAdapter(provider: .antigravity, state: .usage(reading(used: 20)))
            ],
            localUsageIndex: LocalUsageIndex(
                roots: [.init(source: .claudeCode, directory: logs, owner: "claude:.claude")],
                cacheURL: cache
            ),
            settings: settings
        )
        defer { store.shutdown() }
        await waitForRefresh(store)
        await waitUntil { store.localUsage != nil }
        await store.saveLocalUsage()
        let claude = try #require(store.records.first { $0.provider == .claude })
        let antigravity = try #require(store.records.first { $0.provider == .antigravity })
        #expect(store.localUsage(for: claude)?.totals().requests == 1)
        #expect(store.localUsage(for: antigravity) == nil)
        #expect(FileManager.default.fileExists(atPath: cache.path))

        store.setCountsLocalUsage(false)
        #expect(store.localUsage == nil)
        await store.saveLocalUsage()
        #expect(!FileManager.default.fileExists(atPath: cache.path))
        store.refresh()
        await waitForRefresh(store)
        #expect(store.localUsage == nil)

        // Switching back and forth must not let the erasing stop the new scan.
        store.setCountsLocalUsage(true)
        store.setCountsLocalUsage(false)
        store.setCountsLocalUsage(true)
        await waitUntil { store.localUsage != nil }
        #expect(store.localUsage(for: claude)?.totals().requests == 1)
    }

    private func check(_ store: UsageStore, _ adapter: ChangingAdapter, answering state: ProviderState) async {
        await adapter.answer(state)
        store.refresh()
        await waitForRefresh(store)
    }

    private func reading(used: Double, resetDates: [Date] = []) -> UsageSnapshot {
        let dates: [Date?] = resetDates.isEmpty ? [nil] : resetDates
        return UsageSnapshot(
            windows: dates.enumerated().map { index, date in
                UsageWindow(
                    id: "window-\(index)", label: "Weekly", used: used, limit: 100, unit: .percent, resetDate: date
                )
            },
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            sourceLabel: "fixture"
        )
    }
}

private extension LocalUsageIndex {
    /// Keeps the index busy, so every scan asked for meanwhile has to wait.
    func occupy(until release: DispatchSemaphore, started: AsyncStream<Void>.Continuation) {
        started.finish()
        _ = release.wait(timeout: .now() + 10)
    }
}
