import Foundation
import Observation
import ServiceManagement

enum RefreshSchedule: String, CaseIterable, Codable, Identifiable, Sendable {
    case manual
    case oneMinute
    case fiveMinutes
    case fifteenMinutes
    case thirtyMinutes
    case hourly

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .manual:
            "Manual"
        case .oneMinute:
            "Every 1 minute"
        case .fiveMinutes:
            "Every 5 minutes"
        case .fifteenMinutes:
            "Every 15 minutes"
        case .thirtyMinutes:
            "Every 30 minutes"
        case .hourly:
            "Every hour"
        }
    }

    /// Seconds between checks; nil when only the user starts them.
    var interval: TimeInterval? {
        switch self {
        case .manual:
            nil
        case .oneMinute:
            60
        case .fiveMinutes:
            5 * 60
        case .fifteenMinutes:
            15 * 60
        case .thirtyMinutes:
            30 * 60
        case .hourly:
            60 * 60
        }
    }
}

enum SidebarStartupMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case remember
    case hidden
    case compact
    case expanded

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .remember:
            "Where I left it"
        case .hidden:
            "Hidden"
        case .compact:
            "Rail"
        case .expanded:
            "Dashboard"
        }
    }
}

enum SidebarEdge: String, CaseIterable, Codable, Identifiable, Hashable, Sendable {
    case left
    case right
    case top
    case bottom

    var id: String { rawValue }

    var isHorizontal: Bool { self == .top || self == .bottom }

    var displayName: String {
        switch self {
        case .left:
            "Left Edge"
        case .right:
            "Right Edge"
        case .top:
            "Top Edge"
        case .bottom:
            "Bottom Edge"
        }
    }

    var edgeName: String {
        switch self {
        case .left:
            "left"
        case .right:
            "right"
        case .top:
            "top"
        case .bottom:
            "bottom"
        }
    }
}

enum SidebarShortcut: String, CaseIterable, Identifiable, Sendable {
    case off
    case controlOptionU
    case optionCommandU
    case controlOptionSpace

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .off:
            "Off"
        case .controlOptionU:
            "⌃⌥U"
        case .optionCommandU:
            "⌥⌘U"
        case .controlOptionSpace:
            "⌃⌥Space"
        }
    }
}

/// Where the rail sits: a display, and how far along its edge (0 = left or bottom, 1 = right or top).
struct RailPosition: Codable, Equatable, Sendable {
    let display: String
    let fraction: Double
}

struct SidebarPresentationState: Equatable, Sendable {
    let isVisible: Bool
    let isExpanded: Bool
}

/// Everything the user can choose. Each property saves itself when set.
@MainActor
@Observable
final class AppSettings {
    private enum Key: String {
        case refreshSchedule
        case sidebarEdge
        case slimRailEnabled
        case autoHide
        case liquidGlassEnabled
        case sidebarStartupMode
        case rememberedSidebarVisible
        case rememberedSidebarExpanded
        case shortcut
        case menuBarShowsPercent
        case consolidateCodexUsage
        case countsLocalUsage
        case disabledProviders
        case hiddenProviders
        case hiddenAccounts
        case quotaAlertsEnabled
        case alertThresholds
        case alertsOnForecast
        case alertsOnReset
        case railPosition

        var name: String { "SideBarAI.\(rawValue)" }
    }

    let defaults: UserDefaults
    private let loginItem: any LaunchAtLoginManaging

