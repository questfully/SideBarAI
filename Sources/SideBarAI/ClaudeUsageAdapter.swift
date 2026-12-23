import CryptoKit
import Foundation
import LocalAuthentication
import Security

private final class UserDefaultsBox: @unchecked Sendable {
    let value: UserDefaults

    init(_ value: UserDefaults) {
        self.value = value
    }
}

/// The account a Claude Code login belongs to. Holds no secrets.
struct ClaudeLogin: Equatable, Sendable {
    let accountID: String
    let organizationID: String?
    let email: String?
    let planLabel: String?
}

private final class ClaudeLoginCache: @unchecked Sendable {
    enum State {
        case notRead
        case unavailable
        case data(Data)
    }

    struct FileStamp: Equatable {
        let size: Int
        let modified: Date
    }

    private let lock = NSLock()
    private var state: State = .notRead
    private var authorizationFailure: String?
    private var login: ClaudeLogin?
    private var loginStamp: FileStamp?
    /// Kept while signed out, because switching accounts passes through "no login".
    private var lastAccount: [String?]?
    private var ompOwners: Set<String> = []
    private var blockedUntil: Date?

    func currentLogin() -> ClaudeLogin? { lock.withLock { login } }

    func hasLogin(stamp: FileStamp) -> Bool { lock.withLock { loginStamp == stamp } }

    func storeLogin(_ newLogin: ClaudeLogin?, stamp: FileStamp?) {
        lock.withLock {
            if login != newLogin { ompOwners = [] }
            if let newLogin {
                let account = [newLogin.accountID, newLogin.organizationID]
                if let lastAccount, lastAccount != account {
                    state = .notRead
                    rejectedAccessToken = nil
                    blockedUntil = nil
                }
                lastAccount = account
            }
            login = newLogin
            loginStamp = stamp
        }
    }

    func owners() -> Set<String> { lock.withLock { ompOwners } }

    func storeOwners(_ owners: Set<String>, for owner: ClaudeLogin) {
        lock.withLock {
            if login == owner { ompOwners = owners }
        }
    }

    func isBlocked(at date: Date) -> Bool {
        lock.withLock { blockedUntil.map { date < $0 } ?? false }
    }

    func block(until date: Date) {
        lock.withLock { blockedUntil = date }
    }

    func failureMessage() -> String? { lock.withLock { authorizationFailure } }

    func setFailureMessage(_ message: String?) {
        lock.withLock { authorizationFailure = message }
    }
    private var rejectedAccessToken: String?

    func value() -> State {
        lock.withLock { state }
    }

    func reject(_ accessToken: String) {
        lock.withLock {
            rejectedAccessToken = accessToken
            state = .notRead
        }
    }

    func isRejected(_ accessToken: String) -> Bool {
        lock.withLock { rejectedAccessToken == accessToken }
    }

    /// Refuses a login read for an account that is no longer signed in.
    @discardableResult
    func store(_ data: Data, for owner: ClaudeLogin?, ifAllowed: () -> Bool = { true }) -> Bool {
        lock.withLock {
            guard login == owner, ifAllowed() else { return false }
            state = .data(data)
            return true
        }
    }

    func storeUnavailable() {
        lock.withLock { state = .unavailable }
    }

    func clear() {
        lock.withLock { state = .notRead }
    }
}

struct ClaudeUsageAdapter: UsageProviderAdapter {
    private static let keychainAccessDefaultsKey = "SideBarAI.claudeKeychainAccessEnabled"
    private static let refusedKey = "SideBarAI.claudeKeychainRefused"
    private static let ompReadingLifetime: TimeInterval = 15 * 60
    private static let rateLimitWait: ClosedRange<TimeInterval> = 120...3_600

    static let defaultConfigDirectory = ".claude"

    let provider: Provider = .claude
    /// Claude Code config directory relative to home, as passed via `CLAUDE_CONFIG_DIR`.
    let configDirectory: String

    private let http: UsageHTTPClient
    private let credentials: LocalCredentialReader
    private let defaults: UserDefaultsBox
    private let keychainReader: @Sendable (Bool) throws -> Data?
    private let cache = ClaudeLoginCache()
    private let omp: OMPUsageSource?
    private let now: @Sendable () -> Date

