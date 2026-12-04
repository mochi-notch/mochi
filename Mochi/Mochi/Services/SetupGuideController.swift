import AppKit
import SwiftUI

@MainActor final class SetupGuideController: NSObject, NSWindowDelegate {
    static let shared = SetupGuideController()
    private var window: NSWindow?

    func show() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 620),
            styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Set Up Mochi"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = NSHostingView(rootView: SetupGuideView(finish: { [weak self] in self?.finish() }))
        window.center()
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func finish() {
        UserDefaults.standard.set(true, forKey: OnboardingState.completedKey)
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        // Closing is an explicit skip, not a reason to interrupt every future launch.
        UserDefaults.standard.set(true, forKey: OnboardingState.completedKey)
        window = nil
    }
}
