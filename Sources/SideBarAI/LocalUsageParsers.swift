import Darwin
import Foundation

enum ServiceTier: String, Codable, Sendable {
    case standard
    case fast
    case unsupported

    init(_ name: String?) {
        switch name?.lowercased() {
        case nil, "none", "auto", "default", "standard": self = .standard
        case "priority", "fast": self = .fast
        default: self = .unsupported
        }
    }
}

/// OMP's IDs for the two providers with a published rate card.
enum RatedProviderID {
    static let claude = "anthropic"
    static let codex = "openai-codex"
}

/// What a price depends on besides the model and the token counts.
struct PriceClass: OptionSet, Hashable, Sendable {
    let rawValue: UInt8

    static let fast = PriceClass(rawValue: 1)
    static let usOnly = PriceClass(rawValue: 2)
    static let longPrompt = PriceClass(rawValue: 4)
    static let unpriceable = PriceClass(rawValue: 8)
}

struct LocalUsageKey: Hashable, Sendable {
    /// Epoch seconds / 900. Every time zone's midnight falls on a quarter hour.
    let quarterHour: Int
    let owner: String?
    let providerID: String
    let model: String
    let project: String
    let priceClass: PriceClass

    static func quarterHour(of date: Date) -> Int {
        Int((date.timeIntervalSince1970 / 900).rounded(.down))
    }
}

/// Written to the cache file byte for byte: raise `LocalUsageCache.currentVersion` when the fields change.
struct LocalUsageSums: Sendable {
    var requests = 0.0
    var tokens = 0.0
    var input = 0.0
    var output = 0.0
    var cacheRead = 0.0
    var fiveMinuteCacheWrite = 0.0
    var oneHourCacheWrite = 0.0
    var recordedCost = 0.0

    static func += (lhs: inout LocalUsageSums, rhs: LocalUsageSums) {
        lhs.requests += rhs.requests
        lhs.tokens += rhs.tokens
        lhs.input += rhs.input
        lhs.output += rhs.output
        lhs.cacheRead += rhs.cacheRead
        lhs.fiveMinuteCacheWrite += rhs.fiveMinuteCacheWrite
        lhs.oneHourCacheWrite += rhs.oneHourCacheWrite
        lhs.recordedCost += rhs.recordedCost
    }

    func cost(for key: LocalUsageKey) -> Double? {
        guard !key.priceClass.contains(.unpriceable) else { return nil }
        let tier: ServiceTier = key.priceClass.contains(.fast) ? .fast : .standard
        switch key.providerID {
        case RatedProviderID.claude:
            return ClaudeModelPricing.estimate(
                modelID: key.model, input: input, output: output, cacheRead: cacheRead,
                cacheWrite: fiveMinuteCacheWrite + oneHourCacheWrite, oneHourCacheWrite: oneHourCacheWrite,
                serviceTier: tier, longPrompt: key.priceClass.contains(.longPrompt),
                usOnly: key.priceClass.contains(.usOnly)
            )
        case RatedProviderID.codex:
            return CodexModelPricing.estimate(
                modelID: key.model, input: input, output: output, cacheRead: cacheRead,
                cacheWrite: fiveMinuteCacheWrite + oneHourCacheWrite, serviceTier: tier
            )
        default:
            return recordedCost
        }
    }
}

/// A hash that is the same after a restart, unlike Swift's own.
func fnv1a(_ bytes: some Sequence<UInt8>, seed: Int64 = Int64(bitPattern: 0xcbf2_9ce4_8422_2325)) -> Int64 {
    var hash = seed
    for byte in bytes {
        hash = (hash ^ Int64(byte)) &* 0x0000_0100_0000_01b3
    }
    return hash
}

/// One counted request.
struct LocalUsageEntry: Sendable {
    let requestID: Int64?
    let key: LocalUsageKey
    let sums: LocalUsageSums
}

/// Token counts as one log line gives them; nil where the line has no usable number.
private struct RequestTokens {
    let input: Double?
    let output: Double?
    let cacheRead: Double?
    let cacheWrite: Double?
    var oneHourCacheWrite: Double?
    var total: Double?
}

