import AppKit
import SwiftUI

struct AppGlyph: View {
    let size: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
        let colors = [Color(red: 0.23, green: 0.25, blue: 0.43), Color(red: 0.08, green: 0.09, blue: 0.18)]
        shape.fill(LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom))
            .frame(width: size, height: size)
            .overlay {
                VStack(alignment: .leading, spacing: size * 0.09) {
                    Capsule().fill(Provider.claude.accentColor).frame(width: size * 0.45)
                    Capsule().fill(Provider.chatgpt.accentColor).frame(width: size * 0.30)
                    Capsule().fill(Provider.antigravity.accentColor).frame(width: size * 0.17)
                }
                .frame(width: size * 0.58, height: size * 0.48, alignment: .leading)
            }
            .overlay { shape.stroke(.white.opacity(0.14), lineWidth: 0.75) }
            .accessibilityHidden(true)
    }
}

struct HoverButton<Label: View>: View {
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            label()
                .contentShape(Rectangle())
                .background(hovering ? SideBarTheme.hoverFill : .clear, in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .onKeyPress(.return) {
            action()
            return .handled
        }
    }
}

struct IconButton: View {
    private let systemName: String
    private let help: String
    private let action: () -> Void

    init(_ systemName: String, help: String, action: @escaping () -> Void) {
        self.systemName = systemName
        self.help = help
        self.action = action
    }

    var body: some View {
        HoverButton(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 26, height: 26)
        }
        .help(help)
        .accessibilityLabel(help)
    }
}

struct CopyCommandButton: View {
    private let command: String
    private let title: String
    @State private var copied = false

    init(_ command: String, title: String = "Copy Command") {
        self.command = command
        self.title = title
    }

    var body: some View {
        Button(copied ? "Copied" : title) {
            NSPasteboard.general.clearContents()
            copied = NSPasteboard.general.setString(command, forType: .string)
        }
        .help(command)
        .disabled(copied)
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .milliseconds(1500))
            copied = false
        }
    }
}

struct CostLabel: View {
    let label: String

    var body: some View {
        if label.hasPrefix("≈ ") || label.hasPrefix("≥ ") {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(label.prefix(2)).fontWeight(.regular).foregroundStyle(.secondary)
                Text(label.dropFirst(2))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
        } else {
            Text(label)
        }
    }
}

struct SidebarGrip: View {
    let vertical: Bool
    let settings: AppSettings
    @State private var hovering = false

    var body: some View {
        Capsule()
            .fill(.primary.opacity(hovering ? 0.45 : 0.25))
            .frame(width: vertical ? 4 : 18, height: vertical ? 18 : 4)
            .frame(width: vertical ? 14 : 28, height: vertical ? 28 : 14)
            .overlay { NativeGrip() }
            .onHover { hovering = $0 }
            .focusable()
            .onMoveCommand { direction in
                switch direction {
                case .left: settings.edge = .left
                case .right: settings.edge = .right
                case .up: settings.edge = .top
                case .down: settings.edge = .bottom
                default: break
                }
            }
            .help("Drag to move the sidebar or use the arrow keys to choose a screen edge")
            .accessibilityLabel("Move sidebar")
            .accessibilityHint("Use the arrow keys to choose a screen edge")
    }
}

private struct NativeGrip: NSViewRepresentable {
    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            (window?.delegate as? EdgePanelController)?.dragPanel(with: event)
        }
    }

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}
}

extension UsageWindow {
    func hasReset(at now: Date) -> Bool {
        resetDate.map { $0 <= now } ?? false
    }

    func percentLabel(at now: Date) -> String? {
        guard !hasReset(at: now), let percentUsed else { return nil }
        return "\(percentUsed == 100 ? 100 : min(99, Int(percentUsed.rounded())))%"
    }

    func valueLabel(at now: Date) -> String {
        if hasReset(at: now) { return "Reset" }
        if unit == .currency, let amount = UsageNumberFormatter.currencyString(used) {
            if let limit, let total = UsageNumberFormatter.currencyString(limit) { return "\(amount) of \(total)" }
            return amount
        }
        if let percent = percentLabel(at: now) { return "\(percent) used" }
        guard used >= 0, let number = UsageNumberFormatter.roundedIntegerString(used) else { return "Unavailable" }
        switch unit {
        case .requests: return number == "1" ? "1 request" : "\(number) requests"
        case .tokens: return "\(number) tokens"
        case .other: return "\(number) used"
        case .percent, .currency: return "Unavailable"
        }
    }

    func countdown(at now: Date) -> String? {
        guard let resetDate, resetDate > now else { return nil }
        let remaining = resetDate.timeIntervalSince(now)
        return remaining < 60 ? "Resets soon" : "Resets in \(UsageDuration.label(seconds: remaining))"
    }
}

extension SavedResets {
    var readyLabel: String { count == 1 ? "1 limit reset ready" : "\(count) limit resets ready" }

    func expiryLabel(at now: Date, includeTime: Bool = true, calendar: Calendar = .current) -> String? {
        guard let expiresAt, expiresAt > now else { return nil }
        let day: String
        if calendar.isDate(expiresAt, inSameDayAs: now) {
            day = "today"
        } else if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
                  calendar.isDate(expiresAt, inSameDayAs: tomorrow) {
            day = "tomorrow"
        } else {
            day = expiresAt.formatted(.dateTime.month(.abbreviated).day())
        }
        guard includeTime else { return "Expires \(day)" }
        return "Expires \(day), \(expiresAt.formatted(date: .omitted, time: .shortened))"
    }
}

enum CheckStatus {
    static func label(lastChecked: Date?, refreshing: Bool, offline: Bool, now: Date) -> String {
        guard let lastChecked, !refreshing else { return "Checking…" }
        let minutes = UsageNumberFormatter.truncatedInteger(now.timeIntervalSince(lastChecked) / 60) ?? 0
        let age = switch minutes {
        case ..<1: "just now"
        case ..<60: "\(minutes) min ago"
        case ..<1440: "\(minutes / 60)h ago"
        default: "\(minutes / 1440)d ago"
        }
        return offline ? "Offline, last reading \(age)" : "Checked \(age)"
    }
}
