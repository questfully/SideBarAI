import SwiftUI

struct DashboardView: View {
    let store: UsageStore
    let model: SidebarModel
    @State private var headerHeight: CGFloat = 0
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        let readings = store.readings
        let problems = store.problems
        let offline = !readings.isEmpty && readings.allSatisfy { $0.staleReason != nil }
        let lastReading = offline ? readings.compactMap { $0.state.snapshot?.updatedAt }.max() : nil
        VStack(spacing: 0) {
            DashboardHeader(store: store, model: model, offlineSince: lastReading)
                .padding(12)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
                    headerHeight = height
                    reportHeight()
                }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 10) {
                        if readings.isEmpty && problems.isEmpty {
                            WelcomeCard(store: store).modifier(DashboardCard())
                        }
                        ForEach(readings) { record in
                            UsageCardView(store: store, record: record, offline: offline, showInsights: model.showInsights)
                                .modifier(DashboardCard(highlighted: model.focusedRecordID == record.id))
                                .id(record.id)
                        }
                        if !problems.isEmpty {
                            AttentionCard(store: store, records: problems).modifier(DashboardCard())
                        }
                        if store.settings.countsLocalUsage {
                            MacUsageCard(report: store.localUsage, showInsights: model.showInsights)
                                .modifier(DashboardCard())
                        }
                    }
                    .padding([.horizontal, .bottom], 12)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
                        contentHeight = height
                        reportHeight()
                    }
                }
                // A scroll bar that is always visible would narrow the cards and change the height just measured.
                .scrollIndicators(.never)
                .scrollBounceBehavior(.basedOnSize)
                .task(id: model.focusedRecordID) {
                    guard let id = model.focusedRecordID else { return }
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    proxy.scrollTo(id, anchor: .top)
                    try? await Task.sleep(for: .seconds(1))
                    if !Task.isCancelled { model.focusedRecordID = nil }
                }
            }
        }
    }

    /// Not through `onChange`, which drops the second of two changes in one frame.
    private func reportHeight() {
        if headerHeight > 0 && contentHeight > 0 { model.dashboardHeight = ceil(headerHeight + contentHeight) }
    }
}

private struct DashboardHeader: View {
    let store: UsageStore
    let model: SidebarModel
    let offlineSince: Date?

    private var closeSymbol: String {
        switch model.edge {
        case .left: "chevron.left.2"
        case .right: "chevron.right.2"
        case .top: "chevron.up.2"
        case .bottom: "chevron.down.2"
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            SidebarGrip(vertical: true)
            AppGlyph(size: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text("SideBarAI").font(SideBarTheme.title)
                TimelineView(.everyMinute) { context in
                    Text(CheckStatus.label(lastChecked: offlineSince ?? store.lastChecked, refreshing: store.isRefreshing,
                                           offline: offlineSince != nil, now: context.date))
                        .font(SideBarTheme.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 4) {
                IconButton("chart.bar.xaxis", help: "Usage insights", action: model.showInsights)
                if store.isRefreshing {
                    ProgressView().controlSize(.small).frame(width: 26, height: 26).accessibilityLabel("Checking usage")
                } else {
                    IconButton("arrow.clockwise", help: "Refresh", action: store.refresh)
                }
                IconButton("gearshape", help: "Settings", action: model.showSettings)
                IconButton(closeSymbol, help: "Close dashboard", action: model.close)
            }
        }
    }
}

private struct WelcomeCard: View {
    let store: UsageStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("No accounts yet").font(SideBarTheme.headline)
            Text("Sign in with Claude Code, or add accounts in OMP. They appear here on the next check.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                CopyCommandButton("claude", title: "Copy “claude”")
                CopyCommandButton("omp", title: "Copy “omp”")
                Button("Check Again", action: store.refresh).disabled(store.isRefreshing)
            }
            .controlSize(.small)
        }
    }
}

