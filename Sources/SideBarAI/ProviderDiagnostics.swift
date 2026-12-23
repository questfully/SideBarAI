enum CredentialReadIssue: Error, Equatable, Sendable {
    /// `location` completes "the login in …".
    case unreadable(location: String)
    case accessTokenMissing
    case keychainAuthorizationRequired
    case keychainUnavailable
}

/// Turns failures into what the user can do about them. CLI output and raw errors never get in: they may hold account details.
enum ProviderFailure {
    static let claudeNotSetUp = UsageProblem(
        kind: .notInstalled,
        message: "Claude Code is not set up on this Mac. Install it and sign in to see its usage.",
        command: "claude"
    )

    static func credential(_ issue: CredentialReadIssue, command: String) -> UsageProblem {
        switch issue {
        case let .unreadable(location):
            UsageProblem(
                kind: .signIn,
                message: "SideBarAI cannot read the login in \(location). Sign in to Claude Code again.",
                command: command
            )
        case .accessTokenMissing:
            UsageProblem(
                kind: .signIn,
                message: "Claude Code has no saved login. Sign in to Claude Code to see its usage.",
                command: command
            )
        case .keychainAuthorizationRequired:
            UsageProblem(
                kind: .keychain,
                message: "SideBarAI needs your permission to read Claude Code's login from the Keychain."
            )
        case .keychainUnavailable:
            UsageProblem(
                kind: .signIn,
                message: "The Keychain has no Claude Code login SideBarAI can use. Sign in to Claude Code, then allow Keychain access in Settings.",
                command: command
            )
        }
    }

    static func tokenExpired(command: String) -> UsageProblem {
        UsageProblem(
            kind: .signIn,
            message: "This login has expired. Open Claude Code once to renew it.",
            command: command
        )
    }

    static func claude(_ error: UsageTransportError, command: String) -> UsageProblem {
        switch error {
        case .unauthorized:
            UsageProblem(
                kind: .signIn,
                message: "Claude no longer accepts this login. Sign in to Claude Code again.",
                command: command
            )
        case .forbidden:
            UsageProblem(
                kind: .other,
                message: "This account is not allowed to see its Claude usage. Sign in to Claude Code with another account."
            )
        case .rateLimited:
            UsageProblem(
                kind: .temporary,
                message: "Claude limits how often usage can be checked. SideBarAI waits a while before it asks again."
            )
        case .network:
            UsageProblem(
                kind: .temporary,
                message: "Claude could not be reached. Check your internet connection, then refresh."
            )
        case .httpStatus(500...):
            UsageProblem(
                kind: .temporary,
                message: "Claude has a problem on its side right now. Refresh in a few minutes."
            )
        case .httpStatus, .invalidResponse, .invalidPayload:
            UsageProblem(
                kind: .other,
                message: "SideBarAI does not understand Claude's answer. Update SideBarAI if this keeps happening."
            )
        }
    }

    static func omp(_ error: any Error) -> UsageProblem {
        switch error as? UsageCommandError {
        case .executableNotFound:
            UsageProblem(
                kind: .notInstalled,
                message: "OMP is not installed. Install it and sign in to see its accounts.",
                command: "omp"
            )
        case .timedOut:
            UsageProblem(kind: .temporary, message: "OMP did not answer in time. Refresh to try again.")
        case .invalidOutput:
            UsageProblem(
                kind: .other,
                message: "SideBarAI does not understand OMP's answer. Update OMP and SideBarAI if this keeps happening."
            )
        case .commandFailed, .outputTooLarge, nil:
            UsageProblem(kind: .temporary, message: "OMP could not check its accounts. Refresh to try again.")
        }
    }

    static let antigravityOutdated = UsageProblem(
        kind: .other,
        message: "This Antigravity CLI is too old. Update agy to 1.1.11 or newer, then refresh."
    )

    static func antigravity(_ error: any Error) -> UsageProblem {
        switch error as? UsageCommandError {
        case .executableNotFound:
            UsageProblem(
                kind: .notInstalled,
                message: "The Antigravity CLI is not installed. Install it and sign in to see its usage.",
                command: "agy"
            )
        case .timedOut:
            UsageProblem(kind: .temporary, message: "Antigravity did not answer in time. Refresh to try again.")
        case .commandFailed, .invalidOutput, .outputTooLarge, nil:
            UsageProblem(
                kind: .signIn,
                message: "Antigravity did not report any usage. Open agy, sign in, then refresh.",
                command: "agy"
            )
        }
    }
}
