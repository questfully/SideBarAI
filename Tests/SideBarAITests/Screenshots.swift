import AppKit
import SwiftUI
import Testing
@testable import SideBarAI

/// Renders the real views with made-up accounts, for visual checks and the README.
/// SIDEBARAI_SCREENSHOTS=<folder> swift test --filter Screenshots
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["SIDEBARAI_SCREENSHOTS"] != nil))
@MainActor
struct Screenshots {
    private let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SIDEBARAI_SCREENSHOTS"] ?? "/tmp")
    private let now = Date()

    /// The pictures in the README: SIDEBARAI_SCREENSHOTS=docs/images swift test --filter Screenshots/readme
    @Test
    func readme() async throws {
        let demo = try await Demo(accounts: Array(Demo.typical(now).prefix(2)))
        defer { demo.cleanUp() }
        // The click opens the chart of the Codex quota that runs out early.
        try await dashboard(demo.store, name: "dashboard", appearance: .darkAqua, clicking: [CGPoint(x: 120, y: 500)])
        let insights = InsightsView(store: demo.store)
        try save(await render(insights, size: CGSize(width: 760, height: 560), appearance: .darkAqua, isWindow: true), "insights")

        let model = SidebarModel(edge: .right)
        let metrics = RailMetrics(isSlim: false, isHorizontal: false, tiles: 2)
        let peek = PeekView(
            store: demo.store, recordID: "claude", tail: PeekTail(edge: .trailing, position: 0.3), onOpen: {}, onHover: { _ in }
        )
        let height = NSHostingController(rootView: peek).sizeThatFits(in: CGSize(width: 300, height: 1_000)).height
        let rail = HStack(alignment: .top, spacing: 10) {
            peek.frame(height: height)
            SidebarRootView(store: demo.store, model: model)
                .frame(width: metrics.size.width, height: metrics.size.height)
                .padding(.top, 40)
        }
        try save(await render(rail, size: CGSize(width: 310 + metrics.size.width, height: height), appearance: .darkAqua), "rail")
    }

    @Test
    func sidebar() async throws {
        let demo = try await Demo(accounts: Demo.typical(now))
        defer { demo.cleanUp() }
        for scheme in [NSAppearance.Name.darkAqua, .aqua] {
            let suffix = scheme == .aqua ? "light" : "dark"
            try await dashboard(demo.store, name: "dashboard-\(suffix)", appearance: scheme)
            try await rail(demo.store, edge: .right, name: "rail-\(suffix)", appearance: scheme)
            try await peek(demo.store, "claude", edge: .trailing, name: "peek-\(suffix)", appearance: scheme)
        }
        try await rail(demo.store, edge: .top, name: "rail-top", appearance: .darkAqua)
        try await rail(demo.store, edge: .left, mode: .tucked, name: "tucked", appearance: .darkAqua)
        try await peek(demo.store, "chatgpt:one", edge: .top, position: 0.2, name: "peek-top", appearance: .darkAqua)
        demo.store.settings.slimRail = true
        try await rail(demo.store, edge: .right, name: "rail-slim", appearance: .darkAqua)
    }

    @Test
    func openedRows() async throws {
        let demo = try await Demo(accounts: Demo.typical(now))
        defer { demo.cleanUp() }
        for scheme in [NSAppearance.Name.darkAqua, .aqua] {
            let suffix = scheme == .aqua ? "light" : "dark"
            // Bottom up, so opening one row does not move the next: Codex weekly, Claude's local usage, Claude's 5-hour row.
            let rows = [CGPoint(x: 120, y: 500), CGPoint(x: 120, y: 366), CGPoint(x: 120, y: 150)]
            try await dashboard(demo.store, name: "opened-\(suffix)", appearance: scheme, clicking: rows)
        }
    }

