import SwiftUI

struct SidebarRootView: View {
    let store: UsageStore
    let model: SidebarModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            let opened = model.isPresented || reduceMotion
            Group {
                switch model.mode {
                case .dashboard:
                    DashboardView(store: store, model: model)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .modifier(PanelSurface(shape: corners))
                        .scaleEffect(opened ? 1 : 0.96, anchor: model.edge.anchor)
                case .rail:
                    RailView(store: store, model: model)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .modifier(PanelSurface(shape: corners))
                        .offset(opened ? .zero : model.edge.hiddenOffset(in: geometry.size))
                case .tucked:
                    let now = Date()
                    let worst = store.readings.compactMap { $0.state.snapshot?.tightestWindow(at: now) }
                        .filter { !$0.hasReset(at: now) }.compactMap(\.percentUsed).max()
                    Button { model.open(nil) } label: {
                        Capsule().fill(SideBarTheme.level(worst, normal: .primary.opacity(0.35)))
                            .padding(model.edge.isHorizontal ? .horizontal : .vertical, 12)
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Open dashboard")
                    .help("Open dashboard")
                }
            }
            .opacity(model.isPresented ? 1 : 0)
        }
        .environment(\.sideBarLiquidGlassEnabled, store.settings.liquidGlass)
        .font(SideBarTheme.body)
        .monospacedDigit()
    }

    private var corners: UnevenRoundedRectangle {
        let edge = model.isDetached ? nil : model.edge
        return UnevenRoundedRectangle(
            topLeadingRadius: edge == .left || edge == .top ? 0 : 18,
            bottomLeadingRadius: edge == .left || edge == .bottom ? 0 : 18,
            bottomTrailingRadius: edge == .right || edge == .bottom ? 0 : 18,
            topTrailingRadius: edge == .right || edge == .top ? 0 : 18,
            style: .continuous
        )
    }
}

private extension SidebarEdge {
    var anchor: UnitPoint {
        switch self {
        case .left: .leading
        case .right: .trailing
        case .top: .top
        case .bottom: .bottom
        }
    }

    func hiddenOffset(in size: CGSize) -> CGSize {
        CGSize(width: (anchor.x * 2 - 1) * size.width, height: (anchor.y * 2 - 1) * size.height)
    }

    var openSymbol: String {
        switch self {
        case .left: "chevron.right"
        case .right: "chevron.left"
        case .top: "chevron.down"
        case .bottom: "chevron.up"
        }
    }
}

private struct RailView: View {
    let store: UsageStore
    let model: SidebarModel

    var body: some View {
        let records = store.readings
        let horizontal = model.edge.isHorizontal
        let metrics = RailMetrics(isSlim: store.settings.slimRail, isHorizontal: horizontal, tiles: max(records.count, 1))
        let layout = horizontal ? AnyLayout(HStackLayout(spacing: metrics.spacing)) : AnyLayout(VStackLayout(spacing: metrics.spacing))
        layout {
            SidebarGrip(vertical: horizontal)
            ScrollView(horizontal ? .horizontal : .vertical) {
                layout {
                    if records.isEmpty {
                        HoverButton(action: { model.open(nil) }) {
                            Image(systemName: "plus").font(SideBarTheme.title)
                                .frame(width: metrics.cell.width, height: metrics.cell.height)
                        }
                        .help("Set up accounts")
                        .accessibilityLabel("Set up accounts")
                    }
                    ForEach(records) { record in
                        RailTile(record: record, metrics: metrics, model: model)
                    }
                }
                .frame(maxWidth: horizontal ? nil : .infinity, maxHeight: horizontal ? .infinity : nil)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            IconButton(model.edge.openSymbol, help: "Open dashboard") { model.open(nil) }
                .frame(width: horizontal ? metrics.button : nil, height: horizontal ? nil : metrics.button)
        }
        .padding(horizontal ? .horizontal : .vertical, metrics.inset)
        .contentShape(Rectangle())
        .contextMenu {
            Button("Refresh Now", action: store.refresh)
            Button("Usage Insights…", action: model.showInsights)
            Button("Settings…", action: model.showSettings)
            Divider()
            Button("Hide Sidebar", action: model.hide)
            // The menu bar icon can be hidden by macOS or another app, and with it the only other way to quit.
            Button("Quit SideBarAI") { NSApplication.shared.terminate(nil) }
        }
    }
}

private struct RailTile: View {
    let record: ProviderRecord
    let metrics: RailMetrics
    let model: SidebarModel

    var body: some View {
        let snapshot = record.state.snapshot
        TimelineView(.everyMinute) { context in
            let now = context.date
            let window = snapshot?.tightestWindow(at: now)
            let percent = window?.hasReset(at: now) == true ? nil : window?.percentUsed
            let label = window?.percentLabel(at: now)
            let danger = (percent ?? 0) >= 90
            let early = percent != nil && snapshot.flatMap { reading in
                window.flatMap { UsagePace($0, readAt: reading.updatedAt)?.runsOutAt }
            } != nil
            let forecast = snapshot.flatMap { window?.forecastLabel(readAt: $0.updatedAt, now: now) }
            HoverButton(action: { model.open(record.id) }) {
                VStack(spacing: metrics.labelGap) {
                    ZStack(alignment: .bottom) {
                        SideBarTheme.hoverFill
                        SideBarTheme.level(percent, normal: record.provider.accentColor)
                            .opacity(0.65)
                            .frame(height: metrics.tile * (percent ?? 0) / 100)
                    }
                    .frame(width: metrics.tile, height: metrics.tile)
                    .clipShape(RoundedRectangle(cornerRadius: metrics.tile * 0.28, style: .continuous))
                    .overlay { ProviderIcon(provider: record.provider, size: metrics.tile * 0.55) }
                    .overlay(alignment: .topTrailing) {
                        if danger || early {
                            Circle().fill(danger ? SideBarTheme.danger : SideBarTheme.warning)
                                .frame(width: 7, height: 7)
                                .overlay { Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 1) }
                        }
                    }
                    Text(label ?? "–")
                        .font(SideBarTheme.figure(metrics.isSlim ? 10 : 11))
                        .frame(height: metrics.labelHeight)
                }
                .frame(width: metrics.cell.width, height: metrics.cell.height)
                .opacity(record.state.isLoading || record.staleReason != nil ? 0.55 : 1)
            }
            .onHover { model.peek(record.id, $0) }
            .help("Open \(record.provider.displayName) in the dashboard")
            .accessibilityLabel([record.provider.displayName, record.displayAccountLabel, window?.label,
                                 window?.valueLabel(at: now), forecast, record.staleReason?.message]
                .compactMap { $0 }.joined(separator: ", "))
        }
    }
}
