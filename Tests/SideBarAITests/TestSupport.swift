import Foundation
import Testing
@testable import SideBarAI

/// Settings on a throwaway suite; remove the suite when done. `alertsEnabled: nil` is a first launch.
@MainActor
func makeSettings(
    alertsEnabled: Bool? = false,
    seed: [String: Any] = [:]
) throws -> (settings: AppSettings, suite: String) {
    let suite = "SideBarAITests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    if let alertsEnabled { defaults.set(alertsEnabled, forKey: "SideBarAI.quotaAlertsEnabled") }
    for (key, value) in seed { defaults.set(value, forKey: key) }
    return (AppSettings(defaults: defaults), suite)
}

@MainActor
func waitUntil(_ condition: @MainActor () async -> Bool) async {
    for _ in 0..<400 {
        if await condition() { return }
        try? await Task.sleep(for: .milliseconds(5))
    }
}

@MainActor
func waitForRefresh(_ store: UsageStore) async {
    await waitUntil { !store.isRefreshing }
}

@MainActor
func settle() async {
    for _ in 0..<8 {
        await Task.yield()
    }
}

func makeHome() throws -> URL {
    let home = FileManager.default.temporaryDirectory
        .appendingPathComponent("SideBarAI-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    return home
}

func write(_ content: String, to url: URL) throws {
    let directory = url.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data(content.utf8).write(to: url)
}


/// Canned HTTP responses by path. Each session carries its own set, so suites can run in parallel.
func fixtureSession(
    _ fixtures: [String: String],
    statusCodes: [String: Int] = [:]
) -> URLSession {
    let id = FixtureURLProtocol.register(fixtures.mapValues { Data($0.utf8) }, statusCodes: statusCodes)
    let configuration = URLSessionConfiguration.ephemeral
    configuration.httpAdditionalHeaders = [FixtureURLProtocol.idHeader: id]
    configuration.protocolClasses = [FixtureURLProtocol.self]
    return URLSession(configuration: configuration)
}

struct StubAdapter: UsageProviderAdapter {
    let provider: Provider
    let recordID: String
    let accountLabel: String?
    let planLabel: String?
    let localOwners: Set<String>
    let state: ProviderState

    init(
        provider: Provider,
        recordID: String? = nil,
        accountLabel: String? = nil,
        planLabel: String? = nil,
        localOwners: Set<String> = [],
        state: ProviderState
    ) {
        self.provider = provider
        self.recordID = recordID ?? provider.rawValue
        self.accountLabel = accountLabel
        self.planLabel = planLabel
        self.localOwners = localOwners
        self.state = state
    }

    func fetch() async -> ProviderState {
        state
    }
}

/// Its answer can change between checks, and it counts them.
actor ChangingAdapter: UsageProviderAdapter {
    nonisolated let provider: Provider
    private var state: ProviderState
    private(set) var fetchCount = 0

    init(provider: Provider, state: ProviderState) {
        self.provider = provider
        self.state = state
    }

    func answer(_ state: ProviderState) {
        self.state = state
    }

    func fetch() async -> ProviderState {
        fetchCount += 1
        return state
    }
}

final class KeychainReaderRecorder: @unchecked Sendable {
    let data: Data?
    var values: [Bool] = []

    init(data: Data?) {
        self.data = data
    }
}

final class FixtureURLProtocol: URLProtocol, @unchecked Sendable {
    static let idHeader = "X-Fixture-ID"

    private struct Fixture {
        let bodies: [String: Data]
        let statusCodes: [String: Int]
        var authorizationHeaders: [String] = []
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var registry: [String: Fixture] = [:]

    static func register(_ bodies: [String: Data], statusCodes: [String: Int]) -> String {
        let id = UUID().uuidString
        lock.withLock { registry[id] = Fixture(bodies: bodies, statusCodes: statusCodes) }
        return id
    }

    /// `Authorization` values the session sent, oldest first.
    static func authorizationHeaders(of session: URLSession) -> [String] {
        let id = session.configuration.httpAdditionalHeaders?[idHeader] as? String ?? ""
        return lock.withLock { registry[id]?.authorizationHeaders ?? [] }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let id = request.value(forHTTPHeaderField: Self.idHeader) ?? ""
        let authorization = request.value(forHTTPHeaderField: "Authorization")
        let fixture = Self.lock.withLock {
            if let authorization { Self.registry[id]?.authorizationHeaders.append(authorization) }
            return Self.registry[id]
        }
        guard let url = request.url, let data = fixture?.bodies[url.path] else {
            client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist))
            return
        }
        guard let response = HTTPURLResponse(
            url: url,
            statusCode: fixture?.statusCodes[url.path] ?? 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }

        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class CancellingURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
    }

    override func stopLoading() {}
}

struct StubUsageCommandRunner: UsageCommandRunning {
    let data: Data

    func run() async throws -> Data {
        data
    }
}

actor CountingUsageCommandRunner: UsageCommandRunning {
    let data: Data
    private(set) var callCount = 0

    init(data: Data) { self.data = data }

    func run() async throws -> Data {
        callCount += 1
        return data
    }
}