    @Test
    func windows() async throws {
        let demo = try await Demo(accounts: Demo.typical(now))
        defer { demo.cleanUp() }
        for pane in SettingsPane.allCases {
            let height: CGFloat = pane == .accounts ? 900 : 520
            let view = SettingsView(pane: pane, store: demo.store, updates: .shared)
            try save(await render(view, size: CGSize(width: 480, height: height), appearance: .darkAqua, isWindow: true), "settings-\(pane.rawValue)")
        }
        let size = CGSize(width: 760, height: 560)
        let defaults = demo.store.settings.defaults
        for (name, measure, grouping, range) in [
            ("models", "cost", "model", 30), ("projects", "tokens", "project", 14), ("accounts", "requests", "account", 7), ("tools", "cost", "tool", 30)
        ] {
            defaults.set(measure, forKey: "SideBarAI.insightsMeasure")
            defaults.set(grouping, forKey: "SideBarAI.insightsGrouping")
            defaults.set(range, forKey: "SideBarAI.insightsRange")
            for scheme in name == "models" ? [NSAppearance.Name.darkAqua, .aqua] : [.darkAqua] {
                let image = try await render(InsightsView(store: demo.store), size: size, appearance: scheme, isWindow: true)
                try save(image, "insights-\(name)\(scheme == .aqua ? "-light" : "")")
            }
        }
    }

    @Test
    func unusualStates() async throws {
        let many = try await Demo(accounts: Demo.many(now))
        defer { many.cleanUp() }
        try await dashboard(many.store, name: "many", appearance: .darkAqua)

        let empty = try await Demo(accounts: Demo.nothingSetUp, logs: false)
        defer { empty.cleanUp() }
        try await dashboard(empty.store, name: "empty", appearance: .darkAqua)
        try await rail(empty.store, edge: .right, name: "rail-empty", appearance: .darkAqua)

        let loading = try await Demo(accounts: [.init(provider: .claude, id: "claude", state: .loading)], logs: false, waits: false)
        defer { loading.cleanUp() }
        try await dashboard(loading.store, name: "loading", appearance: .darkAqua)

        let failing = FlakyState()
        let stale = try await Demo(accounts: Demo.typical(now).map { $0.failingLater(failing) })
        defer { stale.cleanUp() }
        failing.isFailing = true
        stale.store.refresh()
        await stale.settle()
        try await dashboard(stale.store, name: "stale", appearance: .darkAqua)
    }

    private func dashboard(
        _ store: UsageStore, name: String, appearance: NSAppearance.Name, clicking points: [CGPoint] = []
    ) async throws {
        let model = SidebarModel(edge: .right)
        model.mode = .dashboard
        let view = SidebarRootView(store: store, model: model)
        let size = CGSize(width: RailMetrics.dashboardWidth, height: 900)
        // Fits the window to the measured content, as the panel controller does.
        let image = try await render(view, size: size, appearance: appearance, clicking: points) {
            CGSize(width: size.width, height: model.dashboardHeight > 0 ? model.dashboardHeight : size.height)
        }
        try save(image, name)
    }

    private func rail(
        _ store: UsageStore, edge: SidebarEdge, mode: SidebarModel.Mode = .rail, name: String, appearance: NSAppearance.Name
    ) async throws {
        let model = SidebarModel(edge: edge)
        model.mode = mode
        let metrics = RailMetrics(
            isSlim: store.settings.slimRail, isHorizontal: edge.isHorizontal, tiles: max(store.readings.count, 1)
        )
        let size = mode == .tucked ? CGSize(width: RailMetrics.tuckedThickness, height: metrics.length) : metrics.size
        try save(await render(SidebarRootView(store: store, model: model), size: size, appearance: appearance), name)
    }

