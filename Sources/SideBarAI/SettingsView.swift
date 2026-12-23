import SwiftUI

struct SettingsView: View {
    let pane: SettingsPane
    let store: UsageStore
    let updates: AppUpdates

    var body: some View {
        Form {
            switch pane {
            case .general: general
            case .sidebar: sidebar
            case .accounts: accounts
            case .alerts: alerts
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private var general: some View {
        @Bindable var settings = store.settings
        Section {
            Picker("Check usage", selection: Binding(get: { settings.refreshSchedule }, set: store.setRefreshSchedule)) {
                ForEach(RefreshSchedule.allCases) { schedule in
                    Text(schedule.displayName).tag(schedule)
                }
            }
        } footer: {
            Text("Checks stop while the display sleeps, and run right after a quota resets.")
        }
        Section {
            Toggle("Open at login", isOn: Binding(get: { settings.opensAtLogin }, set: settings.setOpensAtLogin))
                .disabled(!settings.canOpenAtLogin)
        } footer: {
            if let message = settings.loginItemMessage { Text(message) }
        }
        Section {
            Picker("Keyboard shortcut", selection: $settings.shortcut) {
                ForEach(SidebarShortcut.allCases) { shortcut in
                    Text(shortcut.displayName).tag(shortcut)
                }
            }
        } footer: {
            if settings.isShortcutTaken {
                Text("Another app already uses this shortcut. Choose another one.")
            } else {
                Text("Opens and closes the dashboard from any app.")
            }
        }
        Section {
            Toggle("Count usage on this Mac", isOn: Binding(get: { settings.countsLocalUsage }, set: store.setCountsLocalUsage))
        } footer: {
            Text("Reads token counts from the logs of OMP, Claude Code and Codex. Message text is skipped, and nothing leaves this Mac.")
        }
        Section {
            LabeledContent("Version") {
                let info = Bundle.main.infoDictionary
                if let version = info?["CFBundleShortVersionString"] as? String, let build = info?["CFBundleVersion"] as? String {
                    Text("\(version) (\(build))").monospacedDigit()
                }
                Button("Check for Updates…") { updates.checkForUpdates() }
                    .disabled(!updates.canCheckForUpdates)
            }
        }
    }

    @ViewBuilder
    private var sidebar: some View {
        @Bindable var settings = store.settings
        Section {
            Picker("Position", selection: $settings.edge) {
                ForEach(SidebarEdge.allCases) { edge in
                    Text(edge.edgeName.capitalized).tag(edge)
                }
            }
        } footer: {
            Text("You can also drag the sidebar by its grip. Away from an edge it floats.")
        }
        Section {
            Toggle("Hide until the pointer reaches the edge", isOn: $settings.autoHide)
            Toggle("Narrow rail", isOn: $settings.slimRail)
            Toggle("Liquid Glass", isOn: $settings.liquidGlass)
        }
        Section {
            Picker("When SideBarAI starts", selection: $settings.startupMode) {
                ForEach(SidebarStartupMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            Toggle("Show the highest percentage in the menu bar", isOn: $settings.menuBarShowsPercent)
        }
    }

    @ViewBuilder
    private var accounts: some View {
        let grouped = Dictionary(grouping: store.accounts, by: \.provider)
        let others = store.settings.disabledProviders.union(grouped.keys).subtracting(Provider.builtIn).sorted {
            let order = $0.displayName.localizedCaseInsensitiveCompare($1.displayName)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        let providers = Provider.builtIn + others
        ForEach(providers) { provider in
            providerSection(provider, records: grouped[provider] ?? [], isLast: provider == providers.last)
        }
        Section("Add an account") {
            LabeledContent("Claude Code: run claude and sign in.") { CopyCommandButton("claude") }
            LabeledContent("Any other provider: run omp, then /login.") { CopyCommandButton("omp") }
            Button("Check Now", action: store.refresh)
                .disabled(store.isRefreshing)
        }
    }

    private func providerSection(_ provider: Provider, records: [ProviderRecord], isLast: Bool) -> some View {
        @Bindable var settings = store.settings
        let canCombine = provider == .chatgpt && records.count > 1
        return Section {
            if settings.disabledProviders.contains(provider) {
                Text("Not checked").foregroundStyle(.secondary)
            }
            ForEach(records) { record in
                accountRow(record, among: records)
            }
            if provider == .claude, store.claudeKeychainEnabled || records.contains(where: { $0.loginSource != "OMP" }) {
                keychain
            }
            if canCombine {
                Toggle("Combine Codex accounts", isOn: $settings.consolidateCodex)
            }
        } header: {
            HStack {
                ProviderIcon(provider: provider, tint: provider.accentColor).accessibilityHidden(true)
                Text(provider.displayName).font(SideBarTheme.headline)
                Spacer()
                Toggle("Check", isOn: Binding(
                    get: { !settings.disabledProviders.contains(provider) },
                    set: { store.setProviderEnabled($0, for: provider) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel("Check \(provider.displayName)")
                .help("Check \(provider.displayName)")
            }
        } footer: {
            if canCombine { Text("Shows one card with the sum of all accounts.") }
            if isLast { Text("Switch off an account to keep it out of the sidebar.") }
        }
    }

    private func accountRow(_ record: ProviderRecord, among records: [ProviderRecord]) -> some View {
        let name = record.displayAccountLabel ?? "\(record.loginSource) login"
        let problem = record.staleReason ?? record.state.problem
        let title = record.displayPlanLabel.map { "\(name) · \($0)" } ?? name
        let status = problem?.message ?? record.usageStatus
        return LabeledContent {
            if let command = problem?.command { CopyCommandButton(command) }
            // What is not installed never shows in the sidebar anyway.
            if problem?.kind != .notInstalled {
                Toggle("Show", isOn: Binding(
                    get: { store.settings.isShown(record) },
                    set: { store.settings.setShown($0, for: record, among: records) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel("Show \(record.provider.displayName) account \(name)")
            }
        } label: {
            Text(title).lineLimit(1).truncationMode(.middle).help(title)
            Text(status)
                .monospacedDigit()
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .help(status)
        }
    }

    private var keychain: some View {
        let needsPermission = !store.claudeKeychainEnabled || store.accounts.contains { $0.state.problem?.kind == .keychain }
        return LabeledContent {
            if needsPermission {
                Button("Use Keychain", action: store.authorizeClaudeKeychain)
            }
            if store.claudeKeychainEnabled {
                Button("Stop Using", action: store.disableClaudeKeychain)
                    .accessibilityLabel("Stop using Keychain for Claude Code")
            }
        } label: {
            Text("Keychain")
            Text(store.claudeKeychainMessage ?? (needsPermission
                ? "SideBarAI reads Claude Code's login only after you allow it."
                : "Allowed. Used only for logins OMP does not know."))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var alerts: some View {
        @Bindable var settings = store.settings
        Section {
            Toggle("Alert me about quotas", isOn: Binding(
                get: { settings.alertsEnabled },
                set: { enabled in Task { await store.setAlertsEnabled(enabled) } }
            ))
            .disabled(store.isRequestingAlertPermission)
            if let message = store.alertMessage {
                LabeledContent(message) {
                    Button("Open System Settings") {
                        let id = Bundle.main.bundleIdentifier ?? ""
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
        }
        Group {
            Section("When a limit reaches") {
                ForEach([50, 75, 90, 100], id: \.self) { threshold in
                    Toggle("\(threshold)%", isOn: $settings.alertRules[threshold: threshold])
                        .accessibilityLabel("When a limit reaches \(threshold)%")
                }
            }
            Section {
                Toggle("When a quota may run out before it resets", isOn: $settings.alertRules.onForecast)
                Toggle("When a quota is full again, or a saved reset is about to expire", isOn: $settings.alertRules.onReset)
            }
        }
        .disabled(!settings.alertsEnabled)
    }
}

private extension AlertRules {
    subscript(threshold value: Int) -> Bool {
        get { thresholds.contains(value) }
        set {
            if newValue { thresholds.insert(value) } else { thresholds.remove(value) }
        }
    }
}

private extension ProviderRecord {
    var loginSource: String {
        if let snapshot = state.snapshot { return snapshot.sourceLabel }
        if recordID.hasPrefix("\(provider.rawValue):omp-") { return "OMP" }
        if provider == .claude { return "Claude Code" }
        if provider == .antigravity { return "Antigravity CLI" }
        return "OMP"
    }

    var usageStatus: String {
        guard let snapshot = state.snapshot else { return "Checking…" }
        guard let window = snapshot.tightestWindow(), let percent = window.percentUsed else {
            return "No limit reported by \(snapshot.sourceLabel)"
        }
        if let reset = window.resetDate, reset <= Date() { return "\(window.label) reset" }
        let used = percent >= 100 ? 100 : min(99, Int(percent.rounded()))
        return "\(window.label) \(used)% used, read from \(snapshot.sourceLabel)"
    }
}
