import SwiftUI

@MainActor
enum SideBarTheme {
    static let title = Font.system(size: 15, weight: .semibold)
    static let headline = Font.system(size: 13, weight: .semibold)
    static let body = Font.system(size: 12)
    static let label = Font.system(size: 12, weight: .medium)
    static let caption = Font.system(size: 11)

    static func figure(_ size: CGFloat) -> Font {
        .system(size: size, weight: .semibold, design: .rounded).monospacedDigit()
    }

    static let cardFill = Color(nsColor: .controlBackgroundColor)
    static let cardBorder = Color.primary.opacity(0.09)
    static let track = Color.primary.opacity(0.12)
    static let hoverFill = Color.primary.opacity(0.08)
    static let success = Color.green
    static let warning = Color.orange
    static let danger = Color.red

    static func level(_ percentUsed: Double?, normal: Color) -> Color {
        guard let percentUsed else { return normal }
        if percentUsed >= 90 { return danger }
        return percentUsed >= 75 ? warning : normal
    }
}

extension Provider {
    @MainActor var accentColor: Color {
        let rgb = UInt32(colorHex.dropFirst(), radix: 16)!
        return Color(red: Double(rgb >> 16) / 255, green: Double(rgb >> 8 & 255) / 255, blue: Double(rgb & 255) / 255)
    }
}

extension EnvironmentValues {
    @Entry var sideBarLiquidGlassEnabled = false
}

struct PanelSurface<S: Shape>: ViewModifier {
    let shape: S
    @Environment(\.sideBarLiquidGlassEnabled) private var glass

    func body(content: Content) -> some View {
        if !glass {
            content.background(Color(nsColor: .windowBackgroundColor), in: shape)
                .overlay { shape.stroke(SideBarTheme.cardBorder, lineWidth: 1).allowsHitTesting(false) }
        } else if #available(macOS 26, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(.ultraThinMaterial, in: shape)
        }
    }
}

struct DashboardCard: ViewModifier {
    var highlighted = false
    @Environment(\.sideBarLiquidGlassEnabled) private var glass

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(glass ? Color.primary.opacity(0.05) : SideBarTheme.cardFill, in: shape)
            .overlay {
                shape.strokeBorder(highlighted ? Color.accentColor : SideBarTheme.cardBorder,
                                   lineWidth: highlighted ? 1.5 : 0.5)
                    .allowsHitTesting(false)
            }
    }
}
