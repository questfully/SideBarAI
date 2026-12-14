import CryptoKit
import Darwin
import Foundation

struct OMPAccountIdentity: Equatable, Sendable {
    let provider: String
    let accountID: String?
    let email: String?
    let organizationID: String?
    let projectID: String?

    init(
        provider: String,
        accountID: String? = nil,
        email: String? = nil,
        organizationID: String? = nil,
        projectID: String? = nil
    ) {
        self.provider = provider.trimmingCharacters(in: .whitespacesAndNewlines)
        self.accountID = Self.normalized(accountID)
        self.email = Self.normalized(email)
        self.organizationID = Self.normalized(organizationID)
        self.projectID = Self.normalized(projectID)
    }

    var credentialPinHash: String? {
        guard accountID != nil || email != nil else { return nil }

        let value = [
            provider,
            accountID ?? "",
            email ?? "",
            organizationID ?? "",
            projectID ?? ""
        ].joined(separator: "\u{0}")
        let digest = SHA256.hash(data: Data(value.utf8))
        return digest.map { String(format: "%02x", Int($0)) }.joined()
    }

    private static func normalized(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

struct OMPModelUsageReport: Sendable {
    let summaries: [ModelUsageSummary]
    let unattributedRequestCount: Int
    let pricing: ModelPricingCatalog?
}

actor OMPModelUsageSource {
    static let lookbackInterval: TimeInterval = 30 * 24 * 60 * 60
    static let lookbackLabel = "last 30 days"

    private let sessionsDirectory: URL
    private let cacheLifetime: TimeInterval
    private var cachedSessions: [URL: CachedSession] = [:]
    private var sessionOrder: [URL] = []
    private var cachedAt: Date?

    init(
        sessionsDirectory: URL? = nil,
        cacheLifetime: TimeInterval = 2
    ) {
        let directory = sessionsDirectory ?? Self.defaultSessionsDirectory()
        self.sessionsDirectory = directory.standardizedFileURL
        self.cacheLifetime = cacheLifetime.isFinite && cacheLifetime > 0 ? cacheLifetime : 0
    }

    func report(
        for identity: OMPAccountIdentity,
        now: Date = Date()
    ) -> OMPModelUsageReport {
        let credentialPinHash = identity.credentialPinHash
        let provider = identity.provider.lowercased()

        let cutoff = now.addingTimeInterval(-Self.lookbackInterval)
        refreshEvents(modifiedAfter: cutoff)
        var grouped: [String: ModelUsageAccumulator] = [:]
        var order: [String] = []
        var unattributedRequestCount = 0
        for fileURL in sessionOrder {
            guard let session = cachedSessions[fileURL] else { continue }
            for event in session.events where event.provider == provider
                && event.timestamp >= cutoff && event.timestamp <= now {
                guard let eventPin = event.credentialPinHash else {
                    unattributedRequestCount += 1
                    continue
                }
                guard eventPin == credentialPinHash else { continue }
                if grouped[event.modelID] == nil { order.append(event.modelID) }
                grouped[event.modelID, default: ModelUsageAccumulator()].add(event)
            }
        }
        return OMPModelUsageReport(
            summaries: order.compactMap { grouped[$0]?.summary(modelID: $0) },
            unattributedRequestCount: unattributedRequestCount,
            pricing: ModelPricingCatalog(ompProvider: provider)
        )
    }

    private static func defaultSessionsDirectory() -> URL {
        let homeDirectory = FileManager.default.homeDirectoryForCurrentUser
        let agentDirectory: URL
        if let configured = ProcessInfo.processInfo.environment["PI_CODING_AGENT_DIR"],
           !configured.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            agentDirectory = URL(fileURLWithPath: configured)
        } else {
            agentDirectory = homeDirectory.appendingPathComponent(".omp/agent", isDirectory: true)
        }
        return agentDirectory
            .standardizedFileURL
            .appendingPathComponent("sessions", isDirectory: true)
    }

    private func refreshEvents(modifiedAfter cutoff: Date) {
        if let cachedAt, Date().timeIntervalSince(cachedAt) < cacheLifetime { return }
        var sessions: [URL: CachedSession] = [:]
        var order: [URL] = []
        defer {
            cachedSessions = sessions
            sessionOrder = order
            cachedAt = Date()
        }
        guard let enumerator = FileManager.default.enumerator(
            at: sessionsDirectory, includingPropertiesForKeys: nil, options: []
        ) else { return }

        let decoder = JSONDecoder()
        for case let fileURL as URL in enumerator {
            guard fileURL.pathExtension == "jsonl",
                  let stamp = SessionFileStamp(fileURL),
                  // A file last written before the window can't hold events inside it.
                  stamp.modifiedAt >= cutoff else { continue }
            if let cached = cachedSessions[fileURL], cached.stamp == stamp {
                sessions[fileURL] = cached
            } else {
                guard let data = try? Data(contentsOf: fileURL) else { continue }
                // A concurrent writer must not make a partial read reusable.
                let stableStamp = SessionFileStamp(fileURL) == stamp ? stamp : nil
                sessions[fileURL] = CachedSession(
                    stamp: stableStamp, events: Self.parseEvents(data, decoder: decoder)
                )
            }
            order.append(fileURL)
        }
        // Replacing the cache also removes deleted or unreadable session files.
    }

    private static func parseEvents(_ data: Data, decoder: JSONDecoder) -> [OMPPinnedModelUsageEvent] {
        var events: [OMPPinnedModelUsageEvent] = []
        var pinsByProvider: [String: String] = [:]
        var serviceTier: CodexServiceTier = .standard
        let newline = Data([0x0A])
        var start = data.startIndex
        while start < data.endIndex {
            let separator = data.range(of: newline, in: start..<data.endIndex)
            let end = separator?.lowerBound ?? data.endIndex
            let line = data[start..<end]
            start = separator?.upperBound ?? data.endIndex
            guard !line.isEmpty, let entry = try? decoder.decode(OMPSessionEntry.self, from: line) else { continue }
            switch entry {
            case let .pin(provider, hash):
                guard let provider = normalized(provider), let hash = normalized(hash) else { continue }
                pinsByProvider[provider.lowercased()] = hash.lowercased()
            case let .tier(tier):
                serviceTier = tier
            case let .usage(provider, model, usage, timestamp):
                guard let provider = normalized(provider)?.lowercased(),
                      let modelID = normalized(model) else { continue }
                let pin = pinsByProvider[provider]
                events.append(OMPPinnedModelUsageEvent(
                    provider: provider, credentialPinHash: pin, modelID: modelID, timestamp: timestamp,
                    input: usage.inputValue, output: usage.outputValue,
                    cacheRead: usage.cacheReadValue, cacheWrite: usage.cacheWriteValue,
                    total: usage.totalValue,
                    estimatedCost: pin == nil ? nil : usage.estimatedCost(
                        provider: provider, modelID: modelID, serviceTier: serviceTier
                    )
                ))
            case .ignored:
                continue
            }
        }
        return events
    }

    private static func normalized(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

private struct CachedSession {
    let stamp: SessionFileStamp?
    let events: [OMPPinnedModelUsageEvent]
}

// Size and modification time alone miss same-size rewrites and replacements.
private struct SessionFileStamp: Equatable {
    private let device: dev_t
    private let inode: ino_t
    private let size: off_t
    private let modifiedSeconds: Int
    private let modifiedNanoseconds: Int
    private let changedSeconds: Int
    private let changedNanoseconds: Int

    init?(_ url: URL) {
        var info = stat()
        let result = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(-1) }
            return fstatat(AT_FDCWD, path, &info, 0)
        }
        guard result == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        device = info.st_dev
        inode = info.st_ino
        size = info.st_size
        modifiedSeconds = info.st_mtimespec.tv_sec
        modifiedNanoseconds = info.st_mtimespec.tv_nsec
        changedSeconds = info.st_ctimespec.tv_sec
        changedNanoseconds = info.st_ctimespec.tv_nsec
    }

    var modifiedAt: Date {
        Date(timeIntervalSince1970: TimeInterval(modifiedSeconds) + TimeInterval(modifiedNanoseconds) / 1e9)
    }
}

private struct OMPPinnedModelUsageEvent: Sendable {
    let provider: String
    let credentialPinHash: String?
    let modelID: String
    let timestamp: Date
    let input: Double
    let output: Double
    let cacheRead: Double
    let cacheWrite: Double
    let total: Double
    let estimatedCost: Double?
}

/// Sums one model's usage; shared by per-account reports and the consolidated Codex card.
struct ModelUsageAccumulator: Sendable {
    private var requestCount = 0
    private var inputTokens = 0.0
    private var outputTokens = 0.0
    private var cacheReadTokens = 0.0
    private var cacheWriteTokens = 0.0
    private var totalTokens = 0.0
    private var estimatedCost = 0.0
    private var hasCompleteCost = true
    private var isValid = true

