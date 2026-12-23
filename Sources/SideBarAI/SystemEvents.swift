import AppKit
import Network

/// Stops checking while nobody can look, and catches up after sleep or a lost connection.
@MainActor
final class SystemEvents: NSObject {
    private let store: UsageStore
    private let network = NWPathMonitor()
    private var isOnline = true

    init(store: UsageStore) {
        self.store = store
        super.init()

        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification] {
            center.addObserver(self, selector: #selector(didSleep(_:)), name: name, object: nil)
        }
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification] {
            center.addObserver(self, selector: #selector(didWake(_:)), name: name, object: nil)
        }

        network.pathUpdateHandler = { [weak self] path in
            let isOnline = path.status == .satisfied
            // Delivered on the main queue, see below.
            MainActor.assumeIsolated { self?.networkChanged(isOnline: isOnline) }
        }
        network.start(queue: .main)
    }

    @objc
    private func didSleep(_ notification: Notification) {
        store.pause()
    }

    @objc
    private func didWake(_ notification: Notification) {
        store.resume()
    }

    private func networkChanged(isOnline: Bool) {
        let isBack = isOnline && !self.isOnline
        self.isOnline = isOnline
        if isBack { store.retryAfterReconnect() }
    }
}
