import SwiftUI

struct PeekTail: Equatable, Sendable {
    var edge: Edge
    var position: CGFloat
}

struct PeekBubble: Shape {
    static let depth: CGFloat = 10
    let tail: PeekTail

    func path(in rect: CGRect) -> Path {
        let vertical = tail.edge == .leading || tail.edge == .trailing
        let length = vertical ? rect.height : rect.width
        let depth = min(Self.depth, (vertical ? rect.width : rect.height) / 3)
        let half = min(9, length / 6)
        let clearance = min(length / 2, 18 + half)
        let center = max(clearance, min(length - clearance, length * tail.position))
        let edge: CGRectEdge = switch tail.edge {
        case .leading: .minXEdge
        case .trailing: .maxXEdge
        case .top: .minYEdge
        case .bottom: .maxYEdge
        }
        let (_, body) = rect.divided(atDistance: depth, from: edge)
        func point(_ along: CGFloat, _ inset: CGFloat) -> CGPoint {
            switch tail.edge {
            case .leading: CGPoint(x: rect.minX + inset, y: rect.minY + along)
            case .trailing: CGPoint(x: rect.maxX - inset, y: rect.minY + along)
            case .top: CGPoint(x: rect.minX + along, y: rect.minY + inset)
            case .bottom: CGPoint(x: rect.minX + along, y: rect.maxY - inset)
            }
        }
        let base = depth + min(1, depth)
        var triangle = Path()
        triangle.move(to: point(center - half, base))
        triangle.addLine(to: point(center, 0))
        triangle.addLine(to: point(center + half, base))
        triangle.closeSubpath()
        return Path(roundedRect: body, cornerRadius: min(18, body.width / 2, body.height / 2), style: .circular).union(triangle)
    }
}

struct PeekView: View {
    let store: UsageStore
    let recordID: String
    let tail: PeekTail
    let onOpen: () -> Void
    let onHover: (Bool) -> Void

    var body: some View {
        VStack(spacing: 12) {
            if let record = store.readings.first(where: { $0.id == recordID }) {
                let quota = QuotaReading(record: record, history: store.history, isInteractive: false, offline: false)
                ViewThatFits(in: .vertical) {
                    quota.fixedSize(horizontal: false, vertical: true)
                    ScrollView { quota }
                }
            }
            HoverButton(action: onOpen) {
                Text("Open Dashboard").font(SideBarTheme.label)
                    .frame(maxWidth: .infinity, minHeight: 28)
                    .background(SideBarTheme.cardBorder, in: RoundedRectangle(cornerRadius: 7))
            }
        }
        .padding(14)
        .padding(Edge.Set(tail.edge), PeekBubble.depth)
        .frame(width: 300)
        .modifier(PanelSurface(shape: PeekBubble(tail: tail)))
        .environment(\.sideBarLiquidGlassEnabled, store.settings.liquidGlass)
        .font(SideBarTheme.body)
        .monospacedDigit()
        .onHover(perform: onHover)
    }
}
