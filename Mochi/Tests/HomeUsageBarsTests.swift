import XCTest
@testable import Mochi

final class HomeUsageBarsTests: XCTestCase {
    func testUpToFourProvidersAllGetABar() {
        let bars = HomeUsageBars.split(["a", "b", "c", "d"], inUse: "d")

        XCTAssertEqual(bars.shown, ["a", "b", "c", "d"])
        XCTAssertEqual(bars.hidden, [])
    }

    func testMoreThanFourLeavesRoomForTheButton() {
        let bars = HomeUsageBars.split(["a", "b", "c", "d", "e"], inUse: nil)

        XCTAssertEqual(bars.shown, ["a", "b", "c"])
        XCTAssertEqual(bars.hidden, ["d", "e"])
    }

    func testTheProviderInUseAlwaysGetsABarWithoutReordering() {
        XCTAssertEqual(HomeUsageBars.split(["a", "b", "c", "d", "e"], inUse: "b").shown, ["a", "b", "c"])

        let bars = HomeUsageBars.split(["a", "b", "c", "d", "e"], inUse: "e")
        XCTAssertEqual(bars.shown, ["a", "b", "e"])
        XCTAssertEqual(bars.hidden, ["c", "d"])
    }

    func testAProviderWithoutABarDoesNotTakeAPlace() {
        XCTAssertEqual(HomeUsageBars.split(["a", "b", "c", "d", "e"], inUse: "z").shown, ["a", "b", "c"])
    }
}
