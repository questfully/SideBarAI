import Foundation

// Claude API list prices; a Claude Pro/Max subscription is not billed per token.
// OMP's recorded per-message cost uses its own catalog, so it is not reused here.
enum ClaudeModelPricing {
    static let verifiedOn = "2026-12-24"
    static let sourceURL = URL(string: "https://platform.claude.com/docs/en/about-claude/pricing")!
    static let assumptions = "Published Claude API rates, not your subscription bill. Batch discounts and tool fees are left out."
    /// Input tokens of one request, cached ones included, above which Haiku 5.5 costs more.
    static let longPromptThreshold = 100_000.0

    private static let fastModels: Set<String> = [
        "claude-fable-5-2", "claude-mythos-5-2", "claude-opus-5-6", "claude-opus-5-5", "claude-opus-5"
    ]

    private struct Rates {
        let input: Double
        let cacheWrite: Double
        let cacheRead: Double
        let output: Double
    }

    static func estimate(
        modelID: String,
        input: Double,
        output: Double,
        cacheRead: Double,
        cacheWrite: Double,
        oneHourCacheWrite: Double = 0,
        serviceTier: ServiceTier = .standard,
        longPrompt: Bool = false,
        usOnly: Bool = false
    ) -> Double? {
        guard input.isFinite, input >= 0,
              output.isFinite, output >= 0,
              cacheRead.isFinite, cacheRead >= 0,
              cacheWrite.isFinite, cacheWrite >= 0,
              oneHourCacheWrite.isFinite, oneHourCacheWrite >= 0, oneHourCacheWrite <= cacheWrite,
              let rates = rates(for: modelID, longPrompt: longPrompt) else { return nil }

        var multiplier = usOnly ? 1.1 : 1
        switch serviceTier {
        case .standard:
            break
        case .fast:
            guard fastModels.contains(baseModelID(modelID)) else { return nil }
            multiplier *= 2
        case .unsupported:
            return nil
        }

        // Input excludes cache reads and writes. 1-hour cache writes cost 2x input.
        let cost = (input * rates.input
            + (cacheWrite - oneHourCacheWrite) * rates.cacheWrite
            + oneHourCacheWrite * rates.input * 2
            + cacheRead * rates.cacheRead
            + output * rates.output) * multiplier / 1_000_000
        return cost.isFinite && cost >= 0 ? cost : nil
    }

    private static func rates(for modelID: String, longPrompt: Bool) -> Rates? {
        switch baseModelID(modelID) {
        case "claude-fable-5-2", "claude-mythos-5-2":
            Rates(input: 8, cacheWrite: 10, cacheRead: 0.2, output: 40)
        case "claude-fable-5-1", "claude-mythos-5-1":
            Rates(input: 10, cacheWrite: 12.5, cacheRead: 0.25, output: 50)
        case "claude-fable-5", "claude-mythos-5":
            Rates(input: 10, cacheWrite: 12.5, cacheRead: 1, output: 50)
        case "claude-opus-5-6", "claude-opus-5-5":
            Rates(input: 4, cacheWrite: 5, cacheRead: 0.2, output: 20)
        case "claude-opus-5", "claude-opus-4-8", "claude-opus-4-7", "claude-opus-4-6", "claude-opus-4-5":
            Rates(input: 5, cacheWrite: 6.25, cacheRead: 0.5, output: 25)
        case "claude-opus-4-1", "claude-opus-4", "claude-opus-4-0":
            Rates(input: 15, cacheWrite: 18.75, cacheRead: 1.5, output: 75)
        case "claude-sonnet-5-6", "claude-sonnet-5-5":
            Rates(input: 2, cacheWrite: 2.5, cacheRead: 0.1, output: 10)
        case "claude-sonnet-5":
            Rates(input: 2, cacheWrite: 2.5, cacheRead: 0.2, output: 10)
        case "claude-sonnet-4-6", "claude-sonnet-4-5", "claude-sonnet-4", "claude-sonnet-4-0":
            Rates(input: 3, cacheWrite: 3.75, cacheRead: 0.3, output: 15)
        case "claude-haiku-5-5":
            longPrompt
                ? Rates(input: 0.5, cacheWrite: 0.625, cacheRead: 0.05, output: 2.5)
                : Rates(input: 0.1, cacheWrite: 0.125, cacheRead: 0.01, output: 0.5)
        case "claude-haiku-4-5":
            Rates(input: 1, cacheWrite: 1.25, cacheRead: 0.1, output: 5)
        case "claude-3-5-haiku":
            Rates(input: 0.8, cacheWrite: 1, cacheRead: 0.08, output: 4)
        default:
            // Unlisted models (e.g. announced but unpriced) stay unpriced, never borrowed.
            nil
        }
    }

    /// Drops a dated snapshot suffix such as `-20251001`; snapshots share their alias's price.
    private static func baseModelID(_ modelID: String) -> String {
        let id = modelID.lowercased()
        guard let dash = id.lastIndex(of: "-") else { return id }
        let suffix = id[id.index(after: dash)...]
        guard suffix.count == 8, suffix.allSatisfy(\.isASCIIDigit) else { return id }
        return String(id[..<dash])
    }
}

/// The published rate card behind a provider's local cost.
enum ModelPricingCatalog {
    case openAICodex
    case anthropic

    init?(provider: Provider) {
        switch provider {
        case .chatgpt: self = .openAICodex
        case .claude: self = .anthropic
        default: return nil
        }
    }

    var rateLinkTitle: String {
        switch self {
        case .openAICodex: "OpenAI rates · verified \(CodexModelPricing.verifiedOn)"
        case .anthropic: "Anthropic rates · verified \(ClaudeModelPricing.verifiedOn)"
        }
    }

    var sourceURL: URL {
        switch self {
        case .openAICodex: CodexModelPricing.sourceURL
        case .anthropic: ClaudeModelPricing.sourceURL
        }
    }

    var assumptions: String {
        switch self {
        case .openAICodex: CodexModelPricing.assumptions
        case .anthropic: ClaudeModelPricing.assumptions
        }
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