    init(
        http: UsageHTTPClient = UsageHTTPClient(),
        credentials: LocalCredentialReader = LocalCredentialReader(),
        defaults: UserDefaults = .standard,
        configDirectory: String = ClaudeUsageAdapter.defaultConfigDirectory,
        keychainReader: (@Sendable (Bool) throws -> Data?)? = nil,
        omp: OMPUsageSource? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.http = http
        self.credentials = credentials
        self.defaults = UserDefaultsBox(defaults)
        self.configDirectory = configDirectory
        let service = Self.keychainService(
            configDirectory: configDirectory,
            homeDirectoryURL: credentials.homeDirectoryURL
        )
        self.keychainReader = keychainReader ?? {
            try ClaudeUsageAdapter.readKeychainData(service: service, allowInteraction: $0)
        }
        self.omp = omp
        self.now = now
    }

    private var isDefaultAccount: Bool { configDirectory == Self.defaultConfigDirectory }

    /// Suffix after `.claude-`, e.g. "personal" for `~/.claude-personal`.
    private var accountName: String? {
        isDefaultAccount ? nil : String(configDirectory.trimmingPrefix(".claude-"))
    }

    var recordID: String { accountName.map { "claude:\($0)" } ?? provider.rawValue }
    // Read on the main thread, so these use only what `login()` cached.
    var accountLabel: String? { cache.currentLogin()?.email ?? accountName }
    var planLabel: String? { cache.currentLogin()?.planLabel }
    var localOwners: Set<String> { cache.owners().union(["claude:\(configDirectory)"]) }

    private var credentialsPath: String { "~/\(configDirectory)/.credentials.json" }
    private var signInCommand: String {
        guard !isDefaultAccount else { return "claude" }
        let safe = configDirectory.allSatisfy { $0.isLetter || $0.isNumber || "._-".contains($0) }
        let name = safe ? configDirectory : "'" + configDirectory.replacingOccurrences(of: "'", with: "'\\''") + "'"
        return "CLAUDE_CONFIG_DIR=~/\(name) claude"
    }

    private var loginPath: String { isDefaultAccount ? ".claude.json" : "\(configDirectory)/.claude.json" }

    /// The account this login belongs to, from Claude Code's settings file. Reads disk; call off the main thread.
    func login() -> ClaudeLogin? {
        let path = credentials.homeDirectoryURL.appendingPathComponent(loginPath).resolvingSymlinksInPath().path
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attributes[.size] as? Int,
              let modified = attributes[.modificationDate] as? Date else {
            cache.storeLogin(nil, stamp: nil)
            return nil
        }
        let stamp = ClaudeLoginCache.FileStamp(size: size, modified: modified)
        if !cache.hasLogin(stamp: stamp) {
            cache.storeLogin(readLogin(), stamp: stamp)
        }
        return cache.currentLogin()
    }

    private func readLogin() -> ClaudeLogin? {
        guard let data = credentials.data(relativePath: loginPath),
              let account = (try? JSONDecoder().decode(ClaudeSettingsFile.self, from: data))?.oauthAccount,
              let accountID = nonEmpty(account.accountUuid) else { return nil }
        return ClaudeLogin(
            accountID: accountID,
            organizationID: nonEmpty(account.organizationUuid),
            email: nonEmpty(account.emailAddress),
            planLabel: Self.planLabel(type: account.organizationType, tier: account.organizationRateLimitTier)
        )
    }

    private static func planLabel(type: String?, tier: String?) -> String? {
        let multiplier = tier?.firstMatch(of: /max_([0-9]+)x/).map { "\($0.output.1)x" }
        let plan: String? = switch type {
        case "claude_max": "Max"
        case "claude_pro": "Pro"
        case "claude_team": "Team"
        case "claude_enterprise": "Enterprise"
        default: multiplier == nil ? nil : "Max"
        }
        return plan.map { [$0, multiplier].compactMap { $0 }.joined(separator: " ") }
    }