/// Reads one log file line by line. Everything needed to go on from the last line lives here and is cached.
struct LocalUsageParser: Codable, Sendable {
    let source: LocalUsageSource
    /// Owner of every request in the folder, when the folder decides it.
    let rootOwner: String?
    private var project = LocalUsageParser.projectName(nil)
    /// Owner tags by provider ID, from OMP's credential pins or the Codex session header.
    private var owners: [String: String] = [:]
    /// Session tiers by provider ID; missing means standard.
    private var tiers: [String: ServiceTier] = [:]
    private var model: String?
    private var hasSessionHeader = false
    private var hasUsageRecords = false
    private(set) var lastSessionTotal: Double?

    init(source: LocalUsageSource, rootOwner: String?) {
        self.source = source
        self.rootOwner = rootOwner
    }

    mutating func parse(_ line: UnsafeRawBufferPointer, decoder: JSONDecoder) -> LocalUsageEntry? {
        switch source {
        case .omp: parseOMP(line, decoder: decoder)
        case .claudeCode: parseClaudeCode(line, decoder: decoder)
        case .codex: parseCodex(line, decoder: decoder)
        }
    }

    static func projectName(_ directory: String?) -> String {
        guard var path = directory, !path.isEmpty else { return "Unknown" }
        if let range = path.range(of: "/.claude/worktrees/") { path = String(path[..<range.lowerBound]) }
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        if path == homePath { return "Home" }
        if temporaryPaths.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { return "Temporary" }
        return path.split(separator: "/").last.map(String.init) ?? path
    }

    private static let homePath = NSHomeDirectory()
    private static let temporaryPaths = ["/tmp", "/private/tmp", "/var/folders", "/private/var/folders"]

