import AppKit

@main
@MainActor
enum SideBarAIApp {
    static func main() {
        if CommandLine.arguments.contains("--update-selftest") {
            try! AppUpdates.selftest()
            return
        }
        let application = NSApplication.shared
        let delegate = SideBarAIAppDelegate()
        application.delegate = delegate
        withExtendedLifetime(delegate) {
            application.run()
        }
    }
}

@MainActor
final class SideBarAIAppDelegate: NSObject, NSApplicationDelegate {
    private let settings: AppSettings
    private let store: UsageStore
    private let settingsWindowController: SettingsWindowController
    private let panelController: EdgePanelController
    private let menuBarController: MenuBarController
    private let shortcut: GlobalShortcut
    private let systemEvents: SystemEvents
    private var isQuitting = false
    private var hasAnsweredQuit = false

    override init() {
        // First, before anything in this process can open the old cache again.
        if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first,
           let identifier = Bundle.main.bundleIdentifier {
            UsageHTTPClient.removeOldCache(in: caches.appendingPathComponent(identifier))
        }
        let settings = AppSettings(loginItem: DefaultLaunchAtLoginManager.make())
        let store = UsageStore.live(settings: settings)
        let settingsWindowController = SettingsWindowController(store: store, updates: AppUpdates.shared)
        let insightsWindowController = InsightsWindowController(store: store)
        let panelController = EdgePanelController(
            store: store,
            showSettings: { settingsWindowController.show() },
            showInsights: { insightsWindowController.show() }
        )

        self.settings = settings
        self.store = store
        self.settingsWindowController = settingsWindowController
        self.panelController = panelController
        menuBarController = MenuBarController(
            store: store,
            panelController: panelController,
            settingsWindowController: settingsWindowController,
            insightsWindowController: insightsWindowController,
            updates: AppUpdates.shared
        )
        shortcut = GlobalShortcut(settings: settings) { [weak panelController] in
            panelController?.toggleDashboard()
        }
        systemEvents = SystemEvents(store: store)
        store.alertDelivery.onOpen = { [weak panelController] in panelController?.open() }
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppUpdates.shared.start()
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApplication.shared.mainMenu = makeMainMenu()
        let startupState = settings.startupState
        if startupState.isExpanded {
            panelController.open()
        } else if startupState.isVisible {
            panelController.show()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        panelController.open()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isQuitting else { return .terminateLater }
        isQuitting = true
        settings.remember(isVisible: panelController.isVisible, isExpanded: panelController.isExpanded)
        store.shutdown()
        panelController.shutdown()

        let store = store
        Task { [weak self] in
            await store.saveLocalUsage()
            self?.answerQuit()
        }
        // A timer, because it also fires when the main queue is what asked to quit and is still busy.
        let deadline = Timer(timeInterval: 2, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.answerQuit() }
        }
        RunLoop.main.add(deadline, forMode: .common)
        return .terminateLater
    }

    private func answerQuit() {
        guard !hasAnsweredQuit else { return }
        hasAnsweredQuit = true
        NSApplication.shared.reply(toApplicationShouldTerminate: true)
    }

    /// Never on screen in an accessory app, but its shortcuts work in the app's windows.
    private func makeMainMenu() -> NSMenu {
        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(showSettings(_:)), keyEquivalent: ",")
        settingsItem.target = self
        let menus = [
            ("SideBarAI", [
                settingsItem,
                NSMenuItem(title: "Quit SideBarAI", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            ]),
            ("Edit", [
                NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"),
                NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
            ]),
            ("Window", [
                NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"),
                NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
            ])
        ]

        let mainMenu = NSMenu()
        for (title, items) in menus {
            let menu = NSMenu(title: title)
            menu.items = items
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = menu
            mainMenu.addItem(item)
        }
        return mainMenu
    }

    @objc
    private func showSettings(_ sender: Any?) {
        settingsWindowController.show()
    }
}
