import AppKit
import Combine
import SwiftUI
import XCTest
@testable import Mochi

final class ShelfSelectionTests: XCTestCase {
    private let a = UUID()
    private let b = UUID()
    private let c = UUID()
    private let d = UUID()
    private var order: [UUID] { [a, b, c, d] }

    func testPlainClickReplacesAndToggleAddsAndRemoves() {
        var selection = ShelfSelection()

        selection.click(a, .plain, order: order)
        XCTAssertEqual(selection.ids, [a])
        XCTAssertEqual(selection.cursor, a)

        selection.click(b, .plain, order: order)
        XCTAssertEqual(selection.ids, [b])
        XCTAssertEqual(selection.cursor, b)

        selection.click(d, .toggle, order: order)
        XCTAssertEqual(selection.ids, [b, d])
        XCTAssertEqual(selection.cursor, d)

        selection.click(a, .toggle, order: order)
        XCTAssertEqual(selection.ids, [a, b, d])
        XCTAssertEqual(selection.cursor, a)

        // Removing the cursor moves it to the first file still selected in order.
        selection.click(a, .toggle, order: order)
        XCTAssertEqual(selection.ids, [b, d])
        XCTAssertEqual(selection.cursor, b)

        // Removing a non-cursor file keeps the cursor where it is.
        selection.click(d, .toggle, order: order)
        XCTAssertEqual(selection.ids, [b])
        XCTAssertEqual(selection.cursor, b)

        selection.click(b, .toggle, order: order)
        XCTAssertTrue(selection.ids.isEmpty)
        XCTAssertNil(selection.cursor)
    }

    func testRangeRunsFromTheLastClickInEitherDirection() {
        var selection = ShelfSelection()
        selection.click(b, .plain, order: order)

        selection.click(d, .range, order: order)
        XCTAssertEqual(selection.ids, [b, c, d])
        XCTAssertEqual(selection.cursor, b)

        // Re-measures from the same cursor in the opposite direction and replaces.
        selection.click(a, .range, order: order)
        XCTAssertEqual(selection.ids, [a, b])
        XCTAssertEqual(selection.cursor, b)

        selection.click(c, .range, order: order)
        XCTAssertEqual(selection.ids, [b, c])
        XCTAssertEqual(selection.cursor, b)

        selection.click(b, .range, order: order)
        XCTAssertEqual(selection.ids, [b])
        XCTAssertEqual(selection.cursor, b)

        // Adding via toggle moves the cursor so the next range measures from it.
        selection.click(d, .toggle, order: order)
        selection.click(a, .range, order: order)
        XCTAssertEqual(selection.ids, [a, b, c, d])
        XCTAssertEqual(selection.cursor, d)
    }

    func testRangeWithNothingSelectedSelectsThatFile() {
        var selection = ShelfSelection()
        selection.click(c, .range, order: order)
        XCTAssertEqual(selection.ids, [c])
        XCTAssertEqual(selection.cursor, c)

        // Cursor no longer in order also acts as a plain click.
        var stale = ShelfSelection()
        stale.select([UUID()])
        stale.click(c, .range, order: order)
        XCTAssertEqual(stale.ids, [c])
        XCTAssertEqual(stale.cursor, c)
    }

    func testMoveStartsAtTheFirstFileAndStopsAtTheEnds() {
        var selection = ShelfSelection()

        selection.move(by: 1, order: [])
        XCTAssertTrue(selection.ids.isEmpty)
        XCTAssertNil(selection.cursor)

        selection.move(by: 1, order: order)
        XCTAssertEqual(selection.ids, [a])
        XCTAssertEqual(selection.cursor, a)

        selection.clear()
        selection.move(by: -1, order: order)
        XCTAssertEqual(selection.ids, [a])
        XCTAssertEqual(selection.cursor, a)

        selection.move(by: -1, order: order)
        XCTAssertEqual(selection.ids, [a])
        XCTAssertEqual(selection.cursor, a)

        selection.move(by: 1, order: order)
        XCTAssertEqual(selection.ids, [b])
        XCTAssertEqual(selection.cursor, b)

        selection.move(by: 10, order: order)
        XCTAssertEqual(selection.ids, [d])
        XCTAssertEqual(selection.cursor, d)

        selection.move(by: 1, order: order)
        XCTAssertEqual(selection.ids, [d])
        XCTAssertEqual(selection.cursor, d)

        // Moving from a multi-selection ends as a single selection from the cursor.
        selection.select([b, c])
        selection.move(by: 1, order: order)
        XCTAssertEqual(selection.ids, [c])
        XCTAssertEqual(selection.cursor, c)
    }

    func testStepBackLeavesFormatChoiceThenSelection() {
        var selection = ShelfSelection()
        selection.click(a, .plain, order: order)
        selection.isChoosingFormat = true

        XCTAssertTrue(selection.stepBack())
        XCTAssertFalse(selection.isChoosingFormat)
        XCTAssertEqual(selection.ids, [a])
        XCTAssertEqual(selection.cursor, a)

        XCTAssertTrue(selection.stepBack())
        XCTAssertFalse(selection.isChoosingFormat)
        XCTAssertTrue(selection.ids.isEmpty)
        XCTAssertNil(selection.cursor)

        XCTAssertFalse(selection.stepBack())
    }