    private var isSetUp: Bool {
        let home = credentials.homeDirectoryURL
        return !isDefaultAccount || [loginPath, configDirectory].contains {
            FileManager.default.fileExists(atPath: home.appendingPathComponent($0).path)
        }
    }

    /// Claude Code suffixes the Keychain service with the first 8 hex chars of
    /// sha256(absolute config dir) whenever `CLAUDE_CONFIG_DIR` is set.
    static func keychainService(configDirectory: String, homeDirectoryURL: URL) -> String {
        guard configDirectory != defaultConfigDirectory else { return "Claude Code-credentials" }
        let path = homeDirectoryURL.appendingPathComponent(configDirectory).path
        let hex = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", Int($0)) }.joined()
        return "Claude Code-credentials-\(hex.prefix(8))"
    }

    /// `~/.claude` plus every `~/.claude-*` directory that holds a Claude Code login.
    static func discoverConfigDirectories(homeDirectoryURL: URL) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: homeDirectoryURL.path)) ?? []
        let extras = names.filter { name in
            var isDirectory: ObjCBool = false
            let dir = homeDirectoryURL.appendingPathComponent(name)
            guard name.hasPrefix(".claude-"),
                  FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDirectory),
                  isDirectory.boolValue else { return false }
            // A search, because this runs at launch and Claude Code's settings can be several megabytes of JSON.
            return FileManager.default.fileExists(atPath: dir.appendingPathComponent(".credentials.json").path)
                || (try? Data(contentsOf: dir.appendingPathComponent(".claude.json")))?
                    .range(of: Data("\"accountUuid\"".utf8)) != nil
        }
        return [defaultConfigDirectory] + extras.sorted()
    }

    private var refusedDirectories: [String] {
        defaults.value.stringArray(forKey: Self.refusedKey) ?? []
    }

    var keychainAccessEnabled: Bool {
        defaults.value.bool(forKey: Self.keychainAccessDefaultsKey)
    }

    var keychainAccessAuthorizedForRun: Bool {
        guard case let .data(data) = cache.value(),
              case let .success(oauth) = decodeKeychainCredentials(data) else {
            return false
        }
        return isUsableForAuthorization(oauth)
    }

    func fetch() async -> ProviderState {
        // OMP already checked this account: no second request to a rate-limited endpoint, no Keychain access.
        let ompReading = try? await ompSnapshot()
        guard !Task.isCancelled else { return .loading }
        if let ompReading { return .usage(ompReading) }
        return await fetchDirectly()
    }

    /// nil when OMP has no recent reading for the account this login belongs to.
    private func ompSnapshot() async throws -> UsageSnapshot? {
        guard let login = login(), let omp,
              let account = try await omp.claudeAccount(
                  accountID: login.accountID,
                  organizationID: login.organizationID
              ) else { return nil }
        cache.storeOwners(account.localOwners, for: login)
        guard !account.isDisabled,
              let snapshot = try await omp.snapshot(for: account),
              now().timeIntervalSince(snapshot.updatedAt) <= Self.ompReadingLifetime else { return nil }
        return UsageSnapshot(
            windows: snapshot.windows,
            updatedAt: snapshot.updatedAt,
            accountLabel: snapshot.accountLabel ?? login.email,
            planLabel: snapshot.planLabel ?? login.planLabel,
            sourceLabel: snapshot.sourceLabel,
            savedResets: snapshot.savedResets
        )
    }

    private func fetchDirectly() async -> ProviderState {
        let oauth: ClaudeOAuthCredentials
        switch loadOAuthCredentials() {
        case let .failure(issue):
            return .unavailable(isSetUp
                ? ProviderFailure.credential(issue, command: signInCommand)
                : ProviderFailure.claudeNotSetUp)
        case let .success(value):
            oauth = value
        }

        guard let accessToken = nonEmpty(oauth.accessToken) else {
            return .unavailable(ProviderFailure.credential(.accessTokenMissing, command: signInCommand))
        }

        if let expiresAt = oauth.expiresAt?.value {
            guard let expiryDate = UsageDateParser.epoch(expiresAt) else {
                cache.clear()
                return .unavailable(ProviderFailure.credential(
                    .unreadable(location: credentialsPath),
                    command: signInCommand
                ))
            }
            if expiryDate <= now().addingTimeInterval(30) {
                cache.clear()
                return .unavailable(ProviderFailure.tokenExpired(command: signInCommand))
            }
        }

        // Keychain keeps serving a revoked token until Claude Code rotates it; don't resend it.
        if cache.isRejected(accessToken) {
            return .unavailable(ProviderFailure.claude(.unauthorized, command: signInCommand))
        }
        if cache.isBlocked(at: now()) {
            return .unavailable(ProviderFailure.claude(.rateLimited(retryAfter: nil), command: signInCommand))
        }

        guard let url = URL(string: "https://api.anthropic.com/api/oauth/usage") else {
            return .unavailable(ProviderFailure.claude(.invalidResponse, command: signInCommand))
        }

        let headers = [
            "Authorization": "Bearer \(accessToken)",
            "anthropic-beta": "oauth-2025-04-20"
        ]

        do {
            let response: ClaudeUsageResponse = try await http.getJSON(url, headers: headers)
            let windows = response.windows
            guard !windows.isEmpty else { throw UsageTransportError.invalidPayload }
            return .usage(UsageSnapshot(
                windows: windows,
                updatedAt: now(),
                accountLabel: accountLabel,
                planLabel: planLabel,
                sourceLabel: "Claude Code"
            ))
        } catch is CancellationError {
            return .loading
        } catch {
            let error = error as? UsageTransportError ?? .invalidPayload
            switch error {
            case .unauthorized:
                cache.reject(accessToken)
            case let .rateLimited(retryAfter):
                let wait = min(max(retryAfter ?? 0, Self.rateLimitWait.lowerBound), Self.rateLimitWait.upperBound)
                cache.block(until: now().addingTimeInterval(wait))
            default:
                break
            }
            return .unavailable(ProviderFailure.claude(error, command: signInCommand))
        }
    }

    private func loadOAuthCredentials() -> Result<ClaudeOAuthCredentials, CredentialReadIssue> {
        var readableFileWithoutOAuth = false

        if let data = credentials.data(relativePath: "\(configDirectory)/.credentials.json") {
            guard let envelope = try? JSONDecoder().decode(ClaudeCredentialEnvelope.self, from: data) else {
                return .failure(.unreadable(location: credentialsPath))
            }
            if let oauth = envelope.oauth {
                return .success(oauth)
            }
            readableFileWithoutOAuth = true
        }

        guard !refusedDirectories.contains(configDirectory) else { return .failure(.keychainAuthorizationRequired) }
        if !keychainAccessEnabled {
            return .failure(readableFileWithoutOAuth
                ? .accessTokenMissing
                : .keychainAuthorizationRequired)
        }

        let cached = cache.value()
        if case let .data(data) = cached,
           case let .success(oauth) = decodeKeychainCredentials(data),
           isUsableForAuthorization(oauth) {
            return .success(oauth)
        }

        // Claude Code rotates the token in Keychain; pick it up silently (never prompts).
        // An expired login is returned too, so fetch() says "expired" rather than asking for Keychain access.
        let owner = cache.currentLogin()
        if let data = keychainData(allowInteraction: false),
           case let .success(oauth) = decodeKeychainCredentials(data) {
            guard cache.store(data, for: owner, ifAllowed: {
                keychainAccessEnabled && !refusedDirectories.contains(configDirectory)
            }) else { return .failure(.keychainAuthorizationRequired) }
            return .success(oauth)
        }

        switch cached {
        case let .data(data):
            return decodeKeychainCredentials(data)
        case .unavailable:
            return .failure(.keychainUnavailable)
        case .notRead:
            return .failure(.keychainAuthorizationRequired)
        }
    }

    private func decodeKeychainCredentials(
        _ data: Data
    ) -> Result<ClaudeOAuthCredentials, CredentialReadIssue> {
        guard let envelope = try? JSONDecoder().decode(ClaudeCredentialEnvelope.self, from: data) else {
            return .failure(.unreadable(location: "the Keychain"))
        }
        guard let oauth = envelope.oauth,
              nonEmpty(oauth.accessToken) != nil else {
            return .failure(.accessTokenMissing)
        }
        return .success(oauth)
    }

    var keychainAuthorizationFailure: String? { cache.failureMessage() }

    private func keychainData(allowInteraction: Bool) -> Data? {
        do {
            return try keychainReader(allowInteraction)
        } catch {
            if allowInteraction {
                let code = (error as NSError).code
                if (code == Int(errSecUserCanceled) || code == Int(errSecAuthFailed)),
                   !refusedDirectories.contains(configDirectory) {
                    defaults.value.set(refusedDirectories + [configDirectory], forKey: Self.refusedKey)
                }
                let detail = SecCopyErrorMessageString(OSStatus(clamping: code), nil) as String? ?? "Unknown Security error"
                cache.setFailureMessage("macOS Keychain error \(code): \(detail)")
            }
            return nil
        }
    }

    private static let keychainInteractionLock = NSLock()

    private static func readKeychainData(service: String, allowInteraction: Bool) throws -> Data? {
        // Login-Keychain ACL prompts are not controlled by LAContext. Serialize
        // all reads while temporarily changing its process-wide interaction flag.
        keychainInteractionLock.lock()
        defer { keychainInteractionLock.unlock() }
        var previousInteraction: DarwinBoolean = false
        if !allowInteraction {
            guard SecKeychainGetUserInteractionAllowed(&previousInteraction) == errSecSuccess,
                  SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else {
                return nil
            }
        }
        defer {
            if !allowInteraction {
                _ = SecKeychainSetUserInteractionAllowed(previousInteraction.boolValue)
            }
        }
        let context = LAContext()
        context.interactionNotAllowed = !allowInteraction
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
            kSecUseAuthenticationContext: context
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else {
            // Claude Code rewrites the item via /usr/bin/security on every token refresh,
            // which drops our "Always Allow" ACL entry. `security` created the item, so it
            // stays trusted and can read it without prompting.
            if !allowInteraction, let data = readKeychainDataViaSecurityCLI(service: service) {
                return data
            }
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        return result as? Data
    }

    private static let securityCLITimeout: TimeInterval = 5

    private static func readKeychainDataViaSecurityCLI(service: String) -> Data? {
        var status: SecKeychainStatus = 0
        guard SecKeychainGetStatus(nil, &status) == errSecSuccess,
              status & SecKeychainStatus(kSecUnlockStateStatus) != 0 else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["find-generic-password", "-s", service, "-w"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        // A stalled `security` (for example on a Keychain unlock prompt) must not hold the
        // Keychain lock, and with it every refresh, forever.
        let pid = process.processIdentifier
        let deadline = DispatchWorkItem { _ = Darwin.kill(pid, SIGKILL) }
        DispatchQueue.global().asyncAfter(deadline: .now() + securityCLITimeout, execute: deadline)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        deadline.cancel()
        return process.terminationStatus == 0 && !data.isEmpty ? data : nil
    }

    @MainActor
    internal func authorizeKeychainAccess() -> Bool {
        // Seen here, a changed login is no news to the next check, which would drop what is read now.
        let owner = login()
        cache.clear()
        cache.setFailureMessage(nil)
        guard let data = keychainData(allowInteraction: true) else {
            cache.storeUnavailable()
            return false
        }

        let oauth: ClaudeOAuthCredentials
        switch decodeKeychainCredentials(data) {
        case let .success(value):
            oauth = value
        case let .failure(issue):
            cache.setFailureMessage(ProviderFailure.credential(issue, command: signInCommand).message)
            cache.storeUnavailable()
            return false
        }
        guard isUsableForAuthorization(oauth) else {
            cache.setFailureMessage("Keychain access succeeded, but the Claude login has expired or is invalid. Run \(signInCommand) and sign in again, then choose Use Keychain.")
            cache.storeUnavailable()
            return false
        }

        defaults.value.set(refusedDirectories.filter { $0 != configDirectory }, forKey: Self.refusedKey)
        defaults.value.set(true, forKey: Self.keychainAccessDefaultsKey)
        cache.store(data, for: owner)
        return true
    }

    internal func disableKeychainAccess() {
        defaults.value.set(false, forKey: Self.keychainAccessDefaultsKey)
        cache.clear()
    }

    private func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func isUsableForAuthorization(_ oauth: ClaudeOAuthCredentials) -> Bool {
        guard nonEmpty(oauth.accessToken) != nil else { return false }
        guard let expiresAt = oauth.expiresAt?.value else { return true }
        guard let expiryDate = UsageDateParser.epoch(expiresAt) else { return false }
        return expiryDate > now().addingTimeInterval(30)
    }
}

private struct ClaudeSettingsFile: Decodable {
    struct Account: Decodable {
        let accountUuid: String?
        let organizationUuid: String?
        let emailAddress: String?
        let organizationType: String?
        let organizationRateLimitTier: String?

        private enum CodingKeys: String, CodingKey {
            case accountUuid, organizationUuid, emailAddress, organizationType, organizationRateLimitTier
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            accountUuid = try? container.decode(String.self, forKey: .accountUuid)
            organizationUuid = try? container.decode(String.self, forKey: .organizationUuid)
            emailAddress = try? container.decode(String.self, forKey: .emailAddress)
            organizationType = try? container.decode(String.self, forKey: .organizationType)
            organizationRateLimitTier = try? container.decode(String.self, forKey: .organizationRateLimitTier)
        }
    }

    let oauthAccount: Account?
}

private struct ClaudeCredentialEnvelope: Decodable, Sendable {
    let claudeAiOauth: ClaudeOAuthCredentials?
    let accessToken: String?
    let expiresAt: FlexibleDouble?

    var oauth: ClaudeOAuthCredentials? {
        if let claudeAiOauth,
           let accessToken = claudeAiOauth.accessToken,
           !accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return claudeAiOauth
        }
        if let accessToken {
            return ClaudeOAuthCredentials(accessToken: accessToken, expiresAt: expiresAt)
        }
        // A signed-out stub (empty token) must not shadow the live Keychain login.
        return nil
    }

    private enum CodingKeys: String, CodingKey {
        case claudeAiOauth
        case accessToken
        case expiresAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        claudeAiOauth = try? container.decode(ClaudeOAuthCredentials.self, forKey: .claudeAiOauth)
        accessToken = try? container.decode(String.self, forKey: .accessToken)
        expiresAt = try? container.decode(FlexibleDouble.self, forKey: .expiresAt)
    }
}

