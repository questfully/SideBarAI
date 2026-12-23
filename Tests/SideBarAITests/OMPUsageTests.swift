import Foundation
import Testing
@testable import SideBarAI

@Suite(.serialized)
@MainActor
struct OMPUsageTests {
    @Test
    func ompAccountsProduceIndependentLiveRecordsWithoutLocalCredentials() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let name = "SideBarAITests.OMPAccounts.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        // Use a separate suite and disable all automatic work outside the injected fixtures.
        defaults.set(false, forKey: "SideBarAI.quotaAlertsEnabled")
        let data = Data(#"{"reports":[{"provider":"openai-codex","metadata":{"email":"one@example.com","accountId":"chat-one","planType":"plus"},"limits":[{"id":"primary","label":"5 hours","amount":{"used":15,"limit":100,"unit":"percent"},"status":"ok"}]},{"provider":"openai-codex","metadata":{"email":"two@example.com","accountId":"chat-two","planType":"pro"},"limits":[{"id":"primary","label":"5 hours","amount":{"used":42,"limit":100,"unit":"percent"},"status":"ok"}]}]}"#.utf8)
        let source = OMPUsageSource(
            runner: StubUsageCommandRunner(data: data),
            modelUsageSource: OMPModelUsageSource(sessionsDirectory: home), cacheLifetime: 60
        )
        let store = UsageStore(
            adapters: [StubAdapter(provider: .claude, state: .unavailable(message: "fixture")),
                       StubAdapter(provider: .antigravity, state: .unavailable(message: "fixture"))],
            defaults: defaults, refreshInterval: .zero,
            codexAdaptersFactory: { try await DefaultUsageAdapters.makeCodex(ompUsageSource: source) }
        )
        defer { store.shutdown() }
        await waitForRefresh(store)
        let codexRecords = store.records(for: .chatgpt)
        #expect(codexRecords.count == 2)
        #expect(Set(codexRecords.map(\.recordID)).count == 2)
        #expect(codexRecords.allSatisfy { !$0.isActive && $0.hasUsableCredentials })
        #expect(Set(codexRecords.compactMap(\.accountLabel)) == ["one@example.com", "two@example.com"])
        #expect(Set(codexRecords.compactMap(\.planLabel)) == ["plus", "pro"])
        #expect(codexRecords.allSatisfy { if case .usage = $0.state { true } else { false } })
    }

    @Test
    func codexRediscoveryAndClaudeFetchShareOMPReportCache() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let name = "SideBarAITests.OMPSharedCache.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(false, forKey: "SideBarAI.quotaAlertsEnabled")
        try write(#"{"claudeAiOauth":{"accessToken":"fixture-token"}}"#,
                  to: home.appendingPathComponent(".claude/.credentials.json"))
        let data = Data(#"{"reports":[{"provider":"openai-codex","metadata":{"email":"owner@example.com","accountId":"account-one","planType":"plus"},"limits":[{"id":"primary","label":"5 hours","amount":{"used":15,"limit":100,"unit":"percent"},"status":"ok"}]},{"provider":"anthropic","metadata":{"email":"claude@example.com"},"limits":[]}]}"#.utf8)
        let runner = CountingUsageCommandRunner(data: data)
        let source = OMPUsageSource(
            runner: runner, modelUsageSource: OMPModelUsageSource(sessionsDirectory: home), cacheLifetime: 60
        )
        let claude = ClaudeUsageAdapter(
            http: UsageHTTPClient(session: fixtureSession([
                "/api/oauth/usage": #"{"five_hour":{"utilization":42}}"#
            ])),
            credentials: LocalCredentialReader(homeDirectoryURL: home), defaults: defaults,
            keychainReader: { _ in nil }, ompUsageSource: source
        )
        let store = UsageStore(
            adapters: [claude], defaults: defaults, refreshInterval: .zero,
            codexAdaptersFactory: { try await DefaultUsageAdapters.makeCodex(ompUsageSource: source) }
        )
        defer { store.shutdown() }
        await waitForRefresh(store)
        #expect(store.records(for: .chatgpt).count == 1)
        #expect(store.record(for: .claude)?.state.errorMessage == nil)
        #expect(await runner.callCount == 1)
        let ids = store.records.map(\.recordID)
        store.refresh()
        await waitForRefresh(store)
        #expect(store.records.map(\.recordID) == ids)
        #expect(await runner.callCount == 1)
    }