    fileprivate mutating func add(_ event: OMPPinnedModelUsageEvent) {
        add(requests: 1, input: event.input, output: event.output, cacheRead: event.cacheRead,
            cacheWrite: event.cacheWrite, total: event.total, cost: event.estimatedCost)
    }

    mutating func add(_ summary: ModelUsageSummary) {
        add(requests: summary.requestCount, input: summary.inputTokens, output: summary.outputTokens,
            cacheRead: summary.cacheReadTokens, cacheWrite: summary.cacheWriteTokens,
            total: summary.totalTokens, cost: summary.estimatedCost)
    }

    private mutating func add(
        requests: Int, input: Double, output: Double, cacheRead: Double,
        cacheWrite: Double, total: Double, cost: Double?
    ) {
        let (nextRequestCount, requestOverflow) = requestCount.addingReportingOverflow(requests)
        guard !requestOverflow else {
            isValid = false
            return
        }

        let nextInputTokens = inputTokens + input
        let nextOutputTokens = outputTokens + output
        let nextCacheReadTokens = cacheReadTokens + cacheRead
        let nextCacheWriteTokens = cacheWriteTokens + cacheWrite
        let nextTotalTokens = totalTokens + total
        guard nextInputTokens.isFinite, nextInputTokens >= 0,
              nextOutputTokens.isFinite, nextOutputTokens >= 0,
              nextCacheReadTokens.isFinite, nextCacheReadTokens >= 0,
              nextCacheWriteTokens.isFinite, nextCacheWriteTokens >= 0,
              nextTotalTokens.isFinite, nextTotalTokens >= 0 else {
            isValid = false
            return
        }

        requestCount = nextRequestCount
        inputTokens = nextInputTokens
        outputTokens = nextOutputTokens
        cacheReadTokens = nextCacheReadTokens
        cacheWriteTokens = nextCacheWriteTokens
        totalTokens = nextTotalTokens

        if let cost {
            let nextEstimatedCost = estimatedCost + cost
            guard nextEstimatedCost.isFinite, nextEstimatedCost >= 0 else {
                isValid = false
                return
            }
            estimatedCost = nextEstimatedCost
        } else {
            hasCompleteCost = false
        }
    }

