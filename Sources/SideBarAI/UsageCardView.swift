import SwiftUI

struct UsageCardView: View {
    let store: UsageStore
    let record: ProviderRecord
    let offline: Bool
    let showInsights: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            QuotaReading(record: record, history: store.history, isInteractive: true, offline: offline)
            if let report = store.localUsage(for: record) {
                Divider()
                AccountUsage(report: report, provider: record.provider, showInsights: showInsights)
            }
        }
    }
}

struct QuotaReading: View {
    let record: ProviderRecord
    let history: WindowHistory
    let isInteractive: Bool
    let offline: Bool
    @State private var expandedWindow: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            QuotaHeader(record: record, history: history)
            if let snapshot = record.state.snapshot {
                ForEach(snapshot.windows) { window in
                    QuotaWindowRow(window: window, readAt: snapshot.updatedAt, color: record.provider.accentColor,
                                   samples: history.samples(recordID: record.id, window: window),
                                   isInteractive: isInteractive, expandedWindow: $expandedWindow)
                }
                if let saved = snapshot.savedResets {
                    SavedResetLine(saved: saved, includeTime: isInteractive)
                }
                if let reason = record.staleReason {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Image(systemName: "wifi.exclamationmark").accessibilityHidden(true)
                        let reading = "Reading from \(snapshot.updatedAt.formatted(date: .omitted, time: .shortened))."
                        Text(offline ? reading : "\(reading) \(reason.message)")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(SideBarTheme.caption)
                    .foregroundStyle(.secondary)
                }
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Checking usage").font(SideBarTheme.label)
                    Capsule().fill(SideBarTheme.track).frame(height: 6)
                    Text("Checking reset time").font(SideBarTheme.caption)
                }
                .redacted(reason: .placeholder)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Checking usage")
            }
        }
    }
}

private struct QuotaHeader: View {
    let record: ProviderRecord
    let history: WindowHistory

    var body: some View {
        HStack(spacing: 8) {
            ProviderIcon(provider: record.provider, size: 24, tint: record.provider.accentColor)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(record.provider.displayName).font(SideBarTheme.headline).layoutPriority(1)
                    if let plan = record.displayPlanLabel {
                        Text(plan).font(SideBarTheme.caption)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(SideBarTheme.hoverFill, in: Capsule())
                            .help(plan)
                    }
                }
                if let account = record.displayAccountLabel {
                    Text(account).font(SideBarTheme.caption).foregroundStyle(.secondary)
                        .truncationMode(.middle).help(account)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let snapshot = record.state.snapshot {
                TimelineView(.everyMinute) { context in
                    if let window = snapshot.tightestWindow(at: context.date), let label = window.percentLabel(at: context.date) {
                        HStack(spacing: 8) {
                            let samples = history.samples(recordID: record.id, window: window)
                            if !samples.isEmpty, let reset = window.resetDate, let period = window.periodSeconds {
                                WindowSketch(samples: samples, reset: reset, period: period, color: record.provider.accentColor)
                            }
                            VStack(alignment: .trailing, spacing: 0) {
                                Text(label).font(SideBarTheme.figure(22))
                                    .foregroundStyle(SideBarTheme.level(window.percentUsed, normal: .primary))
                                    .fixedSize()
                                Text(window.label).font(SideBarTheme.caption).foregroundStyle(.secondary)
                                    .help(window.label)
                            }
                            .frame(maxWidth: 82, alignment: .trailing)
                            .fixedSize(horizontal: true, vertical: false)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("\(window.label), \(label) used")
                        }
                    }
                }
            }
        }
        .lineLimit(1)
    }
}

private struct QuotaWindowRow: View {
    let window: UsageWindow
    let readAt: Date
    let color: Color
    let samples: [WindowHistory.Sample]
    let isInteractive: Bool
    @Binding var expandedWindow: String?
    @State private var hovering = false

    private var expanded: Bool { expandedWindow == window.id }

    var body: some View {
        TimelineView(.everyMinute) { context in
            let now = context.date
            let pace = window.hasReset(at: now) ? nil : UsagePace(window, readAt: readAt)
            if isInteractive, let pace, let reset = window.resetDate, let period = window.periodSeconds,
               let percent = window.percentUsed {
                VStack(spacing: 12) {
                    HoverButton(action: { expandedWindow = expanded ? nil : window.id }) {
                        reading(now: now, pace: pace)
                            .padding(5)
                    }
                    .padding(-5)
                    .onHover { hovering = $0 }
                    .accessibilityHint(expanded ? "Hide usage chart" : "Show usage chart")
                    if expanded {
                        WindowChart(samples: samples, reset: reset, period: period, readAt: readAt, now: now,
                                    percent: percent, pace: pace, color: color)
                            .modifier(DisclosureFade())
                    }
                }
            } else {
                reading(now: now, pace: pace)
            }
        }
    }

