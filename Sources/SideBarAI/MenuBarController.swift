import AppKit
import Observation
import SwiftUI

@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private let store: UsageStore
    private let panelController: EdgePanelController
    private let settingsWindowController: SettingsWindowController
    private let insightsWindowController: InsightsWindowController
    private let updates: AppUpdates
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private let dashboardItem = NSMenuItem()
    private let visibilityItem = NSMenuItem()
    private let attachmentMenu = NSMenu()
    private let refreshItem = NSMenuItem()
    private let updatesItem = NSMenuItem()
    /// Accounts and problems, with the separator below them.
    private var rows: [NSMenuItem] = []
    private var isMenuOpen = false
    private var drawnMeters: [Int]?
    private var resetTask: Task<Void, Never>?

    init(
        store: UsageStore,
        panelController: EdgePanelController,
        settingsWindowController: SettingsWindowController,
        insightsWindowController: InsightsWindowController,
        updates: AppUpdates
    ) {
        self.store = store
        self.panelController = panelController
        self.settingsWindowController = settingsWindowController
        self.insightsWindowController = insightsWindowController
        self.updates = updates
        super.init()

        menu.autoenablesItems = false
        menu.delegate = self
        attachmentMenu.autoenablesItems = false
        for edge in SidebarEdge.allCases {
            let item = NSMenuItem()
            configure(item, edge.displayName, symbol: edge.menuSymbolName, action: #selector(attachToEdge(_:)))
            item.representedObject = edge.rawValue
            attachmentMenu.addItem(item)
        }
        let attachItem = NSMenuItem(title: "Attach To", action: nil, keyEquivalent: "")
        attachItem.image = Self.symbol("rectangle.inset.filled")
        attachItem.submenu = attachmentMenu

        let insightsItem = NSMenuItem()
        configure(insightsItem, "Usage Insights…", symbol: "chart.bar.xaxis", action: #selector(openInsights(_:)))
        configure(refreshItem, "Refresh Now", symbol: "arrow.clockwise", action: #selector(refreshUsage(_:)), key: "r")
        let settingsItem = NSMenuItem()
        configure(settingsItem, "Settings…", symbol: "gearshape", action: #selector(openSettings(_:)), key: ",")
        updates.configure(updatesItem)
        updatesItem.image = Self.symbol("arrow.down.circle")
        let quitItem = NSMenuItem()
        configure(quitItem, "Quit SideBarAI", symbol: "power", action: #selector(quit(_:)), key: "q")

        menu.items = [
            dashboardItem, visibilityItem, attachItem, .separator(),
            insightsItem, refreshItem, settingsItem, updatesItem, .separator(),
            quitItem
        ]
        statusItem.menu = menu
        statusItem.button?.font = .monospacedDigitSystemFont(
            ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular
        )
        observeChanges()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        updateMenu()
    }

    func menuWillOpen(_ menu: NSMenu) {
        isMenuOpen = true
    }

    func menuDidClose(_ menu: NSMenu) {
        isMenuOpen = false
    }

    @objc
    private func openDashboard(_ sender: NSMenuItem) {
        panelController.open(sender.representedObject as? String, withKeyboard: true)
    }

    @objc
    private func toggleDashboard(_ sender: Any?) {
        panelController.toggleDashboard()
    }

    @objc
    private func toggleVisibility(_ sender: Any?) {
        panelController.toggleVisibility()
    }

    @objc
    private func attachToEdge(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String, let edge = SidebarEdge(rawValue: rawValue) else { return }
        panelController.attach(to: edge)
    }

    @objc
    private func openInsights(_ sender: Any?) {
        insightsWindowController.show()
    }

    @objc
    private func refreshUsage(_ sender: Any?) {
        store.refresh()
    }

    @objc
    private func openSettings(_ sender: Any?) {
        settingsWindowController.show()
    }

    @objc
    private func quit(_ sender: Any?) {
        NSApplication.shared.terminate(nil)
    }

    private func observeChanges() {
        withObservationTracking {
            _ = store.problems
            _ = store.isRefreshing
            _ = store.lastChecked
            updateStatusItem()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.observeChanges()
                if self.isMenuOpen { self.updateMenu() }
            }
        }
    }

    static func status(for readings: [ProviderRecord], now: Date) -> (meters: [Int], highest: String?, nextReset: Date?) {
        var meters: [Int] = []
        var highest: UsageWindow?
        var nextReset: Date?
        for record in readings {
            guard let snapshot = record.state.snapshot else { continue }
            for window in snapshot.windows {
                if let reset = window.resetDate, reset > now {
                    nextReset = min(nextReset ?? reset, reset)
                }
            }
            guard let window = snapshot.tightestWindow(at: now) else { continue }
            let percent = window.hasReset(at: now) ? nil : window.percentUsed
            if meters.count < 3 { meters.append(Int((percent ?? 0).rounded())) }
            if let percent, percent > (highest?.percentUsed ?? -1) { highest = window }
        }
        return (meters, highest?.percentLabel(at: now), nextReset)
    }

    private func updateStatusItem() {
        resetTask?.cancel()
        guard let button = statusItem.button else { return }
        let now = Date()
        let readings = store.readings
        let (meters, highest, nextReset) = Self.status(for: readings, now: now)
        if let nextReset {
            resetTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(0, nextReset.timeIntervalSinceNow)))
                guard !Task.isCancelled, let self else { return }
                self.updateStatusItem()
                if self.isMenuOpen { self.updateMenu() }
            }
        }
        if meters != drawnMeters {
            drawnMeters = meters
            button.image = Self.statusGlyph(meters: meters)
        }

        let title = store.settings.menuBarShowsPercent ? highest ?? "" : ""
        if button.title != title { button.title = title }
        button.imagePosition = title.isEmpty ? .imageOnly : .imageLeading

        let summary = readings.map { record in
            let name = [record.provider.displayName, accountLabel(for: record)].compactMap { $0 }.joined(separator: ", ")
            return "\(name): \(Self.usage(of: record, now: now, includeCountdown: false))"
        }.joined(separator: "\n")
        button.toolTip = summary.isEmpty ? "SideBarAI" : summary
        button.setAccessibilityLabel(summary.isEmpty ? "SideBarAI" : "SideBarAI\n" + summary)
    }

    private func updateMenu() {
        let isExpanded = panelController.isExpanded
        configure(
            dashboardItem,
            isExpanded ? "Close Dashboard" : "Open Dashboard",
            symbol: isExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
            action: #selector(toggleDashboard(_:))
        )
        let isVisible = panelController.isVisible
        configure(
            visibilityItem,
            isVisible ? "Hide Sidebar" : "Show Sidebar",
            symbol: isVisible ? "eye.slash" : "eye",
            action: #selector(toggleVisibility(_:))
        )
        for item in attachmentMenu.items {
            item.state = item.representedObject as? String == panelController.attachedEdge?.rawValue ? .on : .off
        }

        let isRefreshing = store.isRefreshing
        refreshItem.title = isRefreshing ? "Checking…" : "Refresh Now"
        refreshItem.isEnabled = !isRefreshing
        if #available(macOS 14.4, *) {
            refreshItem.subtitle = isRefreshing ? nil : store.lastChecked.map {
                CheckStatus.label(lastChecked: $0, refreshing: false, offline: false, now: Date())
            }
        }
        updatesItem.isEnabled = updates.canCheckForUpdates

        for item in rows { menu.removeItem(item) }
        rows = store.readings.map { row(for: $0, detail: Self.usage(of: $0, now: Date())) }
            + store.problems.map { row(for: $0, detail: Self.firstSentence($0.state.problem?.message ?? "")) }
        if !rows.isEmpty { rows.append(.separator()) }
        for (index, item) in rows.enumerated() {
            menu.insertItem(item, at: index)
        }
    }

    private func row(for record: ProviderRecord, detail: String) -> NSMenuItem {
        let secondary: [NSAttributedString.Key: Any] = [
            .font: NSFont.menuFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        let title = NSMutableAttributedString(
            string: record.provider.displayName,
            attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.menuFont(ofSize: 0).pointSize, weight: .semibold),
                .foregroundColor: NSColor.labelColor
            ]
        )
        if let label = accountLabel(for: record) {
            let short = label.count > 36 ? String(label.prefix(36)) + "…" : label
            title.append(NSAttributedString(string: "  " + short, attributes: secondary))
        }
        title.append(NSAttributedString(string: "\n" + detail, attributes: secondary))

        let item = NSMenuItem(title: title.string, action: #selector(openDashboard(_:)), keyEquivalent: "")
        item.target = self
        item.attributedTitle = title
        item.image = Self.providerImage(for: record.provider)
        item.representedObject = record.recordID
        return item
    }

    /// Only worth the space when the provider has several accounts.
    private func accountLabel(for record: ProviderRecord) -> String? {
        let shown = store.accounts.count { $0.provider == record.provider && store.settings.isShown($0) }
        return shown > 1 ? record.displayAccountLabel : nil
    }

    static func usage(of record: ProviderRecord, now: Date, includeCountdown: Bool = true) -> String {
        guard let snapshot = record.state.snapshot else { return "Checking…" }
        let age = record.staleReason == nil ? "" : ", read \(snapshot.updatedAt.formatted(date: .omitted, time: .shortened))"
        guard let window = snapshot.tightestWindow(at: now) else { return "No limit reported" + age }
        guard !window.hasReset(at: now) else { return "\(window.label) has reset" + age }
        guard let percent = window.percentLabel(at: now) else { return "No limit reported" + age }
        let usage = "\(window.label) \(percent) used" + age
        guard includeCountdown, let resetDate = window.resetDate else { return usage }
        return "\(usage), resets in \(UsageDuration.label(seconds: resetDate.timeIntervalSince(now)))"
    }

    private static func firstSentence(_ message: String) -> String {
        message.range(of: ". ").map { String(message[..<$0.lowerBound]) + "." } ?? message
    }

    private func configure(_ item: NSMenuItem, _ title: String, symbol: String, action: Selector, key: String = "") {
        item.title = title
        item.image = Self.symbol(symbol)
        item.action = action
        item.target = self
        item.keyEquivalent = key
    }

    private static func symbol(_ name: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)
    }

    /// Provider brand mark tinted with its accent color for menu rows.
    private static func providerImage(for provider: Provider) -> NSImage? {
        let size = NSSize(width: 16, height: 16)
        let accent = NSColor(provider.accentColor)
        if let mark = ProviderIcon.templateImage(for: provider) {
            return NSImage(size: size, flipped: false) { rect in
                mark.draw(in: rect)
                accent.set()
                rect.fill(using: .sourceAtop)
                return true
            }
        }
        let configuration = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
            .applying(.init(paletteColors: [accent]))
        return symbol(provider.systemImage)?.withSymbolConfiguration(configuration)
    }

    /// Template glyph mirroring the app icon: a window with a meter sidebar docked to it.
    /// Each meter is a percentage; without any the glyph shows three fixed ones.
    private static func statusGlyph(meters: [Int]) -> NSImage {
        let widths = meters.isEmpty ? [4.5, 3.25, 2.0] : meters.map { max(1, 4.5 * Double($0) / 100) }
        let image = NSImage(size: NSSize(width: 18, height: 16), flipped: false) { _ in
            guard let context = NSGraphicsContext.current else { return false }
            NSColor.black.set()

            let window = NSBezierPath(
                roundedRect: NSRect(x: 0.75, y: 2.75, width: 12, height: 10.5),
                xRadius: 2.5,
                yRadius: 2.5
            )
            window.lineWidth = 1.5
            window.stroke()

            let panelRect = NSRect(x: 10, y: 0.5, width: 7.5, height: 15)
            context.compositingOperation = .clear
            NSBezierPath(roundedRect: panelRect.insetBy(dx: -1.25, dy: -0.5), xRadius: 3.5, yRadius: 3.5).fill()
            context.compositingOperation = .sourceOver
            NSBezierPath(roundedRect: panelRect, xRadius: 2.5, yRadius: 2.5).fill()

            for (index, width) in widths.enumerated() {
                let track = NSRect(x: 11.5, y: 11.25 - Double(index) * 3.75, width: 4.5, height: 1.75)
                // Half erased, so an almost empty meter still reads as one.
                context.compositingOperation = .destinationOut
                NSColor.black.withAlphaComponent(0.4).setFill()
                NSBezierPath(roundedRect: track, xRadius: 0.875, yRadius: 0.875).fill()
                context.compositingOperation = .clear
                let radius = min(width, 1.75) / 2
                NSBezierPath(
                    roundedRect: NSRect(x: track.minX, y: track.minY, width: width, height: track.height),
                    xRadius: radius, yRadius: radius
                ).fill()
            }
            context.compositingOperation = .sourceOver
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "SideBarAI"
        return image
    }
}

private extension SidebarEdge {
    var menuSymbolName: String {
        switch self {
        case .left:
            "rectangle.lefthalf.inset.filled"
        case .right:
            "rectangle.righthalf.inset.filled"
        case .top:
            "rectangle.tophalf.inset.filled"
        case .bottom:
            "rectangle.bottomhalf.inset.filled"
        }
    }
}
