import Foundation
import Testing
@testable import SideBarAI

/// Codex records keep their identity across refreshes: alerts and history are stored under it.
struct CodexRegressionTests {
    @Test
    func discoverySeparatesUsersWorkspacesAndProjects() async throws {
        let source = source(data: try document([
            report(email: "alice@example.com", accountID: "shared", organizationID: "org-one", projectID: "project-one", used: 10),
            report(email: "bob@example.com", accountID: "shared", organizationID: "org-one", projectID: "project-one", used: 20),
            report(email: "alice@example.com", accountID: "shared", organizationID: "org-two", projectID: "project-one", used: 30),
            report(email: "alice@example.com", accountID: "shared", organizationID: "org-one", projectID: "project-two", used: 40)
        ]))
        let accounts = try await source.accounts()
        #expect(accounts.count == 4)
        #expect(accounts.allSatisfy { !$0.localOwners.contains("chatgpt:shared") })
        #expect(Set(accounts.map(\.recordID)).count == 4)
        #expect(Set(accounts.map(\.label)).count == 4)
        for account in accounts {
            let snapshot = try #require(try await source.snapshot(for: account))
            let expected: Double = account.identity.email == "bob@example.com" ? 20
                : account.identity.organizationID == "org-two" ? 30
                : account.identity.projectID == "project-two" ? 40 : 10
            #expect(snapshot.windows.first?.used == expected)
            #expect(snapshot.accountLabel == account.label)
        }
    }