    private func peek(
        _ store: UsageStore, _ recordID: String, edge: Edge, position: CGFloat = 0.5, name: String, appearance: NSAppearance.Name
    ) async throws {
        let view = PeekView(
            store: store, recordID: recordID, tail: PeekTail(edge: edge, position: position), onOpen: {}, onHover: { _ in }
        )
        let height = NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: 300, height: 1_000)).height
        try save(await render(view, size: CGSize(width: 300, height: height), appearance: appearance), name)
    }

    /// Draws at twice the size in a window that is never shown. `fit` gives the final size once the content is measured.
    private func render(
        _ view: some View, size: CGSize, appearance: NSAppearance.Name, isWindow: Bool = false, clicking points: [CGPoint] = [],
        fit: () -> CGSize? = { nil }
    ) async throws -> NSBitmapImageRep {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.backgroundColor = isWindow ? .windowBackgroundColor : .clear
        window.isOpaque = isWindow
        let host = NSHostingView(rootView: view.background(isWindow ? Color(nsColor: .windowBackgroundColor) : .clear))
        host.sizingOptions = []
        window.contentView = host
        // Lets onAppear, measuring and image loading finish.
        func settle() async throws {
            for _ in 0..<12 {
                try await Task.sleep(for: .milliseconds(40))
                host.layoutSubtreeIfNeeded()
            }
        }
        try await settle()
        if !points.isEmpty {
            // Clicks only reach a window that is on screen, so it opens far outside every display.
            window.setFrameOrigin(CGPoint(x: -20_000, y: -20_000))
            window.orderFrontRegardless()
            try await settle()
        }
        for point in points {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(try #require(NSEvent.mouseEvent(
                    with: type, location: CGPoint(x: point.x, y: size.height - point.y), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: 1
                )))
            }
            try await settle()
        }
        let size = fit() ?? size
        window.setContentSize(size)
        try await settle()
        let image = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        image.size = size
        host.cacheDisplay(in: host.bounds, to: image)
        window.close()
        return image
    }

    private func save(_ image: NSBitmapImageRep, _ name: String) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try #require(image.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent("\(name).png"))
    }
}

/// A store with invented accounts, a week of history and a month of invented logs.
@MainActor
final class Demo {
    struct Account: UsageProviderAdapter {
        let provider: Provider
        let id: String
        var label: String?
        var plan: String?
        var owners: Set<String> = []
        let state: ProviderState
        var flaky: FlakyState?

        var recordID: String { id }
        var accountLabel: String? { label }
        var planLabel: String? { plan }
        var localOwners: Set<String> { owners }

        func fetch() async -> ProviderState {
            guard flaky?.isFailing != true else {
                return .unavailable(UsageProblem(kind: .temporary, message: "The check failed. Check your network connection."))
            }
            return state
        }

        func failingLater(_ flaky: FlakyState) -> Account {
            var copy = self
            copy.flaky = flaky
            return copy
        }
    }

    let store: UsageStore
    private let suiteName = "SideBarAITests.Screenshots.\(UUID().uuidString)"
    private let logs = FileManager.default.temporaryDirectory.appendingPathComponent("SideBarAI-demo-\(UUID().uuidString)")

    init(accounts: [Account], logs hasLogs: Bool = true, waits: Bool = true) async throws {
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.set(false, forKey: "SideBarAI.quotaAlertsEnabled")
        Self.fillHistory(for: accounts, defaults: defaults)
        if hasLogs { try Self.writeLogs(to: logs) }
        let index = hasLogs ? LocalUsageIndex(
            roots: [
                .init(source: .omp, directory: logs.appendingPathComponent("omp"), owner: nil),
                .init(source: .claudeCode, directory: logs.appendingPathComponent("claude"), owner: "claude:.claude")
            ],
            cacheURL: nil
        ) : nil
        store = UsageStore(adapters: accounts, localUsageIndex: index, settings: AppSettings(defaults: defaults))
        if waits { await settle() }
        while hasLogs, store.localUsage == nil { try await Task.sleep(for: .milliseconds(10)) }
    }

    func settle() async {
        while store.isRefreshing { try? await Task.sleep(for: .milliseconds(10)) }
    }