private struct ClaudeOAuthCredentials: Decodable, Sendable {
    let accessToken: String?
    let expiresAt: FlexibleDouble?

    private enum CodingKeys: String, CodingKey {
        case accessToken
        case expiresAt
    }

    init(accessToken: String?, expiresAt: FlexibleDouble?) {
        self.accessToken = accessToken
        self.expiresAt = expiresAt
    }
}

private struct ClaudeUsageResponse: Decodable, Sendable {
    /// Top-level limits first: they win over rows of the same window.
    private let limits: [ClaudeLimit]
    private let extraUsage: ClaudeExtraUsage?

    private enum CodingKeys: String, CodingKey {
        case fiveHour = "five_hour"
        case sevenDay = "seven_day"
        case sevenDaySonnet = "seven_day_sonnet"
        case sevenDayOpus = "seven_day_opus"
        case limits
        case extraUsage = "extra_usage"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func limit(_ key: CodingKeys, kind: ClaudeLimit.Kind, model: String? = nil) -> ClaudeLimit? {
            guard var limit = try? container.decode(ClaudeLimit.self, forKey: key) else { return nil }
            limit.kind = kind
            limit.model = model
            return limit
        }
        let topLevel = [
            limit(.fiveHour, kind: .session),
            limit(.sevenDay, kind: .weekly),
            limit(.sevenDaySonnet, kind: .weeklyModel, model: "Sonnet"),
            limit(.sevenDayOpus, kind: .weeklyModel, model: "Opus")
        ].compactMap { $0 }
        limits = topLevel + ((try? container.decode([ClaudeLimit].self, forKey: .limits)) ?? [])
        extraUsage = try? container.decode(ClaudeExtraUsage.self, forKey: .extraUsage)
    }

