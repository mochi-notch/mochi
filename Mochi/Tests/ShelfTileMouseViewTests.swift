import AppKit
import SwiftUI
import XCTest
@testable import Mochi

@MainActor
final class ShelfTileMouseViewTests: XCTestCase {
    func testModifiersChooseTheKindOfClick() throws {
        var clicks: [ShelfSelection.Click] = []
        let view = ShelfTileMouseView(
            isSelected: false,
            onClick: { clicks.append($0) },
            onDoubleClick: {},
            dragURLs: { [] }
        )
        view.frame = NSRect(x: 0, y: 0, width: 100, height: 66)

        try sendMouse(.leftMouseDown, to: view, at: NSPoint(x: 20, y: 20))
        try sendMouse(.leftMouseUp, to: view, at: NSPoint(x: 20, y: 20))
        XCTAssertEqual(clicks, [.plain])

        try sendMouse(.leftMouseDown, to: view, at: NSPoint(x: 20, y: 20), modifiers: [.command])
        XCTAssertEqual(clicks, [.plain, .toggle])
        try sendMouse(.leftMouseUp, to: view, at: NSPoint(x: 20, y: 20), modifiers: [.command])
        XCTAssertEqual(clicks, [.plain, .toggle])

        try sendMouse(.leftMouseDown, to: view, at: NSPoint(x: 20, y: 20), modifiers: [.shift])
        XCTAssertEqual(clicks, [.plain, .toggle, .range])
        try sendMouse(.leftMouseUp, to: view, at: NSPoint(x: 20, y: 20), modifiers: [.shift])
        XCTAssertEqual(clicks, [.plain, .toggle, .range])

        // Command wins over Shift when both are held.
        try sendMouse(.leftMouseDown, to: view, at: NSPoint(x: 20, y: 20), modifiers: [.command, .shift])
        XCTAssertEqual(clicks, [.plain, .toggle, .range, .toggle])
        try sendMouse(.leftMouseUp, to: view, at: NSPoint(x: 20, y: 20), modifiers: [.command, .shift])
        XCTAssertEqual(clicks, [.plain, .toggle, .range, .toggle])
    }

    func testPlainClickOnASelectedFileWaitsForMouseUp() throws {
        var clicks: [ShelfSelection.Click] = []
        let view = ShelfTileMouseView(
            isSelected: true,
            onClick: { clicks.append($0) },
            onDoubleClick: {},
            dragURLs: { [] }
        )
        view.frame = NSRect(x: 0, y: 0, width: 100, height: 66)

        try sendMouse(.leftMouseDown, to: view, at: NSPoint(x: 20, y: 20))
        XCTAssertTrue(clicks.isEmpty)

        try sendMouse(.leftMouseUp, to: view, at: NSPoint(x: 20, y: 20))
        XCTAssertEqual(clicks, [.plain])

        // Modified clicks on a selected file still fire once on mouse down.
        try sendMouse(.leftMouseDown, to: view, at: NSPoint(x: 20, y: 20), modifiers: [.command])
        XCTAssertEqual(clicks, [.plain, .toggle])
        try sendMouse(.leftMouseUp, to: view, at: NSPoint(x: 20, y: 20), modifiers: [.command])
        XCTAssertEqual(clicks, [.plain, .toggle])

        try sendMouse(.leftMouseDown, to: view, at: NSPoint(x: 20, y: 20), modifiers: [.shift])
        XCTAssertEqual(clicks, [.plain, .toggle, .range])
        try sendMouse(.leftMouseUp, to: view, at: NSPoint(x: 20, y: 20), modifiers: [.shift])
        XCTAssertEqual(clicks, [.plain, .toggle, .range])
    }

    func testDoubleClickOpens() throws {
        var clicks: [ShelfSelection.Click] = []
        var doubleClicks = 0
        let view = ShelfTileMouseView(
            isSelected: true,
            onClick: { clicks.append($0) },
            onDoubleClick: { doubleClicks += 1 },
            dragURLs: { [] }
        )
        view.frame = NSRect(x: 0, y: 0, width: 100, height: 66)

        try sendMouse(.leftMouseDown, to: view, at: NSPoint(x: 20, y: 20), clickCount: 1)
        try sendMouse(.leftMouseUp, to: view, at: NSPoint(x: 20, y: 20), clickCount: 1)
        XCTAssertEqual(clicks, [.plain])
        XCTAssertEqual(doubleClicks, 0)

        try sendMouse(.leftMouseDown, to: view, at: NSPoint(x: 20, y: 20), clickCount: 2)
        XCTAssertEqual(doubleClicks, 1)
        XCTAssertEqual(clicks, [.plain])

        try sendMouse(.leftMouseUp, to: view, at: NSPoint(x: 20, y: 20), clickCount: 2)
        XCTAssertEqual(doubleClicks, 1)
        XCTAssertEqual(clicks, [.plain])

        // Modified double-clicks stay selection gestures instead of opening.
        try sendMouse(.leftMouseDown, to: view, at: NSPoint(x: 20, y: 20), modifiers: [.command], clickCount: 2)
        try sendMouse(.leftMouseUp, to: view, at: NSPoint(x: 20, y: 20), modifiers: [.command], clickCount: 2)
        XCTAssertEqual(doubleClicks, 1)
        XCTAssertEqual(clicks, [.plain, .toggle])
    }

