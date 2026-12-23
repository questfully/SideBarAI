import AppKit
import Foundation
import UserNotifications

struct QuotaAlert: Equatable, Sendable {
    let identifier: String
    let title: String
    let body: String
    /// The highest threshold passed; nil for forecasts and resets.
    let threshold: Int?
}

struct AlertRules: Equatable, Sendable {
    var thresholds: Set<Int> = [75, 90, 100]
    /// May run out before it resets.
    var onForecast = true
    /// A nearly used-up quota is full again, or a saved reset is about to expire.
    var onReset = true
}

@MainActor
protocol QuotaAlertDelivering: AnyObject {
    /// Called when the user clicks a delivered alert.
    var onOpen: (() -> Void)? { get set }
    func requestAuthorization() async -> Bool
    func deliver(_ alert: QuotaAlert) async -> Bool
}

@MainActor
final class UnavailableQuotaAlertDelivery: QuotaAlertDelivering {
    var onOpen: (() -> Void)?

    func requestAuthorization() async -> Bool {
        false
    }

    func deliver(_ alert: QuotaAlert) async -> Bool { false }
}

@MainActor
enum DefaultQuotaAlertDelivery {
    static func make() -> any QuotaAlertDelivering {
        guard Bundle.main.bundleIdentifier != nil else {
            return QuotaAlertToastDelivery()
        }
        return UserNotificationQuotaAlertDelivery(
            center: UNUserNotificationCenter.current()
        )
    }
}

@MainActor
final class UserNotificationQuotaAlertDelivery: NSObject, QuotaAlertDelivering, UNUserNotificationCenterDelegate {
    var onOpen: (() -> Void)? {
        didSet { toast?.onOpen = onOpen }
    }

    private let center: UNUserNotificationCenter
    /// Set once macOS refuses notifications from this build, as it does for locally signed ones.
    private var toast: QuotaAlertToastDelivery?

    init(center: UNUserNotificationCenter) {
        self.center = center
        super.init()
        center.delegate = self
    }

    func requestAuthorization() async -> Bool {
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound])
            toast = nil
            return granted
        } catch {
            if toast == nil {
                let toast = QuotaAlertToastDelivery()
                toast.onOpen = onOpen
                self.toast = toast
            }
            return true
        }
    }

    func deliver(_ alert: QuotaAlert) async -> Bool {
        if let toast { return await toast.deliver(alert) }

        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.body = alert.body
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: alert.identifier,
            content: content,
            trigger: nil
        )
        do {
            try await center.add(request)
            return true
        } catch {
            // Permission is asked for once, so after a relaunch this is where a refused build shows up.
            guard await requestAuthorization(), let toast else { return false }
            return await toast.deliver(alert)
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        await open()
    }

    private func open() {
        onOpen?()
    }
}

@MainActor
final class QuotaAlertToastDelivery: QuotaAlertDelivering {
    var onOpen: (() -> Void)?

    private let panel: NSPanel
    private let toastView: ToastView
    private let titleLabel: NSTextField
    private let bodyLabel: NSTextField
    private var dismissalTask: Task<Void, Never>?

    init() {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 104),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        let background = ToastView()
        background.material = .hudWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 14
        background.layer?.masksToBounds = true
        background.setAccessibilityElement(true)
        background.setAccessibilityRole(.button)

        let titleLabel = NSTextField(labelWithString: "")
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        let bodyLabel = NSTextField(wrappingLabelWithString: "")
        bodyLabel.font = .systemFont(ofSize: 12)
        bodyLabel.textColor = .secondaryLabelColor
        bodyLabel.maximumNumberOfLines = 3
        bodyLabel.translatesAutoresizingMaskIntoConstraints = false

        background.addSubview(titleLabel)
        background.addSubview(bodyLabel)
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 16),
            titleLabel.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -16),
            titleLabel.topAnchor.constraint(equalTo: background.topAnchor, constant: 14),
            bodyLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            bodyLabel.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),
            bodyLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 6),
            bodyLabel.bottomAnchor.constraint(lessThanOrEqualTo: background.bottomAnchor, constant: -14)
        ])

        panel.contentView = background
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        self.panel = panel
        self.toastView = background
        self.titleLabel = titleLabel
        self.bodyLabel = bodyLabel

        background.onClick = { [weak self] in
            self?.dismissalTask?.cancel()
            self?.onOpen?()
        }
    }

    func requestAuthorization() async -> Bool {
        true
    }

    func deliver(_ alert: QuotaAlert) async -> Bool {
        // One panel shows every alert, so the next one waits its turn.
        while let dismissalTask { await dismissalTask.value }
        guard !Task.isCancelled else { return false }

        titleLabel.stringValue = alert.title
        bodyLabel.stringValue = alert.body
        toastView.setAccessibilityLabel("\(alert.title). \(alert.body)")

        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let visibleFrame = screen.visibleFrame
            let origin = NSPoint(
                x: visibleFrame.maxX - panel.frame.width - 16,
                y: visibleFrame.maxY - panel.frame.height - 16
            )
            panel.setFrameOrigin(origin)
        }
        panel.orderFrontRegardless()

        dismissalTask = Task { @MainActor [weak self] in
            // A click cancels the wait and hides the panel at once.
            try? await Task.sleep(for: .seconds(6))
            self?.panel.orderOut(nil)
            self?.dismissalTask = nil
        }
        return true
    }
}