    var windows: [UsageWindow] {
        var windows: [UsageWindow] = []
        for kind in ClaudeLimit.Kind.allCases {
            for limit in limits where limit.kind == kind {
                guard let window = limit.window, !windows.contains(where: { $0.id == window.id }) else { continue }
                windows.append(window)
            }
        }
        if let extra = extraUsage?.window { windows.append(extra) }
        return windows
    }
}

private struct ClaudeLimit: Decodable, Sendable {
    enum Kind: String, CaseIterable, Decodable, Sendable {
        case session
        case weekly = "weekly_all"
        case weeklyModel = "weekly_scoped"
    }

    private struct Scope: Decodable {
        struct Model: Decodable {
            let displayName: String?

            private enum CodingKeys: String, CodingKey {
                case displayName = "display_name"
            }
        }

        let model: Model?
    }

    var kind: Kind?
    var model: String?
    private let percent: Double?
    private let resetsAt: String?

    private enum CodingKeys: String, CodingKey {
        case kind, percent, utilization, scope
        case resetsAt = "resets_at"
    }

    /// Never throws, so one malformed row does not cost the others.
    init(from decoder: Decoder) {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        kind = try? container?.decode(Kind.self, forKey: .kind)
        model = (try? container?.decode(Scope.self, forKey: .scope))?.model?.displayName
        percent = (try? container?.decode(FlexibleDouble.self, forKey: .utilization))?.value
            ?? (try? container?.decode(FlexibleDouble.self, forKey: .percent))?.value
        resetsAt = try? container?.decode(String.self, forKey: .resetsAt)
    }