    func cleanUp() {
        store.shutdown()
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: logs)
    }

    static func typical(_ now: Date) -> [Account] {
        [
            Account(
                provider: .claude, id: "claude", label: "alex@example.com", plan: "Max 5x", owners: ["claude:.claude", "pin:claude"],
                state: .usage(UsageSnapshot(
                    windows: [
                        window("anthropic:5h", "5-hour", 38, resetsIn: 2.6 * 3_600, of: 5 * 3_600, now: now),
                        window("anthropic:7d", "Weekly", 46, resetsIn: 2.9 * 86_400, of: 7 * 86_400, now: now),
                        window("anthropic:7d:fable", "Weekly · Fable", 21, resetsIn: 2.9 * 86_400, of: 7 * 86_400, now: now)
                    ],
                    updatedAt: now, sourceLabel: "OMP", savedResets: SavedResets(count: 1, expiresAt: now.addingTimeInterval(31 * 3_600))
                ))
            ),
            Account(
                provider: .chatgpt, id: "chatgpt:one", label: "alex@example.com", plan: "Pro", owners: ["pin:codex"],
                state: .usage(UsageSnapshot(
                    windows: [window("openai-codex:primary", "Weekly", 78, resetsIn: 3.1 * 86_400, of: 7 * 86_400, now: now)],
                    updatedAt: now, sourceLabel: "OMP"
                ))
            ),
            Account(
                provider: Provider(ompID: "github-copilot"), id: "github-copilot:one", label: "alex-example",
                state: .usage(UsageSnapshot(
                    windows: [window("copilot:premium", "Monthly", 23, resetsIn: 8 * 86_400, of: 30 * 86_400, now: now)],
                    updatedAt: now, sourceLabel: "OMP"
                ))
            ),
            Account(
                provider: .claude, id: "claude:work", label: "alex@work.example",
                state: .unavailable(UsageProblem(
                    kind: .signIn, message: "This login has expired. Open Claude Code once to renew it.",
                    command: "CLAUDE_CONFIG_DIR=~/.claude-work claude"
                ))
            )
        ] + nothingSetUp
    }

    static func many(_ now: Date) -> [Account] {
        typical(now) + (1...4).map { number in
            Account(
                provider: Provider(ompID: ["cursor", "zai", "xai-oauth", "kimi-code"][number - 1]), id: "more:\(number)",
                label: "a.very.long.address.number\(number)@department.example.com", plan: "Business",
                state: .usage(UsageSnapshot(
                    windows: [
                        window("w", "Weekly", [99.6, 100, 4, 91][number - 1], resetsIn: 86_400, of: 7 * 86_400, now: now),
                        UsageWindow(id: "extra", label: "Extra usage", used: 12.4, limit: 50, unit: .currency, resetDate: nil)
                    ],
                    updatedAt: now, sourceLabel: "OMP"
                ))
            )
        }
    }

    static let nothingSetUp: [Account] = [
        Account(provider: .antigravity, id: "antigravity", state: .unavailable(UsageProblem(
            kind: .notInstalled, message: "The Antigravity CLI is not installed. Install it and sign in to see its usage."
        )))
    ]

    private static func window(
        _ id: String, _ label: String, _ used: Double, resetsIn seconds: TimeInterval, of period: TimeInterval, now: Date
    ) -> UsageWindow {
        UsageWindow(
            id: id, label: label, used: used, limit: 100, unit: .percent,
            resetDate: now.addingTimeInterval(seconds), periodSeconds: period
        )
    }

    /// Usage that climbs in bursts up to the current reading.
    private static func fillHistory(for accounts: [Account], defaults: UserDefaults) {
        let now = Date()
        var readings: [(date: Date, record: ProviderRecord)] = []
        for account in accounts {
            for window in account.state.snapshot?.windows ?? [] {
                guard let period = window.periodSeconds, let reset = window.resetDate else { continue }
                let start = reset.addingTimeInterval(-period)
                for step in 0..<60 {
                    let share = Double(step) / 60
                    let climbed = max(0, share + 0.045 * sin(share * 22))
                    let date = start.addingTimeInterval(now.timeIntervalSince(start) * share)
                    readings.append((date, ProviderRecord(
                        recordID: account.id, provider: account.provider,
                        state: .usage(UsageSnapshot(windows: [UsageWindow(
                            id: window.id, label: window.label, used: window.used * climbed, limit: window.limit,
                            unit: window.unit, resetDate: reset, periodSeconds: period
                        )], updatedAt: date, sourceLabel: "OMP"))
                    )))
                }
            }
        }
        var history = WindowHistory(defaults: defaults)
        // In order of time, because the history drops readings dated after the newest one.
        for reading in readings.sorted(by: { $0.date < $1.date }) {
            history.record([reading.record], now: reading.date)
        }
    }

    private static func writeLogs(to folder: URL) throws {
        let calendar = Calendar.current
        let midnight = calendar.startOfDay(for: Date())
        let formatter = ISO8601DateFormatter()
        let projects = ["orbit", "field-notes", "atlas", "paperboat"]
        var omp: [String] = []
        var claude: [String] = []
        for age in 0..<30 {
            guard let day = calendar.date(byAdding: .day, value: -age, to: midnight) else { continue }
            let isWeekend = calendar.isDateInWeekend(day)
            let requests = age == 0 ? 3 : (isWeekend ? 2 : 6 + (age * 7) % 5)
            for request in 0..<requests {
                let time = formatter.string(from: min(day.addingTimeInterval(Double(request) * 3_000 + 60), Date()))
                let scale = Double(3 + (age * 5 + request * 3) % 7)
                let codexModel = request % 3 == 0 ? "gpt-6.2-sol" : "gpt-6.3-astra"
                omp.append(ompLine("openai-codex", "codex", codexModel, time, projects[(age + request) % 4], scale * 900_000))
                omp.append(ompLine("anthropic", "claude", "claude-opus-5-6", time, projects[(age + request) % 3], scale * 700_000))
                claude.append(claudeLine(
                    request % 4 == 0 ? "claude-fable-5-2" : "claude-opus-5-6", time, projects[request % 4],
                    scale * 500_000, id: "\(age)-\(request)"
                ))
            }
        }
        try write(omp.joined(separator: "\n") + "\n", to: folder.appendingPathComponent("omp/session.jsonl"))
        try write(claude.joined(separator: "\n") + "\n", to: folder.appendingPathComponent("claude/session.jsonl"))
    }

    private static func ompLine(
        _ provider: String, _ pin: String, _ model: String, _ time: String, _ project: String, _ cached: Double
    ) -> String {
        """
        {"type":"session","cwd":"/work/\(project)"}
        {"type":"credential_pin","provider":"\(provider)","hash":"\(pin)"}
        {"type":"model_usage","provider":"\(provider)","model":"\(model)","timestamp":"\(time)","usage":{"input":\(Int(cached / 12)),"output":\(Int(cached / 60)),"cacheRead":\(Int(cached)),"cacheWrite":0}}
        """
    }

    private static func claudeLine(_ model: String, _ time: String, _ project: String, _ cached: Double, id: String) -> String {
        """
        {"type":"assistant","timestamp":"\(time)","requestId":"\(id)","cwd":"/work/\(project)","message":{"id":"\(id)","model":"\(model)","usage":{"input_tokens":40,"output_tokens":\(Int(cached / 60)),"cache_read_input_tokens":\(Int(cached)),"cache_creation_input_tokens":\(Int(cached / 15))}}}
        """
    }
}

/// Shared by copies of one account, so a test can break its later checks.
final class FlakyState: @unchecked Sendable {
    private let lock = NSLock()
    private var failing = false

    var isFailing: Bool {
        get { lock.withLock { failing } }
        set { lock.withLock { failing = newValue } }
    }
}
