import Foundation
import Testing
@testable import SideBarAI

private let now = Date(timeIntervalSince1970: 1_800_000_000)

@Suite(.serialized)
@MainActor
struct QuotaAlertsTests {
    private let week = 604_800.0
    /// 3d 4h, so a bit more than half of the week is over.
    private let untilReset = 273_600.0
    private let thresholdsOnly = AlertRules(onForecast: false, onReset: false)

    @Test
    func alertsUseHighestNewThresholdAndPersistDeduplication() throws {
        try withDefaults { defaults in
            var evaluator = QuotaAlertEvaluator(defaults: defaults)
            let first = evaluator.deliver([record(used: 91)], rules: thresholdsOnly)
            #expect(first.map(\.threshold) == [90])
            #expect(first.map(\.title) == ["Codex weekly limit: 91% used"])
            #expect(first.map(\.body) == ["Resets \(moment(untilReset)), in 3d 4h."])

            var reloaded = QuotaAlertEvaluator(defaults: defaults)
            #expect(reloaded.deliver([record(used: 91)], rules: thresholdsOnly).isEmpty)
            let exhausted = reloaded.deliver([record(used: 100)], rules: thresholdsOnly)
            #expect(exhausted.map(\.threshold) == [100])
            #expect(exhausted.map(\.title) == ["Codex weekly limit reached"])
        }
    }

    @Test
    func failedDeliveryIsOfferedAgain() throws {
        try withDefaults { defaults in
            var evaluator = QuotaAlertEvaluator(defaults: defaults)
            let first = evaluator.alerts(for: [record(used: 76)], rules: thresholdsOnly, now: now)
            #expect(first.count == 1)
            #expect(evaluator.alerts(for: [record(used: 76)], rules: thresholdsOnly, now: now).isEmpty)
            for alert in first { evaluator.recordDeliveryFailure(alert) }
            #expect(evaluator.alerts(for: [record(used: 76)], rules: thresholdsOnly, now: now) == first)
        }
    }

    @Test
    func customThresholdsReplaceTheDefaults() throws {
        try withDefaults { defaults in
            var rules = thresholdsOnly
            rules.thresholds = [60]
            var evaluator = QuotaAlertEvaluator(defaults: defaults)
            #expect(evaluator.deliver([record(used: 59)], rules: rules).isEmpty)
            #expect(evaluator.deliver([record(used: 61)], rules: rules).map(\.threshold) == [60])
            #expect(evaluator.deliver([record(used: 95)], rules: rules).isEmpty)

            // Adding a threshold below one already announced is not news.
            rules.thresholds = [50, 60]
            #expect(evaluator.deliver([record(used: 95)], rules: rules).isEmpty)
        }
    }

    @Test
    func resetDateJitterDoesNotRepeatAnAlert() throws {
        try withDefaults { defaults in
            var evaluator = QuotaAlertEvaluator(defaults: defaults)
            #expect(evaluator.deliver([record(used: 91)], rules: thresholdsOnly).count == 1)
            for shift in [0.4, 0.6, -0.6, 1, 59, 60, -60] {
                let shifted = record(used: 91, resetIn: untilReset + shift)
                #expect(evaluator.deliver([shifted], rules: thresholdsOnly).isEmpty)
            }
            let nextCycle = record(used: 91, resetIn: untilReset + week)
            #expect(evaluator.deliver([nextCycle], rules: thresholdsOnly).count == 1)
        }
    }

    @Test
    func forecastFollowsTheThresholdOncePerCycle() throws {
        try withDefaults { defaults in
            var evaluator = QuotaAlertEvaluator(defaults: defaults)
            let rules = AlertRules()
            #expect(evaluator.deliver([record(used: 80)], rules: rules).map(\.threshold) == [75])

            // 92 hours in, the last fifth lasts 23 more; the reset is 76 away.
            let forecast = evaluator.deliver([record(used: 80)], rules: rules)
            #expect(forecast.map(\.title) == ["Codex weekly limit may run out early"])
            #expect(forecast.map(\.body) == ["At this pace it runs out \(moment(82_800)), 2d 5h before it resets."])
            #expect(forecast.map(\.threshold) == [nil])
            #expect(evaluator.deliver([record(used: 81)], rules: rules).isEmpty)
        }
    }

