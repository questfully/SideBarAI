import CoreGraphics
import Testing
@testable import SideBarAI

struct SidebarPlacementTests {
    @Test
    func sidebarAttachmentSupportsEveryScreenEdge() {
        let visibleFrame = CGRect(x: 100, y: 50, width: 1_000, height: 700)
        let size = CGSize(width: 80, height: 200)
        let edgeFrames: [(SidebarEdge, CGRect)] = [
            (.left, CGRect(x: 100, y: 240, width: 80, height: 200)),
            (.right, CGRect(x: 1_020, y: 240, width: 80, height: 200)),
            (.top, CGRect(x: 560, y: 550, width: 80, height: 200)),
            (.bottom, CGRect(x: 560, y: 50, width: 80, height: 200))
        ]

        for (edge, frame) in edgeFrames {
            #expect(
                SidebarFramePlacement.isAttached(
                    frame,
                    to: visibleFrame,
                    threshold: 0,
                    edge: edge
                )
            )
            #expect(
                SidebarFramePlacement.nearestEdge(
                    for: frame,
                    to: visibleFrame,
                    threshold: 0
                ) == edge
            )
            #expect(
                SidebarFramePlacement.attachedFrame(
                    CGRect(x: 400, y: 300, width: 20, height: 20),
                    size: size,
                    to: visibleFrame,
                    edge: edge,
                    preservingPosition: edge == .left || edge == .right ? 240 : 560
                ) == frame
            )
        }

        let detached = CGRect(x: 500, y: 300, width: 80, height: 200)
        #expect(
            SidebarFramePlacement.nearestEdge(
                for: detached,
                to: visibleFrame,
                threshold: 72
            ) == nil
        )
    }

    @Test
    func attachedPeekAppearsInsideTheScreenForEveryEdge() {
        let visibleFrame = CGRect(x: 100, y: 50, width: 1_000, height: 700)
        let panelSize = CGSize(width: 80, height: 200)
        let peekSize = CGSize(width: 300, height: 300)

        for edge in SidebarEdge.allCases {
            let panelFrame = SidebarFramePlacement.attachedFrame(
                CGRect(x: 400, y: 300, width: 20, height: 20),
                size: panelSize,
                to: visibleFrame,
                edge: edge,
                preservingPosition: edge == .left || edge == .right ? 240 : 560
            )
            let peekFrame = SidebarFramePlacement.peekFrame(
                for: panelFrame,
                peekSize: peekSize,
                visibleFrame: visibleFrame,
                edge: edge,
                gap: 10
            )

            #expect(visibleFrame.contains(peekFrame))
            switch edge {
            case .left:
                #expect(peekFrame.minX >= panelFrame.maxX + 10)
            case .right:
                #expect(peekFrame.maxX <= panelFrame.minX - 10)
            case .top:
                #expect(peekFrame.maxY <= panelFrame.minY - 10)
            case .bottom:
                #expect(peekFrame.minY >= panelFrame.maxY + 10)
            }
        }
    }

    @Test
    func droppingPastAnEdgeAttachesToIt() {
        let visibleFrame = CGRect(x: 100, y: 50, width: 1_000, height: 700)
        // A horizontal rail held at its left end hangs far over the right edge when the pointer reaches it.
        let overRight = CGRect(x: 1_080, y: 300, width: 144, height: 61)
        let overTop = CGRect(x: 500, y: 720, width: 44, height: 162)
        #expect(SidebarFramePlacement.nearestEdge(for: overRight, to: visibleFrame, threshold: 72, current: .top) == .right)
        #expect(SidebarFramePlacement.nearestEdge(for: overTop, to: visibleFrame, threshold: 72, current: .right) == .top)
    }

    @Test
    func sidebarAttachmentUsesRightEdgeThreshold() {
        let visibleFrame = CGRect(x: 100, y: 50, width: 1_000, height: 700)
        let nearEdge = CGRect(x: 980, y: 200, width: 80, height: 200)
        let detached = CGRect(x: 900, y: 200, width: 80, height: 200)

        #expect(
            SidebarFramePlacement.isAttached(
                nearEdge,
                to: visibleFrame,
                threshold: 72
            )
        )
        #expect(
            !SidebarFramePlacement.isAttached(
                detached,
                to: visibleFrame,
                threshold: 72
            )
        )
    }

    @Test
    func detachedSidebarFrameStaysInsideVisibleFrame() {
        let visibleFrame = CGRect(x: 100, y: 50, width: 1_000, height: 700)
        let frame = CGRect(x: 40, y: 600, width: 120, height: 200)

        let result = SidebarFramePlacement.clamped(frame, to: visibleFrame)

        #expect(result.origin.x == 100)
        #expect(result.origin.y == 550)
    }

    @Test
    func detachedPeekChoosesAvailableSide() {
        let visibleFrame = CGRect(x: 0, y: 0, width: 1_000, height: 800)
        let peekSize = CGSize(width: 300, height: 300)
        let nearLeft = CGRect(x: 20, y: 250, width: 64, height: 100)
        let nearRight = CGRect(x: 916, y: 250, width: 64, height: 100)

        #expect(
            SidebarFramePlacement.peekOrigin(
                for: nearLeft,
                peekSize: peekSize,
                visibleFrame: visibleFrame,
                gap: 10
            ) == 94
        )
        #expect(
            SidebarFramePlacement.peekOrigin(
                for: nearRight,
                peekSize: peekSize,
                visibleFrame: visibleFrame,
                gap: 10
            ) == 606
        )
    }
}