    /// IDs match OMP's, so history and alerts carry over when the source changes.
    var window: UsageWindow? {
        switch kind {
        case .session:
            return window(id: "anthropic:5h", label: "5-hour", periodSeconds: 18_000)
        case .weekly:
            return window(id: "anthropic:7d", label: "Weekly", periodSeconds: 604_800)
        case .weeklyModel:
            guard let name = model?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
            let slug = name.lowercased().replacing(/[^a-z0-9]+/, with: "-")
            return window(id: "anthropic:7d:\(slug)", label: "Weekly · \(name)", periodSeconds: 604_800)
        case nil:
            return nil
        }
    }

    private func window(id: String, label: String, periodSeconds: Double) -> UsageWindow? {
        guard let percent else { return nil }
        return UsageWindow(
            id: id,
            label: label,
            used: min(max(percent, 0), 100),
            limit: 100,
            unit: .percent,
            resetDate: UsageDateParser.iso8601(resetsAt),
            periodSeconds: periodSeconds
        )
    }
}

private struct ClaudeExtraUsage: Decodable, Sendable {
    private let isEnabled: Bool?
    private let monthlyLimit: Double?
    private let usedCredits: Double?
    private let decimalPlaces: Double?
    private let currency: String?

    private enum CodingKeys: String, CodingKey {
        case isEnabled = "is_enabled"
        case monthlyLimit = "monthly_limit"
        case usedCredits = "used_credits"
        case decimalPlaces = "decimal_places"
        case currency
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try? container.decode(Bool.self, forKey: .isEnabled)
        monthlyLimit = (try? container.decode(FlexibleDouble.self, forKey: .monthlyLimit))?.value
        usedCredits = (try? container.decode(FlexibleDouble.self, forKey: .usedCredits))?.value
        decimalPlaces = (try? container.decode(FlexibleDouble.self, forKey: .decimalPlaces))?.value
        currency = try? container.decode(String.self, forKey: .currency)
    }

    var window: UsageWindow? {
        let places = decimalPlaces ?? 2
        guard isEnabled == true, currency?.uppercased() == "USD", (0...6).contains(places),
              let monthlyLimit, monthlyLimit > 0, let usedCredits else { return nil }
        let unitsPerDollar = pow(10, places)
        return UsageWindow(
            id: "anthropic:extra",
            label: "Extra usage",
            used: max(usedCredits, 0) / unitsPerDollar,
            limit: monthlyLimit / unitsPerDollar,
            unit: .currency,
            resetDate: nil
        )
    }
}