    @Test
    func delayedEvaluationUsesPaceAtTheReading() throws {
        try withDefaults { defaults in
            var evaluator = QuotaAlertEvaluator(defaults: defaults)
            let alerts = evaluator.alerts(
                for: [record(used: 80)], rules: AlertRules(thresholds: []), now: now.addingTimeInterval(72_000)
            )
            #expect(alerts.map(\.body) == ["At this pace it runs out \(moment(82_800)), 2d 5h before it resets."])
        }
    }

    @Test
    func savedResetRearmsForecastWithoutMovingTheResetDate() throws {
        try withDefaults { defaults in
            var evaluator = QuotaAlertEvaluator(defaults: defaults)
            let rules = AlertRules(thresholds: [], onReset: false)
            let high = record(used: 95)
            let first = evaluator.deliver([high], rules: rules)
            #expect(first.count == 1)
            #expect(evaluator.deliver([record(used: 5)], rules: rules).isEmpty)
            #expect(evaluator.deliver([high], rules: rules) == first)
        }
    }

    @Test
    func forecastNeedsHalfTheQuotaAndAClearMargin() throws {
        try withDefaults { defaults in
            var evaluator = QuotaAlertEvaluator(defaults: defaults)
            // Runs out only a few hours before the reset.
            #expect(evaluator.deliver([record(used: 56)], rules: AlertRules()).isEmpty)
            // Fast, but most of the quota is left.
            #expect(evaluator.deliver([record(used: 45, resetIn: week * 0.9)], rules: AlertRules()).isEmpty)
            #expect(evaluator.deliver([record(used: 70)], rules: thresholdsOnly).isEmpty)
        }
    }

    @Test
    func nearlyUsedUpQuotaIsAnnouncedOnceWhenFullAgain() throws {
        try withDefaults { defaults in
            var rules = AlertRules()
            rules.onForecast = false
            var evaluator = QuotaAlertEvaluator(defaults: defaults)
            #expect(evaluator.deliver([record(used: 95)], rules: rules).count == 1)

            var reloaded = QuotaAlertEvaluator(defaults: defaults)
            let fresh = record(used: 5, resetIn: untilReset + week)
            let back = reloaded.deliver([fresh], rules: rules)
            #expect(back.map(\.title) == ["Codex weekly limit has reset"])
            #expect(reloaded.deliver([fresh], rules: rules).isEmpty)

            // A saved reset empties the window without moving its reset date.
            let refilled = record(used: 92, resetIn: untilReset + week)
            #expect(reloaded.deliver([refilled], rules: rules).map(\.threshold) == [90])
            #expect(reloaded.deliver([fresh], rules: rules).map(\.title) == ["Codex weekly limit has reset"])
        }
    }

