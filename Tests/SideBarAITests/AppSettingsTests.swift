import Foundation
import Testing
@testable import SideBarAI

@Suite(.serialized)
@MainActor
struct AppSettingsTests {
    @Test
    func everyChoiceSurvivesARelaunch() throws {
        let (settings, suite) = try makeSettings()
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        #expect(settings.refreshSchedule == .fiveMinutes)
        #expect(settings.edge == .right)
        #expect(settings.shortcut == .off)
        #expect(settings.countsLocalUsage)
        #expect(settings.alertRules == AlertRules())
        #expect(settings.railPosition == nil)

        settings.refreshSchedule = .hourly
        settings.edge = .bottom
        settings.slimRail = true
        settings.autoHide = true
        settings.liquidGlass = true
        settings.startupMode = .expanded
        settings.shortcut = .optionCommandU
        settings.isShortcutTaken = true
        settings.menuBarShowsPercent = true
        settings.consolidateCodex = true
        settings.countsLocalUsage = false
        settings.disabledProviders.insert(.antigravity)
        settings.alertsEnabled = true
        settings.alertRules.thresholds = [90]
        settings.alertRules.onForecast = false
        settings.alertRules.onReset = false
        settings.railPosition = RailPosition(display: "main", fraction: 0.25)

        let reloaded = AppSettings(defaults: settings.defaults)
        #expect(reloaded.refreshSchedule == .hourly)
        #expect(reloaded.edge == .bottom)
        #expect(reloaded.slimRail)
        #expect(reloaded.autoHide)
        #expect(reloaded.liquidGlass)
        #expect(reloaded.startupMode == .expanded)
        #expect(reloaded.shortcut == .optionCommandU)
        #expect(!reloaded.isShortcutTaken)
        #expect(reloaded.menuBarShowsPercent)
        #expect(reloaded.consolidateCodex)
        #expect(!reloaded.countsLocalUsage)
        #expect(reloaded.disabledProviders == [.antigravity])
        #expect(reloaded.alertsEnabled)
        #expect(reloaded.alertRules == AlertRules(thresholds: [90], onForecast: false, onReset: false))
        #expect(reloaded.railPosition == RailPosition(display: "main", fraction: 0.25))

        reloaded.railPosition = nil
        #expect(AppSettings(defaults: settings.defaults).railPosition == nil)
    }

    @Test
    func choicesOfTheFirstVersionStillApply() throws {
        let (settings, suite) = try makeSettings(alertsEnabled: true, seed: [
            "SideBarAI.refreshSchedule": "manual",
            "SideBarAI.sidebarStartupMode": "remember",
            "SideBarAI.sidebarEdge": "left",
            "SideBarAI.liquidGlassEnabled": true,
            "SideBarAI.slimRailEnabled": true,
            "SideBarAI.rememberedSidebarVisible": true,
            "SideBarAI.rememberedSidebarExpanded": true,
            "SideBarAI.consolidateCodexUsage": true,
            "SideBarAI.disabledProviders": ["gemini", "claude"],
            "SideBarAI.hiddenProviders": ["gemini", "chatgpt"]
        ])
        defer { settings.defaults.removePersistentDomain(forName: suite) }

        #expect(settings.refreshSchedule == .manual)
        #expect(settings.edge == .left)
        #expect(settings.liquidGlass)
        #expect(settings.slimRail)
        #expect(settings.startupState == SidebarPresentationState(isVisible: true, isExpanded: true))
        #expect(settings.consolidateCodex)
        #expect(settings.alertsEnabled)
        #expect(settings.disabledProviders == [.antigravity, .claude])
        #expect(!settings.isShown(record("antigravity", .antigravity)))
        #expect(!settings.isShown(record("chatgpt:one", .chatgpt)))
        #expect(settings.isShown(record("claude", .claude)))
    }

    @Test
    func showingOneAccountOfAHiddenProviderShowsOnlyThatOne() throws {
        let (settings, suite) = try makeSettings(seed: ["SideBarAI.hiddenProviders": ["chatgpt", "antigravity"]])
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        let records = [
            record("chatgpt:one", .chatgpt),
            record("chatgpt:two", .chatgpt),
            record("chatgpt:three", .chatgpt),
            record("antigravity", .antigravity),
            record("claude", .claude)
        ]
        settings.setShown(true, for: records[1], among: records)

        let reloaded = AppSettings(defaults: settings.defaults)
        for settings in [settings, reloaded] {
            #expect(records.filter { settings.isShown($0) }.map(\.id) == ["chatgpt:two", "claude"])
        }
        reloaded.setShown(true, for: records[0], among: records)
        reloaded.setShown(false, for: records[4], among: records)
        #expect(records.filter { reloaded.isShown($0) }.map(\.id) == ["chatgpt:one", "chatgpt:two"])
    }

    @Test
    func startupModesAndRememberedStatePersist() throws {
        let (settings, suite) = try makeSettings()
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        #expect(settings.startupState == SidebarPresentationState(isVisible: true, isExpanded: false))

        settings.remember(isVisible: true, isExpanded: true)
        #expect(
            AppSettings(defaults: settings.defaults).startupState
                == SidebarPresentationState(isVisible: true, isExpanded: true)
        )
        settings.remember(isVisible: false, isExpanded: true)
        #expect(settings.startupState == SidebarPresentationState(isVisible: false, isExpanded: false))

        settings.startupMode = .compact
        #expect(settings.startupState == SidebarPresentationState(isVisible: true, isExpanded: false))
        settings.startupMode = .expanded
        #expect(settings.startupState == SidebarPresentationState(isVisible: true, isExpanded: true))
        settings.startupMode = .hidden
        #expect(settings.startupState == SidebarPresentationState(isVisible: false, isExpanded: false))
    }

    @Test
    func refusedAlertsCountAsDecided() throws {
        let (settings, suite) = try makeSettings(alertsEnabled: nil)
        defer { settings.defaults.removePersistentDomain(forName: suite) }
        #expect(!settings.hasDecidedAlerts)
        settings.alertsEnabled = false
        #expect(settings.hasDecidedAlerts)
        #expect(!AppSettings(defaults: settings.defaults).alertsEnabled)
    }

    @Test
    func launchAtLoginUsesInjectedServiceState() throws {
        let (base, suite) = try makeSettings()
        defer { base.defaults.removePersistentDomain(forName: suite) }
        #expect(!base.canOpenAtLogin)
        base.setOpensAtLogin(true)
        #expect(!base.opensAtLogin)
        #expect(base.loginItemMessage != nil)

        let manager = RecordingLaunchAtLoginManager()
        let settings = AppSettings(defaults: base.defaults, loginItem: manager)
        #expect(settings.canOpenAtLogin)
        #expect(!settings.opensAtLogin)

        settings.setOpensAtLogin(true)
        #expect(manager.requestedValues == [true])
        #expect(settings.opensAtLogin)
        #expect(settings.loginItemMessage == nil)

        manager.requiresApproval = true
        settings.refreshLoginItem()
        #expect(settings.loginItemMessage?.contains("System Settings") == true)
    }

    private func record(_ id: String, _ provider: Provider) -> ProviderRecord {
        ProviderRecord(recordID: id, provider: provider, state: .loading)
    }
}

@MainActor
private final class RecordingLaunchAtLoginManager: LaunchAtLoginManaging {
    let isSupported = true
    var isEnabled = false
    var requiresApproval = false
    private(set) var requestedValues: [Bool] = []

    func setEnabled(_ enabled: Bool) throws {
        requestedValues.append(enabled)
        isEnabled = enabled
    }
}