    private static func trimmed(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    private func requestID(_ id: String?, _ suffix: String? = nil) -> Int64? {
        guard let id, !id.isEmpty else { return nil }
        let hash = fnv1a(id.utf8, seed: fnv1a(source.rawValue.utf8))
        guard let suffix else { return hash }
        return fnv1a(suffix.utf8, seed: fnv1a(CollectionOfOne(UInt8(0)), seed: hash))
    }

    private mutating func parseOMP(_ line: UnsafeRawBufferPointer, decoder: JSONDecoder) -> LocalUsageEntry? {
        switch line.entryType {
        case "session":
            if let session = decoder.decode(OMPSession.self, line: line) {
                project = Self.projectName(session.cwd)
            }
        case "credential_pin":
            if let pin = decoder.decode(OMPCredentialPin.self, line: line),
               let provider = Self.trimmed(pin.provider), let hash = Self.trimmed(pin.hash) {
                owners[provider.lowercased()] = "pin:\(hash.lowercased())"
            }
        case "service_tier_change":
            // An unreadable change must not be priced as if nothing changed.
            let change = decoder.decode(OMPTierChange.self, line: line)
            tiers = [
                RatedProviderID.codex: change.map { ServiceTier($0.serviceTier?.openai) } ?? .unsupported,
                RatedProviderID.claude: change.map { ServiceTier($0.serviceTier?.anthropic) } ?? .unsupported
            ]
        case "model_usage":
            guard line.contains("\"usage\""),
                  let request = decoder.decode(OMPRequest.self, line: line) else { return nil }
            return ompEntry(request, id: request.id?.text, loggedAt: request.timestamp)
        case "message":
            guard line.contains("\"usage\""),
                  let entry = decoder.decode(OMPMessageEntry.self, line: line),
                  entry.message.role == "assistant" else { return nil }
            return ompEntry(entry.message, id: entry.id?.text, loggedAt: entry.timestamp)
        default:
            break
        }
        return nil
    }

    private func ompEntry(_ request: OMPRequest, id: String?, loggedAt: LogDate?) -> LocalUsageEntry? {
        guard let usage = request.usage,
              let providerID = Self.trimmed(request.provider)?.lowercased(),
              let model = Self.trimmed(request.model),
              let date = request.timestamp?.date ?? loggedAt?.date else { return nil }
        let credential = request.credentialId?.value.flatMap { Int(exactly: $0) }.map { "cred:\(providerID):\($0)" }
        return entry(
            // A copied entry keeps its ID and time. The provider's response ID is no help: local servers may repeat it.
            requestID: id.flatMap { id in loggedAt?.timestampText.flatMap { requestID(id, $0) } },
            date: date, owner: owners[providerID] ?? credential, providerID: providerID, model: model,
            tokens: RequestTokens(
                input: usage.input?.value, output: usage.output?.value,
                cacheRead: usage.cacheRead?.value, cacheWrite: usage.cacheWrite?.value,
                oneHourCacheWrite: usage.cttl?.ephemeral1h?.value, total: usage.totalTokens?.value
            ),
            tier: request.serviceTier.map { ServiceTier($0) } ?? tiers[providerID] ?? .standard,
            recordedCost: usage.cost?.total?.value ?? 0
        )
    }

    private mutating func parseClaudeCode(_ line: UnsafeRawBufferPointer, decoder: JSONDecoder) -> LocalUsageEntry? {
        guard line.contains("\"usage\""),
              let response = decoder.decode(ClaudeCodeEntry.self, line: line),
              response.type == "assistant",
              let message = response.message, let usage = message.usage,
              let model = Self.trimmed(message.model), model != "<synthetic>",
              let date = response.timestamp?.date else { return nil }

        project = Self.projectName(response.cwd)
        return entry(
            requestID: requestID(message.id, response.requestId),
            date: date, owner: rootOwner, providerID: RatedProviderID.claude, model: model,
            tokens: RequestTokens(
                input: usage.input?.value, output: usage.output?.value,
                cacheRead: usage.cacheRead?.value, cacheWrite: usage.cacheWrite?.value,
                oneHourCacheWrite: usage.cacheCreation?.oneHour?.value
            ),
            tier: ServiceTier(usage.speed), usOnly: usage.inferenceGeo?.lowercased() == "us"
        )
    }

    private mutating func parseCodex(_ line: UnsafeRawBufferPointer, decoder: JSONDecoder) -> LocalUsageEntry? {
        switch line.entryType {
        case "session_meta":
            // A second header describes the parent session.
            guard !hasSessionHeader,
                  let session = decoder.decode(CodexEntry<CodexSession>.self, line: line)?.payload else { return nil }
            hasSessionHeader = true
            project = Self.projectName(session.cwd)
            if let account = Self.trimmed(session.accountID) {
                owners[RatedProviderID.codex] = "chatgpt:\(account)"
            }
        case "turn_context":
            guard let turn = decoder.decode(CodexEntry<CodexTurn>.self, line: line)?.payload else { return nil }
            if let model = Self.trimmed(turn.model) { self.model = model }
            if let cwd = turn.cwd { project = Self.projectName(cwd) }
        case "token_usage_record":
            guard line.contains("\"usage\""),
                  let record = decoder.decode(CodexEntry<CodexUsageRecord>.self, line: line),
                  let usage = record.payload.usage else { return nil }
            hasUsageRecords = true
            return codexEntry(
                usage, model: record.payload.model, at: record.timestamp, responseID: record.payload.responseID?.text
            )
        case "event_msg":
            if line.contains("\"thread_settings_applied\"") {
                if let event = decoder.decode(CodexEntry<CodexSettingsEvent>.self, line: line)?.payload,
                   event.type == "thread_settings_applied" {
                    tiers[RatedProviderID.codex] = ServiceTier(event.settings?.serviceTier)
                }
            } else if !hasUsageRecords, line.contains("\"token_count\"") {
                guard let event = decoder.decode(CodexEntry<CodexTokenCount>.self, line: line),
                      event.payload.type == "token_count", let info = event.payload.info else { return nil }
                if let total = info.sessionTotal?.total?.value {
                    // The same count is sent again when only the rate limits changed.
                    guard total != lastSessionTotal else { return nil }
                    lastSessionTotal = total
                }
                guard let usage = info.lastUsage else { return nil }
                return codexEntry(usage, model: nil, at: event.timestamp)
            }
        default:
            break
        }
        return nil
    }

    private func codexEntry(
        _ usage: CodexUsage, model recordedModel: String?, at timestamp: LogDate?, responseID: String? = nil
    ) -> LocalUsageEntry? {
        guard let date = timestamp?.date else { return nil }
        let cached = usage.cachedInput?.value
        // Codex counts cached input inside the input.
        let input = usage.input?.value.flatMap { input in cached.map { input - $0 } }
        return entry(
            requestID: requestID(responseID),
            date: date, owner: owners[RatedProviderID.codex] ?? rootOwner, providerID: RatedProviderID.codex,
            model: Self.trimmed(recordedModel) ?? model ?? "unknown",
            tokens: RequestTokens(
                input: input, output: usage.output?.value, cacheRead: cached, cacheWrite: 0, total: usage.total?.value
            ),
            tier: tiers[RatedProviderID.codex] ?? .standard
        )
    }

    private func entry(
        requestID: Int64?, date: Date, owner: String?, providerID: String, model: String, tokens: RequestTokens,
        tier: ServiceTier, usOnly: Bool = false, recordedCost: Double = 0
    ) -> LocalUsageEntry {
        let input = max(tokens.input ?? 0, 0)
        let output = max(tokens.output ?? 0, 0)
        let cacheRead = max(tokens.cacheRead ?? 0, 0)
        let cacheWrite = max(tokens.cacheWrite ?? 0, 0)
        let oneHourCacheWrite = min(max(tokens.oneHourCacheWrite ?? 0, 0), cacheWrite)
        let sum = input + output + cacheRead + cacheWrite

        var priceClass: PriceClass = []
        switch providerID {
        case RatedProviderID.claude, RatedProviderID.codex:
            // A total alone cannot tell expensive output from discounted cached input.
            let isComplete = [tokens.input, tokens.output, tokens.cacheRead, tokens.cacheWrite]
                .allSatisfy { ($0 ?? -1) >= 0 }
                && (tokens.oneHourCacheWrite ?? 0) == oneHourCacheWrite
                && (tokens.total ?? sum) == sum
            guard isComplete, tier != .unsupported else {
                priceClass = .unpriceable
                break
            }
            if tier == .fast { priceClass.insert(.fast) }
            if usOnly { priceClass.insert(.usOnly) }
            if providerID == RatedProviderID.claude, sum - output > ClaudeModelPricing.longPromptThreshold {
                priceClass.insert(.longPrompt)
            }
        default:
            if recordedCost <= 0 { priceClass = .unpriceable }
        }

        return LocalUsageEntry(
            requestID: requestID,
            key: LocalUsageKey(
                quarterHour: LocalUsageKey.quarterHour(of: date), owner: owner, providerID: providerID,
                model: model, project: project, priceClass: priceClass
            ),
            sums: LocalUsageSums(
                requests: 1, tokens: tokens.total.flatMap { $0 >= 0 ? $0 : nil } ?? sum,
                input: input, output: output, cacheRead: cacheRead,
                fiveMinuteCacheWrite: cacheWrite - oneHourCacheWrite, oneHourCacheWrite: oneHourCacheWrite,
                recordedCost: max(recordedCost, 0)
            )
        )
    }
}

private extension UnsafeRawBufferPointer {
    /// The first "type" near the start of the line, read without decoding the line.
    var entryType: String? {
        guard let baseAddress, let key = memmem(baseAddress, Swift.min(count, 160), "\"type\":\"", 8) else { return nil }
        let start = UnsafeRawPointer(key) - baseAddress + 8
        return String(decoding: self[start...].prefix(40).prefix { $0 != UInt8(ascii: "\"") }, as: UTF8.self)
    }

