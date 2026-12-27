import AppKit
import SwiftUI

/// AppKit overlay for a shelf tile: handles plain/⌘/⇧ clicks, double-click, and multi-file drag-out.
/// SwiftUI's `onDrag` carries only one file on macOS 15, so tile mouse handling lives here.
struct ShelfTileMouseArea: NSViewRepresentable {
    var isSelected: Bool
    var onClick: (ShelfSelection.Click) -> Void
    var onDoubleClick: () -> Void
    var dragURLs: () -> [URL]

    func makeNSView(context: Context) -> ShelfTileMouseView {
        ShelfTileMouseView(
            isSelected: isSelected,
            onClick: onClick,
            onDoubleClick: onDoubleClick,
            dragURLs: dragURLs
        )
    }

    func updateNSView(_ view: ShelfTileMouseView, context: Context) {
        view.isSelected = isSelected
        view.onClick = onClick
        view.onDoubleClick = onDoubleClick
        view.dragURLs = dragURLs
    }
}

final class ShelfTileMouseView: NSView, NSDraggingSource {
    static let dragThreshold: CGFloat = 4
    static let dragIconSize: CGFloat = 34
    static let dragStackOffset: CGFloat = 4
    static let maxStackedIcons = 4

    var isSelected: Bool
    var onClick: (ShelfSelection.Click) -> Void
    var onDoubleClick: () -> Void
    var dragURLs: () -> [URL]

    /// Replaces `beginDraggingSession` in tests so drag items can be inspected without a live drag loop.
    var beginDrag: (([NSDraggingItem], NSEvent) -> Void)?
    /// Replaces the OS `beginDraggingSession` call in tests while exercising source retention.
    var dragSessionStarter: (([NSDraggingItem], NSEvent, NSDraggingSource) -> Void)?

    private var mouseDownPoint: NSPoint?
    private var pendingPlainClick = false
    private var didStartDrag = false
    // Keep the dragging source alive if the panel closes and removes this view mid-drag.
    private var dragRetention: ShelfTileMouseView?

    init(
        isSelected: Bool = false,
        onClick: @escaping (ShelfSelection.Click) -> Void = { _ in },
        onDoubleClick: @escaping () -> Void = {},
        dragURLs: @escaping () -> [URL] = { [] }
    ) {
        self.isSelected = isSelected
        self.onClick = onClick
        self.onDoubleClick = onDoubleClick
        self.dragURLs = dragURLs
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func isAccessibilityElement() -> Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Pass right-clicks and Control-clicks through so SwiftUI's context menu opens.
        if let event = NSApp.currentEvent {
            switch event.type {
            case .rightMouseDown, .rightMouseUp, .rightMouseDragged:
                return nil
            case .leftMouseDown where event.modifierFlags.contains(.control):
                return nil
            default:
                break
            }
        }
        return super.hitTest(point)
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = nil
        pendingPlainClick = false
        didStartDrag = false

        let click = Self.clickKind(for: event.modifierFlags)
        if click == .plain && event.clickCount == 2 {
            onDoubleClick()
            return
        }

        mouseDownPoint = convert(event.locationInWindow, from: nil)
        switch click {
        case .plain:
            // Unselected clicks fire immediately so a drag that follows carries the new selection.
            if isSelected {
                pendingPlainClick = true
            } else {
                onClick(.plain)
            }
        case .toggle, .range:
            onClick(click)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint else { return }
        let current = convert(event.locationInWindow, from: nil)
        guard hypot(current.x - start.x, current.y - start.y) >= Self.dragThreshold else { return }

        // Clear before calling dragURLs so we evaluate the drag threshold only once per press.
        mouseDownPoint = nil
        let urls = dragURLs()
        guard !urls.isEmpty else { return }

        didStartDrag = true
        pendingPlainClick = false
        let items = Self.makeDraggingItems(for: urls, centeredAt: current)
        if let beginDrag {
            beginDrag(items, event)
        } else {
            dragRetention = self
            if let dragSessionStarter {
                dragSessionStarter(items, event, self)
            } else {
                beginDraggingSession(with: items, event: event, source: self)
            }
        }
    }

    override func mouseUp(with event: NSEvent) {
        let shouldReportPlainClick = pendingPlainClick && !didStartDrag
        mouseDownPoint = nil
        pendingPlainClick = false
        didStartDrag = false

        if shouldReportPlainClick {
            onClick(.plain)
        }
    }

    func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        // Originals are never moved or deleted; drags only ever copy.
        .copy
    }

    func draggingSession(
        _ session: NSDraggingSession,
        endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        dragRetention = nil
    }

    static func clickKind(for modifierFlags: NSEvent.ModifierFlags) -> ShelfSelection.Click {
        if modifierFlags.contains(.command) { return .toggle }
        if modifierFlags.contains(.shift) { return .range }
        return .plain
    }

    static func makeDraggingItems(for urls: [URL], centeredAt point: NSPoint) -> [NSDraggingItem] {
        let size = NSSize(width: dragIconSize, height: dragIconSize)
        return urls.enumerated().map { index, url in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let sharedIcon = NSWorkspace.shared.icon(forFile: url.path)
            let icon = (sharedIcon.copy() as? NSImage) ?? sharedIcon
            icon.size = size
            let step = CGFloat(min(index, maxStackedIcons - 1)) * dragStackOffset
            let origin = NSPoint(
                x: point.x - dragIconSize / 2 + step,
                y: point.y - dragIconSize / 2 - step
            )
            item.setDraggingFrame(NSRect(origin: origin, size: size), contents: icon)
            return item
        }
    }
}
