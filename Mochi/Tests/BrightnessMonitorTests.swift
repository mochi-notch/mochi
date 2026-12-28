import XCTest
@testable import Mochi

@MainActor
final class BrightnessMonitorTests: XCTestCase {
    func testAutomaticBrightnessDoesNotChangeOrProlongIndicator() async throws {
        var systemLevel: Float = 0.5
        var writes = 0
        let monitor = BrightnessMonitor(readLevel: { systemLevel }, writeLevel: {
            systemLevel = $0
            writes += 1
            return true
        })
        XCTAssertTrue(monitor.step(up: true, fine: false))
        let displayedLevel = monitor.level
        let changedAt = monitor.lastChangedAt
        // Simulate ambient-light adjustments while the user isn't pressing keys.
        for _ in 0..<4 {
            systemLevel -= 0.01
            try await Task.sleep(for: .milliseconds(450))
            XCTAssertEqual(monitor.level, displayedLevel)
            XCTAssertEqual(monitor.lastChangedAt, changedAt)
        }
        XCTAssertFalse(monitor.isShowing)
        XCTAssertEqual(writes, 1)
        // The next explicit press reads the current system brightness, not a stale value.
        let expected = BrightnessMonitor.steppedLevel(systemLevel, up: false, fine: false)
        XCTAssertTrue(monitor.step(up: false, fine: false))
        XCTAssertEqual(monitor.level, expected)
        XCTAssertEqual(writes, 2)
    }

    func testFailedBrightnessWriteDoesNotShowIndicator() {
        let monitor = BrightnessMonitor(readLevel: { 0.5 }, writeLevel: { _ in false })
        XCTAssertFalse(monitor.step(up: true, fine: false))
        XCTAssertFalse(monitor.isShowing)
    }

    func testReadableDisplayCannotBeAdjustedWhenControlIsUnavailable() {
        var available = false
        let monitor = BrightnessMonitor(readLevel: { 0.5 }, writeLevel: { _ in true }, canChangeBrightness: { available })
        XCTAssertFalse(monitor.canControl)
        XCTAssertFalse(monitor.step(up: true, fine: false))
        XCTAssertFalse(monitor.isShowing)
        available = true
        XCTAssertTrue(monitor.canControl)
        XCTAssertTrue(monitor.step(up: true, fine: false))
    }
}
