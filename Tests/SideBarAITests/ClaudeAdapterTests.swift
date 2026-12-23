import Foundation
import os
import Testing
@testable import SideBarAI

@Suite(.serialized)
@MainActor
struct ClaudeAdapterTests {
    private static let keychainKey = "SideBarAI.claudeKeychainAccessEnabled"
    private static let usagePath = "/api/oauth/usage"
    private static let usage = #"{"five_hour":{"utilization":42,"resets_at":"2030-01-01T00:00:00Z"}}"#
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test
    func missingClaudeCodeIsNotInstalled() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let (settings, suite) = try makeSettings()
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let adapter = keychainAdapter(home: home, defaults: settings.defaults, recorder: KeychainReaderRecorder(data: nil))

        let problem = await adapter.fetch().problem
        #expect(problem?.kind == .notInstalled)
        // A command that is not there yet is no help.
        #expect(problem?.command == nil)

        try write("{}", to: home.appendingPathComponent(".claude.json"))
        #expect(await adapter.fetch().problem?.kind == .keychain)
    }

    @Test
    func expiredFileLoginAsksToRenewIt() async throws {
        let home = try makeClaudeHome(credentials: #"{"claudeAiOauth":{"accessToken":"expired-token","expiresAt":1}}"#)
        defer { try? FileManager.default.removeItem(at: home) }
        let adapter = ClaudeUsageAdapter(credentials: LocalCredentialReader(homeDirectoryURL: home))

        let problem = await adapter.fetch().problem
        #expect(problem?.kind == .signIn)
        #expect(problem?.message.contains("expired") == true)
        #expect(problem?.command == "claude")
    }

    @Test
    func explicitClaudeKeychainAuthorizationEnablesLaterNoninteractiveFetch() async throws {
        let home = try makeClaudeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let (settings, suite) = try makeSettings()
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let recorder = KeychainReaderRecorder(data: Self.keychainLogin)
        let adapter = keychainAdapter(home: home, defaults: settings.defaults, recorder: recorder)

        #expect(adapter.authorizeKeychainAccess())
        #expect(settings.defaults.bool(forKey: Self.keychainKey))
        #expect(await adapter.fetch().snapshot?.windows.first?.percentUsed == 42)
        #expect(await adapter.fetch().snapshot != nil)
        #expect(recorder.values == [true])
    }

    @Test
    func persistedClaudeKeychainAccessReadsSilently() async throws {
        let home = try makeClaudeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let (settings, suite) = try makeSettings(seed: [Self.keychainKey: true])
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let recorder = KeychainReaderRecorder(data: Self.keychainLogin)
        let adapter = keychainAdapter(home: home, defaults: settings.defaults, recorder: recorder)

        #expect(adapter.keychainAccessEnabled)
        #expect(!adapter.keychainAccessAuthorizedForRun)
        #expect(await adapter.fetch().snapshot != nil)
        #expect(adapter.keychainAccessAuthorizedForRun)
        #expect(!recorder.values.isEmpty)
        #expect(recorder.values.allSatisfy { !$0 })
    }

    @Test(arguments: [
        [#"{"oauthAccount":{"accountUuid":"another","organizationUuid":"org"}}"#],
        [#"{"oauthAccount":{"accountUuid":"one","organizationUuid":"another"}}"#],
        ["{}", #"{"oauthAccount":{"accountUuid":"another","organizationUuid":"org"}}"#]
    ])
    func switchingLoginReadsTheNewKeychainItem(logins: [String]) async throws {
        let home = try makeClaudeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let (settings, suite) = try makeSettings(seed: [Self.keychainKey: true])
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let recorder = KeychainReaderRecorder(data: Self.keychainLogin)
        let adapter = keychainAdapter(home: home, defaults: settings.defaults, recorder: recorder)
        let file = home.appendingPathComponent(".claude.json")
        try write(#"{"oauthAccount":{"accountUuid":"one","organizationUuid":"org"}}"#, to: file)
        #expect(await adapter.fetch().snapshot != nil)
        for login in logins {
            try write(login, to: file)
            #expect(await adapter.fetch().snapshot != nil)
        }
        #expect(recorder.values == [false, false])
    }

    @Test
    func aKeychainReadForTheAccountBeforeIsDropped() async throws {
        let home = try makeClaudeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let (settings, suite) = try makeSettings(seed: [Self.keychainKey: true])
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let file = home.appendingPathComponent(".claude.json")
        try write(#"{"oauthAccount":{"accountUuid":"one"}}"#, to: file)
        let data = Self.keychainLogin
        let running = OSAllocatedUnfairLock<ClaudeUsageAdapter?>(initialState: nil)
        let adapter = ClaudeUsageAdapter(
            http: UsageHTTPClient(session: fixtureSession([Self.usagePath: Self.usage])),
            credentials: LocalCredentialReader(homeDirectoryURL: home),
            defaults: settings.defaults,
            keychainReader: { _ in
                // Another account signs in, and a newer check notices, while this one still reads.
                try write(#"{"oauthAccount":{"accountUuid":"another"}}"#, to: file)
                _ = running.withLock { $0 }?.login()
                return data
            }
        )
        running.withLock { $0 = adapter }
        #expect(await adapter.fetch().snapshot == nil)
        #expect(!adapter.keychainAccessAuthorizedForRun)
        #expect(await adapter.fetch().snapshot != nil)
    }

    @Test
    func authorizingRightAfterAnAccountSwitchKeepsWhatWasRead() async throws {
        let home = try makeClaudeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let (settings, suite) = try makeSettings()
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let file = home.appendingPathComponent(".claude.json")
        try write(#"{"oauthAccount":{"accountUuid":"one"}}"#, to: file)
        let data = Self.keychainLogin
        let adapter = ClaudeUsageAdapter(
            http: UsageHTTPClient(session: fixtureSession([Self.usagePath: Self.usage])),
            credentials: LocalCredentialReader(homeDirectoryURL: home),
            defaults: settings.defaults,
            // Allowed once, not always.
            keychainReader: { allowInteraction in allowInteraction ? data : nil }
        )
        #expect(await adapter.fetch().problem?.kind == .keychain)
        try write(#"{"oauthAccount":{"accountUuid":"another"}}"#, to: file)
        #expect(adapter.authorizeKeychainAccess())
        #expect(await adapter.fetch().snapshot != nil)
    }

    @Test
    func disablingDuringReadDiscardsTheResult() async throws {
        let home = try makeClaudeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let (settings, suite) = try makeSettings(seed: [Self.keychainKey: true])
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let key = Self.keychainKey
        let data = Self.keychainLogin
        let adapter = ClaudeUsageAdapter(
            http: UsageHTTPClient(session: fixtureSession([Self.usagePath: Self.usage])),
            credentials: LocalCredentialReader(homeDirectoryURL: home),
            defaults: settings.defaults,
            keychainReader: { _ in
                UserDefaults(suiteName: suite)?.set(false, forKey: key)
                return data
            }
        )
        #expect(await adapter.fetch().problem?.kind == .keychain)
        #expect(!adapter.keychainAccessAuthorizedForRun)
    }

    @Test(arguments: [-128, -25293])
    func refusalPersistsUntilThatLoginIsAuthorized(code: Int) async throws {
        let home = try makeClaudeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let (settings, suite) = try makeSettings()
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let denied = ClaudeUsageAdapter(
            credentials: LocalCredentialReader(homeDirectoryURL: home),
            defaults: settings.defaults,
            keychainReader: { _ in throw NSError(domain: NSOSStatusErrorDomain, code: code) }
        )
        #expect(!denied.authorizeKeychainAccess())
        denied.disableKeychainAccess()
        let data = Self.keychainLogin
        let other = ClaudeUsageAdapter(
            credentials: LocalCredentialReader(homeDirectoryURL: home),
            defaults: settings.defaults,
            configDirectory: ".claude-other",
            keychainReader: { _ in data }
        )
        #expect(other.authorizeKeychainAccess())
        let recorder = KeychainReaderRecorder(data: data)
        let adapter = keychainAdapter(home: home, defaults: settings.defaults, recorder: recorder)
        #expect(await adapter.fetch().problem?.kind == .keychain)
        #expect(recorder.values.isEmpty)
        #expect(adapter.authorizeKeychainAccess())
        let reopened = keychainAdapter(home: home, defaults: settings.defaults, recorder: recorder)
        #expect(await reopened.fetch().snapshot != nil)
        #expect(recorder.values == [true, false])
    }

    @Test
    func discoveryRecognizesOnlySignedInSettingsFiles() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try write(#"{"oauthAccount":{"accountUuid":"one"}}"#, to: home.appendingPathComponent(".claude-work/.claude.json"))
        try write(#"{"oauthAccount":{}}"#, to: home.appendingPathComponent(".claude-empty/.claude.json"))
        #expect(ClaudeUsageAdapter.discoverConfigDirectories(homeDirectoryURL: home) == [".claude", ".claude-work"])
    }

    @Test
    func signInQuotesShellCharactersInTheFolderName() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let (settings, suite) = try makeSettings()
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let name = ".claude-team's $(date)"
        try write("{}", to: home.appendingPathComponent("\(name)/.credentials.json"))
        let adapter = ClaudeUsageAdapter(
            credentials: LocalCredentialReader(homeDirectoryURL: home),
            defaults: settings.defaults,
            configDirectory: name
        )
        #expect(await adapter.fetch().problem?.command == #"CLAUDE_CONFIG_DIR=~/'.claude-team'\''s $(date)' claude"#)
    }

    @Test
    func deniedSilentClaudeKeychainReadRequiresExplicitAuthorization() async throws {
        let home = try makeClaudeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let (settings, suite) = try makeSettings(seed: [Self.keychainKey: true])
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let recorder = KeychainReaderRecorder(data: nil)
        let adapter = keychainAdapter(home: home, defaults: settings.defaults, recorder: recorder)

        #expect(await adapter.fetch().problem?.kind == .keychain)
        #expect(recorder.values.allSatisfy { !$0 })
    }

    @Test
    func disablingClaudeKeychainAccessPreventsFurtherReads() async throws {
        let home = try makeClaudeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let (settings, suite) = try makeSettings()
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let recorder = KeychainReaderRecorder(data: Self.keychainLogin)
        let store = UsageStore(
            adapters: [keychainAdapter(home: home, defaults: settings.defaults, recorder: recorder)],
            settings: settings
        )
        defer { store.shutdown() }
        await waitForRefresh(store)
        #expect(!store.claudeKeychainAuthorized)

        store.authorizeClaudeKeychain()
        await waitForRefresh(store)
        #expect(store.claudeKeychainEnabled)
        #expect(store.claudeKeychainAuthorized)

        store.disableClaudeKeychain()
        await waitForRefresh(store)
        #expect(store.records.first?.state.problem?.kind == .keychain)
        #expect(recorder.values == [true])
        #expect(!store.claudeKeychainEnabled)
        #expect(!store.claudeKeychainAuthorized)
        #expect(!settings.defaults.bool(forKey: Self.keychainKey))
    }

    @Test
    func claudeKeychainRequiresExplicitOptIn() async throws {
        let home = try makeClaudeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let (settings, suite) = try makeSettings()
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let recorder = KeychainReaderRecorder(data: Self.keychainLogin)
        let adapter = keychainAdapter(home: home, defaults: settings.defaults, recorder: recorder)

        #expect(await adapter.fetch().problem?.kind == .keychain)
        #expect(recorder.values.isEmpty)
    }

    @Test
    func failedExplicitClaudeKeychainAuthorizationNeverPromptsAgain() async throws {
        let home = try makeClaudeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let (settings, suite) = try makeSettings(seed: [Self.keychainKey: true])
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let recorder = KeychainReaderRecorder(data: nil)
        let adapter = keychainAdapter(home: home, defaults: settings.defaults, recorder: recorder)

        #expect(!adapter.authorizeKeychainAccess())
        _ = await adapter.fetch()
        _ = await adapter.fetch()
        #expect(recorder.values.first == true)
        #expect(recorder.values.dropFirst().allSatisfy { !$0 })
    }

    @Test
    func expiredClaudeKeychainCredentialsDoNotAuthorizeExplicitAccess() async throws {
        let home = try makeClaudeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let (settings, suite) = try makeSettings()
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let recorder = KeychainReaderRecorder(
            data: Data(#"{"claudeAiOauth":{"accessToken":"fixture-token","expiresAt":1}}"#.utf8)
        )
        let store = UsageStore(
            adapters: [keychainAdapter(home: home, defaults: settings.defaults, recorder: recorder)],
            settings: settings
        )
        defer { store.shutdown() }
        await waitForRefresh(store)

        store.authorizeClaudeKeychain()
        await waitForRefresh(store)
        #expect(recorder.values == [true])
        #expect(!store.claudeKeychainEnabled)
        #expect(!store.claudeKeychainAuthorized)
        #expect(store.claudeKeychainMessage?.contains("expired") == true)
        #expect(store.records.first?.state.problem?.kind == .keychain)
    }

    @Test
    func unauthorizedClaudeKeychainCredentialsReenableExplicitAuthorization() async throws {
        let home = try makeClaudeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let (settings, suite) = try makeSettings()
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let recorder = KeychainReaderRecorder(data: Self.keychainLogin)
        let store = UsageStore(
            adapters: [keychainAdapter(
                home: home,
                defaults: settings.defaults,
                recorder: recorder,
                session: fixtureSession([Self.usagePath: "{}"], statusCodes: [Self.usagePath: 401])
            )],
            settings: settings
        )
        defer { store.shutdown() }
        await waitForRefresh(store)

        store.authorizeClaudeKeychain()
        await waitForRefresh(store)
        #expect(recorder.values == [true])
        #expect(store.claudeKeychainEnabled)
        #expect(!store.claudeKeychainAuthorized)
        #expect(store.claudeKeychainMessage?.contains("Choose Use Keychain") == true)
        #expect(store.records.first?.state.problem?.kind == .signIn)
    }

    @Test
    func claudeAdapterDoesNotResendRejectedToken() async throws {
        let home = try makeClaudeHome(credentials: #"{"claudeAiOauth":{"accessToken":"revoked-token"}}"#)
        defer { try? FileManager.default.removeItem(at: home) }
        let session = fixtureSession([Self.usagePath: "{}"], statusCodes: [Self.usagePath: 401])
        let adapter = ClaudeUsageAdapter(
            http: UsageHTTPClient(session: session),
            credentials: LocalCredentialReader(homeDirectoryURL: home)
        )
        _ = await adapter.fetch()
        #expect(await adapter.fetch().problem?.kind == .signIn)
        #expect(FixtureURLProtocol.authorizationHeaders(of: session) == ["Bearer revoked-token"])

        try write(
            #"{"claudeAiOauth":{"accessToken":"rotated-token"}}"#,
            to: home.appendingPathComponent(".claude/.credentials.json")
        )
        _ = await adapter.fetch()
        #expect(FixtureURLProtocol.authorizationHeaders(of: session) == ["Bearer revoked-token", "Bearer rotated-token"])
    }

    @Test
    func modelLimitsComeFromRowsAndTopLevelLimitsWin() async throws {
        let snapshot = try #require(try await directReading("""
        {"five_hour":{"utilization":12.0,"resets_at":"2030-01-01T00:00:00.123+00:00"},"seven_day":null,
         "seven_day_opus":{"utilization":19},"seven_day_sonnet":null,
         "limits":[null,"malformed",{"kind":"session","percent":99},{"kind":"weekly_all","percent":3,"is_active":false},
          {"kind":"weekly_scoped","percent":4,"resets_at":"2030-01-07T00:00:00Z","scope":{"model":{"display_name":"Fable"}}},
          {"kind":"weekly_scoped","percent":5,"scope":{"model":{"display_name":"Big Model 2.0"}}},
          {"kind":"weekly_scoped","percent":88,"scope":{"model":{"display_name":"Opus"}}},
          {"kind":"weekly_scoped","percent":6,"scope":null},{"kind":"unknown","percent":7}]}
        """))

        #expect(snapshot.windows.map(\.id) == [
            "anthropic:5h", "anthropic:7d", "anthropic:7d:opus", "anthropic:7d:fable", "anthropic:7d:big-model-2-0"
        ])
        #expect(snapshot.windows.map(\.label) == [
            "5-hour", "Weekly", "Weekly · Opus", "Weekly · Fable", "Weekly · Big Model 2.0"
        ])
        #expect(snapshot.windows.map(\.percentUsed) == [12, 3, 19, 4, 5])
        #expect(snapshot.windows.map(\.periodSeconds) == [18_000, 604_800, 604_800, 604_800, 604_800])
        #expect(snapshot.windows[3].resetDate == UsageDateParser.iso8601("2030-01-07T00:00:00Z"))
        #expect(snapshot.sourceLabel == "Claude Code")
    }

    @Test
    func extraUsageIsShownInDollars() async throws {
        let snapshot = try #require(try await directReading(
            #"{"five_hour":{"utilization":1},"extra_usage":{"is_enabled":true,"monthly_limit":5000,"used_credits":1240,"decimal_places":2,"currency":"USD"}}"#
        ))
        let extra = try #require(snapshot.windows.last)
        #expect(extra.id == "anthropic:extra")
        #expect(extra.label == "Extra usage")
        #expect(extra.unit == .currency)
        #expect(extra.used == 12.4)
        #expect(extra.limit == 50)
    }

    @Test(arguments: [
        #"{"is_enabled":false,"monthly_limit":5000,"used_credits":1240,"currency":"USD"}"#,
        #"{"is_enabled":true,"monthly_limit":null,"used_credits":1240,"currency":"USD"}"#,
        #"{"is_enabled":true,"monthly_limit":0,"used_credits":1240,"currency":"USD"}"#,
        #"{"is_enabled":true,"monthly_limit":5000,"used_credits":1240,"currency":"EUR"}"#
    ])
    func extraUsageWithoutAUsableLimitIsLeftOut(extra: String) async throws {
        let snapshot = try #require(try await directReading(#"{"five_hour":{"utilization":1},"extra_usage":\#(extra)}"#))
        #expect(snapshot.windows.map(\.id) == ["anthropic:5h"])
    }

    @Test(arguments: [
        ("claude_max", "default_claude_max_5x", "Max 5x"),
        ("claude_max", "default_claude_max_20x", "Max 20x"),
        ("claude_pro", "default_claude_ai", "Pro"),
        ("claude_team", "default_claude_max_5x", "Team 5x"),
        ("claude_enterprise", "", "Enterprise"),
        ("something_new", "default_claude_max_5x", "Max 5x"),
        ("something_new", "default_claude_ai", nil)
    ] as [(String, String, String?)])
    func planLabelComesFromTheLoginFile(type: String, tier: String, expected: String?) throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try write(
            #"{"oauthAccount":{"accountUuid":"claude-one","organizationType":"\#(type)","organizationRateLimitTier":"\#(tier)"}}"#,
            to: home.appendingPathComponent(".claude.json")
        )
        let adapter = ClaudeUsageAdapter(credentials: LocalCredentialReader(homeDirectoryURL: home))
        #expect(adapter.login() == ClaudeLogin(
            accountID: "claude-one", organizationID: nil, email: nil, planLabel: expected
        ))
        #expect(adapter.planLabel == expected)
    }

    @Test
    func loginFileIsReadAgainOnlyAfterAChange() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appendingPathComponent(".claude-personal/.claude.json")
        func save(email: String, modified: Date) throws {
            try write(#"{"oauthAccount":{"accountUuid":"claude-one","emailAddress":"\#(email)"}}"#, to: file)
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
        }
        try save(email: "one@example.com", modified: Self.now)
        let adapter = ClaudeUsageAdapter(
            credentials: LocalCredentialReader(homeDirectoryURL: home),
            configDirectory: ".claude-personal"
        )
        #expect(adapter.accountLabel == "personal")
        #expect(adapter.login()?.email == "one@example.com")
        #expect(adapter.accountLabel == "one@example.com")

        // Same size and time: the cached login stays.
        try save(email: "two@example.com", modified: Self.now)
        #expect(adapter.login()?.email == "one@example.com")
        try save(email: "two@example.com", modified: Self.now.addingTimeInterval(1))
        #expect(adapter.login()?.email == "two@example.com")

        try FileManager.default.removeItem(at: file)
        #expect(adapter.login() == nil)
        #expect(adapter.accountLabel == "personal")
    }

    @Test
    func ompReadingOfTheSameAccountNeedsNoRequest() async throws {
        let home = try makeSignedInHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let session = fixtureSession([Self.usagePath: Self.usage])
        let adapter = ompAdapter(home: home, session: session, output: ompReport(ageInMinutes: 5))
        #expect(adapter.localOwners == ["claude:.claude"])

        let snapshot = try #require(await adapter.fetch().snapshot)
        #expect(snapshot.sourceLabel == "OMP")
        #expect(snapshot.windows.first?.percentUsed == 8)
        #expect(snapshot.planLabel == "Max 5x")
        #expect(FixtureURLProtocol.authorizationHeaders(of: session).isEmpty)
        #expect(adapter.localOwners.isSuperset(of: ["claude:.claude", "cred:anthropic:9"]))
    }

    @Test(arguments: [
        ompReport(ageInMinutes: 5, organization: "other-org"),
        ompReport(ageInMinutes: 16),
        "not json"
    ])
    func otherStaleOrFailedOMPReadingsFallBackToTheDirectRequest(output: String) async throws {
        let home = try makeSignedInHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let session = fixtureSession([Self.usagePath: Self.usage])

        let snapshot = try #require(await ompAdapter(home: home, session: session, output: output).fetch().snapshot)
        #expect(snapshot.sourceLabel == "Claude Code")
        #expect(snapshot.windows.first?.percentUsed == 42)
        #expect(snapshot.accountLabel == "owner@example.com")
        #expect(snapshot.planLabel == "Max 5x")
        #expect(FixtureURLProtocol.authorizationHeaders(of: session) == ["Bearer fixture-token"])
    }

    @Test(arguments: [("", 120.0), ("5", 120.0), ("600", 600.0), ("86400", 3_600.0)])
    func rateLimitStopsRequestsUntilTheWaitIsOver(retryAfter: String, wait: Double) async throws {
        let home = try makeSignedInHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let (session, id) = RateLimitedURLProtocol.session(retryAfter: retryAfter)
        let clock = OSAllocatedUnfairLock(initialState: Self.now)
        let adapter = ClaudeUsageAdapter(
            http: UsageHTTPClient(session: session),
            credentials: LocalCredentialReader(homeDirectoryURL: home),
            now: { clock.withLock { $0 } }
        )

        #expect(await adapter.fetch().problem?.kind == .temporary)
        clock.withLock { $0 += wait - 1 }
        #expect(await adapter.fetch().problem?.kind == .temporary)
        #expect(RateLimitedURLProtocol.requestCount(id) == 1)
        clock.withLock { $0 += 2 }
        _ = await adapter.fetch()
        #expect(RateLimitedURLProtocol.requestCount(id) == 2)
    }

    @Test
    func retryAfterCanBeAnHTTPDate() async throws {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        let (session, _) = RateLimitedURLProtocol.session(
            retryAfter: formatter.string(from: Date().addingTimeInterval(600))
        )
        do {
            _ = try await UsageHTTPClient(session: session).getJSON(
                URL(string: "https://api.example.com/test")!
            ) as [String: String]
            Issue.record("Expected HTTP 429 to fail")
        } catch let UsageTransportError.rateLimited(retryAfter) {
            #expect(abs((retryAfter ?? 0) - 600) < 30)
        }
    }

    @Test
    func loginTokensNeverReachADiskCache() throws {
        #expect(UsageHTTPClient().session.configuration.urlCache == nil)

        let folder = try makeHome()
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["Cache.db", "Cache.db-wal", "fsCachedData/response", "local-usage.plist"] {
            try write("old", to: folder.appendingPathComponent(name))
        }
        UsageHTTPClient.removeOldCache(in: folder)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["local-usage.plist"])
    }

    @Test
    func usageTransportNormalizesCancelledURLErrorToCancellationError() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CancellingURLProtocol.self]
        let client = UsageHTTPClient(session: URLSession(configuration: config))

        await #expect(throws: CancellationError.self) {
            _ = try await client.getJSON(URL(string: "https://api.example.com/test")!) as [String: String]
        }
    }

    private static let keychainLogin = Data(#"{"claudeAiOauth":{"accessToken":"fixture-token"}}"#.utf8)

    private func makeClaudeHome(credentials: String? = nil) throws -> URL {
        let home = try makeHome()
        let directory = home.appendingPathComponent(".claude")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let credentials { try write(credentials, to: directory.appendingPathComponent(".credentials.json")) }
        return home
    }

    private func makeSignedInHome() throws -> URL {
        let home = try makeClaudeHome(credentials: #"{"claudeAiOauth":{"accessToken":"fixture-token"}}"#)
        try write(
            #"{"oauthAccount":{"accountUuid":"claude-one","organizationUuid":"claude-org","emailAddress":"owner@example.com","organizationType":"claude_max","organizationRateLimitTier":"default_claude_max_5x"}}"#,
            to: home.appendingPathComponent(".claude.json")
        )
        return home
    }

    private func keychainAdapter(
        home: URL,
        defaults: UserDefaults,
        recorder: KeychainReaderRecorder,
        session: URLSession? = nil
    ) -> ClaudeUsageAdapter {
        ClaudeUsageAdapter(
            http: UsageHTTPClient(session: session ?? fixtureSession([Self.usagePath: Self.usage])),
            credentials: LocalCredentialReader(homeDirectoryURL: home),
            defaults: defaults,
            keychainReader: { allowInteraction in
                recorder.values.append(allowInteraction)
                return recorder.data
            }
        )
    }

    private func ompAdapter(home: URL, session: URLSession, output: String) -> ClaudeUsageAdapter {
        let now = Self.now
        return ClaudeUsageAdapter(
            http: UsageHTTPClient(session: session),
            credentials: LocalCredentialReader(homeDirectoryURL: home),
            omp: OMPUsageSource(runner: StubUsageCommandRunner(data: Data(output.utf8))),
            now: { now }
        )
    }

    private func directReading(_ response: String) async throws -> UsageSnapshot? {
        let home = try makeSignedInHome()
        defer { try? FileManager.default.removeItem(at: home) }
        return await ClaudeUsageAdapter(
            http: UsageHTTPClient(session: fixtureSession([Self.usagePath: response])),
            credentials: LocalCredentialReader(homeDirectoryURL: home)
        ).fetch().snapshot
    }
}

/// Ages count back from `ClaudeAdapterTests.now`.
private func ompReport(ageInMinutes: Int, organization: String = "claude-org") -> String {
    """
    {"reports":[{"provider":"anthropic","fetchedAt":\(1_800_000_000_000 - ageInMinutes * 60_000),
      "limits":[{"id":"anthropic:5h","window":{"id":"5h","durationMs":18000000},"amount":{"used":8,"limit":100,"unit":"percent"}}],
      "metadata":{"accountId":"claude-one","orgId":"\(organization)","credentialId":9}}]}
    """
}

/// Answers every request with HTTP 429 and counts them per session.
private final class RateLimitedURLProtocol: URLProtocol, @unchecked Sendable {
    private static let idHeader = "X-Fixture-ID"
    private static let retryHeader = "X-Fixture-Retry-After"
    private static let counts = OSAllocatedUnfairLock(initialState: [String: Int]())

    static func session(retryAfter: String) -> (session: URLSession, id: String) {
        let id = UUID().uuidString
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpAdditionalHeaders = [idHeader: id, retryHeader: retryAfter]
        configuration.protocolClasses = [RateLimitedURLProtocol.self]
        return (URLSession(configuration: configuration), id)
    }

    static func requestCount(_ id: String) -> Int {
        counts.withLock { $0[id, default: 0] }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let id = request.value(forHTTPHeaderField: Self.idHeader) ?? ""
        Self.counts.withLock { $0[id, default: 0] += 1 }
        let retryAfter = request.value(forHTTPHeaderField: Self.retryHeader) ?? ""
        guard let url = request.url, let response = HTTPURLResponse(
            url: url,
            statusCode: 429,
            httpVersion: "HTTP/1.1",
            headerFields: retryAfter.isEmpty ? [:] : ["Retry-After": retryAfter]
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
