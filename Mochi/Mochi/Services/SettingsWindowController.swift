import AppKit
import SwiftUI

/// Mochi's settings live in their own window, with a sidebar of panes like System Settings.
@MainActor final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowController()
    private var window: NSWindow?

    func show(pane: SettingsPane? = nil) {
        if let pane { SettingsNavigation.shared.select(pane) }
        let window = window ?? makeWindow()
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func makeWindow() -> NSWindow {
        let window = SettingsWindow(
            contentRect: NSRect(x: 0, y: 0, width: 780, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = String(localized: "Settings")
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentViewController = NSHostingController(rootView: SettingsWindowView())
        window.toolbar = NSToolbar(identifier: "MochiSettingsToolbar")
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .automatic
        window.minSize = NSSize(width: 700, height: 460)
        window.setContentSize(NSSize(width: 780, height: 600))
        window.center()
        window.setFrameAutosaveName("MochiSettingsWindow")
        return window
    }

    func windowWillClose(_ notification: Notification) {
        // The next open starts fresh on the same pane, without stale sub-pages.
        SettingsNavigation.shared.path = []
    }
}

/// Mochi has no menu bar of its own, so the window handles ⌘W itself.
private final class SettingsWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, event.charactersIgnoringModifiers == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
