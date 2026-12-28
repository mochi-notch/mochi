import AppKit
import CoreGraphics

/// Hides the notch while the front app is full screen on the notch's display (videos, games),
/// when "Hide in Full Screen" is on. Uses only window sizes, which need no permission.
@MainActor
final class FullScreenMonitor {
    static let shared = FullScreenMonitor()

    private weak var panel: NSPanel?
    private var observers: [NSObjectProtocol] = []
    private var recheckTask: Task<Void, Never>?
    private(set) var isHidingPanel = false

    func attach(to panel: NSPanel) {
        self.panel = panel
        guard observers.isEmpty else { return }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleCheck() }
            })
        }
        observers.append(NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        })
        update()
    }

    /// Spaces animate when switching to and from full screen, so look again once they settle.
    private func scheduleCheck() {
        update()
        recheckTask?.cancel()
        recheckTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            self?.update()
        }
    }

    func update() {
        guard let panel else { return }
        let enabled = MochiPreferences.bool(MochiPreferences.hideInFullScreenKey, default: false)
        let shouldHide = enabled && isFrontAppFullScreen(on: panel.screen ?? NSScreen.main)
        guard shouldHide != isHidingPanel else { return }
        isHidingPanel = shouldHide
        NotchPanelManager.shared.setHiddenForFullScreen(shouldHide)
        AnimationVisibility.shared.isHiddenForFullScreen = shouldHide
        panel.ignoresMouseEvents = shouldHide
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            panel.animator().alphaValue = shouldHide ? 0 : 1
        }
    }

    private func isFrontAppFullScreen(on screen: NSScreen?) -> Bool {
        guard let screen,
              let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return false }
        let target = Self.cgRect(for: screen.frame)
        return windows.contains { info in
            guard (info[kCGWindowOwnerPID as String] as? pid_t) == app.processIdentifier,
                  (info[kCGWindowLayer as String] as? Int) == 0,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict) else { return false }
            return Self.covers(bounds, target)
        }
    }

    /// Converts an AppKit screen frame (origin bottom-left) to window-server coordinates (origin top-left).
    static func cgRect(for frame: CGRect) -> CGRect {
        let mainHeight = NSScreen.screens.first?.frame.height ?? frame.height
        return CGRect(x: frame.minX, y: mainHeight - frame.maxY, width: frame.width, height: frame.height)
    }

    nonisolated static func covers(_ window: CGRect, _ screen: CGRect, tolerance: CGFloat = 2) -> Bool {
        abs(window.minX - screen.minX) <= tolerance && abs(window.minY - screen.minY) <= tolerance
            && abs(window.width - screen.width) <= tolerance && abs(window.height - screen.height) <= tolerance
    }
}
