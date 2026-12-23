import AppKit
import SwiftUI

enum SettingsWindowPlacement {
    static func centeredFrame(for frame: CGRect, in visibleFrame: CGRect) -> CGRect {
        let centered = CGRect(
            x: visibleFrame.midX - frame.width / 2,
            y: visibleFrame.midY - frame.height / 2,
            width: frame.width,
            height: frame.height
        )
        return SidebarFramePlacement.clamped(centered, to: visibleFrame)
    }

    static func restoredFrame(
        for frame: CGRect,
        in visibleFrames: [CGRect]
    ) -> CGRect? {
        guard let targetFrame = SidebarFramePlacement.nearestVisibleFrame(
            to: frame,
            among: visibleFrames
        ) else {
            return nil
        }

        if visibleFrames.contains(where: { $0.intersects(frame) }) {
            return SidebarFramePlacement.clamped(frame, to: targetFrame)
        }
        return centeredFrame(for: frame, in: targetFrame)
    }
}

enum SettingsPane: String, CaseIterable {
    case general, sidebar, accounts, alerts

    fileprivate var symbol: String {
        switch self {
        case .general: "gearshape"
        case .sidebar: "sidebar.right"
        case .accounts: "person.crop.circle"
        case .alerts: "bell"
        }
    }

    // Grouped forms have no intrinsic height. Use these until the scroll view reports its content size.
    fileprivate var initialHeight: CGFloat {
        switch self {
        case .general: 440
        case .sidebar: 336
        case .accounts: 560
        case .alerts: 404
        }
    }
}

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let store: UsageStore
    private let updates: AppUpdates
    private var window: SettingsWindow?
    private var lastPaneIndex = 0

    init(store: UsageStore, updates: AppUpdates) {
        self.store = store
        self.updates = updates
        super.init()
    }

    private func makeWindow() -> SettingsWindow {
        let window = SettingsWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: SettingsPane.general.initialHeight),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.delegate = self
        return window
    }

    private func makeTabs(in window: NSWindow) -> SettingsTabs {
        let tabs = SettingsTabs()
        tabs.tabStyle = .toolbar
        tabs.transitionOptions = []
        for pane in SettingsPane.allCases {
            let host = NSHostingController(rootView: form(for: pane, in: tabs))
            host.sizingOptions = []
            let item = NSTabViewItem(viewController: host)
            item.label = pane.rawValue.capitalized
            item.image = NSImage(systemSymbolName: pane.symbol, accessibilityDescription: item.label)
            item.identifier = pane.rawValue
            tabs.addTabViewItem(item)
        }
        window.contentViewController = tabs
        tabs.selectedTabViewItemIndex = lastPaneIndex
        return tabs
    }

    @ViewBuilder
    private func form(for pane: SettingsPane, in tabs: SettingsTabs) -> some View {
        let form = SettingsView(pane: pane, store: store, updates: updates)
        if #available(macOS 15, *) {
            form.onScrollGeometryChange(for: CGFloat.self) { geometry in
                ceil(geometry.contentSize.height + geometry.contentInsets.top + geometry.contentInsets.bottom)
            } action: { [weak tabs] _, height in
                tabs?.setHeight(height, for: pane)
            }
        } else {
            form
        }
    }

    func show(_ pane: SettingsPane? = nil) {
        store.settings.refreshLoginItem()
        let firstShow = self.window == nil
        let window = self.window ?? makeWindow()
        self.window = window
        let tabs = window.contentViewController as? SettingsTabs ?? makeTabs(in: window)
        if let pane, let index = SettingsPane.allCases.firstIndex(of: pane) {
            tabs.selectedTabViewItemIndex = index
        }
        tabs.fitWindow(window)

        let visibleFrames = NSScreen.screens.map(\.visibleFrame)
        if firstShow {
            if let visibleFrame = NSScreen.main?.visibleFrame ?? visibleFrames.first {
                let frame = SettingsWindowPlacement.centeredFrame(
                    for: window.frame,
                    in: visibleFrame
                )
                window.setFrame(frame, display: false)
            } else {
                window.center()
            }
        } else if let frame = SettingsWindowPlacement.restoredFrame(
            for: window.frame,
            in: visibleFrames
        ) {
            window.setFrame(frame, display: false)
        }

        NSApplication.shared.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window, let tabs = window.contentViewController as? SettingsTabs else { return }
        lastPaneIndex = tabs.selectedTabViewItemIndex
        window.contentViewController = nil
        window.toolbar = nil
    }
}

private final class SettingsTabs: NSTabViewController {
    private var heights: [SettingsPane: CGFloat] = [:]

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        if let window = tabView.window { fitWindow(window) }
    }

    func setHeight(_ height: CGFloat, for pane: SettingsPane) {
        guard height > 0 else { return }
        heights[pane] = min(height, 560)
        if let window = view.window, tabView.selectedTabViewItem?.identifier as? String == pane.rawValue {
            fitWindow(window)
        }
    }

    func fitWindow(_ window: NSWindow) {
        guard let item = tabView.selectedTabViewItem, let id = item.identifier as? String,
              let pane = SettingsPane(rawValue: id) else { return }
        window.title = item.label
        let size = NSSize(width: 480, height: heights[pane] ?? pane.initialHeight)
        var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: size))
        frame.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
        if let screen = window.screen {
            frame = SidebarFramePlacement.clamped(frame, to: screen.visibleFrame)
        }
        if window.frame != frame { window.setFrame(frame, display: window.isVisible) }
    }
}

private final class SettingsWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) {
        performClose(sender)
    }
}
