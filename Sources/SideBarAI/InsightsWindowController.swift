import AppKit
import SwiftUI

@MainActor
final class InsightsWindowController: NSObject, NSWindowDelegate {
    private static let frameName = "SideBarAI.insights"

    private let store: UsageStore
    private var window: NSWindow?

    init(store: UsageStore) {
        self.store = store
        super.init()
    }

    func show() {
        let window = self.window ?? makeWindow()
        self.window = window
        if !(window.contentView is NSHostingView<InsightsView>) {
            let content = NSHostingView(rootView: InsightsView(store: store))
            // The window decides the size, not the content.
            content.sizingOptions = []
            window.contentView = content
        }
        NSApplication.shared.activate()
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }

    /// Without its content a closed window neither observes the store nor computes anything.
    func windowWillClose(_ notification: Notification) {
        window?.contentView = NSView()
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 560),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Usage Insights"
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 640, height: 460)
        window.delegate = self
        if !window.setFrameUsingName(Self.frameName) { window.center() }
        window.setFrameAutosaveName(Self.frameName)
        return window
    }
}
