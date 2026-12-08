import XCTest
@testable import Mochi

@MainActor
final class NotchWidthTests: XCTestCase {
    func testWideWingsClearTheCamera() {
        let notchWidth: CGFloat = 185
        let sideWidth: CGFloat = 44
        let wing = NotchContentView.liveWingWidth(for: .timer)
        let extra = NotchContentView.liveWingExtraWidth(wingWidth: wing, notchWidth: notchWidth, sideWidth: sideWidth, cornerInset: 6)
        XCTAssertGreaterThan(extra, 0)
        // Usual width plus the extra on both sides fits both wings (and their gap) beside the camera.
        let total = notchWidth - 6 + sideWidth + extra * 2
        XCTAssertEqual(total, (wing + NotchContentView.liveWingInnerPadding) * 2 + notchWidth, accuracy: 0.001)
    }

    func testWingsAreSizedToTheirContent() {
        XCTAssertLessThan(NotchContentView.liveWingWidth(for: .timer), 54, "the timer used to reserve 54 pt a side")
        XCTAssertGreaterThan(NotchContentView.liveWingWidth(for: .volume), NotchContentView.liveWingWidth(for: .timer))
        XCTAssertEqual(NotchContentView.liveWingWidth(for: .agent), 0)
        XCTAssertEqual(NotchContentView.liveWingWidth(for: .music), 0)
        XCTAssertEqual(NotchContentView.liveWingWidth(for: nil), 0)
    }

    func testWidenGrowsBothSidesOnly() {
        let rect = CGRect(x: 100, y: 0, width: 200, height: 32)
        let wide = NotchPanelManager.widen(rect, by: 30)
        XCTAssertEqual(wide.minX, 70)
        XCTAssertEqual(wide.width, 260)
        XCTAssertEqual(wide.height, 32)
        XCTAssertEqual(NotchPanelManager.widen(rect, by: 0), rect)
    }

    func testHoverAreaFollowsTheWiderNotch() {
        let manager = NotchPanelManager(startEventMonitors: false, observeExternalState: false)
        let notchRect = CGRect(x: 600, y: 900, width: 230, height: 32)
        manager.setGeometryForTesting(notchSize: CGSize(width: 185, height: 32), notchRect: notchRect)
        let usual = manager.collapsedTrackingRect
        manager.setCollapsedExtraWidth(37)
        XCTAssertEqual(manager.collapsedTrackingRect.width, usual.width + 74, accuracy: 0.001)
        manager.setCollapsedExtraWidth(0)
        XCTAssertEqual(manager.collapsedTrackingRect, usual)
    }

    func testFourTabsFitBesideTheCamera() {
        let side = NotchContentView.headerSideWidth(
            contentWidth: NotchConstants.expandedPanelContentWidth,
            notchWidth: 200
        )
        let buttonWidth = PanelTabSwitcher.buttonWidth(availableWidth: side - 4, preferredWidth: 32)
        let tabs = buttonWidth * 4 + 10
        XCTAssertGreaterThanOrEqual(buttonWidth, 23)
        XCTAssertLessThanOrEqual(tabs + 4, side)
    }
}