    private func reading(now: Date, pace: UsagePace?) -> some View {
        let percent = window.hasReset(at: now) ? nil : window.percentUsed
        let level = SideBarTheme.level(percent, normal: color)
        let warning = pace?.runsOutAt != nil || percent == 100
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Text(window.label).font(SideBarTheme.label)
                if isInteractive && pace != nil && (hovering || expanded) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(SideBarTheme.caption).foregroundStyle(.secondary).accessibilityHidden(true)
                }
                Spacer(minLength: 4)
                Text(window.valueLabel(at: now)).font(SideBarTheme.body.weight(.semibold))
            }
            QuotaMeter(percent: percent ?? 0, elapsed: pace?.elapsed, color: level)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if let countdown = window.countdown(at: now), let reset = window.resetDate {
                    Text(countdown).help(UsageDuration.moment(reset, now: now, exact: true))
                }
                Spacer(minLength: 0)
                if let forecast = window.forecastLabel(readAt: readAt, now: now) {
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        if warning { Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true) }
                        Text(forecast).multilineTextAlignment(.trailing)
                    }
                    .foregroundStyle(warning ? SideBarTheme.level(percent, normal: SideBarTheme.warning) : Color.secondary)
                    .help(window.forecastDetail(readAt: readAt, now: now) ?? forecast)
                }
            }
            .font(SideBarTheme.caption).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

private struct QuotaMeter: View {
    let percent: Double
    let elapsed: Double?
    let color: Color

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let position = min(width - 1, max(1, (elapsed ?? 0) * width))
            let track = SideBarTheme.track
            Canvas { context, size in
                var bars = context
                if elapsed != nil {
                    let gap = CGRect(x: position - 2.5, y: 0, width: 5, height: 10)
                    bars.clip(to: Path(gap), options: .inverse)
                }
                let bounds = CGRect(x: 0, y: 2, width: size.width, height: 6)
                bars.fill(Capsule().path(in: bounds), with: .color(track))
                let fill = CGRect(x: 0, y: 2, width: size.width * percent / 100, height: 6)
                bars.fill(Capsule().path(in: fill), with: .color(color))
                if elapsed != nil {
                    let tick = CGRect(x: position - 1, y: 0, width: 2, height: 10)
                    context.fill(Capsule().path(in: tick), with: .color(.primary.opacity(0.6)))
                }
            }
            .overlay(alignment: .leading) {
                if let elapsed {
                    let hint = "Even pace: \(Int((elapsed * 100).rounded()))%"
                    Color.clear.frame(width: 14).contentShape(Rectangle())
                        .help(hint).accessibilityElement().accessibilityLabel(hint)
                        .offset(x: position - 7)
                }
            }
        }
        .frame(height: 10)
    }
}

private struct SavedResetLine: View {
    let saved: SavedResets
    let includeTime: Bool

    var body: some View {
        TimelineView(.everyMinute) { context in
            let remaining = saved.expiresAt?.timeIntervalSince(context.date) ?? .infinity
            if remaining > 0 {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Image(systemName: "arrow.counterclockwise").accessibilityHidden(true)
                    Text(saved.readyLabel)
                    Spacer(minLength: 0)
                    if let expiry = saved.expiryLabel(at: context.date, includeTime: includeTime) {
                        Text(expiry).multilineTextAlignment(.trailing)
                            .foregroundStyle(remaining <= 48 * 3600 ? SideBarTheme.warning : Color.secondary)
                    }
                }
                .font(SideBarTheme.caption)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct DisclosureFade: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false

    func body(content: Content) -> some View {
        content.opacity(visible || reduceMotion ? 1 : 0)
            .onAppear { withAnimation(.snappy(duration: 0.2)) { visible = true } }
    }
}

private struct AccountUsage: View {
    let report: LocalUsageReport
    let provider: Provider
    let showInsights: () -> Void
    @State private var expanded = false

    var body: some View {
        let totals = report.totals()
        HoverButton(action: { expanded.toggle() }) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Used on this Mac").font(SideBarTheme.label)
                    Text("\(totals.tokenLabel) in 30 days").font(SideBarTheme.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 5) {
                    CostLabel(label: totals.costLabel ?? "No price").font(SideBarTheme.figure(15))
                    if totals.costLabel != nil {
                        Text("at API prices").font(SideBarTheme.caption).foregroundStyle(.secondary)
                    }
                }
                Image(systemName: expanded ? "chevron.down" : "chevron.right").accessibilityHidden(true)
            }
            .padding(5)
        }
        .padding(-5)
        .accessibilityHint(expanded ? "Hide model usage" : "Show model usage")
        if expanded {
            details.modifier(DisclosureFade())
        }
    }

    private var details: some View {
        let models = report.totals(by: \.model).sorted {
            $0.value.cost == $1.value.cost ? $0.key < $1.key : $0.value.cost > $1.value.cost
        }
        return VStack(alignment: .leading, spacing: 10) {
            DailyBars(report: report, provider: provider)
            ForEach(models.prefix(6), id: \.key) { name, totals in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(name).font(SideBarTheme.label).lineLimit(1).truncationMode(.middle).help(name)
                        Spacer(minLength: 4)
                        CostLabel(label: totals.costLabel ?? "No price").fixedSize()
                    }
                    Text("\(totals.requests.formatted()) \(totals.requests == 1 ? "request" : "requests") · \(totals.tokenLabel)")
                        .font(SideBarTheme.caption).foregroundStyle(.secondary)
                }
            }
            if models.count > 6 {
                Button("Show All in Insights", action: showInsights).buttonStyle(.link)
            }
            Text("What this would cost at published API prices, not your bill.")
                .font(SideBarTheme.caption).foregroundStyle(.secondary)
            if let catalog = ModelPricingCatalog(provider: provider) {
                Link(catalog.rateLinkTitle, destination: catalog.sourceURL).font(SideBarTheme.caption)
            }
        }
    }
}
