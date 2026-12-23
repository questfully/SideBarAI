/// Whose quota a card shows. An open set: OMP can report providers this app has never heard of.
struct Provider: RawRepresentable, Hashable, Identifiable, Sendable {
    let rawValue: String

    var id: String { rawValue }

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    /// OMP's ID, as in `omp usage --json` and session logs.
    init(ompID: String) {
        let id = ompID.lowercased()
        switch id {
        case "anthropic": self = .claude
        // OMP logs web searches made with a Codex login as "codex".
        case "openai-codex", "codex": self = .chatgpt
        case "google-antigravity": self = .antigravity
        default: self.init(rawValue: id)
        }
    }

    static let claude = Provider(rawValue: "claude")
    /// Stored in settings under this name since 1.0; shown as "Codex".
    static let chatgpt = Provider(rawValue: "chatgpt")
    static let antigravity = Provider(rawValue: "antigravity")

    /// Checked even without an OMP login, in display order.
    static let builtIn: [Provider] = [.claude, .chatgpt, .antigravity]

    var displayName: String {
        Self.known[rawValue]?.name ?? rawValue
            .split { $0 == "-" || $0 == "_" || $0 == " " }
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
    }

    var colorHex: String {
        if let color = Self.known[rawValue]?.colorHex { return color }
        // FNV-1a, because `hashValue` changes on every launch.
        let hash = rawValue.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 }
        return Self.palette[Int(hash % UInt32(Self.palette.count))]
    }

    /// SF Symbol used when there is no bundled brand mark.
    var systemImage: String {
        if self == .antigravity { return "circle.hexagongrid.fill" }
        // SF Symbols has circled marks for ASCII letters and digits only.
        guard let mark = displayName.lowercased().first(where: { $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            return "questionmark.circle.fill"
        }
        return "\(mark).circle.fill"
    }

    private static let palette = [
        "#5B8DEF", "#E07A5F", "#3DA58A", "#B36AE2", "#D29A2E", "#D9608F", "#4AA3BF", "#8A9A3B"
    ]

    private static let known: [String: (name: String, colorHex: String)] = [
        "claude": ("Claude", "#D97757"),
        "chatgpt": ("Codex", "#10A37F"),
        "antigravity": ("Antigravity", "#4285F4"),
        "alibaba-token-plan": ("Alibaba Token Plan", "#FF6A00"),
        "kimi-code": ("Kimi", "#5B7FFF"),
        "kimi-code-global": ("Kimi", "#5B7FFF"),
        "minimax-code": ("MiniMax", "#F0426B"),
        "muse-code": ("Muse", "#0A84E0"),
        "neuralwatt": ("Neuralwatt", "#3FAE49"),
        "ollama": ("Ollama", "#8A8F98"),
        "ollama-cloud": ("Ollama", "#8A8F98"),
        "cline-pass": ("ClinePass", "#9B6BFF"),
        "zai": ("Z.ai", "#3B6FE0"),
        "umans": ("Umans", "#E0A100"),
        "opencode-go": ("OpenCode Go", "#B58863"),
        "github-copilot": ("GitHub Copilot", "#8957E5"),
        "cursor": ("Cursor", "#6E8CA0"),
        "google-ai-ultra": ("Google AI Ultra", "#1A9FB5"),
        "synthetic": ("Synthetic", "#E0559B"),
        "venice": ("Venice", "#D9483B"),
        "xai-oauth": ("Grok", "#7A869A"),
        "devin": ("Devin", "#2BB8A3"),
        "fireworks-nexus": ("Fireworks", "#7C4DFF"),
        "charm-hyper": ("Charm Hyper", "#FF5FD2"),
        "commandcode": ("Command Code", "#5FA82E"),
        "kiro": ("Kiro", "#B04AF0"),
        "stencil": ("Stencil", "#C77B30"),
        "openrouter": ("OpenRouter", "#6D7BEA")
    ]
}