    func summary(modelID: String) -> ModelUsageSummary? {
        guard isValid,
              requestCount > 0 else {
            return nil
        }
        return ModelUsageSummary(
            modelID: modelID,
            requestCount: requestCount,
            inputTokens: inputTokens,
            outputTokens: outputTokens,
            cacheReadTokens: cacheReadTokens,
            cacheWriteTokens: cacheWriteTokens,
            totalTokens: totalTokens,
            estimatedCost: hasCompleteCost ? estimatedCost : nil
        )
    }

}

private enum OMPSessionEntry: Decodable, Sendable {
    case pin(String, String)
    case tier(CodexServiceTier)
    case usage(String, String, OMPTokenUsagePayload, Date)
    case ignored

    private enum CodingKeys: String, CodingKey {
        case type, timestamp, provider, model, hash, usage, message, serviceTier, role
    }

    init(from decoder: Decoder) throws {
        let entry = try decoder.container(keyedBy: CodingKeys.self)
        let payload: KeyedDecodingContainer<CodingKeys>
        let messageDate: Date?
        switch try entry.decode(String.self, forKey: .type) {
        case "credential_pin":
            self = try .pin(entry.decode(String.self, forKey: .provider), entry.decode(String.self, forKey: .hash))
            return
        case "service_tier_change":
            self = .tier((try? entry.decode(OMPServiceTierSelection.self, forKey: .serviceTier))?.value ?? .unsupported)
            return
        case "model_usage":
            payload = entry
            messageDate = nil
        case "message":
            payload = try entry.nestedContainer(keyedBy: CodingKeys.self, forKey: .message)
            guard try payload.decode(String.self, forKey: .role) == "assistant" else {
                self = .ignored
                return
            }
            messageDate = try payload.decodeIfPresent(OMPHistoryDate.self, forKey: .timestamp)?.date
        default:
            self = .ignored
            return
        }

        guard let usage = try payload.decodeIfPresent(OMPTokenUsagePayload.self, forKey: .usage),
              let date = try messageDate ?? entry.decode(OMPHistoryDate.self, forKey: .timestamp).date else {
            self = .ignored
            return
        }
        self = try .usage(
            payload.decode(String.self, forKey: .provider),
            payload.decode(String.self, forKey: .model), usage, date
        )
    }
}

private struct OMPHistoryDate: Decodable, Sendable {
    let date: Date?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            date = nil
        } else if let value = try? container.decode(FlexibleDouble.self) {
            date = UsageDateParser.epoch(value.value)
        } else if let value = try? container.decode(String.self) {
            date = UsageDateParser.iso8601(value)
        } else {
            date = nil
        }
    }
}