    var refreshSchedule: RefreshSchedule {
        didSet { save(refreshSchedule, replacing: oldValue, as: .refreshSchedule) }
    }
    var edge: SidebarEdge {
        didSet { save(edge, replacing: oldValue, as: .sidebarEdge) }
    }
    var slimRail: Bool {
        didSet { save(slimRail, replacing: oldValue, as: .slimRailEnabled) }
    }
    var autoHide: Bool {
        didSet { save(autoHide, replacing: oldValue, as: .autoHide) }
    }
    var liquidGlass: Bool {
        didSet { save(liquidGlass, replacing: oldValue, as: .liquidGlassEnabled) }
    }
    var startupMode: SidebarStartupMode {
        didSet { save(startupMode, replacing: oldValue, as: .sidebarStartupMode) }
    }
    var shortcut: SidebarShortcut {
        didSet { save(shortcut, replacing: oldValue, as: .shortcut) }
    }
    /// macOS refused the shortcut because another app owns it. Not saved.
    var isShortcutTaken = false
    var menuBarShowsPercent: Bool {
        didSet { save(menuBarShowsPercent, replacing: oldValue, as: .menuBarShowsPercent) }
    }
    var consolidateCodex: Bool {
        didSet { save(consolidateCodex, replacing: oldValue, as: .consolidateCodexUsage) }
    }
    var countsLocalUsage: Bool {
        didSet { save(countsLocalUsage, replacing: oldValue, as: .countsLocalUsage) }
    }
    var disabledProviders: Set<Provider> {
        didSet { save(Self.stored(disabledProviders), replacing: Self.stored(oldValue), as: .disabledProviders) }
    }
    var alertsEnabled: Bool {
        didSet {
            // A refusal on first launch is a decision too, even though it leaves the value at false.
            guard alertsEnabled != oldValue || !hasDecidedAlerts else { return }
            defaults.set(alertsEnabled, forKey: Key.quotaAlertsEnabled.name)
        }
    }
    var alertRules: AlertRules {
        didSet {
            save(alertRules.thresholds.sorted(), replacing: oldValue.thresholds.sorted(), as: .alertThresholds)
            save(alertRules.onForecast, replacing: oldValue.onForecast, as: .alertsOnForecast)
            save(alertRules.onReset, replacing: oldValue.onReset, as: .alertsOnReset)
        }
    }
    var railPosition: RailPosition? {
        didSet {
            guard railPosition != oldValue else { return }
            defaults.set(railPosition.flatMap { try? JSONEncoder().encode($0) }, forKey: Key.railPosition.name)
        }
    }

    /// Written by 1.0, which could only hide a provider as a whole.
    private var hiddenProviders: Set<Provider> {
        didSet { save(Self.stored(hiddenProviders), replacing: Self.stored(oldValue), as: .hiddenProviders) }
    }
    private var hiddenAccounts: Set<String> {
        didSet { save(hiddenAccounts.sorted(), replacing: oldValue.sorted(), as: .hiddenAccounts) }
    }
    private var rememberedVisible: Bool {
        didSet { save(rememberedVisible, replacing: oldValue, as: .rememberedSidebarVisible) }
    }
    private var rememberedExpanded: Bool {
        didSet { save(rememberedExpanded, replacing: oldValue, as: .rememberedSidebarExpanded) }
    }

    private(set) var opensAtLogin: Bool
    private(set) var loginItemMessage: String?

    init(
        defaults: UserDefaults = .standard,
        loginItem: any LaunchAtLoginManaging = UnavailableLaunchAtLoginManager()
    ) {
        func flag(_ key: Key, default fallback: Bool) -> Bool {
            defaults.object(forKey: key.name) == nil ? fallback : defaults.bool(forKey: key.name)
        }
        func choice<Value: RawRepresentable>(_ key: Key, default fallback: Value) -> Value
        where Value.RawValue == String {
            defaults.string(forKey: key.name).flatMap { Value(rawValue: $0) } ?? fallback
        }
        func providers(_ key: Key) -> Set<Provider> {
            // "gemini" is what early versions called Antigravity.
            Set((defaults.stringArray(forKey: key.name) ?? []).map {
                Provider(rawValue: $0 == "gemini" ? "antigravity" : $0)
            })
        }

        self.defaults = defaults
        self.loginItem = loginItem
        refreshSchedule = choice(.refreshSchedule, default: .fiveMinutes)
        edge = choice(.sidebarEdge, default: .right)
        slimRail = flag(.slimRailEnabled, default: false)
        autoHide = flag(.autoHide, default: false)
        liquidGlass = flag(.liquidGlassEnabled, default: false)
        startupMode = choice(.sidebarStartupMode, default: .remember)
        shortcut = choice(.shortcut, default: .off)
        menuBarShowsPercent = flag(.menuBarShowsPercent, default: false)
        consolidateCodex = flag(.consolidateCodexUsage, default: false)
        countsLocalUsage = flag(.countsLocalUsage, default: true)
        disabledProviders = providers(.disabledProviders)
        alertsEnabled = flag(.quotaAlertsEnabled, default: false)
        let standardRules = AlertRules()
        alertRules = AlertRules(
            thresholds: (defaults.array(forKey: Key.alertThresholds.name) as? [Int]).map { Set($0) }
                ?? standardRules.thresholds,
            onForecast: flag(.alertsOnForecast, default: standardRules.onForecast),
            onReset: flag(.alertsOnReset, default: standardRules.onReset)
        )
        railPosition = defaults.data(forKey: Key.railPosition.name).flatMap {
            try? JSONDecoder().decode(RailPosition.self, from: $0)
        }
        hiddenProviders = providers(.hiddenProviders)
        hiddenAccounts = Set(defaults.stringArray(forKey: Key.hiddenAccounts.name) ?? [])
        rememberedVisible = flag(.rememberedSidebarVisible, default: true)
        rememberedExpanded = flag(.rememberedSidebarExpanded, default: false)
        opensAtLogin = loginItem.isEnabled
        loginItemMessage = nil
    }