    /// A quoted needle never matches inside a JSON string, where quotes are escaped.
    func contains(_ needle: StaticString) -> Bool {
        guard let baseAddress else { return false }
        return memmem(baseAddress, count, needle.utf8Start, needle.utf8CodeUnitCount) != nil
    }
}

private extension JSONDecoder {
    func decode<Value: Decodable>(_ type: Value.Type, line: UnsafeRawBufferPointer) -> Value? {
        guard let baseAddress = line.baseAddress else { return nil }
        let data = Data(
            bytesNoCopy: UnsafeMutableRawPointer(mutating: baseAddress), count: line.count, deallocator: .none
        )
        return try? decode(type, from: data)
    }
}

/// A number or numeric string; anything else is nil instead of failing the whole line.
private struct LogNumber: Decodable {
    let value: Double?

    init(from decoder: Decoder) throws {
        value = (try? FlexibleDouble(from: decoder))?.value
    }
}

/// IDs only find copies, so one of an unexpected type must not cost the request.
private struct LogID: Decodable {
    let text: String?

    init(from decoder: Decoder) throws {
        text = try? decoder.singleValueContainer().decode(String.self)
    }
}

/// An ISO 8601 string or epoch time.
private struct LogDate: Decodable {
    private let text: String?
    private let number: Double?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let text = try? container.decode(String.self) {
            self.text = text
            number = nil
        } else {
            text = nil
            number = try? container.decode(Double.self)
        }
    }