    @Test
    func expiringSavedResetIsAnnouncedOncePerExpiry() throws {
        try withDefaults { defaults in
            var evaluator = QuotaAlertEvaluator(defaults: defaults)
            @MainActor func reading(_ count: Int, expiresIn seconds: TimeInterval) -> [ProviderRecord] {
                let saved = SavedResets(count: count, expiresAt: now.addingTimeInterval(seconds))
                return [record(provider: .claude, used: 10, savedResets: saved)]
            }
            #expect(evaluator.deliver(reading(1, expiresIn: 90_000), rules: AlertRules()).isEmpty)
            #expect(evaluator.deliver(reading(1, expiresIn: 80_000), rules: thresholdsOnly).isEmpty)

            let alerts = evaluator.deliver(reading(1, expiresIn: 80_000), rules: AlertRules())
            #expect(alerts.map(\.title) == ["Claude limit reset expires soon"])
            #expect(alerts.map(\.body)
                == ["1 saved reset expires \(moment(80_000)). Use it before then or it is lost."])
            #expect(evaluator.deliver(reading(1, expiresIn: 80_001), rules: AlertRules()).isEmpty)
            #expect(evaluator.deliver(reading(2, expiresIn: 85_000), rules: AlertRules()).count == 1)
        }
    }

    @Test
    func accountIsNamedOnlyAmongSeveral() throws {
        try withDefaults { defaults in
            var evaluator = QuotaAlertEvaluator(defaults: defaults)
            let work = record(recordID: "one", account: "Work", used: 91)
            let personal = record(recordID: "two", account: "Personal", used: 10)
            let claude = record(provider: .claude, recordID: "claude", account: "Solo", used: 91)
            let bodies = evaluator.alerts(for: [work, personal, claude], rules: thresholdsOnly, now: now).map(\.body)
            let resets = "Resets \(moment(untilReset)), in 3d 4h."
            #expect(bodies == ["Work: \(resets)", resets])
        }
    }

    @Test
    func windowNamesReadAsPartOfASentence() throws {
        try withDefaults { defaults in
            var evaluator = QuotaAlertEvaluator(defaults: defaults)
            let titles = ["5-hour", "Weekly · Fable", "Gemini models · Weekly", "Extra usage"].flatMap { label in
                evaluator.alerts(
                    for: [record(provider: .claude, recordID: label, label: label, used: 100)],
                    rules: thresholdsOnly,
                    now: now
                ).map(\.title)
            }
            #expect(titles == [
                "Claude 5-hour limit reached",
                "Claude weekly Fable limit reached",
                "Claude weekly Gemini models limit reached",
                "Claude extra usage limit reached"
            ])
        }
    }

    @Test
    func staleReadingsAreSkipped() throws {
        try withDefaults { defaults in
            var stale = record(used: 95)
            stale.staleReason = UsageProblem(kind: .temporary, message: "fixture")
            var evaluator = QuotaAlertEvaluator(defaults: defaults)
            #expect(evaluator.alerts(for: [stale], rules: AlertRules(), now: now).isEmpty)
        }
    }

    @Test
    func storedMonthlyWarningsSurviveChangesInPeriodLength() throws {
        try withDefaults { defaults in
            let key = ["chatgpt", "chatgpt:one", "weekly", "percent", "2678400.0"].joined(separator: "\u{1F}")
            let cycle: [String: Any] = [
                "thresholds": [75, 90], "forecastSent": false, "wasNearlyUsedUp": true,
                "resetDate": now.addingTimeInterval(untilReset).timeIntervalSinceReferenceDate,
                "updatedAt": now.timeIntervalSinceReferenceDate
            ]
            let stored: [String: Any] = ["windows": [key: cycle], "savedResets": [String: Double]()]
            defaults.set(try JSONSerialization.data(withJSONObject: stored), forKey: "SideBarAI.quotaAlertState")

            var evaluator = QuotaAlertEvaluator(defaults: defaults)
            let current = record(label: "Monthly", used: 91, period: 30 * 86_400)
            #expect(evaluator.deliver([current], rules: thresholdsOnly).isEmpty)
            let next = record(label: "Monthly", used: 5, resetIn: untilReset + 28 * 86_400, period: 28 * 86_400)
            #expect(evaluator.deliver([next], rules: AlertRules()).map(\.title) == ["Codex monthly limit has reset"])
        }
    }

    @Test
    func stateOfTheFirstVersionStillPreventsARepeat() throws {
        try withDefaults { defaults in
            let resetSeconds = Int64(now.timeIntervalSince1970 + untilReset)
            // One entry per reset date: last week's, this week's, and a newer one without a date.
            let entries: [(reset: String, thresholds: [Int], age: TimeInterval)] = [
                (String(resetSeconds - 604_800), [75], 3_000), (String(resetSeconds), [75, 90], 2_000), ("none", [75], 1_000)
            ]
            let cycles = entries.map { entry -> (String, [String: Any]) in
                let key = ["chatgpt", "chatgpt:one", "weekly", "percent", "604800.0", entry.reset].joined(separator: "\u{1F}")
                return (Data(key.utf8).base64EncodedString(), [
                    "thresholds": entry.thresholds, "updatedAt": now.timeIntervalSinceReferenceDate - entry.age
                ])
            }
            let stored = ["cycles": Dictionary(uniqueKeysWithValues: cycles)]
            defaults.set(try JSONSerialization.data(withJSONObject: stored), forKey: "SideBarAI.quotaAlertState")

            var evaluator = QuotaAlertEvaluator(defaults: defaults)
            #expect(evaluator.deliver([record(used: 91)], rules: thresholdsOnly).isEmpty)
            #expect(evaluator.deliver([record(used: 100)], rules: thresholdsOnly).map(\.threshold) == [100])
        }
    }

    @Test
    func defaultAlertsRequestPermissionAndDeliverCurrentWarning() async throws {
        let suiteName = "SideBarAITests.QuotaDelivery.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let delivery = RecordingQuotaAlertDelivery(authorizationGranted: true)
        let window = UsageWindow(id: "weekly", label: "Weekly", used: 76, limit: 100, unit: .percent, resetDate: nil)
        let adapter = QuotaStubAdapter(
            provider: .chatgpt,
            state: .usage(UsageSnapshot(windows: [window], updatedAt: now, sourceLabel: "fixture"))
        )
        let store = UsageStore(
            adapters: [adapter],
            settings: AppSettings(defaults: defaults),
            alertDelivery: delivery
        )
        defer { store.shutdown() }
        await waitForRefresh(store)
        await settle()

        #expect(store.settings.alertsEnabled)
        #expect(delivery.authorizationRequestCount == 1)
        #expect(delivery.alerts.map(\.threshold) == [75])

        store.refresh()
        await waitForRefresh(store)
        await settle()
        #expect(delivery.alerts.map(\.threshold) == [75])
    }

    @Test
    func deniedNotificationPermissionKeepsAlertsDisabled() async throws {
        let suiteName = "SideBarAITests.QuotaDenied.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = UsageStore(
            adapters: [],
            settings: AppSettings(defaults: defaults),
            alertDelivery: RecordingQuotaAlertDelivery(authorizationGranted: false)
        )
        defer { store.shutdown() }
        await waitForRefresh(store)
        await settle()

        await store.setAlertsEnabled(true)

        #expect(!store.settings.alertsEnabled)
        #expect(store.alertMessage?.contains("System Settings") == true)
    }

    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let suiteName = "SideBarAITests.QuotaAlerts.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        try body(defaults)
    }

    private func moment(_ seconds: TimeInterval) -> String {
        now.addingTimeInterval(seconds).formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }

    private func record(
        provider: Provider = .chatgpt,
        recordID: String = "chatgpt:one",
        account: String? = nil,
        label: String = "Weekly",
        used: Double,
        resetIn seconds: TimeInterval? = nil,
        period: TimeInterval? = nil,
        savedResets: SavedResets? = nil
    ) -> ProviderRecord {
        let window = UsageWindow(
            id: "weekly", label: label, used: used, limit: 100, unit: .percent,
            resetDate: now.addingTimeInterval(seconds ?? untilReset), periodSeconds: period ?? week
        )
        return ProviderRecord(
            recordID: recordID,
            provider: provider,
            accountLabel: account,
            state: .usage(UsageSnapshot(
                windows: [window], updatedAt: now, sourceLabel: "fixture", savedResets: savedResets
            ))
        )
    }
}

private extension QuotaAlertEvaluator {
    /// Evaluates and reports every alert as delivered.
    mutating func deliver(_ records: [ProviderRecord], rules: AlertRules) -> [QuotaAlert] {
        let alerts = self.alerts(for: records, rules: rules, now: now)
        for alert in alerts {
            recordDeliverySuccess(alert, now: now)
        }
        return alerts
    }
}

private struct QuotaStubAdapter: UsageProviderAdapter {
    let provider: Provider
    let state: ProviderState

    func fetch() async -> ProviderState {
        state
    }
}

@MainActor
private final class RecordingQuotaAlertDelivery: QuotaAlertDelivering {
    var onOpen: (() -> Void)?
    let authorizationGranted: Bool
    private(set) var authorizationRequestCount = 0
    private(set) var alerts: [QuotaAlert] = []

    init(authorizationGranted: Bool) {
        self.authorizationGranted = authorizationGranted
    }

    func requestAuthorization() async -> Bool {
        authorizationRequestCount += 1
        return authorizationGranted
    }

    func deliver(_ alert: QuotaAlert) async -> Bool {
        alerts.append(alert)
        return true
    }
}
