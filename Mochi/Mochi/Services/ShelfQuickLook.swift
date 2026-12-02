import AppKit
import Quartz

/// Space-bar Quick Look for files on the shelf. `NotchPanel` hands the shared preview panel to this object.
@MainActor
final class ShelfQuickLook: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = ShelfQuickLook()

    private var urls: [URL] = []
    private var index = 0

    private override init() {
        super.init()
    }

    private var isPanelVisible: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
    }

    /// Whether the Quick Look panel is on screen.
    var isShowing: Bool { isPanelVisible }

    /// Opens Quick Look on `urls[index]`, or closes it when it's already open.
    func toggle(urls: [URL], index: Int) {
        if isPanelVisible {
            QLPreviewPanel.shared().orderOut(nil)
            return
        }
        guard urls.indices.contains(index) else { return }
        self.urls = urls
        self.index = index
        // The app is an accessory (LSUIElement) app; Quick Look needs it active to take the keyboard.
        NSApp.activate()
        let panel = QLPreviewPanel.shared()
        panel?.dataSource = self
        panel?.delegate = self
        panel?.reloadData()
        panel?.currentPreviewItemIndex = index
        panel?.makeKeyAndOrderFront(nil)
    }

    /// Points an open Quick Look panel at another file.
    func update(urls: [URL], index: Int) {
        guard isPanelVisible, urls.indices.contains(index) else { return }
        self.urls = urls
        self.index = index
        let panel = QLPreviewPanel.shared()
        panel?.reloadData()
        panel?.currentPreviewItemIndex = index
    }

    // MARK: QLPreviewPanelDataSource

    // Quick Look calls these on the main thread, like any other AppKit data source.
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        urls.count
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        guard urls.indices.contains(index) else { return nil }
        return urls[index] as NSURL
    }
}