private struct AttentionCard: View {
    let store: UsageStore
    let records: [ProviderRecord]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Needs attention").font(SideBarTheme.headline)
            ForEach(records) { record in
                if let problem = record.state.problem {
                    if record.id != records.first?.id { Divider() }
                    HStack(alignment: .top, spacing: 8) {
                        ProviderIcon(provider: record.provider, size: 18, tint: record.provider.accentColor)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 5) {
                            Text([record.provider.displayName, record.displayAccountLabel].compactMap { $0 }.joined(separator: " · "))
                                .font(SideBarTheme.label)
                            Text(problem.message).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack {
                                if let command = problem.command { CopyCommandButton(command) }
                                if problem.kind == .keychain {
                                    Button("Use Keychain", action: store.authorizeClaudeKeychain)
                                } else if problem.kind == .temporary {
                                    Button("Try Again", action: store.refresh).disabled(store.isRefreshing)
                                }
                            }
                            .controlSize(.small)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        IconButton("eye.slash", help: "Hide this account") {
                            store.settings.setShown(false, for: record, among: store.accounts)
                        }
                    }
                }
            }
        }
    }
}

private struct MacUsageCard: View {
    let report: LocalUsageReport?
    let showInsights: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("On this Mac").font(SideBarTheme.headline)
                Text("at API prices").font(SideBarTheme.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Insights", action: showInsights).buttonStyle(.link)
            }
            VStack(spacing: 12) {
                HStack(alignment: .top, spacing: 4) {
                    column("Today", days: 1)
                    column("7 days", days: 7)
                    column("30 days", days: 30)
                }
                if let report {
                    DailyBars(report: report, provider: nil)
                } else {
                    Color.clear.frame(height: 44)
                }
            }
            .opacity(report == nil ? 0 : 1)
            .accessibilityHidden(report == nil)
            .overlay {
                if report == nil { Text("Reading logs…").foregroundStyle(.secondary) }
            }
        }
    }

    private func column(_ label: String, days: Int) -> some View {
        let totals = report?.totals(lastDays: days) ?? LocalUsageTotals()
        return VStack(alignment: .leading, spacing: 5) {
            Text(label).font(SideBarTheme.label)
            CostLabel(label: totals.costLabel ?? (totals.requests == 0 ? "$0" : "No price"))
                .font(SideBarTheme.figure(17)).lineLimit(1).minimumScaleFactor(0.7)
            Text(totals.tokenLabel).font(SideBarTheme.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct DailyBars: View {
    let report: LocalUsageReport
    let provider: Provider?

    var body: some View {
        let totals = report.totals()
        let priced = totals.requests > totals.unpricedRequests
        let bars = values(priced: priced)
        let peak = bars.map { $0.reduce(0) { $0 + $1.amount } }.max() ?? 0
        VStack(spacing: 5) {
            Canvas { context, size in
                guard peak > 0 else { return }
                let step = size.width / CGFloat(bars.count)
                for (index, bar) in bars.enumerated() {
                    var y = size.height
                    for segment in bar {
                        let height = size.height * segment.amount / peak
                        y -= height
                        let rect = CGRect(x: CGFloat(index) * step, y: y, width: step - 2, height: height)
                        context.fill(Path(rect), with: .color(segment.color))
                    }
                }
            }
            .frame(height: provider == nil ? 44 : 36)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Daily \(priced ? "cost" : "tokens") over 30 days, \(totals.costLabel ?? totals.tokenLabel) total")
            if provider != nil, let first = report.days.first, let last = report.days.last {
                HStack {
                    Text(first.formatted(.dateTime.month(.abbreviated).day()))
                    Spacer()
                    Text(last.formatted(.dateTime.month(.abbreviated).day()))
                }
                .font(SideBarTheme.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func values(priced: Bool) -> [[(amount: Double, color: Color)]] {
        var daily: [Date: [Provider: Double]] = [:]
        for row in report.rows {
            daily[row.day, default: [:]][provider ?? row.provider, default: 0] += priced ? row.totals.cost : row.totals.tokens
        }
        return report.days.map { day in
            (daily[day] ?? [:]).sorted { $0.key.rawValue < $1.key.rawValue }.map { ($0.value, $0.key.accentColor) }
        }
    }
}