/// The whole toast is one button. Its panel never becomes key, so it has to take the first click.
private final class ToastView: NSVisualEffectView {
    var onClick: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        onClick?()
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }
}

struct QuotaAlertEvaluator {
    private static let defaultsKey = "SideBarAI.quotaAlertState"
    private static let retentionInterval: TimeInterval = 45 * 24 * 60 * 60
    private static let separator = "\u{1F}"

    private let defaults: UserDefaults
    private var state: PersistedState
    private var pendingDeliveries: [String: PendingDelivery] = [:]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        state = defaults.data(forKey: Self.defaultsKey).flatMap(Self.decodeState) ?? PersistedState()
    }

    mutating func alerts(
        for records: [ProviderRecord],
        rules: AlertRules,
        now: Date = Date()
    ) -> [QuotaAlert] {
        let previousState = state
        let accountCounts = Dictionary(records.map { ($0.provider, 1) }, uniquingKeysWith: +)
        var alerts: [QuotaAlert] = []
        var activeKeys: Set<String> = []

        for record in records where record.staleReason == nil {
            guard let snapshot = record.state.snapshot else { continue }
            let account = accountCounts[record.provider, default: 0] > 1 ? record.displayAccountLabel : nil

            for window in snapshot.windows {
                guard let percent = window.percentUsed else { continue }
                let key = Self.windowKey(record: record, window: window)
                activeKeys.insert(key)

                let event = updateCycle(
                    key: key, window: window, percent: percent, rules: rules, readAt: snapshot.updatedAt, now: now
                )
                guard let event else { continue }
                let text = Self.text(for: event, provider: record.provider, window: window, percent: percent, now: now)
                if let alert = enqueue(event, key: key, resetDate: window.resetDate, account: account, text: text) {
                    alerts.append(alert)
                }
            }

            if rules.onReset, let saved = snapshot.savedResets, let expiresAt = saved.expiresAt {
                let key = [record.provider.rawValue, record.recordID].joined(separator: Self.separator)
                let timeLeft = expiresAt.timeIntervalSince(now)
                let isAnnounced = state.savedResets[key].map { Self.isSameMoment($0, expiresAt) } ?? false
                if timeLeft > 0, timeLeft <= 24 * 60 * 60, !isAnnounced,
                   let alert = enqueue(
                       .savedResetExpiry(expiresAt),
                       key: key,
                       resetDate: nil,
                       account: account,
                       text: Self.text(for: saved, expiresAt: expiresAt, provider: record.provider, now: now)
                   ) {
                    alerts.append(alert)
                }
            }
        }

        let cutoff = now.addingTimeInterval(-Self.retentionInterval)
        state.windows = state.windows.filter { activeKeys.contains($0.key) || $0.value.updatedAt >= cutoff }
        state.savedResets = state.savedResets.filter { $0.value > cutoff }
        if state != previousState {
            persistState()
        }
        return alerts
    }

    mutating func recordDeliverySuccess(
        _ alert: QuotaAlert,
        now: Date = Date()
    ) {
        guard let pending = pendingDeliveries.removeValue(forKey: alert.identifier) else {
            return
        }

        if case let .savedResetExpiry(expiresAt) = pending.event {
            state.savedResets[pending.key] = expiresAt
            persistState()
            return
        }

        var cycle = StoredCycle(resetDate: pending.resetDate)
        if let stored = state.windows[pending.key], stored.covers(pending.resetDate) {
            cycle = stored
        }
        switch pending.event {
        case let .thresholds(crossed):
            cycle.thresholds.formUnion(crossed)
        case .forecast:
            cycle.forecastSent = true
        case .reset, .savedResetExpiry:
            cycle.wasNearlyUsedUp = false
        }
        cycle.updatedAt = now
        state.windows[pending.key] = cycle.isBlank ? nil : cycle
        persistState()
    }

    mutating func recordDeliveryFailure(_ alert: QuotaAlert) {
        pendingDeliveries.removeValue(forKey: alert.identifier)
    }

    mutating func cancelPendingDeliveries() {
        pendingDeliveries.removeAll()
    }

    /// Brings the stored cycle up to date with a new reading and returns what is worth an alert, if anything.
    private mutating func updateCycle(
        key: String,
        window: UsageWindow,
        percent: Double,
        rules: AlertRules,
        readAt: Date,
        now: Date
    ) -> Event? {
        let stored = state.windows[key]
        var cycle = StoredCycle(resetDate: window.resetDate)
        if let stored {
            if stored.covers(window.resetDate) {
                cycle = stored
                cycle.resetDate = stored.resetDate ?? window.resetDate
            } else {
                cycle.wasNearlyUsedUp = stored.wasNearlyUsedUp
            }
        }

        cycle.thresholds = cycle.thresholds.filter { percent >= Double($0) }
        if percent >= 90 {
            cycle.wasNearlyUsedUp = true
        } else if percent < 50, cycle.wasNearlyUsedUp {
            cycle.forecastSent = false
            if !rules.onReset { cycle.wasNearlyUsedUp = false }
        }

        if cycle != stored {
            cycle.updatedAt = now
            state.windows[key] = cycle.isBlank ? nil : cycle
        }

        let crossed = rules.thresholds.filter { percent >= Double($0) }
        if let highest = crossed.max(), !cycle.thresholds.contains(where: { $0 >= highest }) {
            return .thresholds(crossed)
        }
        if rules.onForecast, !cycle.forecastSent, percent >= 50,
           let runsOutAt = UsagePace(window, readAt: readAt)?.runsOutAt, runsOutAt > now,
           let resetDate = window.resetDate,
           let period = window.periodSeconds,
           resetDate.timeIntervalSince(runsOutAt) >= period / 10 {
            return .forecast(runsOutAt)
        }
        return percent < 50 && cycle.wasNearlyUsedUp ? .reset : nil
    }

    /// nil while the same alert is still being delivered.
    private mutating func enqueue(
        _ event: Event,
        key: String,
        resetDate: Date?,
        account: String?,
        text: (title: String, body: String)
    ) -> QuotaAlert? {
        let kind: String
        var threshold: Int?
        switch event {
        case let .thresholds(crossed):
            threshold = crossed.max()
            kind = threshold.map(String.init) ?? "threshold"
        case .forecast:
            kind = "forecast"
        case .reset:
            kind = "reset"
        case .savedResetExpiry:
            kind = "savedReset"
        }

        let identifier = "SideBarAI.quota.\(Data(key.utf8).base64EncodedString()).\(kind)"
        guard pendingDeliveries[identifier] == nil else { return nil }
        pendingDeliveries[identifier] = PendingDelivery(key: key, resetDate: resetDate, event: event)
        return QuotaAlert(
            identifier: identifier,
            title: text.title,
            body: account.map { "\($0): \(text.body)" } ?? text.body,
            threshold: threshold
        )
    }

    private func persistState() {
        guard let data = try? JSONEncoder().encode(state) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }

    private static func windowKey(record: ProviderRecord, window: UsageWindow) -> String {
        [
            record.provider.rawValue,
            record.recordID,
            window.id,
            window.unit.rawValue,
            window.periodSeconds.map(periodKey) ?? "none"
        ].joined(separator: separator)
    }

    /// The name where there is one, because months differ in length.
    private static func periodKey(_ seconds: Double) -> String {
        UsageWindow.periodLabel(seconds: seconds) ?? String(seconds)
    }

    private static func text(
        for event: Event,
        provider: Provider,
        window: UsageWindow,
        percent: Double,
        now: Date
    ) -> (title: String, body: String) {
        let name = "\(provider.displayName) \(limitName(window))"
        // 99.6% must not read as used up.
        let used = percent >= 100 ? 100 : min(99, Int(percent.rounded()))
        let resets = resetSentence(window.resetDate, now: now)

        switch event {
        case .forecast(let runsOutAt):
            let moment = UsageDuration.moment(runsOutAt, now: now, exact: true)
            let early = window.resetDate.map {
                ", \(UsageDuration.label(seconds: $0.timeIntervalSince(runsOutAt))) before it resets"
            } ?? ""
            return ("\(name) may run out early", "At this pace it runs out \(moment)\(early).")
        case .reset:
            return ("\(name) has reset", "\(used)% used. \(resets)")
        case .thresholds, .savedResetExpiry:
            return (used == 100 ? "\(name) reached" : "\(name): \(used)% used", resets)
        }
    }

    private static func text(
        for saved: SavedResets,
        expiresAt: Date,
        provider: Provider,
        now: Date
    ) -> (title: String, body: String) {
        let subject = saved.count == 1 ? "1 saved reset" : "The first of \(saved.count) saved resets"
        let moment = UsageDuration.moment(expiresAt, now: now, exact: true)
        return (
            "\(provider.displayName) limit reset expires soon",
            "\(subject) expires \(moment). Use it before then or it is lost."
        )
    }

    private static func resetSentence(_ resetDate: Date?, now: Date) -> String {
        guard let resetDate else { return "No reset time reported." }
        let seconds = resetDate.timeIntervalSince(now)
        guard seconds > 0 else { return "It should reset any moment." }
        let moment = UsageDuration.moment(resetDate, now: now, exact: true)
        return "Resets \(moment), in \(UsageDuration.label(seconds: seconds))."
    }

    /// "weekly limit", "5-hour limit", "weekly Fable limit": lower case except for model names, period first.
    private static func limitName(_ window: UsageWindow) -> String {
        var parts = window.label.components(separatedBy: " · ")
        if parts.count > 1, parts.last == UsageWindow.periodLabel(seconds: window.periodSeconds) {
            parts.insert(parts.removeLast(), at: 0)
        }
        let plainWords: Set = ["Daily", "Weekly", "Monthly", "Extra usage"]
        return (parts.map { plainWords.contains($0) ? $0.lowercased() : $0 } + ["limit"]).joined(separator: " ")
    }

    /// Providers report the same reset a few seconds apart from one check to the next.
    private static func isSameMoment(_ lhs: Date, _ rhs: Date) -> Bool {
        abs(lhs.timeIntervalSince(rhs)) <= 60
    }

    private static func decodeState(_ data: Data) -> PersistedState? {
        let decoder = JSONDecoder()
        if var state = try? decoder.decode(PersistedState.self, from: data) {
            for (key, cycle) in state.windows.sorted(by: { $0.value.updatedAt < $1.value.updatedAt }) {
                guard let split = key.lastIndex(of: "\u{1F}"),
                      let seconds = Double(key[key.index(after: split)...]) else { continue }
                let normalized = String(key[...split]) + periodKey(seconds)
                guard normalized != key else { continue }
                state.windows.removeValue(forKey: key)
                state.merge(cycle, for: normalized)
            }
            return state
        }
        guard let legacy = try? decoder.decode(LegacyState.self, from: data) else { return nil }

        // 1.0 kept one entry per reset date, which was the last part of its key. The newest one counts.
        var state = PersistedState()
        for (encodedKey, old) in legacy.cycles.sorted(by: { $0.value.updatedAt < $1.value.updatedAt }) {
            guard let keyData = Data(base64Encoded: encodedKey) else { continue }
            var parts = String(decoding: keyData, as: UTF8.self).components(separatedBy: separator)
            guard parts.count == 6 else { continue }
            let resetDate = Double(parts.removeLast()).map { Date(timeIntervalSince1970: $0) }
            if let seconds = Double(parts[4]) { parts[4] = periodKey(seconds) }
            let cycle = StoredCycle(resetDate: resetDate, thresholds: old.thresholds, updatedAt: old.updatedAt)
            state.merge(cycle, for: parts.joined(separator: separator))
        }
        return state
    }

    private enum Event {
        case thresholds(Set<Int>)
        case forecast(Date)
        case reset
        case savedResetExpiry(Date)
    }

    private struct PendingDelivery {
        let key: String
        let resetDate: Date?
        let event: Event
    }

    private struct PersistedState: Codable, Equatable {
        /// The latest cycle of each window that has something to remember.
        var windows: [String: StoredCycle] = [:]
        /// Expiry last announced for each account.
        var savedResets: [String: Date] = [:]

        mutating func merge(_ cycle: StoredCycle, for key: String) {
            var latest = cycle
            if var other = windows[key] {
                if other.updatedAt > latest.updatedAt { swap(&latest, &other) }
                if latest.covers(other.resetDate) {
                    latest.resetDate = latest.resetDate ?? other.resetDate
                    latest.thresholds.formUnion(other.thresholds)
                    latest.forecastSent = latest.forecastSent || other.forecastSent
                    latest.wasNearlyUsedUp = latest.wasNearlyUsedUp || other.wasNearlyUsedUp
                }
            }
            windows[key] = latest
        }
    }

    private struct StoredCycle: Codable, Equatable {
        var resetDate: Date?
        /// Thresholds already announced.
        var thresholds: Set<Int> = []
        var forecastSent = false
        /// Reached 90% and has not been announced as full again.
        var wasNearlyUsedUp = false
        var updatedAt: Date = .distantPast

        var isBlank: Bool { thresholds.isEmpty && !forecastSent && !wasNearlyUsedUp }

        /// A window without a reset date cannot be told apart from the stored cycle; a drop in use still re-arms it.
        func covers(_ resetDate: Date?) -> Bool {
            guard let resetDate, let stored = self.resetDate else { return true }
            return QuotaAlertEvaluator.isSameMoment(stored, resetDate)
        }
    }

    private struct LegacyState: Decodable {
        struct Cycle: Decodable {
            let thresholds: Set<Int>
            let updatedAt: Date
        }

        let cycles: [String: Cycle]
    }
}
