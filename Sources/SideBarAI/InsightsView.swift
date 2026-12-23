import AppKit
import Charts
import SwiftUI

struct InsightsView: View {
    let store: UsageStore

    @AppStorage private var range: InsightsRange
    @AppStorage private var measure: InsightsMeasure
    @AppStorage private var grouping: InsightsGrouping
    @State private var breakdown: InsightsBreakdown?

    init(store: UsageStore) {
        self.store = store
        let defaults = store.settings.defaults
        _range = AppStorage(wrappedValue: .month, "SideBarAI.insightsRange", store: defaults)
        _measure = AppStorage(wrappedValue: .cost, "SideBarAI.insightsMeasure", store: defaults)
        _grouping = AppStorage(wrappedValue: .model, "SideBarAI.insightsGrouping", store: defaults)
    }

    var body: some View {
        content
            .font(SideBarTheme.body)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var content: some View {
        if !store.settings.countsLocalUsage {
            ContentUnavailableView {
                Label("Local usage is switched off", systemImage: "chart.bar.xaxis")
            } description: {
                Text("Switch it on to count the requests made on this Mac.")
            } actions: {
                Button("Count Local Usage") { store.setCountsLocalUsage(true) }
            }
        } else if let report = store.localUsage {
            if report.rows.isEmpty {
                ContentUnavailableView(
                    "No usage yet",
                    systemImage: "chart.bar.xaxis",
                    description: Text("Requests made with OMP, Claude Code or Codex on this Mac show up here.")
                )
            } else {
                filled(report)
            }
        } else {
            VStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Reading logs…").font(SideBarTheme.headline)
                Text("The first time can take a few seconds.").foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func filled(_ report: LocalUsageReport) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            controls
            if let breakdown {
                InsightsReport(breakdown: breakdown, range: range, grouping: grouping)
            } else {
                Spacer()
            }
        }
        .padding(16)
        .onChange(of: InsightsBreakdown.Inputs(
            report: report,
            range: range,
            measure: measure,
            grouping: grouping,
            accounts: grouping == .account ? InsightsAccount.byOwner(store.accounts) : [:]
        ), initial: true) { _, inputs in
            breakdown = InsightsBreakdown(inputs)
        }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Picker("Range", selection: $range) {
                ForEach(InsightsRange.allCases) { Text($0.displayName).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()

            Picker("Measure", selection: $measure) {
                ForEach(InsightsMeasure.allCases) { Text($0.displayName).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()

            Spacer(minLength: 0)

            Picker("Group by", selection: $grouping) {
                ForEach(InsightsGrouping.allCases) { Text($0.displayName).tag($0) }
            }
            .pickerStyle(.menu)
            .fixedSize()
        }
    }
}

/// Holds hover and selection, so neither touches the store or the aggregation.
private struct InsightsReport: View {
    let breakdown: InsightsBreakdown
    let range: InsightsRange
    let grouping: InsightsGrouping

    @State private var hoveredDate: Date?
    @State private var selection: String?

    /// nil also when the selected group has no usage in this range.
    private var selectedID: String? {
        breakdown.groups.contains { $0.id == selection } ? selection : nil
    }

    var body: some View {
        summary
        InsightsChart(breakdown: breakdown, selectedID: selectedID, hoveredDate: $hoveredDate)
            .frame(height: 190)
        InsightsTable(breakdown: breakdown, range: range, grouping: grouping, selectedID: selectedID, selection: $selection)
        InsightsFooter(unpricedNote: breakdown.unpricedNote)
    }

    private var summary: some View {
        let summary = breakdown.summary(day: hoveredDate.flatMap { breakdown.days.firstIndex(of: $0) })
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(summary.figure).font(SideBarTheme.figure(28))
                Text(summary.caption).font(SideBarTheme.label).foregroundStyle(.secondary)
            }
            Text(summary.detail).monospacedDigit().foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}

private struct InsightsChart: View {
    let breakdown: InsightsBreakdown
    let selectedID: String?
    @Binding var hoveredDate: Date?

    var body: some View {
        let days = breakdown.days
        let start = days.first ?? Date()
        let end = Calendar.current.date(byAdding: .day, value: 1, to: days.last ?? start) ?? start
        let peak = breakdown.dayTotals.map { breakdown.measure.value(of: $0) }.max() ?? 0

        Chart {
            if let hoveredDate, days.contains(hoveredDate) {
                RuleMark(x: .value("Day", hoveredDate, unit: .day))
                    .foregroundStyle(Color.primary.opacity(0.35))
                    .lineStyle(StrokeStyle(lineWidth: 1))
            }
            ForEach(breakdown.series(selecting: selectedID)) { series in
                bars(series, color: series.color.color.opacity(selectedID == nil || selectedID == series.id ? 1 : 0.2))
            }
        }
        .chartXScale(domain: start...end)
        .chartYScale(domain: 0...max(peak * 1.05, breakdown.measure.smallestAxis))
        .chartXAxis {
            AxisMarks(values: labelledDays.map { $0.addingTimeInterval(12 * 60 * 60) }) { value in
                let day = value.as(Date.self)
                // With 30 narrow days a centred label on the newest one would not fit, and Charts would drop it.
                let isTight = days.count > 14 && value.index == value.count - 1
                AxisValueLabel(anchor: isTight ? .topTrailing : .top) {
                    if let day {
                        Text(day, format: .dateTime.day().month(.abbreviated)).font(.system(size: 10))
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { value in
                AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
                AxisValueLabel {
                    if let amount = value.as(Double.self) {
                        Text(breakdown.measure.axisLabel(amount)).font(.system(size: 10)).monospacedDigit()
                    }
                }
            }
        }
        .chartLegend(.hidden)
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Rectangle()
                    .fill(.clear)
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        let day = hoveredDay(phase, proxy: proxy, geometry: geometry)
                        if day != hoveredDate { hoveredDate = day }
                    }
            }
        }
        .accessibilityLabel("\(breakdown.measure.displayName) by day")
        .accessibilityChildren {
            HStack(spacing: 0) {
                ForEach(days.indices, id: \.self) { index in
                    Rectangle()
                        .accessibilityLabel(InsightsBreakdown.dayLabel(days[index]))
                        .accessibilityValue(breakdown.measure.phrase(breakdown.dayTotals[index]))
                }
            }
        }
    }

    private func bars(_ series: InsightsBreakdown.Series, color: Color) -> some ChartContent {
        ForEach(breakdown.days.indices, id: \.self) { index in
            let day = breakdown.days[index]
            BarMark(
                x: .value("Day", day, unit: .day),
                y: .value(breakdown.measure.displayName, series.values[index])
            )
            .foregroundStyle(color.opacity(hoveredDate == nil || hoveredDate == day ? 1 : 0.6))
        }
    }

    /// Counted back from today, so the newest day always has a label.
    private var labelledDays: [Date] {
        let days = breakdown.days
        let step = days.count > 14 ? 5 : days.count > 7 ? 2 : 1
        return stride(from: days.count - 1, through: 0, by: -step).map { days[$0] }.reversed()
    }

    private func hoveredDay(_ phase: HoverPhase, proxy: ChartProxy, geometry: GeometryProxy) -> Date? {
        guard case let .active(location) = phase, let anchor = proxy.plotFrame else { return nil }
        let plot = geometry[anchor]
        guard plot.contains(location),
              let date = proxy.value(atX: location.x - plot.minX, as: Date.self) else { return nil }
        return breakdown.days.last { $0 <= date }
    }
}

private enum InsightsColumn {
    static let share: CGFloat = 80
    static let barHeight: CGFloat = 4
    static let cost: CGFloat = 92
    static let tokens: CGFloat = 68
    static let requests: CGFloat = 72
    static let spacing: CGFloat = 12
    static let inset: CGFloat = 8
}

private struct InsightsTable: View {
    let breakdown: InsightsBreakdown
    let range: InsightsRange
    let grouping: InsightsGrouping
    let selectedID: String?
    @Binding var selection: String?

    @FocusState private var isFocused: Bool

    var body: some View {
        Group {
            if breakdown.groups.isEmpty {
                Text("No usage in the last \(range.displayName).")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                rows
            }
        }
    }

    private var headings: some View {
        HStack(spacing: InsightsColumn.spacing) {
            Text(grouping.displayName).frame(maxWidth: .infinity, alignment: .leading)
            Text("Share").frame(width: InsightsColumn.share, alignment: .leading)
            Text("Cost").frame(width: InsightsColumn.cost, alignment: .trailing)
            Text("Tokens").frame(width: InsightsColumn.tokens, alignment: .trailing)
            Text("Requests").frame(width: InsightsColumn.requests, alignment: .trailing)
        }
        .font(SideBarTheme.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, InsightsColumn.inset)
        .padding(.bottom, 4)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .bottom) { Divider() }
        // Every row already speaks its values with their units.
        .accessibilityHidden(true)
    }

    private var rows: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // The headings scroll with the rows, because a scroll bar that is always visible narrows both.
                LazyVStack(spacing: 0, pinnedViews: .sectionHeaders) {
                    Section {
                        ForEach(breakdown.groups) { group in
                            InsightsRow(group: group, measure: breakdown.measure, isSelected: group.id == selectedID) {
                                isFocused = true
                                selection = group.id == selectedID ? nil : group.id
                            }
                        }
                    } header: {
                        headings
                    }
                }
            }
            .focusable()
            .focused($isFocused)
            .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                let target = row(movingBy: press.key == .downArrow ? 1 : -1)
                selection = target
                if let target { proxy.scrollTo(target) }
                return .handled
            }
            .onKeyPress(.escape) {
                guard selectedID != nil else { return .ignored }
                selection = nil
                return .handled
            }
        }
    }

    private func row(movingBy step: Int) -> String? {
        let groups = breakdown.groups
        guard let current = groups.firstIndex(where: { $0.id == selectedID }) else {
            return step > 0 ? groups.first?.id : groups.last?.id
        }
        return groups[min(max(current + step, 0), groups.count - 1)].id
    }
}