    var timestampText: String? { text ?? number.map { String($0) } }

    var date: Date? {
        guard let text else { return UsageDateParser.epoch(number) }
        return LogTimestamp.utcDate(text) ?? UsageDateParser.iso8601(text) ?? UsageDateParser.epoch(Double(text))
    }
}

/// `ISO8601DateFormatter` takes over 100 µs per date, which dominated the first scan.
enum LogTimestamp {
    /// Reads `YYYY-MM-DDTHH:MM:SS`, an optional fraction of 1 to 9 digits, then `Z` or `+00:00`.
    /// nil for every other form, which is left to the formatter.
    static func utcDate(_ text: String) -> Date? {
        var text = text
        return text.withUTF8 { bytes in
            func digit(_ index: Int) -> Int? {
                let value = bytes[index] &- UInt8(ascii: "0")
                return value <= 9 ? Int(value) : nil
            }
            func pair(_ index: Int) -> Int? {
                guard let tens = digit(index), let ones = digit(index + 1) else { return nil }
                return tens * 10 + ones
            }

            guard bytes.count >= 20,
                  bytes[4] == UInt8(ascii: "-"), bytes[7] == UInt8(ascii: "-"), bytes[10] == UInt8(ascii: "T"),
                  bytes[13] == UInt8(ascii: ":"), bytes[16] == UInt8(ascii: ":"),
                  let century = pair(0), let yearOfCentury = pair(2), let month = pair(5), let day = pair(8),
                  let hour = pair(11), let minute = pair(14), let second = pair(17) else { return nil }
            let year = century * 100 + yearOfCentury
            guard (1970...4000).contains(year), (1...12).contains(month),
                  day >= 1, day <= daysInMonth(month, year: year),
                  hour <= 23, minute <= 59, second <= 60 else { return nil }

            var end = 19
            var fraction = 0.0
            if bytes[end] == UInt8(ascii: ".") {
                end += 1
                var digits = 0
                var divisor = 1
                while end < bytes.count, let next = digit(end) {
                    guard divisor < 1_000_000_000 else { return nil }
                    digits = digits * 10 + next
                    divisor *= 10
                    end += 1
                }
                guard divisor > 1 else { return nil }
                fraction = Double(digits) / Double(divisor)
            }
            let zone = bytes[end...]
            guard zone.elementsEqual("Z".utf8) || zone.elementsEqual("+00:00".utf8) else { return nil }

            let seconds = daysSinceEpoch(year: year, month: month, day: day) * 86_400
                + hour * 3_600 + minute * 60 + min(second, 59)
            return Date(timeIntervalSince1970: Double(seconds) + fraction)
        }
    }

    private static func daysInMonth(_ month: Int, year: Int) -> Int {
        switch month {
        case 2: year.isMultiple(of: 4) && (!year.isMultiple(of: 100) || year.isMultiple(of: 400)) ? 29 : 28
        case 4, 6, 9, 11: 30
        default: 31
        }
    }

    /// Counts in years that start in March, so the leap day comes last.
    private static func daysSinceEpoch(year: Int, month: Int, day: Int) -> Int {
        let marchYear = month > 2 ? year : year - 1
        let marchMonth = month > 2 ? month - 3 : month + 9
        let dayOfYear = (153 * marchMonth + 2) / 5 + day - 1
        return marchYear * 365 + marchYear / 4 - marchYear / 100 + marchYear / 400 + dayOfYear - 719_468
    }
}

