import CoreGraphics
import Testing
@testable import SideBarAI

struct PresentationTests {
    @Test
    func compactTokensRoundUpIntoTheNextSuffix() {
        #expect(UsageNumberFormatter.compactTokenString(999) == "999")
        #expect(UsageNumberFormatter.compactTokenString(999.5) == "1.0K")
        #expect(UsageNumberFormatter.compactTokenString(999_949) == "999.9K")
        #expect(UsageNumberFormatter.compactTokenString(999_960) == "1.0M")
        #expect(UsageNumberFormatter.compactTokenString(999_960_000) == "1.0B")
    }

    @Test
    func peekTailPointsAtTheRail() {
        let panel = CGRect(x: 100, y: 100, width: 64, height: 140)
        #expect(SidebarFramePlacement.peekTailEdge(peek: CGRect(x: 0, y: 100, width: 90, height: 100), panel: panel) == .trailing)
        #expect(SidebarFramePlacement.peekTailEdge(peek: CGRect(x: 174, y: 100, width: 90, height: 100), panel: panel) == .leading)
        // AppKit y grows upward: a bubble above the rail points down at it.
        #expect(SidebarFramePlacement.peekTailEdge(peek: CGRect(x: 80, y: 250, width: 90, height: 100), panel: panel) == .bottom)
        #expect(SidebarFramePlacement.peekTailEdge(peek: CGRect(x: 80, y: 0, width: 90, height: 90), panel: panel) == .top)
    }

    @Test
    func valueLabelUsesTheSharedCurrencyFormat() {
        let window = UsageWindow(id: "spend", label: "Spend", used: 0.004, limit: nil, unit: .currency,
                                 resetDate: nil, providerReportedPercentage: false)
        #expect(window.usageValueLabel == "$0.0040")
    }
}
