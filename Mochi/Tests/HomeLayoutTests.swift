import XCTest
@testable import Mochi

final class HomeLayoutTests: XCTestCase {
    func testSwitcherTabsAreHomeFilesCalendarTasks() {
        XCTAssertEqual(PanelTab.switcherTabs, [.home, .files, .calendar, .tasks])
        XCTAssertFalse(PanelTab.switcherTabs.contains(.system), "System opens from its own button on the right")
    }

    func testTabSwitchWaitsBrieflyForThePointerToRest() {
        XCTAssertEqual(PanelTabSwitcher.hoverDwell, .milliseconds(90))
    }

    func testOverviewGrowsWithSessionsUpToThreeRows() {
        let one = HomeLayout.overviewHeight(forestClearance: 100, sessionCount: 1, hasMusic: false, showingFullPlayer: false)
        let three = HomeLayout.overviewHeight(forestClearance: 100, sessionCount: 3, hasMusic: false, showingFullPlayer: false)
        let six = HomeLayout.overviewHeight(forestClearance: 100, sessionCount: 6, hasMusic: false, showingFullPlayer: false)
        XCTAssertEqual(three - one, HomeLayout.sessionRowHeight * 2)
        XCTAssertEqual(six, three, "more than three sessions scroll instead of growing the panel")
    }

    func testMusicStripOnlyAddsRoomWhenSomethingPlays() {
        let quiet = HomeLayout.overviewHeight(forestClearance: 100, sessionCount: 1, hasMusic: false, showingFullPlayer: false)
        let strip = HomeLayout.overviewHeight(forestClearance: 100, sessionCount: 1, hasMusic: true, showingFullPlayer: false)
        let full = HomeLayout.overviewHeight(forestClearance: 100, sessionCount: 1, hasMusic: true, showingFullPlayer: true)
        XCTAssertGreaterThan(strip, quiet)
        XCTAssertEqual(full - strip, HomeLayout.fullPlayerHeight - HomeLayout.musicStripHeight - HomeLayout.musicStripTopInset)
    }

    func testLyricsOnlyReplacesSessionsAndUsage() {
        let few = HomeLayout.overviewHeight(forestClearance: 0, sessionCount: 1, hasMusic: true, showingFullPlayer: true, showingLyrics: true)
        let many = HomeLayout.overviewHeight(forestClearance: 0, sessionCount: 3, hasMusic: true, showingFullPlayer: true, showingLyrics: true)
        XCTAssertEqual(few, many, "sessions are hidden while only lyrics show")
        XCTAssertEqual(few, HomeLayout.topPadding + HomeLayout.lyricsHeight + HomeLayout.bottomPadding)
    }

    func testLyricsNeedTheFullPlayer() {
        let strip = HomeLayout.overviewHeight(forestClearance: 0, sessionCount: 1, hasMusic: true, showingFullPlayer: false)
        let stale = HomeLayout.overviewHeight(forestClearance: 0, sessionCount: 1, hasMusic: true, showingFullPlayer: false, showingLyrics: true)
        XCTAssertEqual(strip, stale)
    }

    func testNoSessionsStillLeavesRoomForAShortMessage() {
        let empty = HomeLayout.overviewHeight(forestClearance: 0, sessionCount: 0, hasMusic: false, showingFullPlayer: false)
        XCTAssertGreaterThan(empty, HomeLayout.emptyStateHeight)
    }

    func testElapsedTimeFormatting() {
        let start = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(HomeSessionRow.elapsed(from: start, to: start.addingTimeInterval(134)), "2:14")
        XCTAssertEqual(HomeSessionRow.elapsed(from: start, to: start.addingTimeInterval(3_725)), "1:02:05")
        XCTAssertEqual(HomeSessionRow.elapsed(from: start, to: start.addingTimeInterval(-5)), "0:00")
    }
}

final class FileShelfLayoutTests: XCTestCase {
    func testEmptyShelfIsJustTheDropTargets() {
        let empty = FileShelfView.height(itemCount: 0)
        XCTAssertEqual(empty, FileShelfView.topPadding + FileShelfView.emptyTargetHeight + FileShelfView.bottomPadding)
        XCTAssertLessThan(empty, 100)
    }

    func testShelfGrowsToTwoRowsThenScrolls() {
        let oneRow = FileShelfView.height(itemCount: 3)
        let twoRows = FileShelfView.height(itemCount: 5)
        let many = FileShelfView.height(itemCount: 30)
        XCTAssertEqual(twoRows - oneRow, FileShelfView.tileHeight + FileShelfView.tileSpacing)
        XCTAssertEqual(many, twoRows)
    }

    func testTargetsSlimDownOnceFilesAreShelved() {
        XCTAssertLessThan(FileShelfView.dropZoneBottom(hasItems: true), FileShelfView.dropZoneBottom(hasItems: false))
    }

    @MainActor
    func testShelfAddsNewestFirstWithoutDuplicates() {
        let store = FileShelfStore(storeURL: nil)
        let a = URL(fileURLWithPath: "/tmp/a.txt")
        let b = URL(fileURLWithPath: "/tmp/b.txt")
        store.add([a])
        store.add([b, a])
        XCTAssertEqual(store.items.map(\.name), ["b.txt", "a.txt"])

        store.remove(store.items[0])
        XCTAssertEqual(store.items.map(\.name), ["a.txt"])
        store.clear()
        XCTAssertTrue(store.items.isEmpty)
    }

    @MainActor
    func testDragStateResetsWhenTheDragEnds() {
        let store = FileShelfStore(storeURL: nil)
        store.setDragActive(true, itemCount: 2)
        store.setHoveredZone(.airDrop)
        XCTAssertEqual(store.dragItemCount, 2)
        store.setDragActive(false)
        XCTAssertNil(store.hoveredZone)
        XCTAssertEqual(store.dragItemCount, 0)
    }
}
