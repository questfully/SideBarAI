import Charts
import SwiftUI

struct WindowChart: View {
    let samples: [WindowHistory.Sample]
    let reset: Date
    let period: TimeInterval
    let now: Date
    let percent: Double
    let pace: UsagePace
    let color: Color

    private var start: Date { reset.addingTimeInterval(-period) }
    private var current: Date { max(start, now) }

    var body: some View {
        let points = [WindowHistory.Sample(date: start, percent: 0)]
            + samples.filter { $0.date > start && $0.date < current }
            + [WindowHistory.Sample(date: current, percent: percent)]
        Chart {
            ForEach(points.indices, id: \.self) { index in
                let sample = points[index]
                AreaMark(x: .value("Time", sample.date), y: .value("Used", sample.percent))
                    .foregroundStyle(color.opacity(0.12))
                LineMark(x: .value("Time", sample.date), y: .value("Used", sample.percent), series: .value("Line", "Usage"))
                    .lineStyle(StrokeStyle(lineWidth: 1.75, lineJoin: .round))
                    .foregroundStyle(color)
            }
            dashed(from: start, value: 0, to: reset, endValue: 100, name: "Even pace", tint: .secondary)
            if let projected = pace.projected, percent < 100 {
                dashed(from: current, value: percent, to: pace.runsOutAt ?? reset,
                       endValue: min(100, projected), name: "Forecast", tint: color)
            }
            if let end = pace.runsOutAt {
                PointMark(x: .value("Time", end), y: .value("Used", 100))
                    .symbolSize(24)
                    .foregroundStyle(SideBarTheme.warning)
                    .annotation(position: .top, spacing: 2, overflowResolution: .init(x: .fit(to: .plot), y: .disabled)) {
                        Text("Runs out \(UsageDuration.moment(end, now: now, exact: false))")
                            .font(SideBarTheme.caption)
                            .fixedSize()
                    }
            }
        }
        .chartXScale(domain: start...reset)
        // Room above 100% for the run-out label, so it never covers a line.
        .chartYScale(domain: 0...(pace.runsOutAt == nil ? 100 : 122))
        .chartYAxis {
            AxisMarks(position: .leading, values: [50.0, 100.0]) { value in
                AxisGridLine().foregroundStyle(Color.primary.opacity(0.12))
                AxisValueLabel {
                    if let number = value.as(Double.self) { Text("\(Int(number))%").font(.system(size: 10)) }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: (0...2).map { start.addingTimeInterval(period * Double($0) / 2) }) { value in
                AxisValueLabel(anchor: value.index == 0 ? .topLeading : (value.index == 2 ? .topTrailing : .top)) {
                    if let date = value.as(Date.self) {
                        Text(date.formatted(axisFormat)).font(.system(size: 10))
                    }
                }
            }
        }
        .frame(height: 96)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Usage since \(UsageDuration.moment(start, now: now, exact: true))")
        .accessibilityValue("\(Int(min(percent.rounded(), percent < 100 ? 99 : 100)))% used, \(Int((pace.elapsed * 100).rounded()))% of the window passed")
    }

    private var axisFormat: Date.FormatStyle {
        if period >= 7 * 86_400 { return .dateTime.month(.abbreviated).day() }
        if period >= 3 * 86_400 { return .dateTime.weekday(.abbreviated) }
        return .dateTime.hour().minute()
    }

    @ChartContentBuilder
    private func dashed(from: Date, value: Double, to: Date, endValue: Double, name: String, tint: Color) -> some ChartContent {
        ForEach([false, true], id: \.self) { end in
            LineMark(x: .value("Time", end ? to : from), y: .value("Used", end ? endValue : value),
                     series: .value("Line", name))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                .foregroundStyle(tint)
        }
    }
}

struct WindowSketch: View {
    let samples: [WindowHistory.Sample]
    let reset: Date
    let period: TimeInterval
    let color: Color

    var body: some View {
        let start = reset.addingTimeInterval(-period)
        Canvas { context, size in
            let origin = CGPoint(x: 0, y: size.height)
            var diagonal = Path()
            diagonal.move(to: origin)
            diagonal.addLine(to: CGPoint(x: size.width, y: 0))
            context.stroke(diagonal, with: .color(.secondary.opacity(0.5)), lineWidth: 0.75)
            var path = Path()
            path.move(to: origin)
            for sample in samples where sample.date > start && sample.date <= reset {
                path.addLine(to: CGPoint(x: size.width * sample.date.timeIntervalSince(start) / period,
                                         y: size.height * (1 - sample.percent / 100)))
            }
            context.stroke(path, with: .color(color), lineWidth: 1.5)
            path.addLine(to: CGPoint(x: path.currentPoint?.x ?? 0, y: size.height))
            path.closeSubpath()
            context.fill(path, with: .color(color.opacity(0.14)))
        }
        .frame(width: 52, height: 24)
        .accessibilityHidden(true)
    }
}
