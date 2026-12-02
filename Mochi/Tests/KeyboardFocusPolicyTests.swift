import XCTest
@testable import Mochi

@MainActor
final class KeyboardFocusPolicyTests: XCTestCase {
    func testExpandedWithoutApprovalTakesKeyFocus() {
        XCTAssertTrue(NotchContentView.shouldTakeKeyFocusOnExpand(expanded: true, openedForApproval: false))
    }

    func testExpandedForApprovalDoesNotTakeKeyFocus() {
        XCTAssertFalse(NotchContentView.shouldTakeKeyFocusOnExpand(expanded: true, openedForApproval: true))
    }

    func testCollapsedNeverTakesKeyFocus() {
        XCTAssertFalse(NotchContentView.shouldTakeKeyFocusOnExpand(expanded: false, openedForApproval: false))
        XCTAssertFalse(NotchContentView.shouldTakeKeyFocusOnExpand(expanded: false, openedForApproval: true))
    }
}