    /// False until alerts were switched on or off, or permission was asked for, once.
    var hasDecidedAlerts: Bool {
        defaults.object(forKey: Key.quotaAlertsEnabled.name) != nil
    }

    func isShown(_ record: ProviderRecord) -> Bool {
        !hiddenProviders.contains(record.provider) && !hiddenAccounts.contains(record.recordID)
    }

    func setShown(_ shown: Bool, for record: ProviderRecord, among records: [ProviderRecord]) {
        guard shown else {
            hiddenAccounts.insert(record.recordID)
            return
        }
        var hidden = hiddenAccounts
        if hiddenProviders.contains(record.provider) {
            hidden.formUnion(records.filter { $0.provider == record.provider }.map(\.recordID))
            hiddenProviders.remove(record.provider)
        }
        hidden.remove(record.recordID)
        hiddenAccounts = hidden
    }

    var startupState: SidebarPresentationState {
        switch startupMode {
        case .remember:
            SidebarPresentationState(
                isVisible: rememberedVisible,
                isExpanded: rememberedVisible && rememberedExpanded
            )
        case .hidden:
            SidebarPresentationState(isVisible: false, isExpanded: false)
        case .compact:
            SidebarPresentationState(isVisible: true, isExpanded: false)
        case .expanded:
            SidebarPresentationState(isVisible: true, isExpanded: true)
        }
    }

    func remember(isVisible: Bool, isExpanded: Bool) {
        rememberedVisible = isVisible
        rememberedExpanded = isVisible && isExpanded
    }

    var canOpenAtLogin: Bool { loginItem.isSupported }

    func setOpensAtLogin(_ enabled: Bool) {
        guard loginItem.isSupported else {
            refreshLoginItem()
            return
        }
        do {
            try loginItem.setEnabled(enabled)
            refreshLoginItem()
        } catch {
            refreshLoginItem()
            loginItemMessage = "Could not update Login Items: \(error.localizedDescription)"
        }
    }

    func refreshLoginItem() {
        opensAtLogin = loginItem.isEnabled
        if !loginItem.isSupported {
            loginItemMessage = "Available when SideBarAI is installed as a macOS app."
        } else if loginItem.requiresApproval {
            loginItemMessage = "Approval is required in System Settings → Login Items."
        } else {
            loginItemMessage = nil
        }
    }

    private static func stored(_ providers: Set<Provider>) -> [String] {
        providers.map(\.rawValue).sorted()
    }

    private func save<Value: Equatable>(_ value: Value, replacing oldValue: Value, as key: Key) {
        guard value != oldValue else { return }
        defaults.set(value, forKey: key.name)
    }

    private func save<Value: RawRepresentable & Equatable>(_ value: Value, replacing oldValue: Value, as key: Key)
    where Value.RawValue == String {
        save(value.rawValue, replacing: oldValue.rawValue, as: key)
    }
}

@MainActor
protocol LaunchAtLoginManaging: AnyObject {
    var isSupported: Bool { get }
    var isEnabled: Bool { get }
    var requiresApproval: Bool { get }
    func setEnabled(_ enabled: Bool) throws
}

@MainActor
final class UnavailableLaunchAtLoginManager: LaunchAtLoginManaging {
    let isSupported = false
    let isEnabled = false
    let requiresApproval = false

    func setEnabled(_ enabled: Bool) throws {}
}

@MainActor
enum DefaultLaunchAtLoginManager {
    static func make() -> any LaunchAtLoginManaging {
        guard Bundle.main.bundleURL.pathExtension == "app",
              Bundle.main.bundleIdentifier != nil else {
            return UnavailableLaunchAtLoginManager()
        }
        return ServiceManagementLaunchAtLoginManager(service: .mainApp)
    }
}

@MainActor
final class ServiceManagementLaunchAtLoginManager: LaunchAtLoginManaging {
    private let service: SMAppService

    init(service: SMAppService) {
        self.service = service
    }

    var isSupported: Bool { true }
    var isEnabled: Bool { service.status == .enabled }
    var requiresApproval: Bool { service.status == .requiresApproval }

    func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try service.register()
        } else {
            try service.unregister()
        }
    }
}