private struct OMPSession: Decodable {
    let cwd: String?
}

private struct OMPCredentialPin: Decodable {
    let provider: String?
    let hash: String?
}

private struct OMPTierChange: Decodable {
    struct Families: Decodable {
        let openai: String?
        let anthropic: String?
    }

    let serviceTier: Families?
}

private struct OMPMessageEntry: Decodable {
    let id: LogID?
    let timestamp: LogDate?
    let message: OMPRequest
}

private struct OMPRequest: Decodable {
    struct Usage: Decodable {
        struct Cost: Decodable { let total: LogNumber? }
        struct CacheLifetimes: Decodable { let ephemeral1h: LogNumber? }

        let input: LogNumber?
        let output: LogNumber?
        let cacheRead: LogNumber?
        let cacheWrite: LogNumber?
        let totalTokens: LogNumber?
        let cost: Cost?
        let cttl: CacheLifetimes?
    }

    let id: LogID?
    let role: String?
    let provider: String?
    let model: String?
    let timestamp: LogDate?
    let credentialId: LogNumber?
    let serviceTier: String?
    let usage: Usage?
}

private struct ClaudeCodeEntry: Decodable {
    struct Message: Decodable {
        let id: String?
        let model: String?
        let usage: Usage?
    }

    struct Usage: Decodable {
        struct CacheCreation: Decodable {
            let oneHour: LogNumber?

            private enum CodingKeys: String, CodingKey { case oneHour = "ephemeral_1h_input_tokens" }
        }

        let input: LogNumber?
        let output: LogNumber?
        let cacheRead: LogNumber?
        let cacheWrite: LogNumber?
        let cacheCreation: CacheCreation?
        let inferenceGeo: String?
        let speed: String?

        private enum CodingKeys: String, CodingKey {
            case input = "input_tokens"
            case output = "output_tokens"
            case cacheRead = "cache_read_input_tokens"
            case cacheWrite = "cache_creation_input_tokens"
            case cacheCreation = "cache_creation"
            case inferenceGeo = "inference_geo"
            case speed
        }
    }

    let type: String?
    let requestId: String?
    let timestamp: LogDate?
    let cwd: String?
    let message: Message?
}

private struct CodexEntry<Payload: Decodable>: Decodable {
    let timestamp: LogDate?
    let payload: Payload
}

private struct CodexSession: Decodable {
    let accountID: String?
    let cwd: String?

    private enum CodingKeys: String, CodingKey {
        case accountID = "creator_account_id"
        case cwd
    }
}

private struct CodexTurn: Decodable {
    let model: String?
    let cwd: String?
}

private struct CodexUsageRecord: Decodable {
    let responseID: LogID?
    let model: String?
    let usage: CodexUsage?

    private enum CodingKeys: String, CodingKey {
        case responseID = "response_id"
        case model, usage
    }
}

private struct CodexSettingsEvent: Decodable {
    struct Settings: Decodable {
        let serviceTier: String?

        private enum CodingKeys: String, CodingKey { case serviceTier = "service_tier" }
    }

    let type: String?
    let settings: Settings?

    private enum CodingKeys: String, CodingKey {
        case type
        case settings = "thread_settings"
    }
}

private struct CodexTokenCount: Decodable {
    struct Info: Decodable {
        let lastUsage: CodexUsage?
        let sessionTotal: CodexUsage?

        private enum CodingKeys: String, CodingKey {
            case lastUsage = "last_token_usage"
            case sessionTotal = "total_token_usage"
        }
    }

    let type: String?
    let info: Info?
}

private struct CodexUsage: Decodable {
    let input: LogNumber?
    let cachedInput: LogNumber?
    let output: LogNumber?
    let total: LogNumber?

    private enum CodingKeys: String, CodingKey {
        case input = "input_tokens"
        case cachedInput = "cached_input_tokens"
        case output = "output_tokens"
        case total = "total_tokens"
    }
}
