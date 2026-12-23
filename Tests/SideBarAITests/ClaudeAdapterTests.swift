import Foundation
import Testing
@testable import SideBarAI

@Suite(.serialized)
@MainActor
struct ClaudeAdapterTests {
    @Test
    func providerAdaptersWithoutUsableCredentialsAreInactive() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let reader = LocalCredentialReader(homeDirectoryURL: home)
        let suiteName = "SideBarAITests.ProviderActivity.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Expected test defaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let claude = ClaudeUsageAdapter(
            credentials: reader,
            defaults: defaults,
            keychainReader: { _ in nil }
        )
        let antigravity = AntigravityUsageAdapter()

        #expect(!claude.isActive)
        #expect(!antigravity.isActive)

        try write(
            "{\"claudeAiOauth\":{\"accessToken\":\"expired-token\",\"expiresAt\":1}}",
            to: home.appendingPathComponent(".claude/.credentials.json")
        )
        let expiredClaude = ClaudeUsageAdapter(
            credentials: reader,
            defaults: defaults,
            keychainReader: { _ in nil }
        )
        #expect(!expiredClaude.isActive)
    }

    @Test
    func explicitClaudeKeychainAuthorizationEnablesLaterNoninteractiveFetch() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let suiteName = "SideBarAITests.ClaudeKeychainAuthorized.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Expected test defaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let keychainData = Data("{\"claudeAiOauth\":{\"accessToken\":\"fixture-token\"}}".utf8)
        let recorder = KeychainReaderRecorder(data: keychainData)
        let session = fixtureSession([
            "/api/oauth/usage": "{\"five_hour\":{\"utilization\":42,\"resets_at\":\"2030-01-01T00:00:00Z\"}}"
        ])
        let adapter = ClaudeUsageAdapter(
            http: UsageHTTPClient(session: session),
            credentials: LocalCredentialReader(homeDirectoryURL: home),
            defaults: defaults,
            keychainReader: { allowInteraction in
                recorder.values.append(allowInteraction)
                return recorder.data
            }
        )

        #expect(adapter.authorizeKeychainAccess())
        #expect(defaults.bool(forKey: "SideBarAI.claudeKeychainAccessEnabled"))
        let state = await adapter.fetch()

        guard case let .usage(snapshot) = state else {
            Issue.record("Expected Claude usage after explicit authorization, got \(state)")
            return
        }
        #expect(snapshot.windows.first?.percentUsed == 42)

        guard case .usage = await adapter.fetch() else {
            Issue.record("Expected cached Claude credentials on repeated fetch")
            return
        }
        #expect(recorder.values == [true])
    }

    @Test
    func persistedClaudeKeychainAccessReadsSilently() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let suiteName = "SideBarAITests.ClaudeKeychainCached.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Expected test defaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(true, forKey: "SideBarAI.claudeKeychainAccessEnabled")

        let keychainData = Data("{\"claudeAiOauth\":{\"accessToken\":\"fixture-token\"}}".utf8)
        let recorder = KeychainReaderRecorder(data: keychainData)
        let session = fixtureSession([
            "/api/oauth/usage": "{\"five_hour\":{\"utilization\":42,\"resets_at\":\"2030-01-01T00:00:00Z\"}}"
        ])
        let adapter = ClaudeUsageAdapter(
            http: UsageHTTPClient(session: session),
            credentials: LocalCredentialReader(homeDirectoryURL: home),
            defaults: defaults,
            keychainReader: { allowInteraction in
                recorder.values.append(allowInteraction)
                return recorder.data
            }
        )

        #expect(adapter.keychainAccessEnabled)
        #expect(!adapter.keychainAccessAuthorizedForRun)
        guard case .usage = await adapter.fetch() else {
            Issue.record("Expected silent Keychain read to recover Claude usage")
            return
        }
        #expect(adapter.keychainAccessAuthorizedForRun)
        #expect(recorder.values.allSatisfy { !$0 })
    }

    @Test
    func deniedSilentClaudeKeychainReadRequiresExplicitAuthorization() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let suiteName = "SideBarAITests.ClaudeKeychainDenied.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Expected test defaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(true, forKey: "SideBarAI.claudeKeychainAccessEnabled")

        let recorder = KeychainReaderRecorder(data: nil)
        let adapter = ClaudeUsageAdapter(
            credentials: LocalCredentialReader(homeDirectoryURL: home),
            defaults: defaults,
            keychainReader: { allowInteraction in
                recorder.values.append(allowInteraction)
                return recorder.data
            }
        )

        #expect(!adapter.isActive)
        guard case let .unavailable(message) = await adapter.fetch() else {
            Issue.record("Expected Claude Keychain access to require explicit authorization")
            return
        }
        #expect(message.contains("choose Use Keychain"))
        #expect(recorder.values.allSatisfy { !$0 })
    }

    @Test
    func disablingClaudeKeychainAccessPreventsFurtherReads() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let suiteName = "SideBarAITests.ClaudeKeychainDisabled.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Expected test defaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let keychainData = Data("{\"claudeAiOauth\":{\"accessToken\":\"fixture-token\"}}".utf8)
        let recorder = KeychainReaderRecorder(data: keychainData)
        let session = fixtureSession([
            "/api/oauth/usage": "{\"five_hour\":{\"utilization\":42,\"resets_at\":\"2030-01-01T00:00:00Z\"}}"
        ])
        let adapter = ClaudeUsageAdapter(
            http: UsageHTTPClient(session: session),
            credentials: LocalCredentialReader(homeDirectoryURL: home),
            defaults: defaults,
            keychainReader: { allowInteraction in
                recorder.values.append(allowInteraction)
                return recorder.data
            }
        )
        let store = UsageStore(
            adapters: [adapter],
            defaults: defaults,
            refreshInterval: .seconds(60 * 60)
        )
        defer { store.shutdown() }
        await waitForRefresh(store)
        #expect(!store.claudeKeychainAuthorizedForRun)

        store.authorizeClaudeKeychain()
        await waitForRefresh(store)
        #expect(store.claudeKeychainAccessEnabled)
        #expect(store.claudeKeychainAuthorizedForRun)

        store.disableClaudeKeychainAccess()
        await waitForRefresh(store)
        guard case let .unavailable(message) = store.record(for: .claude)?.state else {
            Issue.record("Expected disabled Claude Keychain access to be unavailable")
            return
        }
        #expect(message.contains("Keychain authorization is required"))
        #expect(recorder.values == [true])
        #expect(!store.claudeKeychainAccessEnabled)
        #expect(!store.claudeKeychainAuthorizedForRun)
        #expect(!defaults.bool(forKey: "SideBarAI.claudeKeychainAccessEnabled"))
    }

    @Test
    func claudeKeychainRequiresExplicitOptIn() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let suiteName = "SideBarAITests.ClaudeKeychain.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Expected test defaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let adapter = ClaudeUsageAdapter(
            credentials: LocalCredentialReader(homeDirectoryURL: home),
            defaults: defaults
        )
        guard case let .unavailable(message) = await adapter.fetch() else {
            Issue.record("Expected Claude without opt-in to be unavailable")
            return
        }
        #expect(message.contains("Keychain authorization is required"))
        #expect(message.contains("Use Keychain"))
    }

    @Test
    func failedExplicitClaudeKeychainAuthorizationNeverPromptsAgain() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let suiteName = "SideBarAITests.ClaudeKeychainUnavailable.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Expected test defaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(true, forKey: "SideBarAI.claudeKeychainAccessEnabled")

        let recorder = KeychainReaderRecorder(data: nil)
        let adapter = ClaudeUsageAdapter(
            credentials: LocalCredentialReader(homeDirectoryURL: home),
            defaults: defaults,
            keychainReader: { allowInteraction in
                recorder.values.append(allowInteraction)
                return recorder.data
            }
        )

        #expect(!adapter.authorizeKeychainAccess())
        #expect(!adapter.isActive)
        _ = await adapter.fetch()
        _ = await adapter.fetch()
        #expect(recorder.values.first == true)
        #expect(recorder.values.dropFirst().allSatisfy { !$0 })
    }

    @Test
    func expiredClaudeKeychainCredentialsDoNotAuthorizeExplicitAccess() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let suiteName = "SideBarAITests.ClaudeKeychainExpired.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Expected test defaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let keychainData = Data("{\"claudeAiOauth\":{\"accessToken\":\"fixture-token\",\"expiresAt\":1}}".utf8)
        let recorder = KeychainReaderRecorder(data: keychainData)
        let adapter = ClaudeUsageAdapter(
            http: UsageHTTPClient(session: fixtureSession([:])),
            credentials: LocalCredentialReader(homeDirectoryURL: home),
            defaults: defaults,
            keychainReader: { allowInteraction in
                recorder.values.append(allowInteraction)
                return recorder.data
            }
        )
        let store = UsageStore(
            adapters: [adapter],
            defaults: defaults,
            refreshInterval: .seconds(60 * 60)
        )
        defer { store.shutdown() }
        await waitForRefresh(store)

        store.authorizeClaudeKeychain()
        await waitForRefresh(store)

        #expect(recorder.values == [true])
        #expect(!store.claudeKeychainAccessEnabled)
        #expect(!store.claudeKeychainAuthorizedForRun)
        guard case let .unavailable(message) = store.record(for: .claude)?.state else {
            Issue.record("Expected expired Claude Keychain credentials to be unavailable")
            return
        }
        #expect(message.contains("Keychain authorization is required"))
    }

    @Test
    func unauthorizedClaudeKeychainCredentialsReenableExplicitAuthorization() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let suiteName = "SideBarAITests.ClaudeKeychainUnauthorized.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Expected test defaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let keychainData = Data("{\"claudeAiOauth\":{\"accessToken\":\"fixture-token\"}}".utf8)
        let recorder = KeychainReaderRecorder(data: keychainData)
        let adapter = ClaudeUsageAdapter(
            http: UsageHTTPClient(session: fixtureSession(
                ["/api/oauth/usage": "{}"],
                statusCodes: ["/api/oauth/usage": 401]
            )),
            credentials: LocalCredentialReader(homeDirectoryURL: home),
            defaults: defaults,
            keychainReader: { allowInteraction in
                recorder.values.append(allowInteraction)
                return recorder.data
            }
        )
        let store = UsageStore(
            adapters: [adapter],
            defaults: defaults,
            refreshInterval: .seconds(60 * 60)
        )
        defer { store.shutdown() }
        await waitForRefresh(store)

        store.authorizeClaudeKeychain()
        await waitForRefresh(store)

        #expect(recorder.values == [true])
        #expect(store.claudeKeychainAccessEnabled)
        #expect(!store.claudeKeychainAuthorizedForRun)
        #expect(store.keychainAuthorizationMessage?.contains("Choose Use Keychain") == true)
        guard case let .unavailable(message) = store.record(for: .claude)?.state else {
            Issue.record("Expected unauthorized Claude Keychain credentials to be unavailable")
            return
        }
        #expect(message.contains("HTTP 401"))
    }

    @Test
    func claudeAdapterMapsOAuthUsageWindows() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try write(
            "{\"claudeAiOauth\":{\"accessToken\":\"fixture-token\"}}",
            to: home.appendingPathComponent(".claude/.credentials.json")
        )

        let session = fixtureSession([
            "/api/oauth/usage": """
            {"five_hour":{"utilization":73,"resets_at":"2030-01-01T00:00:00Z"},"seven_day":{"utilization":7,"resets_at":"2030-01-07T00:00:00Z"}}
            """
        ])
        let adapter = ClaudeUsageAdapter(
            http: UsageHTTPClient(session: session),
            credentials: LocalCredentialReader(homeDirectoryURL: home)
        )
        #expect(adapter.isActive)
        let state = await adapter.fetch()

        guard case let .usage(snapshot) = state else {
            Issue.record("Expected Claude usage snapshot, got \(state)")
            return
        }
        #expect(snapshot.windows.count == 2)
        #expect(snapshot.windows.first?.percentUsed == 73)
        #expect(snapshot.windows.first?.label == "5-hour session")
    }

    @Test
    func claudeAdapterDoesNotResendRejectedToken() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let credentialsURL = home.appendingPathComponent(".claude/.credentials.json")
        try write("{\"claudeAiOauth\":{\"accessToken\":\"revoked-token\"}}", to: credentialsURL)

        let session = fixtureSession(
            ["/api/oauth/usage": "{}"],
            statusCodes: ["/api/oauth/usage": 401]
        )
        let adapter = ClaudeUsageAdapter(
            http: UsageHTTPClient(session: session),
            credentials: LocalCredentialReader(homeDirectoryURL: home)
        )
        _ = await adapter.fetch()
        guard case .unavailable = await adapter.fetch() else {
            Issue.record("Expected rejected Claude token to stay unavailable")
            return
        }
        #expect(FixtureURLProtocol.authorizationHeaders(of: session) == ["Bearer revoked-token"])

        try write("{\"claudeAiOauth\":{\"accessToken\":\"rotated-token\"}}", to: credentialsURL)
        _ = await adapter.fetch()
        #expect(FixtureURLProtocol.authorizationHeaders(of: session) == ["Bearer revoked-token", "Bearer rotated-token"])
    }

    @Test
    func usageTransportNormalizesCancelledURLErrorToCancellationError() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CancellingURLProtocol.self]
        let client = UsageHTTPClient(session: URLSession(configuration: config))

        struct DummyResponse: Decodable {}

        do {
            _ = try await client.getJSON(URL(string: "https://api.example.com/test")!, headers: [:]) as DummyResponse
            #expect(Bool(false), "Expected CancellationError to be thrown")
        } catch is CancellationError {
            #expect(Bool(true))
        } catch {
            #expect(Bool(false), "Expected CancellationError but caught: \\(error)")
        }
    }
}
