import XCTest
@testable import Mochi

/// macOS sends clicks on a transparent window's fully clear pixels to the app behind it.
/// The open panel's glass must always paint something, or clicks fall through it.
final class ExpandedGlassHitTestTests: XCTestCase {
    func testLiquidGlassPaintsEnoughToCatchClicks() {
        XCTAssertGreaterThan(ExpandedGlassBackground.clickCatcherOpacity, 0)
        // Faint enough not to change the glass's look.
        XCTAssertLessThanOrEqual(ExpandedGlassBackground.clickCatcherOpacity, 0.05)
    }
}
