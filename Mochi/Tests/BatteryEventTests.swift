import XCTest
@testable import Mochi

final class BatteryEventTests: XCTestCase {
    private func reading(_ percent: Int, pluggedIn: Bool, charging: Bool? = nil) -> BatteryMonitor.Reading {
        BatteryMonitor.Reading(percent: percent, isCharging: charging ?? pluggedIn, isPluggedIn: pluggedIn, minutesToFull: nil)
    }

    func testFirstReadingAtLaunchShowsNothing() {
        XCTAssertNil(BatteryEvent.event(from: nil, to: reading(50, pluggedIn: true)))
    }

    func testMacWithoutBatteryShowsNothing() {
        XCTAssertNil(BatteryEvent.event(from: reading(50, pluggedIn: true), to: nil))
    }

    func testPluggingInShowsCharging() {
        XCTAssertEqual(BatteryEvent.event(from: reading(42, pluggedIn: false), to: reading(42, pluggedIn: true)), .pluggedIn)
    }

    func testUnpluggingShowsOnBattery() {
        XCTAssertEqual(BatteryEvent.event(from: reading(80, pluggedIn: true), to: reading(80, pluggedIn: false)), .unplugged)
    }

    func testDroppingToTwentyPercentWarns() {
        XCTAssertEqual(BatteryEvent.event(from: reading(21, pluggedIn: false), to: reading(20, pluggedIn: false)), .low(20))
    }

    func testDroppingToTenPercentWarnsAgain() {
        XCTAssertEqual(BatteryEvent.event(from: reading(11, pluggedIn: false), to: reading(10, pluggedIn: false)), .low(10))
    }

    func testSkippingPastBothThresholdsWarnsAtTheLowerOne() {
        XCTAssertEqual(BatteryEvent.event(from: reading(22, pluggedIn: false), to: reading(9, pluggedIn: false)), .low(10))
    }

    func testStayingBelowAThresholdDoesNotWarnAgain() {
        XCTAssertNil(BatteryEvent.event(from: reading(19, pluggedIn: false), to: reading(18, pluggedIn: false)))
    }

    func testNoLowWarningWhilePluggedIn() {
        XCTAssertNil(BatteryEvent.event(from: reading(21, pluggedIn: true, charging: false), to: reading(20, pluggedIn: true, charging: false)))
    }

    func testReachingFullWhilePluggedInShowsCharged() {
        XCTAssertEqual(BatteryEvent.event(from: reading(99, pluggedIn: true), to: reading(100, pluggedIn: true, charging: false)), .charged)
    }

    func testOrdinaryChargeTicksShowNothing() {
        XCTAssertNil(BatteryEvent.event(from: reading(60, pluggedIn: true), to: reading(61, pluggedIn: true)))
        XCTAssertNil(BatteryEvent.event(from: reading(61, pluggedIn: false), to: reading(60, pluggedIn: false)))
    }

    func testBatteryRanksBelowVolumeAndAboveTimer() {
        let ranked = LiveActivity.ranked(
            needsApproval: false, volumeShowing: true, batteryShowing: true,
            timerVisible: true, agentWorking: true, musicPlaying: true
        )
        XCTAssertEqual(ranked, [.volume, .battery, .timer, .agent, .music])
    }

    func testBatteryHasWideWings() {
        XCTAssertGreaterThan(NotchContentView.liveWingWidth(for: .battery), 0)
    }

    func testBatteryIndicatorShowsAndHidesOnItsOwn() async throws {
        let indicator = BatteryIndicator(displayDuration: .milliseconds(50))
        indicator.receive(reading(30, pluggedIn: false))
        XCTAssertFalse(indicator.isShowing, "the first reading only sets the baseline")
        indicator.receive(reading(30, pluggedIn: true))
        XCTAssertTrue(indicator.isShowing)
        XCTAssertEqual(indicator.event, .pluggedIn)
        XCTAssertEqual(indicator.percent, 30)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(indicator.isShowing)
    }
}