    @Test
    func recordIDKeepsTheFormatStoredBySavedAlerts() async throws {
        let accounts = try await source(data: document([
            report(email: "Alice@Example.com", accountID: "account", organizationID: "org")
        ])).accounts()
        let account = try #require(accounts.first)
        #expect(account.recordID == "chatgpt:omp-d78402940382825f423e2ef6c3485a183d781d7325a4b352da779fde2214da17")
        // OMP hashes the e-mail as stored, so the pin keeps its capitals.
        #expect(account.localOwners == [
            "pin:380de494effbaaef762e882257e9568386aa4ef6b0d7a8a9de8dd29e0b9c9e9f",
            "chatgpt:account"
        ])
    }

    @Test
    func identitySurvivesReorderingPlanAndDisplayNameChanges() async throws {
        let first = report(email: "Alice@Example.com", accountID: "account", organizationID: "org", plan: "plus", orgName: "Old name")
        let second = report(email: "bob@example.com", accountID: "other")
        let changed = report(email: " alice@example.com ", accountID: "account", organizationID: "org", plan: "pro", orgName: "New name")
        let before = try await source(data: document([first, second])).accounts()
        let after = try await source(data: document([second, changed])).accounts()
        #expect(before.map(\.recordID) == after.map(\.recordID))
        let alice = try #require(after.first { $0.identity.email == "alice@example.com" })
        #expect(alice.label == "alice@example.com")
        #expect(alice.planLabel == "pro")
    }

    @Test
    func quotaNeverComesFromAConflictingOrIncompleteIdentity() async throws {
        let account = try #require(try await source(data: document([
            report(email: "alice@example.com", accountID: "shared", organizationID: "org", projectID: "project")
        ])).accounts().first)
        let mismatches = [
            report(email: "bob@example.com", accountID: "shared", organizationID: "org", projectID: "project"),
            report(email: "alice@example.com", accountID: "other", organizationID: "org", projectID: "project"),
            report(email: "alice@example.com", accountID: "shared", organizationID: "other", projectID: "project"),
            report(email: "alice@example.com", accountID: "shared", organizationID: "org", projectID: "other"),
            report(email: "alice@example.com", accountID: "shared", projectID: "project"),
            report(email: "alice@example.com", organizationID: "org", projectID: "project")
        ]
        for row in mismatches {
            #expect(try await source(data: document([row])).snapshot(for: account) == nil)
        }
    }

    @Test
    func accountWithoutQuotaStaysListedAndMayRecover() async throws {
        let source = source(data: try document([], unreported: [[
            "provider": "openai-codex", "type": "oauth", "email": "alice@example.com",
            "accountId": "account", "orgId": "org", "orgName": "Workspace"
        ]]))
        let adapters = try await DefaultUsageAdapters.ompAdapters(source, claudeLogins: [])
        let adapter = try #require(adapters.first)
        #expect(adapters.count == 1)
        #expect(adapter.accountLabel == "alice@example.com")
        #expect(await adapter.fetch().problem?.kind == .temporary)
    }

    @Test
    func duplicateIdentityUsesNewestReportWithoutCombiningQuotas() async throws {
        let older = report(email: "alice@example.com", accountID: "account", used: 10, fetchedAt: 1_700_000_000_000)
        let newer = report(email: "alice@example.com", accountID: "account", used: 20, fetchedAt: 1_700_000_100_000, plan: "pro")
        let source = source(data: try document([older, newer]))
        let accounts = try await source.accounts()
        let account = try #require(accounts.first)
        #expect(accounts.count == 1)
        #expect(account.planLabel == "pro")
        let snapshot = try #require(try await source.snapshot(for: account))
        #expect(snapshot.windows.map(\.used) == [20])
    }

    @Test(arguments: [
        "not json", "{}", #"{"reports":null}"#,
        #"{"reports":[null]}"#,
        #"{"reports":[{"provider":"openai-codex"}]}"#,
        #"{"reports":[{"provider":"openai-codex","metadata":{"accountId":42}}]}"#,
        #"{"reports":[{"provider":"openai-codex","metadata":{"accountId":42,"email":"alice@example.com"}}]}"#,
        #"{"reports":[{"provider":"openai-codex","metadata":{"orgId":"workspace-only"}}]}"#,
        #"{"reports":[],"accountsWithoutUsage":[{"provider":"openai-codex","email":42}]}"#,
        #"{"reports":[],"accountsWithoutUsage":[{"provider":"openai-codex"}]}"#
    ])
    func malformedDiscoveryIsAnErrorNotAnEmptyLogout(json: String) async {
        await #expect(throws: UsageCommandError.invalidOutput) {
            try await source(data: Data(json.utf8)).accounts()
        }
    }

    @Test
    func noLoginsIsNotAnError() async throws {
        #expect(try await source(data: document([])).accounts().isEmpty)
    }

    @Test
    func failedCommandIsNotEmptyAndCanRecoverWithStableIdentity() async throws {
        let data = try document([report(email: "alice@example.com", accountID: "account")])
        let runner = CodexReportRunner(results: [.success(data), .failure(.commandFailed(7)), .success(data)])
        let source = OMPUsageSource(runner: runner, cacheLifetime: 0)
        let before = try await source.accounts()
        await #expect(throws: UsageCommandError.commandFailed(7)) { try await source.accounts() }
        #expect(try await source.accounts() == before)
    }

    @Test(arguments: [UsageCommandError.executableNotFound, .timedOut, .invalidOutput, .outputTooLarge, .commandFailed(9)])
    func adapterExplainsCommandFailures(error: UsageCommandError) async throws {
        let data = try document([report(email: "alice@example.com", accountID: "account")])
        let runner = CodexReportRunner(results: [.success(data), .failure(error)])
        let source = OMPUsageSource(runner: runner, cacheLifetime: 0)
        let adapter = try #require(try await DefaultUsageAdapters.ompAdapters(source, claudeLogins: []).first)
        #expect(await adapter.fetch() == .unavailable(ProviderFailure.omp(error)))
    }

    private func report(
        email: String? = nil,
        accountID: String? = nil,
        organizationID: String? = nil,
        projectID: String? = nil,
        used: Double = 10,
        fetchedAt: Double = 1_700_000_000_000,
        plan: String = "plus",
        orgName: String? = nil
    ) -> [String: Any] {
        var metadata: [String: Any] = ["planType": plan]
        metadata["email"] = email
        metadata["accountId"] = accountID
        metadata["orgId"] = organizationID
        metadata["projectId"] = projectID
        metadata["orgName"] = orgName
        return [
            "provider": "openai-codex", "fetchedAt": fetchedAt, "metadata": metadata,
            "limits": [["id": "primary", "amount": ["used": used, "limit": 100, "unit": "percent"]]]
        ]
    }

    private func document(_ reports: [[String: Any]], unreported: [[String: Any]] = []) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["reports": reports, "accountsWithoutUsage": unreported])
    }

    private func source(data: Data) -> OMPUsageSource {
        OMPUsageSource(runner: StubUsageCommandRunner(data: data), cacheLifetime: 60)
    }
}

private actor CodexReportRunner: UsageCommandRunning {
    private var results: [Result<Data, UsageCommandError>]

    init(results: [Result<Data, UsageCommandError>]) {
        self.results = results
    }

    func run() async throws -> Data {
        guard !results.isEmpty else { throw UsageCommandError.invalidOutput }
        let result = results.count > 1 ? results.removeFirst() : results[0]
        return try result.get()
    }
}
