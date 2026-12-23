/// One account OMP reports. OMP owns its credentials, login selection and usage requests.
struct OMPUsageAdapter: UsageProviderAdapter {
    let account: OMPAccount
    let omp: OMPUsageSource

    var provider: Provider { account.provider }
    var recordID: String { account.recordID }
    var accountLabel: String? { account.label }
    var planLabel: String? { account.planLabel }
    var localOwners: Set<String> { account.localOwners }

    func fetch() async -> ProviderState {
        guard !account.isDisabled else {
            return .unavailable(UsageProblem(
                kind: .signIn,
                message: "OMP can no longer use this login. Open omp and run /login.",
                command: "omp"
            ))
        }
        do {
            guard let snapshot = try await omp.snapshot(for: account) else {
                return .unavailable(UsageProblem(
                    kind: .temporary,
                    message: "OMP has no quota for this account right now."
                ))
            }
            return .usage(snapshot)
        } catch is CancellationError {
            return .loading
        } catch {
            return .unavailable(ProviderFailure.omp(error))
        }
    }
}