    @Test
    func ompUsageJSONMapsCodexReport() throws {
        let data = Data(
            #"""
            {"generatedAt":1788335268904,"reports":[{"provider":"openai-codex","fetchedAt":1788335266190,"limits":[{"id":"openai-codex:primary","label":"5 hours","window":{"durationMs":18000000,"resetsAt":1788339647000},"amount":{"used":74,"limit":100,"usedFraction":0.74,"unit":"percent"},"status":"ok"},{"id":"openai-codex:secondary","label":"7 days","window":{"durationMs":604800000,"resetsAt":1788747866000},"amount":{"used":18,"limit":100,"usedFraction":0.18,"unit":"percent"},"status":"ok"}],"metadata":{"planType":"plus","allowed":true,"email":"owner@example.com","accountId":"account-123"}}]}
            """#.utf8
        )
        let account = CodexAccount(
            accountKey: "active",
            accountLabel: "owner@example.com",
            email: "owner@example.com",
            isActive: true,
            chatgptAccountID: "account-123",
            planLabel: "plus"
        )

        guard let snapshot = try OMPUsageParser.parse(data).reports.first?.snapshot(for: account) else {
            Issue.record("Expected OMP Codex report to match account")
            return
        }
        #expect(snapshot.windows.count == 2)
        #expect(snapshot.windows.first?.label == "5 hours")
        #expect(snapshot.windows.first?.used == 74)
        #expect(snapshot.windows.first?.periodSeconds == 18_000)
        #expect(snapshot.windows[1].percentUsed == 18)
        #expect(snapshot.planLabel == "plus")
        #expect(snapshot.sourceLabel == "OMP usage --json")
    }

    @Test
    func ompUsageJSONKeepsWarningCodexWindow() throws {
        let data = Data(
            #"""
            {"reports":[{"provider":"openai-codex","limits":[{"id":"openai-codex:primary","label":"5 hours","window":{"durationMs":18000000,"resetsAt":1788339647000},"amount":{"used":94,"limit":100,"unit":"percent"},"status":"warning"}],"metadata":{"planType":"plus","email":"owner@example.com","accountId":"account-123"}}]}
            """#.utf8
        )
        let account = CodexAccount(
            accountKey: "active",
            accountLabel: "owner@example.com",
            email: "owner@example.com",
            isActive: true,
            chatgptAccountID: "account-123",
            planLabel: "plus"
        )

        guard let snapshot = try OMPUsageParser.parse(data).reports.first?.snapshot(for: account) else {
            Issue.record("Expected warning Codex usage report to match account")
            return
        }
        #expect(snapshot.windows.count == 1)
        #expect(snapshot.windows.first?.label == "5 hours")
        #expect(snapshot.windows.first?.used == 94)
        #expect(snapshot.windows.first?.percentUsed == 94)
    }

    @Test
    func codexAdapterUsesOMPUsageJSONOnly() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let ompData = Data(#"{"reports":[{"provider":"openai-codex","limits":[{"id":"primary","label":"5 hours","amount":{"used":74,"limit":100,"unit":"percent"},"status":"ok"}],"metadata":{"planType":"plus","email":"owner@example.com","accountId":"account-123"}}]}"#.utf8)
        let source = OMPUsageSource(
            runner: StubUsageCommandRunner(data: ompData),
            modelUsageSource: OMPModelUsageSource(sessionsDirectory: home), cacheLifetime: 60
        )
        let adapters = try await DefaultUsageAdapters.makeCodex(ompUsageSource: source)
        let adapter = try #require(adapters.first)
        guard case let .usage(snapshot) = await adapter.fetch() else {
            Issue.record("Expected OMP usage snapshot")
            return
        }
        #expect(snapshot.windows.first?.used == 74)
        #expect(snapshot.sourceLabel == "OMP usage --json")
        #expect(snapshot.planLabel == "plus")
    }

    @Test
    func ompUsageDoesNotMatchConflictingAccountIDsWithSameEmail() throws {
        let reportJSON = """
        {
          "provider": "openai-codex",
          "metadata": {
            "accountId": "account-A",
            "email": "user@example.com"
          },
          "limits": []
        }
        """
        let report = try JSONDecoder().decode(OMPUsageReport.self, from: Data(reportJSON.utf8))
        let conflictingAccount = CodexAccount(
            accountKey: "account-B",
            accountLabel: "user@example.com",
            email: "user@example.com",
            isActive: true,
            chatgptAccountID: "account-B"
        )
        #expect(report.snapshot(for: conflictingAccount) == nil)
    }

    @Test
    func ompParserSalvagesMalformedLimitsAndScalesFractionalPercentages() throws {
        let data = Data(
            #"""
            {
              "reports": [{
                "provider": "openai-codex",
                "limits": [
                  {"id": "", "label": "No ID", "amount": {"used": 10, "limit": 100, "unit": "percent"}},
                  {"id": "broken", "amount": {"used": "not-a-number", "limit": 100, "unit": "percent"}},
                  {"id": "duplicate", "label": "First", "amount": {"used": 20, "limit": 100, "unit": "percent"}},
                  {"id": "duplicate", "label": "Second", "amount": {"used": 30, "limit": 100, "unit": "percent"}},
                  {"id": "fraction", "label": "Fraction", "amount": {"usedFraction": 0.25, "limit": 1, "unit": "percent"}}
                ],
                "metadata": {"email": "owner@example.com", "accountId": "account-123"}
              }]
            }
            """#.utf8
        )
        let account = CodexAccount(
            accountKey: "active",
            accountLabel: "owner@example.com",
            email: "owner@example.com",
            isActive: true,
            chatgptAccountID: "account-123"
        )

        guard let snapshot = try OMPUsageParser.parse(data).reports.first?.snapshot(for: account) else {
            Issue.record("Expected the valid OMP limits to produce a snapshot")
            return
        }

        #expect(snapshot.windows.count == 4)
        #expect(Set(snapshot.windows.map(\.id)).count == snapshot.windows.count)
        #expect(snapshot.windows.allSatisfy { !$0.id.isEmpty })
        let fraction = snapshot.windows.first { $0.label == "Fraction" }
        #expect(fraction?.used == 25)
        #expect(fraction?.limit == 100)
        #expect(fraction?.percentUsed == 25)
    }

    @Test
    func ompParserDropsNegativeUsageButKeepsValidLimits() throws {
        let data = Data(
            #"""
            {
              "reports": [{
                "provider": "openai-codex",
                "limits": [
                  {"id": "negative-used", "amount": {"used": -1, "limit": 100, "unit": "percent"}},
                  {"id": "negative-limit", "amount": {"used": 10, "limit": -100, "unit": "percent"}},
                  {"id": "valid", "amount": {"used": 10, "limit": 100, "unit": "percent"}}
                ],
                "metadata": {"email": "owner@example.com"}
              }]
            }
            """#.utf8
        )
        let account = CodexAccount(
            accountKey: "active",
            accountLabel: "owner@example.com",
            email: "owner@example.com",
            isActive: true
        )
        let snapshot = try OMPUsageParser.parse(data).reports.first?.snapshot(for: account)
        #expect(snapshot?.windows.count == 1)
        #expect(snapshot?.windows.first?.id == "valid")
        #expect(snapshot?.windows.first?.percentUsed == 10)
    }

    @Test
    func ompAccountIDConflictOverridesMatchingEmail() throws {
        let data = Data(
            #"""
            {
              "reports": [{
                "provider": "openai-codex",
                "limits": [{"id": "primary", "amount": {"used": 10, "limit": 100, "unit": "percent"}}],
                "metadata": {"email": "owner@example.com", "accountId": "other-account"}
              }]
            }
            """#.utf8
        )
        let account = CodexAccount(
            accountKey: "active",
            accountLabel: "owner@example.com",
            email: "owner@example.com",
            isActive: true,
            chatgptAccountID: "account-123"
        )

        let snapshot = try OMPUsageParser.parse(data).reports.first?.snapshot(for: account)
        #expect(snapshot == nil)
    }
}
