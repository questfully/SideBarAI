import Foundation
@testable import SideBarAI

@MainActor
func waitForRefresh(_ store: UsageStore) async {
    for _ in 0..<100 {
        if !store.isRefreshing { return }
        try? await Task.sleep(for: .milliseconds(10))
    }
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
    let customRecordID: String?
    let customAccountLabel: String?
    let customIsActive: Bool
    let customPlanLabel: String?
    let state: ProviderState

    var recordID: String { customRecordID ?? provider.rawValue }
    var accountLabel: String? { customAccountLabel }
    var isActive: Bool { customIsActive }
    var planLabel: String? { customPlanLabel }

    init(
        provider: Provider,
        recordID: String? = nil,
        accountLabel: String? = nil,
        isActive: Bool = false,
        planLabel: String? = nil,
        state: ProviderState
    ) {
        self.provider = provider
        self.customRecordID = recordID
        self.customAccountLabel = accountLabel
        self.customIsActive = isActive
        self.customPlanLabel = planLabel
        self.state = state
    }

    func fetch() async -> ProviderState {
        state
    }
}

actor FetchCounter {
    private var count = 0

    func increment() {
        count += 1
    }

    func value() -> Int {
        count
    }
}

struct CountingAdapter: UsageProviderAdapter {
    let provider: Provider
    let counter: FetchCounter
    let state: ProviderState

    func fetch() async -> ProviderState {
        await counter.increment()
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
