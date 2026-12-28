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

    /// The glass uses a circular corner in place of the notch's curve, so its rim must stay on the panel's edge.
    func testGlassCornerFollowsTheNotchCorner() {
        let bottom: CGFloat = 24
        let radius = GlassOutline(topCornerRadius: 19, bottomCornerRadius: bottom).bottomRadius
        for step in 0...1000 {
            let t = CGFloat(step) / 1000
            // A point on the notch's quadratic corner, as distances from the straight side and the bottom edge.
            let x = bottom * t * t
            let y = bottom * (1 - t) * (1 - t)
            let fromCircle = x < radius && y < radius ? radius - hypot(radius - x, radius - y) : min(x, y)
            XCTAssertLessThan(abs(fromCircle), 1.0 / 3)
        }
    }
}
