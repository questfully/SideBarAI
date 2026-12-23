import Foundation
import Testing
@testable import SideBarAI

@Suite(.serialized)
struct PanelLifecycleTests {
    private let display = CGRect(x: 100, y: 50, width: 1_000, height: 700)

    private func metrics(tiles: Int, isSlim: Bool = false, isHorizontal: Bool = false) -> RailMetrics {
        RailMetrics(isSlim: isSlim, isHorizontal: isHorizontal, tiles: tiles)
    }

    private func railFrame(size: CGSize, fraction: CGFloat, edge: SidebarEdge) -> CGRect {
        SidebarFramePlacement.attachedFrame(size: size, centeredAt: fraction, along: edge, in: display)
    }

    @Test
    func offscreenDragUsesNearestDisplayBeforeClamping() {
        let displays = [
            CGRect(x: 0, y: 0, width: 1_000, height: 800),
            CGRect(x: 1_200, y: 0, width: 1_000, height: 800)
        ]
        let draggedFrame = CGRect(x: -900, y: 220, width: 80, height: 160)

        let nearest = SidebarFramePlacement.nearestVisibleFrame(
            to: draggedFrame,
            among: displays
        )
        #expect(nearest == displays[0])

        let recoveredFrame = SidebarFramePlacement.clamped(
            draggedFrame,
            to: nearest ?? .zero
        )
        #expect(recoveredFrame == CGRect(x: 0, y: 220, width: 80, height: 160))
    }

    @Test
    func railGrowsWithItsTilesOnEveryEdge() {
        #expect(metrics(tiles: 3).size == CGSize(width: 64, height: 268))
        #expect(metrics(tiles: 3, isHorizontal: true).size == CGSize(width: 238, height: 74))
        #expect(metrics(tiles: 3, isSlim: true).size == CGSize(width: 44, height: 213))
        #expect(metrics(tiles: 3, isSlim: true, isHorizontal: true).size == CGSize(width: 186, height: 61))
    }

    @Test(arguments: [false, true])
    func emptyRailHasRoomForTheSetUpTile(isHorizontal: Bool) {
        #expect(metrics(tiles: 0, isHorizontal: isHorizontal).size == metrics(tiles: 1, isHorizontal: isHorizontal).size)
    }

    @Test
    func panelNeverExceedsTheScreen() {
        func size(_ mode: SidebarModel.Mode, tiles: Int = 2, dashboardHeight: CGFloat = 0) -> CGSize {
            SidebarFramePlacement.panelSize(
                for: mode, metrics: metrics(tiles: tiles), dashboardHeight: dashboardHeight, in: display
            )
        }
        #expect(size(.rail, tiles: 40) == CGSize(width: 64, height: 700))
        #expect(size(.tucked) == CGSize(width: 6, height: metrics(tiles: 2).length))
        #expect(size(.dashboard) == CGSize(width: 368, height: 560))
        #expect(size(.dashboard, dashboardHeight: 100).height == 240)
        #expect(size(.dashboard, dashboardHeight: 5_000).height == 676)
    }

    @Test(arguments: SidebarEdge.allCases)
    func railReturnsToWhereItWasDropped(edge: SidebarEdge) {
        let size = metrics(tiles: 2, isHorizontal: edge.isHorizontal).size
        let frame = railFrame(size: size, fraction: 0.4, edge: edge)

        #expect(display.contains(frame))
        #expect(SidebarFramePlacement.isAttached(frame, to: display, threshold: 0.01, edge: edge))
        let fraction = SidebarFramePlacement.fraction(
            of: CGPoint(x: frame.midX, y: frame.midY), along: edge, in: display
        )
        #expect(abs(fraction - 0.4) < 0.001)
    }

    @Test(arguments: SidebarEdge.allCases)
    func railStaysOnScreenAtTheEndsOfItsEdge(edge: SidebarEdge) {
        let size = metrics(tiles: 2, isHorizontal: edge.isHorizontal).size
        let first = railFrame(size: size, fraction: 0, edge: edge)
        let last = railFrame(size: size, fraction: 1, edge: edge)

        #expect(edge.isHorizontal ? first.minX == display.minX : first.minY == display.minY)
        #expect(edge.isHorizontal ? last.maxX == display.maxX : last.maxY == display.maxY)
        let beyond = CGPoint(x: display.maxX + 500, y: display.maxY + 500)
        #expect(SidebarFramePlacement.fraction(of: beyond, along: edge, in: display) == 1)
    }

    @Test(arguments: SidebarEdge.allCases, [240, 420, 676] as [CGFloat])
    func dashboardOpensAroundTheRail(edge: SidebarEdge, height: CGFloat) {
        let railSize = metrics(tiles: 1, isHorizontal: edge.isHorizontal).size
        for fraction in [0.05, 0.5, 0.95] as [CGFloat] {
            let rail = railFrame(size: railSize, fraction: fraction, edge: edge)
            let dashboard = railFrame(size: CGSize(width: 368, height: height), fraction: fraction, edge: edge)
            #expect(display.contains(dashboard))
            // The dashboard covers the rail, so closing it puts the rail back under it.
            #expect(dashboard.insetBy(dx: -0.01, dy: -0.01).contains(rail))
        }
    }

