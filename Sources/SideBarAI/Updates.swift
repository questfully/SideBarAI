import AppKit
import Sparkle

@MainActor
final class AppUpdates: NSObject, SPUUpdaterDelegate {
    static let shared = AppUpdates()
    private var controller: SPUStandardUpdaterController?

    func start() {
        guard controller == nil else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        self.controller = controller
        // Override persisted preferences: every network check requires a menu click.
        controller.updater.automaticallyChecksForUpdates = false
        controller.updater.automaticallyDownloadsUpdates = false
        controller.updater.sendsSystemProfile = false
        controller.startUpdater()
    }

    func configure(_ item: NSMenuItem) {
        item.title = "Check for Updates…"
        item.action = #selector(checkForUpdates(_:))
        item.target = self
    }

    // The menu disables auto-enabling, so MenuBarController applies this when the menu opens.
    var canCheckForUpdates: Bool { controller?.updater.canCheckForUpdates == true }
    func checkForUpdates() { controller?.checkForUpdates(nil) }
    @objc private func checkForUpdates(_ sender: Any?) { checkForUpdates() }
    func updaterShouldPromptForPermissionToCheck(forUpdates updater: SPUUpdater) -> Bool { false }

    static func requireManualCheck(_ check: SPUUpdateCheck) throws {
        guard check == .updates else {
            throw NSError(domain: "SideBarAI.Updates", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Choose Check for Updates… from the menu to check for updates."])
        }
    }

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        try Self.requireManualCheck(updateCheck)
    }

    static func selftest() throws {
        precondition((Bundle.main.object(forInfoDictionaryKey: "SURequireSignedFeed") as? Bool) == true)
        precondition((Bundle.main.object(forInfoDictionaryKey: "SUVerifyUpdateBeforeExtraction") as? Bool) == true)
        precondition((Bundle.main.object(forInfoDictionaryKey: "SUAllowsAutomaticUpdates") as? Bool) == false)
        let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String ?? ""
        precondition(URL(string: feed)?.scheme == "https")
        try requireManualCheck(.updates)
        for check: SPUUpdateCheck in [.updatesInBackground, .updateInformation] {
            do { try requireManualCheck(check); preconditionFailure("Unsolicited update check accepted") }
            catch { }
        }
        print("updater selftest ok: manual checks accepted; unsolicited checks rejected")
    }
}