private struct InsightsRow: View {
    let group: InsightsBreakdown.Group
    let measure: InsightsMeasure
    let isSelected: Bool
    let onSelect: () -> Void

    @State private var isHovered = false

    var body: some View {
        let color = group.color.color
        HStack(spacing: InsightsColumn.spacing) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 3, style: .continuous).fill(color).frame(width: 10, height: 10)
                Text(group.name).lineLimit(1).truncationMode(.middle).help(group.name)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Capsule()
                .fill(SideBarTheme.track)
                .overlay(alignment: .leading) {
                    Capsule().fill(color)
                        .frame(width: group.share > 0 ? max(InsightsColumn.share * group.share, InsightsColumn.barHeight) : 0)
                }
                .frame(width: InsightsColumn.share, height: InsightsColumn.barHeight)
                .help(shareLabel)

            Text(InsightsMeasure.cost.figure(group.totals))
                .frame(width: InsightsColumn.cost, alignment: .trailing)
            Text(InsightsMeasure.tokens.figure(group.totals))
                .frame(width: InsightsColumn.tokens, alignment: .trailing)
            Text(InsightsMeasure.requests.figure(group.totals))
                .frame(width: InsightsColumn.requests, alignment: .trailing)
        }
        .monospacedDigit()
        .lineLimit(1)
        .padding(.horizontal, InsightsColumn.inset)
        .frame(height: 26)
        .background(background, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture(perform: onSelect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(group.name)
        .accessibilityValue(
            (InsightsMeasure.allCases.map { $0.phrase(group.totals) } + [shareLabel]).joined(separator: ", ")
        )
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, onSelect)
    }

    private var background: Color {
        if isSelected { return Color.accentColor.opacity(0.2) }
        return isHovered ? SideBarTheme.hoverFill : .clear
    }

    private var shareLabel: String {
        let percent = group.share * 100
        let amount = percent > 0 && percent < 1 ? "under 1%" : "\(Int(percent.rounded()))%"
        return "\(amount) of \(measure.displayName.lowercased())"
    }
}

