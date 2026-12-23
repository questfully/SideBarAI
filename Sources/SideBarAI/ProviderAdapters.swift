import Foundation

enum DefaultUsageAdapters {
    /// `fixed` adapters exist for the whole run; `discover` lists OMP's accounts on every refresh,
    /// leaving out Claude accounts a Claude Code login already covers.
    static func make() -> (fixed: [any UsageProviderAdapter], discover: @Sendable () async throws -> [any UsageProviderAdapter]) {
        let omp = OMPUsageSource()
        let home = FileManager.default.homeDirectoryForCurrentUser
        let claude = ClaudeUsageAdapter.discoverConfigDirectories(homeDirectoryURL: home).map {
            ClaudeUsageAdapter(configDirectory: $0, omp: omp)
        }
        return (
            fixed: claude + [AntigravityUsageAdapter()],
            discover: { try await ompAdapters(omp, claudeLogins: claude.compactMap { $0.login() }) }
        )
    }

    static func ompAdapters(
        _ omp: OMPUsageSource,
        claudeLogins: [ClaudeLogin]
    ) async throws -> [any UsageProviderAdapter] {
        try await omp.accounts()
            .filter { account in
                account.provider != .claude || !claudeLogins.contains {
                    $0.accountID == account.identity.accountID && $0.organizationID == account.identity.organizationID
                }
            }
            .map { OMPUsageAdapter(account: $0, omp: omp) }
    }
}