    func testRightClickPassesThrough() throws {
        let view = ShelfTileMouseView(
            isSelected: false,
            onClick: { _ in },
            onDoubleClick: {},
            dragURLs: { [] }
        )
        let window = NSWindow(
            contentRect: NSRect(x: -4000, y: -4000, width: 100, height: 66),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = view
        let point = NSPoint(x: 50, y: 33)

        XCTAssertNil(hitTest(view, at: point, type: .rightMouseDown, window: window))
        XCTAssertNil(hitTest(view, at: point, type: .rightMouseUp, window: window))
        XCTAssertNil(hitTest(view, at: point, type: .rightMouseDragged, window: window))
        XCTAssertNil(hitTest(view, at: point, type: .leftMouseDown, modifiers: [.control], window: window))

        XCTAssertTrue(hitTest(view, at: point, type: .leftMouseDown, window: window) === view)
        XCTAssertTrue(hitTest(view, at: point, type: .leftMouseDown, modifiers: [.command], window: window) === view)
        XCTAssertTrue(hitTest(view, at: point, type: .leftMouseDown, modifiers: [.shift], window: window) === view)
    }

    func testDragStartsAtFourPointThresholdAndSuppressesClickOnSelectedTile() throws {
        let urls = [
            URL(fileURLWithPath: "/tmp/shelf-drag-1.txt"),
            URL(fileURLWithPath: "/tmp/shelf-drag-2.txt"),
            URL(fileURLWithPath: "/tmp/shelf-drag-3.txt"),
            URL(fileURLWithPath: "/tmp/shelf-drag-4.txt"),
            URL(fileURLWithPath: "/tmp/shelf-drag-5.txt"),
        ]
        var clicks: [ShelfSelection.Click] = []
        var capturedDrags: [[NSDraggingItem]] = []
        let view = ShelfTileMouseView(
            isSelected: true,
            onClick: { clicks.append($0) },
            onDoubleClick: {},
            dragURLs: { urls }
        )
        view.frame = NSRect(x: 0, y: 0, width: 100, height: 66)
        view.beginDrag = { items, _ in capturedDrags.append(items) }

        try sendMouse(.leftMouseDown, to: view, at: NSPoint(x: 30, y: 30))
        // Under 4 pt must not start a drag.
        try sendMouse(.leftMouseDragged, to: view, at: NSPoint(x: 33.9, y: 30))
        XCTAssertTrue(capturedDrags.isEmpty)

        // Reaching 4 pt starts the drag and cancels the pending plain click.
        try sendMouse(.leftMouseDragged, to: view, at: NSPoint(x: 34, y: 30))
        XCTAssertEqual(capturedDrags.count, 1)

        // Further movement during the same press does not start another drag.
        try sendMouse(.leftMouseDragged, to: view, at: NSPoint(x: 50, y: 30))
        XCTAssertEqual(capturedDrags.count, 1)

        try sendMouse(.leftMouseUp, to: view, at: NSPoint(x: 50, y: 30))
        XCTAssertTrue(clicks.isEmpty)

        let items = try XCTUnwrap(capturedDrags.first)
        XCTAssertEqual(items.count, urls.count)
        let draggedURLs = items.compactMap { $0.item as? URL }
        XCTAssertEqual(draggedURLs, urls)

        for (index, item) in items.enumerated() {
            XCTAssertEqual(item.draggingFrame.size, NSSize(width: 34, height: 34))
            XCTAssertNotNil(item.imageComponentsProvider?().first?.contents)
            if index > 0 && index < 4 {
                XCTAssertNotEqual(item.draggingFrame.origin, items[index - 1].draggingFrame.origin)
            }
        }
        // First item is centred on the drag pointer (34, 30).
        XCTAssertEqual(items[0].draggingFrame.midX, 34, accuracy: 0.01)
        XCTAssertEqual(items[0].draggingFrame.midY, 30, accuracy: 0.01)
        // Later items past the first few stop offsetting.
        XCTAssertEqual(items[4].draggingFrame.origin, items[3].draggingFrame.origin)
    }

    func testDragFromUnselectedTileReadsUpdatedDragURLsAfterMouseDown() throws {
        let firstURL = URL(fileURLWithPath: "/tmp/shelf-initial.txt")
        let updatedURL = URL(fileURLWithPath: "/tmp/shelf-updated.txt")
        var dragURLReads = 0
        var clicks: [ShelfSelection.Click] = []
        var capturedDrags: [[NSDraggingItem]] = []

        let view = ShelfTileMouseView(
            isSelected: false,
            onClick: { clicks.append($0) },
            onDoubleClick: {},
            dragURLs: {
                dragURLReads += 1
                return [firstURL]
            }
        )
        view.frame = NSRect(x: 0, y: 0, width: 100, height: 66)
        view.beginDrag = { items, _ in capturedDrags.append(items) }

        try sendMouse(.leftMouseDown, to: view, at: NSPoint(x: 20, y: 20))
        XCTAssertEqual(clicks, [.plain])
        XCTAssertEqual(dragURLReads, 0)

        // Simulate SwiftUI calling updateNSView between mouseDown and mouseDragged.
        view.isSelected = true
        view.dragURLs = {
            dragURLReads += 1
            return [updatedURL]
        }

        try sendMouse(.leftMouseDragged, to: view, at: NSPoint(x: 25, y: 20))
        XCTAssertEqual(dragURLReads, 1)
        XCTAssertEqual(capturedDrags.count, 1)
        XCTAssertEqual(capturedDrags[0].compactMap { $0.item as? URL }, [updatedURL])

        try sendMouse(.leftMouseUp, to: view, at: NSPoint(x: 25, y: 20))
        XCTAssertEqual(clicks, [.plain])
    }

    func testEmptyDragURLsStartsNothing() throws {
        var dragURLReads = 0
        var started = false
        let view = ShelfTileMouseView(
            isSelected: false,
            onClick: { _ in },
            onDoubleClick: {},
            dragURLs: {
                dragURLReads += 1
                return []
            }
        )
        view.frame = NSRect(x: 0, y: 0, width: 100, height: 66)
        view.beginDrag = { _, _ in started = true }

        try sendMouse(.leftMouseDown, to: view, at: NSPoint(x: 10, y: 10))
        try sendMouse(.leftMouseDragged, to: view, at: NSPoint(x: 20, y: 10))
        try sendMouse(.leftMouseDragged, to: view, at: NSPoint(x: 30, y: 10))
        try sendMouse(.leftMouseUp, to: view, at: NSPoint(x: 30, y: 10))

        XCTAssertFalse(started)
        XCTAssertEqual(dragURLReads, 1)
    }

    func testFocusAndAccessibilityConfiguration() throws {
        let view = ShelfTileMouseView(
            isSelected: false,
            onClick: { _ in },
            onDoubleClick: {},
            dragURLs: { [] }
        )
        let event = try mouseEvent(.leftMouseDown, at: .zero)
        XCTAssertTrue(view.acceptsFirstMouse(for: event))
        XCTAssertFalse(view.acceptsFirstResponder)
        XCTAssertFalse(view.isAccessibilityElement())
    }

    func testShelfTileKeepsMouseViewInstanceWhenSelectionChanges() throws {
        let store = FileShelfStore(storeURL: nil)
        let queue = ShelfConversionQueue(store: store, convert: { _, _, _ in throw CancellationError() })
        let photoURL = URL(fileURLWithPath: "/tmp/shelf-tile-identity.png")
        let audioURL = URL(fileURLWithPath: "/tmp/shelf-tile-identity.wav")
        store.add([photoURL, audioURL])
        let photoItem = try XCTUnwrap(store.items.first { $0.url == photoURL.standardizedFileURL })
        let audioItem = try XCTUnwrap(store.items.first { $0.url == audioURL.standardizedFileURL })

        let hostingView = NSHostingView(rootView: ShelfTile(item: photoItem, store: store, queue: queue))
        let window = NSWindow(
            contentRect: NSRect(x: -4000, y: -4000, width: 120, height: 80),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = hostingView
        hostingView.frame = NSRect(x: 0, y: 0, width: 120, height: 80)
        hostingView.layoutSubtreeIfNeeded()

        let initialMouseView = try XCTUnwrap(findMouseView(in: hostingView))

        // Select just the photo (Convert action enabled).
        store.selection.select([photoItem.id])
        pumpMainRunLoop(hostingView)
        XCTAssertTrue(findMouseView(in: hostingView) === initialMouseView, "Replaced mouse view after selecting photo")
        XCTAssertTrue(initialMouseView.isSelected)

        // Change selection to mixed kinds (Convert action disabled/removed).
        store.selection.select([photoItem.id, audioItem.id])
        pumpMainRunLoop(hostingView)
        XCTAssertTrue(findMouseView(in: hostingView) === initialMouseView, "Replaced mouse view after mixed-kind selection")

        // Turn format choice on and off (Convert action hidden/shown).
        store.selection.select([photoItem.id])
        store.selection.isChoosingFormat = true
        pumpMainRunLoop(hostingView)
        XCTAssertTrue(findMouseView(in: hostingView) === initialMouseView, "Replaced mouse view after enabling format choice")

        store.selection.isChoosingFormat = false
        pumpMainRunLoop(hostingView)
        XCTAssertTrue(findMouseView(in: hostingView) === initialMouseView, "Replaced mouse view after disabling format choice")
    }

    func testDragSourceStaysAliveUntilDraggingSessionEnds() throws {
        weak var weakView: ShelfTileMouseView?
        weak var capturedSource: NSDraggingSource?
        let fileURL = URL(fileURLWithPath: "/tmp/shelf-drag-retention.txt")

        try autoreleasepool {
            let view = ShelfTileMouseView(
                isSelected: true,
                onClick: { _ in },
                onDoubleClick: {},
                dragURLs: { [fileURL] }
            )
            view.frame = NSRect(x: 0, y: 0, width: 100, height: 66)
            view.dragSessionStarter = { _, _, source in
                capturedSource = source
            }
            weakView = view

            try sendMouse(.leftMouseDown, to: view, at: NSPoint(x: 20, y: 20))
            try sendMouse(.leftMouseDragged, to: view, at: NSPoint(x: 30, y: 20))
        }

        XCTAssertNotNil(weakView, "Drag source must stay alive while dragging session is active")
        try autoreleasepool {
            let source = try XCTUnwrap(capturedSource)
            source.draggingSession?(NSDraggingSession(), endedAt: .zero, operation: .copy)
        }
        XCTAssertNil(weakView, "Drag source must be released once dragging session ends")
    }

    private func findMouseView(in view: NSView) -> ShelfTileMouseView? {
        if let mouseView = view as? ShelfTileMouseView {
            return mouseView
        }
        for subview in view.subviews {
            if let found = findMouseView(in: subview) {
                return found
            }
        }
        return nil
    }

    private func pumpMainRunLoop(_ view: NSView) {
        RunLoop.main.run(until: Date())
        view.layoutSubtreeIfNeeded()
    }

    private func sendMouse(
        _ type: NSEvent.EventType,
        to view: ShelfTileMouseView,
        at point: NSPoint,
        modifiers: NSEvent.ModifierFlags = [],
        clickCount: Int = 1
    ) throws {
        let event = try mouseEvent(type, at: point, modifiers: modifiers, clickCount: clickCount)
        switch type {
        case .leftMouseDown: view.mouseDown(with: event)
        case .leftMouseDragged: view.mouseDragged(with: event)
        case .leftMouseUp: view.mouseUp(with: event)
        default: XCTFail("Unsupported event type: \(type)")
        }
    }

    private func hitTest(
        _ view: ShelfTileMouseView,
        at point: NSPoint,
        type: NSEvent.EventType,
        modifiers: NSEvent.ModifierFlags = [],
        window: NSWindow
    ) -> NSView? {
        guard let event = NSEvent.mouseEvent(
            with: type,
            location: point,
            modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        ) else {
            XCTFail("Could not create mouse event")
            return nil
        }
        NSApp.postEvent(event, atStart: true)
        guard let current = NSApp.nextEvent(
            matching: NSEvent.EventTypeMask(type: type),
            until: Date(),
            inMode: .default,
            dequeue: true
        ) else {
            XCTFail("Could not dequeue mouse event \(type)")
            return nil
        }
        XCTAssertTrue(NSApp.currentEvent === current, "Expected NSApp.currentEvent to be \(type)")
        return view.hitTest(point)
    }

    private func mouseEvent(
        _ type: NSEvent.EventType,
        at point: NSPoint,
        modifiers: NSEvent.ModifierFlags = [],
        clickCount: Int = 1,
        windowNumber: Int = 0
    ) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(
            with: type,
            location: point,
            modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: clickCount,
            pressure: 1
        ))
    }
}