private struct InsightsFooter: View {
    let unpricedNote: String?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                note.lineLimit(1)
                Spacer(minLength: 0)
                links
            }
            VStack(alignment: .leading, spacing: 4) {
                note.fixedSize(horizontal: false, vertical: true)
                links
            }
        }
        .font(SideBarTheme.caption)
    }

    private var note: some View {
        Text(
            ["Cost is what this usage would cost at published API prices, not what you pay.", unpricedNote]
                .compactMap { $0 }
                .joined(separator: " ")
        )
        .foregroundStyle(.secondary)
    }

    private var links: some View {
        HStack(spacing: 12) {
            ForEach([Provider.claude, .chatgpt]) { provider in
                if let catalog = ModelPricingCatalog(provider: provider) {
                    Link(catalog.rateLinkTitle, destination: catalog.sourceURL).help(catalog.assumptions)
                }
            }
        }
        .lineLimit(1)
    }
}

@MainActor
private extension InsightsColor {
    /// Hue shift in degrees, then how far to blend toward white (above 0) or black (below 0).
    static let shades: [(hue: CGFloat, blend: CGFloat)] = [
        (0, 0), (18, 0.2), (-14, -0.25), (0, 0.5), (18, -0.3), (-14, 0.35), (0, -0.35), (28, 0.4)
    ]
    static let categories: [UInt32] = [
        0x5B8DEF, 0xE0915A, 0x4FA98A, 0xB07CD8, 0xD8B04A, 0xD9708E,
        0x4BA7C2, 0x97A545, 0x8A80E8, 0xC08468, 0x5CB56B, 0xC76BB8
    ]

    // shortcut: a provider's ninth model and the 25th project repeat a colour, extend the lists if both ever share a chart
    var color: Color {
        switch self {
        case let .provider(provider, shade):
            let change = Self.shades[shade % Self.shades.count]
            return Self.adjusted(provider.accentColor, hue: change.hue, blend: change.blend)
        case let .category(rank):
            let rgb = Self.categories[rank % Self.categories.count]
            let base = Color(
                red: Double(rgb >> 16) / 255,
                green: Double(rgb >> 8 & 255) / 255,
                blue: Double(rgb & 255) / 255
            )
            let isSecondRound = (rank / Self.categories.count) % 2 == 1
            return Self.adjusted(base, hue: 0, blend: isSecondRound ? -0.3 : 0)
        case .other:
            return .gray
        }
    }

    static func adjusted(_ color: Color, hue: CGFloat, blend: CGFloat) -> Color {
        guard hue != 0 || blend != 0, let base = NSColor(color).usingColorSpace(.sRGB) else { return color }
        let turned = (base.hueComponent + hue / 360 + 1).truncatingRemainder(dividingBy: 1)
        let shifted = NSColor(
            colorSpace: .sRGB,
            hue: turned,
            saturation: base.saturationComponent,
            brightness: base.brightnessComponent,
            alpha: 1
        )
        return Color(nsColor: shifted.blended(withFraction: abs(blend), of: blend > 0 ? .white : .black) ?? shifted)
    }
}
