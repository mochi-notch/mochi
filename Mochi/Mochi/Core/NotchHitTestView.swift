import AppKit

final class NotchHitTestView: NSView {
    weak var panelManager: NotchPanelManager?
    private var collapsedHoverTrackingArea: NSTrackingArea?
    private var expandedPanelTrackingArea: NSTrackingArea?

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let window, let manager = panelManager else { return nil }
        let screenPoint = window.convertPoint(toScreen: convert(point, to: nil))
        let activeRect = manager.isExpanded ? manager.interactivePanelRect : manager.activeCollapsedRect
        guard activeRect.contains(screenPoint) else { return nil }
        return super.hitTest(point)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        registerForDraggedTypes([.fileURL])
        updateTrackingAreas()
    }

    // MARK: File drops (the Files tab's shelf and AirDrop targets)

    private func fileURLs(from info: NSDraggingInfo) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
    }

    /// AirDrop is the right-hand target, only while the Files tab is showing; anywhere else keeps the file.
    private func dropZone(for info: NSDraggingInfo) -> FileShelfStore.DropZone {
        guard let window, let manager = panelManager, manager.isExpanded else { return .shelf }
        let point = window.convertPoint(toScreen: info.draggingLocation)
        let panel = manager.panelRect
        let hasItems = !FileShelfStore.shared.items.isEmpty
        // A little slack below the targets so a drop right on their bottom edge still counts.
        let targetsBottom = panel.maxY - manager.notchSize.height * manager.panelScale
            - (FileShelfView.dropZoneBottom(hasItems: hasItems) + 8) * manager.panelScale
        return point.x > panel.midX && point.y >= targetsBottom ? .airDrop : .shelf
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let urls = fileURLs(from: sender)
        guard !urls.isEmpty else { return [] }
        NotificationCenter.default.post(name: .mochiFileDragEntered, object: nil)
        panelManager?.expand()
        FileShelfStore.shared.setDragActive(true, itemCount: urls.count)
        FileShelfStore.shared.setHoveredZone(dropZone(for: sender))
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        FileShelfStore.shared.setHoveredZone(dropZone(for: sender))
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        FileShelfStore.shared.setDragActive(false)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = fileURLs(from: sender)
        guard !urls.isEmpty else { return false }
        FileShelfStore.shared.handleDrop(urls, zone: dropZone(for: sender))
        HapticService.shared.playConfirm()
        UISoundService.shared.play(.fileDropped)
        return true
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        FileShelfStore.shared.setDragActive(false)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        updateCollapsedHoverTrackingArea()
        updateExpandedPanelTrackingArea()
    }

    private func updateCollapsedHoverTrackingArea() {
        if let collapsedHoverTrackingArea {
            removeTrackingArea(collapsedHoverTrackingArea)
            self.collapsedHoverTrackingArea = nil
        }

        guard let window, let manager = panelManager else { return }
        guard manager.notchSize != .zero else { return }
        let screenRect = manager.collapsedTrackingRect
        guard !screenRect.isEmpty else { return }

        let viewRect = convert(window.convertFromScreen(screenRect), from: nil)
        let trackingArea = NSTrackingArea(
            rect: viewRect,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .enabledDuringMouseDrag],
            owner: self
        )
        addTrackingArea(trackingArea)
        collapsedHoverTrackingArea = trackingArea
    }

    private func updateExpandedPanelTrackingArea() {
        if let expandedPanelTrackingArea {
            removeTrackingArea(expandedPanelTrackingArea)
            self.expandedPanelTrackingArea = nil
        }

        guard let window, let manager = panelManager else { return }
        guard manager.isExpanded, AppSettings.expandOnHover else { return }
        let screenRect = manager.interactivePanelRect
        guard !screenRect.isEmpty else { return }

        let viewRect = convert(window.convertFromScreen(screenRect), from: nil)
        let trackingArea = NSTrackingArea(
            rect: viewRect,
            options: [.mouseEnteredAndExited, .activeAlways],
            owner: self
        )
        addTrackingArea(trackingArea)
        expandedPanelTrackingArea = trackingArea
    }

    override func mouseEntered(with event: NSEvent) {
        if event.trackingArea === expandedPanelTrackingArea {
            panelManager?.handleExpandedPanelHoverEntered()
            return
        }
        forwardMouseLocation(event)
    }

    override func mouseMoved(with event: NSEvent) {
        forwardMouseLocation(event)
    }

    override func mouseExited(with event: NSEvent) {
        if event.trackingArea === expandedPanelTrackingArea {
            panelManager?.handleExpandedPanelHoverExited()
            return
        }
        panelManager?.handleCollapsedHoverExited()
    }

    private func forwardMouseLocation(_ event: NSEvent) {
        guard let window, let manager = panelManager else { return }
        manager.handleMouseLocationChanged(window.convertPoint(toScreen: event.locationInWindow))
    }
}
