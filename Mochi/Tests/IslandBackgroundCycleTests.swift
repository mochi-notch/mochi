import XCTest
@testable import Mochi

final class IslandBackgroundCycleTests: XCTestCase {
    private let start = Date(timeIntervalSinceReferenceDate: 1_000)

    func testEveryStartingTerrainLastsThirtyMinutesThenCyclesThroughAll() {
        for (index, terrain) in IslandBackground.terrains.enumerated() {
            let cycle = IslandBackgroundCycle(startedAt: start, startingBackground: terrain)
            XCTAssertEqual(cycle.background(at: start), terrain)
            XCTAssertEqual(cycle.background(at: start.addingTimeInterval(1_799.99)), terrain)
            XCTAssertEqual(
                cycle.background(at: start.addingTimeInterval(1_800)),
                IslandBackground.terrains[(index + 1) % IslandBackground.terrains.count]
            )
            XCTAssertEqual(
                cycle.background(at: start.addingTimeInterval(3_600)),
                IslandBackground.terrains[(index + 2) % IslandBackground.terrains.count]
            )
            XCTAssertEqual(
                cycle.background(at: start.addingTimeInterval(Double(IslandBackground.terrains.count) * 1_800)),
                terrain
            )
        }
    }

    func testElapsedTimeCatchesUpAfterPanelDismissalOrSleep() {
        let cycle = IslandBackgroundCycle(startedAt: start, startingBackground: .water)
        let fullCycle = Double(IslandBackground.terrains.count) * 1_800
        XCTAssertEqual(cycle.background(at: start.addingTimeInterval(fullCycle + 20)), .water)
        XCTAssertEqual(cycle.background(at: start.addingTimeInterval(fullCycle + 1_800)), .ground)
    }

    func testClockMovingBackwardsKeepsStartingTerrain() {
        let cycle = IslandBackgroundCycle(startedAt: start, startingBackground: .ground)
        XCTAssertEqual(cycle.background(at: start.addingTimeInterval(-3_600)), .ground)
    }

    func testAutomaticCannotBecomeARecursiveCycleEntry() {
        let cycle = IslandBackgroundCycle(startedAt: start, startingBackground: .automatic)
        XCTAssertEqual(cycle.background(at: start), .grassland)
        XCTAssertEqual(IslandBackground.allCases.first, .automatic)
        XCTAssertFalse(IslandBackground.terrains.contains(.automatic))
    }
}