private struct OMPTokenUsagePayload: Decodable, Sendable {
    let input: FlexibleDouble?
    let output: FlexibleDouble?
    let cacheRead: FlexibleDouble?
    let cacheWrite: FlexibleDouble?
    let totalTokens: FlexibleDouble?
    let oneHourCacheWrite: FlexibleDouble?

    private enum CodingKeys: String, CodingKey {
        case input
        case output
        case cacheRead
        case cacheWrite
        case totalTokens
        case cttl
    }

    private enum CacheTTLKeys: String, CodingKey { case ephemeral1h }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        input = try? container.decode(FlexibleDouble.self, forKey: .input)
        output = try? container.decode(FlexibleDouble.self, forKey: .output)
        cacheRead = try? container.decode(FlexibleDouble.self, forKey: .cacheRead)
        cacheWrite = try? container.decode(FlexibleDouble.self, forKey: .cacheWrite)
        totalTokens = try? container.decode(FlexibleDouble.self, forKey: .totalTokens)
        oneHourCacheWrite = try? container.nestedContainer(keyedBy: CacheTTLKeys.self, forKey: .cttl)
            .decode(FlexibleDouble.self, forKey: .ephemeral1h)
    }

    var inputValue: Double { nonNegative(input?.value) }
    var outputValue: Double { nonNegative(output?.value) }
    var cacheReadValue: Double { nonNegative(cacheRead?.value) }
    var cacheWriteValue: Double { nonNegative(cacheWrite?.value) }

    var totalValue: Double {
        if let totalTokens, totalTokens.value.isFinite, totalTokens.value >= 0 {
            return totalTokens.value
        }
        return inputValue + outputValue + cacheReadValue + cacheWriteValue
    }

    func estimatedCost(provider: String, modelID: String, serviceTier: CodexServiceTier) -> Double? {
        // A total alone cannot distinguish expensive output from discounted cached input.
        guard let pricing = ModelPricingCatalog(ompProvider: provider),
              let input = input?.value, let output = output?.value,
              let cacheRead = cacheRead?.value, let cacheWrite = cacheWrite?.value else { return nil }
        let componentTotal = input + output + cacheRead + cacheWrite
        if let totalTokens, totalTokens.value != componentTotal { return nil }
        switch pricing {
        case .openAICodex:
            return CodexModelPricing.estimate(
                modelID: modelID, input: input, output: output,
                cacheRead: cacheRead, cacheWrite: cacheWrite, serviceTier: serviceTier
            )
        case .anthropic:
            // OMP's service tier records only OpenAI speed; Claude assumes standard speed.
            return ClaudeModelPricing.estimate(
                modelID: modelID, input: input, output: output,
                cacheRead: cacheRead, cacheWrite: cacheWrite,
                oneHourCacheWrite: oneHourCacheWrite?.value ?? 0
            )
        }
    }

    private func nonNegative(_ value: Double?) -> Double {
        guard let value, value.isFinite, value >= 0 else { return 0 }
        return value
    }
}

private struct OMPServiceTierSelection: Decodable {
    let value: CodexServiceTier

    private enum CodingKeys: String, CodingKey { case openai }

    init(from decoder: Decoder) throws {
        if try decoder.singleValueContainer().decodeNil() {
            value = .standard
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decodeIfPresent(String.self, forKey: .openai) {
        case nil, "default", "standard": value = .standard
        case "priority", "fast": value = .fast
        default: value = .unsupported
        }
    }
}
