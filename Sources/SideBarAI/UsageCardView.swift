import Charts
import Foundation
import SwiftUI

@MainActor
struct UsageCardView: View {
    let record: ProviderRecord
    var history: [UsageHistory.Sample] = []
    @Environment(\.sideBarLiquidGlassEnabled) private var usesLiquidGlass

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            header
            content
        }
        .padding(14)
        .background(usesLiquidGlass ? SideBarTheme.glassSurface : SideBarTheme.panel, in: cardShape)
        .sideBarGlassEffect(in: cardShape)
        .overlay { cardShape.strokeBorder(SideBarTheme.border, lineWidth: 0.5) }
        .accessibilityElement(children: .contain)
    }

    private var header: some View {
        HStack(spacing: 9) {
            ProviderIcon(provider: record.provider, size: 25, tint: record.provider.accentColor)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(record.provider.displayName)
                        .font(.system(size: 14, weight: .semibold))
                        .layoutPriority(1)
                    if record.isActive {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .accessibilityLabel("Active account")
                            .help("Active account")
                    }
                    if let plan = record.planStatusLabel {
                        Text(plan)
                            .foregroundStyle(.secondary)
                            .help(plan)
                    }
                }
                .lineLimit(1)
                Text(accountLabel ?? sourceLabel)
                    .foregroundStyle(Color.primary.opacity(0.72))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(accountLabel ?? sourceLabel)
            }
            .font(.system(size: 11))
            Spacer(minLength: 0)
            if let peak = QuotaSummary.highestPercentage(in: [record]) {
                if history.count > 1 {
                    Chart(history, id: \.date) {
                        LineMark(x: .value("Time", $0.date), y: .value("Peak used", min($0.percent, 100)))
                            .lineStyle(StrokeStyle(lineWidth: 1.5, lineJoin: .round))
                    }
                    .chartXAxis(.hidden)
                    .chartYAxis(.hidden)
                    .chartYScale(domain: 0...100)
                    .foregroundStyle(record.provider.accentColor)
                    .frame(width: 46, height: 22)
                    .help("Peak usage over the last 7 days")
                    .accessibilityLabel("Peak usage trend over the last 7 days")
                }
                VStack(alignment: .trailing, spacing: 0) {
                    Text("\(peak)%")
                        .font(.system(size: 21, weight: .semibold, design: .rounded))
                        .foregroundStyle(SideBarTheme.usageColor(percentUsed: Double(peak), normal: .primary))
                        .monospacedDigit()
                    Text("Peak used")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                .fixedSize()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Peak quota usage \(peak)%")
            }
        }
    }

    private var accountLabel: String? {
        record.displayAccountLabel
    }

    @ViewBuilder
    private var content: some View {
        switch record.state {
        case .loading:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                    .tint(SideBarTheme.secondaryText)
                Text("Reading provider usage…")
                    .font(SideBarTheme.body)
                    .foregroundStyle(SideBarTheme.secondaryText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

        case let .authenticated(stateAccountLabel):
            StatusMessage(
                icon: "checkmark.circle",
                title: "Connected",
                detail: accountLabel ?? stateAccountLabel ?? "Credentials found; waiting for usage data."
            )

        case let .unavailable(message):
            StatusMessage(
                icon: "exclamationmark.triangle",
                title: "Unavailable",
                detail: message
            )

        case let .usage(snapshot):
            VStack(alignment: .leading, spacing: 10) {
                ForEach(snapshot.windows) { window in
                    UsageWindowRow(window: window, accent: record.provider.accentColor)
                }
                ForEach([snapshot.savedResetLabel, snapshot.subscriptionRenewalLabel()].compactMap { $0 }, id: \.self) { label in
                    Label(label, systemImage: "calendar")
                        .font(.system(size: 11))
                        .foregroundStyle(SideBarTheme.secondaryText)
                }
                if snapshot.hasModelUsage {
                    ModelUsageSummaryView(
                        snapshot: snapshot,
                        source: "\(snapshot.sourceLabel) · \(updatedLabel(snapshot.updatedAt))"
                    )
                } else {
                    Text("\(snapshot.sourceLabel) · \(updatedLabel(snapshot.updatedAt))")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var sourceLabel: String {
        switch record.state {
        case let .usage(snapshot):
            snapshot.sourceLabel
        default:
            record.provider.sourceDescription
        }
    }

    private func updatedLabel(_ date: Date) -> String {
        let seconds = Date().timeIntervalSince(date)
        guard seconds.isFinite else {
            return seconds.sign == .minus ? "Updated just now" : "Updated a long time ago"
        }
        if seconds < 60 {
            return "Updated just now"
        }
        guard let minutes = UsageNumberFormatter.truncatedInteger(seconds / 60) else {
            return "Updated a long time ago"
        }
        return minutes == 1 ? "Updated 1 min ago" : "Updated \(minutes) min ago"
    }
}

@MainActor
private struct UsageWindowRow: View {
    let window: UsageWindow
    let accent: Color

    private var progress: Double? {
        window.percentUsed.map { min(max($0, 0), 100) / 100 }
    }

    private var levelColor: Color {
        SideBarTheme.usageColor(percentUsed: window.percentUsed, normal: accent)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(window.label)
                    .font(.system(size: 12, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Text(window.resetCountdownLabel)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.primary.opacity(0.72))
                    .help(window.resetClockLabel ?? window.resetCountdownLabel)
                Text(valueLabel)
                    .font(.system(size: 12, weight: .semibold))
                    .frame(minWidth: 64, alignment: .trailing)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .monospacedDigit()
            if let progress {
                UsageMeterBar(progress: progress, color: levelColor, height: 5)
                    .help("\(Int(((1 - progress) * 100).rounded()))% left")
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var valueLabel: String {
        if let percentage = window.percentUsed,
           let formatted = UsageNumberFormatter.roundedIntegerString(percentage) {
            return "\(formatted)% used"
        }

        switch window.unit {
        case .tokens:
            guard let formatted = UsageNumberFormatter.roundedIntegerString(window.used) else {
                return "Usage unavailable"
            }
            return "\(formatted) tokens"
        case .requests:
            guard let formatted = UsageNumberFormatter.roundedIntegerString(window.used) else {
                return "Usage unavailable"
            }
            return "\(formatted) requests"
        case .currency:
            guard window.used.isFinite else { return "Usage unavailable" }
            return String(format: "$%.2f", window.used)
        case .percent:
            return "Usage reported"
        }
    }
}

@MainActor
private struct ModelUsageSummaryView: View {
    let snapshot: UsageSnapshot
    let source: String
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Divider()
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) { expanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Local OMP · \(OMPModelUsageSource.lookbackLabel)")
                            .fontWeight(.medium)
                        Text(tokenSummary)
                            .foregroundStyle(Color.primary.opacity(0.72))
                    }
                    Spacer(minLength: 0)
                    if !snapshot.modelUsage.isEmpty {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(costSummary)
                                .font(.system(size: 13, weight: .semibold))
                                .monospacedDigit()
                            Text(snapshot.hasUnpricedModelUsage ? "Priced subtotal" : "Estimate")
                                .foregroundStyle(Color.primary.opacity(0.72))
                        }
                        .fixedSize()
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(expanded ? "Hide model details" : "Show model details and pricing")
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            .accessibilityHint("Toggle model details and pricing")
            if expanded { details }
        }
        .font(.system(size: 11))
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Token counts include cached input.")
                .foregroundStyle(.secondary)
            ForEach(snapshot.modelUsage) { usage in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(usage.modelID)
                            .fontWeight(.semibold)
                            .help(usage.modelID)
                            .foregroundStyle(SideBarTheme.primaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text("\(usage.requestCount) \(usage.requestCount == 1 ? "request" : "requests")")
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(UsageNumberFormatter.compactTokenString(usage.totalTokens).map { "\($0) tokens" } ?? "Tokens unavailable")
                            .foregroundStyle(SideBarTheme.secondaryText)
                            .monospacedDigit()
                        if let cost = usage.estimatedCost,
                           let formatted = UsageNumberFormatter.currencyString(cost) {
                            Text("≈ \(formatted)")
                                .foregroundStyle(.primary)
                                .monospacedDigit()
                        } else {
                            Text("Cost unavailable")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if snapshot.hasUnpricedModelUsage {
                Text("Subtotal excludes models without published rates or usable token/speed data.")
                    .foregroundStyle(Color.primary.opacity(0.72))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if snapshot.unattributedModelRequestCount > 0 {
                Text("\(snapshot.unattributedModelRequestCount) provider-wide records excluded; account ownership is unknown.")
                    .foregroundStyle(Color.primary.opacity(0.72))
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let pricing = snapshot.modelPricing {
                Link(pricing.rateLinkTitle, destination: pricing.sourceURL)
                Text(pricing.assumptions + " Partial local OMP history, not your subscription bill.")
                    .foregroundStyle(Color.primary.opacity(0.72))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(source)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .contain)
    }

    private var tokenSummary: String {
        guard let total = snapshot.totalModelTokens,
              let formatted = UsageNumberFormatter.compactTokenString(total) else {
            return "No account-linked model totals available."
        }
        let count = snapshot.modelUsage.count
        return "\(formatted) tokens · \(count) \(count == 1 ? "model" : "models")"
    }

    private var costSummary: String {
        guard let cost = snapshot.pricedModelCost,
              let formatted = UsageNumberFormatter.currencyString(cost) else { return "Unavailable" }
        // Unpriced models only add cost, so a partial subtotal is a floor.
        return "\(snapshot.hasUnpricedModelUsage ? "≥" : "≈") \(formatted)"
    }
}

@MainActor
private struct StatusMessage: View {
    let icon: String
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(SideBarTheme.secondaryText)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(SideBarTheme.body.weight(.semibold))
                    .foregroundStyle(SideBarTheme.primaryText)
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(SideBarTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
