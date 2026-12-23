import Foundation
import Testing
@testable import SideBarAI

struct OMPUsageTests {
    /// Codex, Claude and a provider this app does not know, in OMP's own format.
    private static let document = #"""
    {"generatedAt":1798049894765,"reports":[
      {"provider":"openai-codex","fetchedAt":1798049877270,
       "limits":[
        {"id":"openai-codex:primary","label":"7 days","scope":{"provider":"openai-codex","windowId":"7d","shared":true},"window":{"id":"7d","label":"7 days","durationMs":604800000,"resetsAt":1798327042000},"amount":{"used":70,"limit":100,"usedFraction":0.7,"unit":"percent"},"status":"warning"},
        {"id":"openai-codex:secondary","label":"1 hour","scope":{"windowId":"1h"},"window":{"id":"1h","label":"1 hour","durationMs":0},"amount":{"used":0,"limit":100,"usedFraction":0,"unit":"percent"},"status":"ok"}],
       "resetCredits":{"availableCount":0},
       "metadata":{"accountId":"codex-one","email":"owner@example.com","orgId":"codex-org","orgName":"prolite","planType":"prolite","credentialId":1}},
      {"provider":"anthropic","fetchedAt":1798049894029,
       "limits":[
        {"id":"anthropic:5h","label":"Claude 5 Hour","window":{"id":"5h","durationMs":18000000,"resetsAt":1798067400000},"amount":{"used":12,"limit":100,"usedFraction":0.12,"unit":"percent"}},
        {"id":"anthropic:7d","label":"Claude 7 Day","window":{"id":"7d","durationMs":604800000,"resetsAt":1798653600000},"amount":{"used":30,"limit":100,"unit":"percent"}},
        {"id":"anthropic:7d:fable","label":"Claude 7 Day (Fable)","scope":{"tier":"fable"},"window":{"id":"7d","durationMs":604800000,"resetsAt":1798653600000},"amount":{"used":4,"limit":100,"usedFraction":0.04,"unit":"percent"}},
        {"id":"anthropic:extra","label":"Claude Extra Usage","scope":{"windowId":"extra"},"amount":{"used":12.4,"limit":50,"usedFraction":0.248,"unit":"usd"}}],
       "metadata":{"accountId":"claude-one","email":"owner@example.com","orgId":"claude-org","subscriptionPlan":"Max 5x","credentialId":9},
       "resetCredits":{"availableCount":2,"redeemableCount":1,"credits":[
         {"id":"a","remainingCount":1,"usable":true,"expiresAt":"2026-12-25T07:59:00.000Z","status":"available"},
         {"id":"b","remainingCount":0,"usable":false,"expiresAt":"2026-12-24T07:59:00.000Z","status":"redeemed"},
         {"id":"c","remainingCount":1,"usable":false,"expiresAt":"2026-12-24T08:59:00.000Z","status":"unavailable"}]}},
      {"provider":"new-thing","fetchedAt":1798049894029,
       "limits":[{"id":"credits","label":"Monthly Credits","amount":{"used":30,"limit":120,"unit":"credits"}}],
       "metadata":{"accountId":77,"credentialId":12}}]}
    """#

    @Test
    func oneDocumentCoversEveryProvider() async throws {
        let source = source(Self.document)
        let accounts = try await source.accounts()
        #expect(Set(accounts.map(\.provider)) == [.claude, .chatgpt, Provider(rawValue: "new-thing")])

        let codex = try #require(accounts.first { $0.provider == .chatgpt })
        #expect(codex.planLabel == "prolite")
        // The same e-mail at another provider does not make the workspace name necessary.
        #expect(codex.label == "owner@example.com")
        #expect(codex.localOwners.isSuperset(of: ["cred:openai-codex:1", "chatgpt:codex-one"]))
        let codexUsage = try #require(try await source.snapshot(for: codex))
        #expect(codexUsage.windows.map(\.label) == ["Weekly"])
        #expect(codexUsage.windows.first?.percentUsed == 70)
        #expect(codexUsage.windows.first?.resetDate == Date(timeIntervalSince1970: 1_798_327_042))
        #expect(codexUsage.savedResets == nil)
        #expect(codexUsage.updatedAt == Date(timeIntervalSince1970: 1_798_049_877.27))

        let claude = try #require(accounts.first { $0.provider == .claude })
        #expect(claude.recordID.hasPrefix("claude:omp-"))
        #expect(claude.planLabel == "Max 5x")
        #expect(claude.localOwners.contains("cred:anthropic:9"))
        let claudeUsage = try #require(try await source.snapshot(for: claude))
        #expect(claudeUsage.windows.map(\.label) == ["5-hour", "Weekly", "Weekly · Fable", "Extra usage"])
        #expect(claudeUsage.windows.first?.periodSeconds == 18_000)
        #expect(claudeUsage.planLabel == "Max 5x")
        #expect(claudeUsage.sourceLabel == "OMP")
        let extra = try #require(claudeUsage.windows.last)
        #expect(extra.unit == .currency)
        #expect(extra.used == 12.4)
        #expect(extra.limit == 50)
        let expiry = try #require(UsageDateParser.iso8601("2026-12-25T07:59:00Z"))
        #expect(claudeUsage.savedResets == SavedResets(count: 1, expiresAt: expiry))

        let unknown = try #require(accounts.first { $0.provider.rawValue == "new-thing" })
        // Its account ID is unreadable, so the stored credential identifies it.
        #expect(unknown.recordID == "new-thing:omp-12")
        #expect(unknown.label == nil)
        let credits = try #require(try await source.snapshot(for: unknown)?.windows.first)
        #expect(credits.label == "Monthly credits")
        #expect(credits.unit == .percent)
        #expect(credits.percentUsed == 25)
    }

    @Test
    func discoveryAndEveryCardShareOneCommandRun() async throws {
        let runner = CountingUsageCommandRunner(data: Data(Self.document.utf8))
        let source = OMPUsageSource(runner: runner, cacheLifetime: 60)
        let adapters = try await DefaultUsageAdapters.ompAdapters(source, claudeLogins: [])
        for adapter in adapters {
            #expect(await adapter.fetch().snapshot != nil)
        }
        #expect(adapters.count == 3)
        #expect(await runner.callCount == 1)
    }

    @Test
    func claudeAccountOfAClaudeCodeLoginIsNotListedTwice() async throws {
        let source = source(Self.document)
        func providers(coveredBy organizationID: String?) async throws -> Set<Provider> {
            let login = ClaudeLogin(accountID: "claude-one", organizationID: organizationID, email: nil, planLabel: nil)
            return Set(try await DefaultUsageAdapters.ompAdapters(source, claudeLogins: [login]).map(\.provider))
        }
        #expect(try await !providers(coveredBy: "claude-org").contains(.claude))
        #expect(try await providers(coveredBy: "other-org").contains(.claude))
        #expect(try await source.claudeAccount(accountID: "claude-one", organizationID: "claude-org") != nil)
        #expect(try await source.claudeAccount(accountID: "claude-one", organizationID: nil) == nil)
    }

    @Test
    func disabledClaudeAccountOfAClaudeCodeLoginIsNotListed() async throws {
        let source = source(#"{"reports":[],"disabledCredentials":[{"id":7,"provider":"anthropic","accountId":"claude-one","orgId":"claude-org"}]}"#)
        let login = ClaudeLogin(accountID: "claude-one", organizationID: "claude-org", email: nil, planLabel: nil)
        #expect(try await DefaultUsageAdapters.ompAdapters(source, claudeLogins: [login]).isEmpty)
    }

    @Test
    func workspaceNameAppearsOnlyWhenAccountsWouldLookTheSame() async throws {
        let accounts = try await source(#"""
        {"reports":[
          {"provider":"openai-codex","metadata":{"accountId":"a","email":"two@example.com","orgId":"o1","orgName":"Team"}},
          {"provider":"openai-codex","metadata":{"accountId":"b","email":"Two@example.com","orgId":"o2","projectId":"p"}},
          {"provider":"openai-codex","metadata":{"accountId":"c","email":"one@example.com","orgId":"o3","orgName":"Alone"}},
          {"provider":"openai-codex","metadata":{"accountId":"no-mail"}}]}
        """#).accounts()
        #expect(Set(accounts.map(\.label)) == ["two@example.com · Team", "two@example.com · o2 · p", "one@example.com", "no-mail"])
    }

    @Test
    func disabledLoginAsksForSignInUntilItIsOld() async throws {
        let now = Date().timeIntervalSince1970 * 1_000
        let day = 86_400_000.0
        let source = source("""
        {"reports":[],"disabledCredentials":[
          {"id":7,"provider":"anthropic","email":"recent@example.com","disabledAtMs":\(now - 2 * day)},
          {"id":8,"provider":"anthropic","email":"undated@example.com"},
          {"id":9,"provider":"anthropic","email":"old@example.com","disabledAtMs":\(now - 31 * day)},
          {"id":10}]}
        """)
        let adapters = try await DefaultUsageAdapters.ompAdapters(source, claudeLogins: [])
        #expect(Set(adapters.map(\.accountLabel)) == ["recent@example.com", "undated@example.com"])
        for adapter in adapters {
            let problem = try #require(await adapter.fetch().problem)
            #expect(problem.kind == .signIn)
            #expect(problem.command == "omp")
        }
    }

    @Test
    func workingLoginBeatsADisabledOneOfTheSameAccount() async throws {
        let source = source(#"""
        {"reports":[{"provider":"anthropic","limits":[{"id":"5h","amount":{"used":5,"limit":100,"unit":"percent"}}],
          "metadata":{"accountId":"a","email":"owner@example.com","credentialId":9}}],
         "disabledCredentials":[{"id":7,"provider":"anthropic","accountId":"a","email":"Owner@example.com"}]}
        """#)
        let accounts = try await source.accounts()
        #expect(accounts.count == 1)
        let account = try #require(accounts.first)
        #expect(!account.isDisabled)
        #expect(account.localOwners.isSuperset(of: ["cred:anthropic:7", "cred:anthropic:9"]))
        #expect(try await source.snapshot(for: account)?.windows.first?.used == 5)
    }

    @Test
    func malformedLimitsAreLeftOutAndTheRestIsKept() async throws {
        let windows = try await windows(#"""
        {"id":"","label":"No ID","amount":{"used":10,"limit":100,"unit":"percent"}},
        {"id":"broken","amount":{"used":"not-a-number","limit":100,"unit":"percent"}},
        {"id":"negative-used","amount":{"used":-1,"limit":100,"unit":"percent"}},
        {"id":"negative-limit","amount":{"used":10,"limit":-100,"unit":"percent"}},
        {"id":"no-amount","label":"Nothing"},
        null,
        {"id":"duplicate","label":"First","amount":{"used":20,"limit":100,"unit":"percent"}},
        {"id":"duplicate","label":"Second","amount":{"used":30,"limit":100,"unit":"percent"}},
        {"id":"fraction","label":"Fraction","amount":{"usedFraction":0.25,"limit":1,"unit":"percent"}},
        {"id":"of-one","label":"Of one","amount":{"used":0.5,"limit":1,"unit":"percent"}}
        """#)
        #expect(windows.map(\.label) == ["No ID", "First", "Second", "Fraction", "Of one"])
        #expect(windows.map(\.percentUsed) == [10, 20, 30, 25, 50])
        #expect(Set(windows.map(\.id)).count == windows.count)
        #expect(windows.allSatisfy { !$0.id.isEmpty })
    }

    @Test
    func zeroUseIsNotAPlaceholderWithoutAnExplicitZeroDuration() async throws {
        let windows = try await windows(#"""
        {"id":"extra","amount":{"used":0,"limit":50,"unit":"currency"}},
        {"id":"placeholder","window":{"durationMs":0},"amount":{"used":0,"limit":100,"unit":"percent"}}
        """#)
        #expect(windows.map(\.id) == ["extra"])
        #expect(windows.first?.percentUsed == 0)
    }

    @Test
    func countsStayRawOnlyWithALimit() async throws {
        let windows = try await windows(#"""
        {"id":"tokens","amount":{"used":500,"limit":2000,"unit":"tokens"}},
        {"id":"requests","amount":{"used":3,"limit":10,"usedFraction":0.3,"unit":"requests"}},
        {"id":"share","amount":{"used":3,"usedFraction":0.5,"unit":"requests"}},
        {"id":"endless","amount":{"used":3,"unit":"requests"}},
        {"id":"power","amount":{"used":1,"limit":4,"unit":"kwh"}}
        """#)
        #expect(windows.map(\.id) == ["tokens", "requests", "share", "power"])
        #expect(windows.map(\.unit) == [.tokens, .requests, .percent, .percent])
        #expect(windows.map(\.used) == [500, 3, 50, 25])
        #expect(windows.map(\.limit) == [2000, 10, 100, 100])
    }

    @Test
    func windowsOfTheSamePeriodStayDistinguishable() async throws {
        let windows = try await windows(#"""
        {"id":"a","label":"Gemini 3 Pro 5h","window":{"durationMs":18000000},"amount":{"usedFraction":0.1}},
        {"id":"b","label":"Gemini 3 Flash 5h","window":{"durationMs":18000000},"amount":{"usedFraction":0.2}},
        {"id":"c","label":"Grok Build (Weekly)","window":{"durationMs":604800000},"amount":{"usedFraction":0.3}}
        """#)
        #expect(windows.map(\.label) == ["Gemini 3 Pro 5h", "Gemini 3 Flash 5h", "Weekly"])
    }

    @Test
    func savedResetsFallBackToAvailableCredits() async throws {
        let available = try await snapshot(resetCredits: #"""
        {"availableCount":2,"credits":[
          {"expiresAt":"2027-02-01T00:00:00Z","status":"available","remainingCount":1},
          {"expiresAt":"2027-01-15T08:00:00Z","status":"available","remainingCount":1},
          {"expiresAt":"2027-01-01T00:00:00Z","status":"available","remainingCount":0}]}
        """#)
        #expect(available.savedResets == SavedResets(count: 2, expiresAt: Date(timeIntervalSince1970: 1_800_000_000)))
        let none = try await snapshot(resetCredits: #"{"availableCount":2,"redeemableCount":0}"#)
        #expect(none.savedResets == nil)
    }

    @Test
    func unknownProvidersGetAStableNameColorAndSymbol() {
        let unknown = Provider(ompID: "New-Thing")
        #expect(unknown.rawValue == "new-thing")
        #expect(unknown.displayName == "New Thing")
        #expect(unknown.colorHex == "#5B8DEF")
        #expect(Provider(ompID: "acme").colorHex == "#8A9A3B")
        #expect(unknown.systemImage == "n.circle.fill")
        #expect(Provider(ompID: "openai-codex") == .chatgpt)
        #expect(Provider(ompID: "anthropic") == .claude)
        #expect(Provider(ompID: "google-antigravity") == .antigravity)
        #expect(Provider(ompID: "github-copilot").displayName == "GitHub Copilot")
    }

    private func source(_ json: String) -> OMPUsageSource {
        OMPUsageSource(runner: StubUsageCommandRunner(data: Data(json.utf8)), cacheLifetime: 60)
    }

    private func windows(_ limits: String) async throws -> [UsageWindow] {
        try await snapshot(limits: limits).windows
    }

    private func snapshot(
        limits: String = #"{"id":"5h","amount":{"used":5,"limit":100,"unit":"percent"}}"#,
        resetCredits: String = "null"
    ) async throws -> UsageSnapshot {
        let source = source("""
        {"reports":[{"provider":"new-thing","metadata":{"email":"owner@example.com"},
          "limits":[\(limits)],"resetCredits":\(resetCredits)}]}
        """)
        let account = try #require(try await source.accounts().first)
        return try #require(try await source.snapshot(for: account))
    }
}
