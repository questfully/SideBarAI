import CoreGraphics
import Observation

/// What the sidebar window shows. The panel controller drives it, the SwiftUI views read it.
@MainActor
@Observable
final class SidebarModel {
    enum Mode: Equatable { case tucked, rail, dashboard }

    var mode: Mode = .rail
    /// Drives the entrance and exit of whatever `mode` shows. The window already has its final size when this turns
    /// true, and keeps it until the exit has finished, so only SwiftUI animates, never the window.
    var isPresented = true
    var edge: SidebarEdge
    var isDetached = false
    /// The card to scroll to when the dashboard opens from a rail tile. The dashboard clears it.
    var focusedRecordID: String?
    /// Height the open dashboard would like; reported by the view so the window can fit it.
    var dashboardHeight: CGFloat = 0

    init(edge: SidebarEdge) {
        self.edge = edge
    }

    // Set once by the panel controller.
    @ObservationIgnored var open: (_ recordID: String?) -> Void = { _ in }
    @ObservationIgnored var close: () -> Void = {}
    @ObservationIgnored var hide: () -> Void = {}
    @ObservationIgnored var peek: (_ recordID: String?, _ isHovering: Bool) -> Void = { _, _ in }
    @ObservationIgnored var showSettings: () -> Void = {}
    @ObservationIgnored var showInsights: () -> Void = {}
}

/// Rail measurements, shared so the window and its content always agree.
struct RailMetrics: Equatable {
    var isSlim: Bool
    /// Top and bottom edges.
    var isHorizontal: Bool
    /// At least 1: an empty rail shows a set-up tile.
    var tiles: Int

    static let tuckedThickness: CGFloat = 6
    static let dashboardWidth: CGFloat = 368

    var tile: CGFloat { isSlim ? 30 : 40 }
    var labelGap: CGFloat { isSlim ? 3 : 4 }
    var labelHeight: CGFloat { isSlim ? 12 : 14 }
    var cell: CGSize { CGSize(width: isSlim ? 36 : 48, height: tile + labelGap + labelHeight) }
    var spacing: CGFloat { isSlim ? 6 : 8 }
    /// Along the rail, at both ends.
    var inset: CGFloat { isSlim ? 8 : 10 }
    /// Along the rail.
    var grip: CGFloat { 14 }
    /// Along the rail.
    var button: CGFloat { isSlim ? 24 : 28 }
    var thickness: CGFloat { isHorizontal ? cell.height + 16 : (isSlim ? 44 : 64) }
    var length: CGFloat {
        let count = CGFloat(max(tiles, 1))
        return inset * 2 + grip + button + spacing * 2 + count * step + (count - 1) * spacing
    }
    var size: CGSize {
        isHorizontal ? CGSize(width: length, height: thickness) : CGSize(width: thickness, height: length)
    }

    /// Size of one cell along the rail.
    private var step: CGFloat { isHorizontal ? cell.width : cell.height }

    /// The part of the rail on screen that shows one tile. Tiles run from the top or the left.
    func tileFrame(at index: Int, in rail: CGRect) -> CGRect {
        let start = inset + grip + spacing + CGFloat(index) * (step + spacing)
        return isHorizontal
            ? CGRect(x: rail.minX + start, y: rail.minY, width: step, height: rail.height)
            : CGRect(x: rail.minX, y: rail.maxY - start - step, width: rail.width, height: step)
    }
}