    func testChangingTheSelectionLeavesFormatChoice() {
        var selection = ShelfSelection()

        selection.click(a, .plain, order: order)
        selection.isChoosingFormat = true
        selection.click(b, .plain, order: order)
        XCTAssertFalse(selection.isChoosingFormat)

        selection.isChoosingFormat = true
        selection.click(c, .toggle, order: order)
        XCTAssertFalse(selection.isChoosingFormat)

        selection.isChoosingFormat = true
        selection.click(d, .range, order: order)
        XCTAssertFalse(selection.isChoosingFormat)

        selection.isChoosingFormat = true
        selection.move(by: -1, order: order)
        XCTAssertFalse(selection.isChoosingFormat)

        selection.isChoosingFormat = true
        selection.select([a, b])
        XCTAssertFalse(selection.isChoosingFormat)

        selection.isChoosingFormat = true
        selection.clear()
        XCTAssertFalse(selection.isChoosingFormat)
    }

    func testActingOnAnUnselectedFileIgnoresTheSelection() {
        var selection = ShelfSelection()
        selection.select([a, b])

        XCTAssertEqual(selection.targets(for: a), [a, b])
        XCTAssertEqual(selection.targets(for: b), [a, b])
        XCTAssertEqual(selection.targets(for: c), [c])

        selection.clear()
        XCTAssertEqual(selection.targets(for: c), [c])
    }

    @MainActor
    func testRemovingFilesPrunesTheSelection() {
        let store = FileShelfStore(storeURL: nil)
        let urlA = URL(fileURLWithPath: "/tmp/shelf-sel-a.txt")
        let urlB = URL(fileURLWithPath: "/tmp/shelf-sel-b.txt")
        let urlC = URL(fileURLWithPath: "/tmp/shelf-sel-c.txt")
        store.add([urlA, urlB, urlC])
        let items = store.items
        XCTAssertEqual(items.count, 3)

        let first = items[0]
        let second = items[1]
        let third = items[2]

        store.selection.select([first.id, second.id])
        store.selection.isChoosingFormat = true

        // Removing an unselected item changes nothing and must not publish selection.
        var publications = 0
        let cancellable = store.$selection.dropFirst().sink { _ in publications += 1 }
        defer { cancellable.cancel() }

        store.remove(third)
        XCTAssertEqual(publications, 0)
        XCTAssertEqual(store.selection.ids, [first.id, second.id])
        XCTAssertEqual(store.selection.cursor, first.id)
        XCTAssertTrue(store.selection.isChoosingFormat)

        // Removing the cursor moves it to the first remaining selected item and keeps isChoosingFormat.
        store.remove(ids: [first.id])
        XCTAssertEqual(publications, 1)
        XCTAssertEqual(store.selection.ids, [second.id])
        XCTAssertEqual(store.selection.cursor, second.id)
        XCTAssertTrue(store.selection.isChoosingFormat)

        // Re-adding the selected file assigns a new id, pruning the old one and resetting isChoosingFormat.
        store.add([second.url])
        XCTAssertEqual(publications, 2)
        XCTAssertTrue(store.selection.ids.isEmpty)
        XCTAssertNil(store.selection.cursor)
        XCTAssertFalse(store.selection.isChoosingFormat)

        // Clearing the shelf also prunes the selection and resets isChoosingFormat.
        let current = store.items[0]
        store.selection.select([current.id])
        store.selection.isChoosingFormat = true
        store.clear()
        XCTAssertTrue(store.selection.ids.isEmpty)
        XCTAssertNil(store.selection.cursor)
        XCTAssertFalse(store.selection.isChoosingFormat)
    }

    @MainActor
    func testFormatChoiceResetsWhenHeaderStopsChoosingAfterDriveEject() throws {
        var mounted = true
        let notifications = NotificationCenter()
        let store = FileShelfStore(
            storeURL: nil,
            isVolumeMounted: { _ in mounted },
            workspaceNotifications: notifications
        )
        let queue = ShelfConversionQueue(store: store, convert: { _, _, _ in throw CancellationError() })

        let driveFile = URL(fileURLWithPath: "/Volumes/TestDrive/photo.png").standardizedFileURL
        store.add([driveFile])
        let item = try XCTUnwrap(store.items.first)
        store.selection.select([item.id])
        store.selection.isChoosingFormat = true

        let hostingView = NSHostingView(rootView: FileShelfView(store: store, queue: queue))
        let window = NSWindow(
            contentRect: NSRect(x: -4000, y: -4000, width: 360, height: 220),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = hostingView
        hostingView.frame = NSRect(x: 0, y: 0, width: 360, height: 220)
        hostingView.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date())
        hostingView.layoutSubtreeIfNeeded()

        XCTAssertTrue(store.selection.isChoosingFormat)

        // Simulate ejecting the drive while format choice is open.
        mounted = false
        notifications.post(name: NSWorkspace.didUnmountNotification, object: nil)
        RunLoop.main.run(until: Date())
        hostingView.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date())

        XCTAssertFalse(store.isAvailable(item))
        XCTAssertFalse(store.selection.isChoosingFormat)
    }
}