    @Test
    func openDashboardKeepsItsHeaderWhenItGrows() {
        let frame = CGRect(x: 732, y: 200, width: 368, height: 300)
        let grown = SidebarFramePlacement.resized(frame, height: 400, keepingBottom: false, in: display)
        #expect(grown == CGRect(x: 732, y: 100, width: 368, height: 400))

        let attachedToBottom = CGRect(x: 400, y: 50, width: 368, height: 300)
        let grownUp = SidebarFramePlacement.resized(attachedToBottom, height: 400, keepingBottom: true, in: display)
        #expect(grownUp == CGRect(x: 400, y: 50, width: 368, height: 400))

        let tall = SidebarFramePlacement.resized(frame, height: 600, keepingBottom: false, in: display)
        #expect(tall.minY == display.minY)
    }

    @Test
    func tallDashboardCanLeaveItsEdge() {
        let tall = CGRect(x: 500, y: 60, width: 368, height: 676)
        #expect(SidebarFramePlacement.nearestEdge(for: tall, to: display, threshold: 72, current: .right) == nil)
        #expect(SidebarFramePlacement.nearestEdge(for: tall, to: display, threshold: 72, current: .bottom) == .bottom)
    }

    @Test
    func railWaitsOnTheMainDisplayUntilItsOwnReturns() {
        let saved = RailPosition(display: "external", fraction: 0.2)
        #expect(SidebarFramePlacement.displayIndex(for: saved, among: ["built-in", "external"]) == 1)
        #expect(SidebarFramePlacement.displayIndex(for: saved, among: ["built-in"]) == 0)
        #expect(SidebarFramePlacement.displayIndex(for: saved, among: ["built-in", "other", "external"]) == 2)
        #expect(SidebarFramePlacement.displayIndex(for: nil, among: ["built-in", "external"]) == 0)
        #expect(SidebarFramePlacement.displayIndex(for: saved, among: []) == nil)
    }

    @Test
    func tilesFollowTheGripFromTheTopOrLeft() {
        let vertical = CGRect(x: 1_036, y: 200, width: 64, height: 268)
        let first = metrics(tiles: 3).tileFrame(at: 0, in: vertical)
        #expect(first == CGRect(x: 1_036, y: 378, width: 64, height: 58))
        #expect(metrics(tiles: 3).tileFrame(at: 2, in: vertical).midY == 275)

        let horizontal = CGRect(x: 300, y: 676, width: 238, height: 74)
        let second = metrics(tiles: 3, isHorizontal: true).tileFrame(at: 1, in: horizontal)
        #expect(second == CGRect(x: 388, y: 676, width: 48, height: 74))
    }

    @Test
    func peekTailPointsAtTheTile() {
        let peek = CGRect(x: 726, y: 300, width: 300, height: 200)
        let tile = CGRect(x: 1_036, y: 421, width: 64, height: 58)
        #expect(SidebarFramePlacement.peekTail(peek: peek, tile: tile) == PeekTail(edge: .trailing, position: 0.25))
    }

    @Test(arguments: SidebarEdge.allCases, [0, 1] as [CGFloat])
    func peekTailStaysOffTheRoundedCorners(edge: SidebarEdge, fraction: CGFloat) {
        let tile = railFrame(size: CGSize(width: 20, height: 20), fraction: fraction, edge: edge)
        let peek = SidebarFramePlacement.peekFrame(
            for: tile, peekSize: CGSize(width: 300, height: 200), visibleFrame: display, edge: edge, gap: 10
        )
        let tail = SidebarFramePlacement.peekTail(peek: peek, tile: tile)
        let distance = 28 / (edge.isHorizontal ? 300.0 : 200.0)
        // Counted from the top on the sides, where fraction 0 is the bottom.
        let isAtStart = edge.isHorizontal == (fraction == 0)
        #expect(display.contains(peek))
        #expect(abs(tail.position - (isAtStart ? distance : 1 - distance)) < 0.001)
    }

    @Test
    func hideAndShutdownResetInterruptedDragState() {
        var state = PanelLifecycleState()
        state.beginDragging()
        #expect(state.isDragging)

        state.resetForHide()
        #expect(!state.isDragging)

        state.beginDragging()
        state.shutdown()
        #expect(!state.isDragging)
        #expect(state.isShutdown)

        state.beginDragging()
        #expect(!state.isDragging)
    }

    @Test
    func settingsWindowRecentersWhenItsDisplayDisappears() {
        let remainingDisplay = CGRect(x: 0, y: 0, width: 1_200, height: 900)
        let removedDisplayFrame = CGRect(x: 2_200, y: 100, width: 460, height: 400)

        let restored = SettingsWindowPlacement.restoredFrame(
            for: removedDisplayFrame,
            in: [remainingDisplay]
        )
        #expect(
            restored == CGRect(
                x: 370,
                y: 250,
                width: 460,
                height: 400
            )
        )

        let partiallyOffscreen = CGRect(x: -80, y: 120, width: 460, height: 400)
        let clamped = SettingsWindowPlacement.restoredFrame(
            for: partiallyOffscreen,
            in: [remainingDisplay]
        )
        #expect(clamped?.origin == CGPoint(x: 0, y: 120))
    }
}
