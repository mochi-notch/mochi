import XCTest
@testable import Mochi

@MainActor
final class QuietModeDetectorTests: XCTestCase {
    func testFocusActiveWithAssertionRecords() {
        let json = #"{"data":[{"storeAssertionRecords":[{"assertionUUID":"x"}]}]}"#
        XCTAssertTrue(QuietModeDetector.focusIsActive(inAssertionsJSON: Data(json.utf8)))
    }

    func testFocusInactiveWithEmptyRecords() {
        let json = #"{"data":[{"storeAssertionRecords":[]},{}]}"#
        XCTAssertFalse(QuietModeDetector.focusIsActive(inAssertionsJSON: Data(json.utf8)))
    }

    func testFocusInactiveForGarbage() {
        XCTAssertFalse(QuietModeDetector.focusIsActive(inAssertionsJSON: Data("not json".utf8)))
        XCTAssertFalse(QuietModeDetector.focusIsActive(inAssertionsJSON: Data("[]".utf8)))
    }

    func testStaysLoudWhenSettingIsOff() {
        let suite = "QuietModeDetectorTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: MochiPreferences.quietModeKey)
        XCTAssertFalse(QuietModeDetector.shouldStayQuiet(defaults: defaults))
    }
}
