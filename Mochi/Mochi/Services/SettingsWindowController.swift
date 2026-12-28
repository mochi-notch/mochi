import AppKit
import SwiftUI

/// Mochi's settings live in their own window, with a sidebar of panes like System Settings.
@MainActor final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowController()
    private(set) var window: NSWindow?
    private let navigation: SettingsNavigation
    private let rootView: () -> AnyView
    private let frameAutosaveName: String?
    private let isAppActive: () -> Bool
    private let present: (NSWindow) -> Void

    init(
        navigation: SettingsNavigation = .shared,
        rootView: @escaping () -> AnyView = { AnyView(SettingsWindowView()) },
        frameAutosaveName: String? = "MochiSettingsWindow",
        isAppActive: @escaping () -> Bool = { NSApp.isActive },
        present: @escaping (NSWindow) -> Void = { window in
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    ) {
        self.navigation = navigation
        self.rootView = rootView
        self.frameAutosaveName = frameAutosaveName
        self.isAppActive = isAppActive
        self.present = present
    }

    // The isolated-deinit back-deploy shim aborts on macOS 15; this deinit only releases stored properties.
    nonisolated deinit {}

    func show(pane: SettingsPane? = nil) {
        if let pane { navigation.select(pane) }
        let isReopening = window != nil && !navigation.isWindowVisible
        // Set before building or showing, so the views know they can be seen.
        navigation.isWindowVisible = true
        // An inactive app announces a reopen by becoming active; an active one needs telling.
        if isReopening, isAppActive() { navigation.activeReopenCount += 1 }
        let window = window ?? makeWindow()
        self.window = window
        present(window)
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
        window.contentViewController = NSHostingController(rootView: rootView())
        window.toolbar = NSToolbar(identifier: "MochiSettingsToolbar")
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .automatic
        window.minSize = NSSize(width: 700, height: 460)
        window.setContentSize(NSSize(width: 780, height: 600))
        window.center()
        if let frameAutosaveName { window.setFrameAutosaveName(frameAutosaveName) }
        return window
    }

    func windowWillClose(_ notification: Notification) {
        // Ends any text editing, so fields that save on losing focus do.
        (notification.object as? NSWindow)?.makeFirstResponder(nil)
        // The window and its views are kept, so they have to be told nobody can see them.
        navigation.isWindowVisible = false
        // The next open starts fresh on the same pane, without stale sub-pages.
        navigation.path = []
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

extension View {
    /// Holds looping animations still while the Settings window is closed.
    func pausedWhileSettingsClosed(_ navigation: SettingsNavigation) -> some View {
        environment(\.isAnimationPaused, !navigation.isWindowVisible)
    }

    /// Runs `action` when the window holding this view closes. A kept window keeps its views,
    /// so `onDisappear` doesn't fire for it.
    func onWindowClose(perform action: @escaping () -> Void) -> some View {
        background(WindowCloseObserver(action: action).frame(width: 0, height: 0))
    }
}

private struct WindowCloseObserver: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.action = action
        return view
    }

    func updateNSView(_ nsView: ObserverView, context: Context) {
        nsView.action = action
    }

    final class ObserverView: NSView {
        var action: () -> Void = {}

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
            if let newWindow {
                center.addObserver(self, selector: #selector(windowWillClose), name: NSWindow.willCloseNotification, object: newWindow)
            }
        }

        @objc private func windowWillClose() {
            // Commit the field being typed in before the action reads it.
            window?.makeFirstResponder(nil)
            action()
        }
    }
}
