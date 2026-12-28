import AppKit
import Observation
import SwiftUI

/// Tracks whether anyone can see the panel, so its looping animations can pause while the
/// display sleeps or the panel window is fully occluded, and whether the Mac is idle, so
/// background polling can wait until it wakes. Posts `.mochiDidWake` when the display or the
/// system wakes.
@MainActor
@Observable
final class AnimationVisibility {
    static let shared = AnimationVisibility()

    // The isolated-deinit back-deploy shim aborts on macOS 15; this deinit only releases stored properties.
    nonisolated deinit {}

    private(set) var isDisplayAsleep = false
    private(set) var isSystemAsleep = false
    private(set) var isPanelOccluded = false

    var isHiddenForFullScreen = false
    var isPaused: Bool { isIdleForBackgroundWork || isPanelOccluded || isHiddenForFullScreen }
    /// True while nobody is at the Mac, so scheduled refreshes can be skipped until `.mochiDidWake`.
    var isIdleForBackgroundWork: Bool { isDisplayAsleep || isSystemAsleep }

    private var isWindowVisible: @MainActor (NSWindow) -> Bool = AnimationVisibility.isOnScreen

    func start(
        observing panel: NSWindow,
        workspaceNotificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        notificationCenter: NotificationCenter = .default,
        isWindowVisible: @escaping @MainActor (NSWindow) -> Bool = AnimationVisibility.isOnScreen
    ) {
        self.isWindowVisible = isWindowVisible
        updateOcclusion(of: panel)

        workspaceNotificationCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.isDisplayAsleep = true }
        }
        workspaceNotificationCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isDisplayAsleep = false
                self?.isSystemAsleep = false
                notificationCenter.post(name: .mochiDidWake, object: nil)
            }
        }
        workspaceNotificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.isSystemAsleep = true }
        }
        workspaceNotificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isSystemAsleep = false
                notificationCenter.post(name: .mochiDidWake, object: nil)
            }
        }
        notificationCenter.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification,
            object: panel,
            queue: .main
        ) { [weak self, weak panel] _ in
            MainActor.assumeIsolated {
                guard let panel else { return }
                self?.updateOcclusion(of: panel)
            }
        }
    }

    private static func isOnScreen(_ window: NSWindow) -> Bool {
        window.occlusionState.contains(.visible)
    }

    private func updateOcclusion(of panel: NSWindow) {
        isPanelOccluded = !isWindowVisible(panel)
    }
}

extension Notification.Name {
    /// Posted on the main thread when the display or the Mac wakes, so skipped refreshes can run.
    static let mochiDidWake = Notification.Name("MochiDidWake")
}

/// Runs `action` on the main actor each time Mochi wakes, until this observer is released.
nonisolated final class MochiWakeObserver {
    private let center: NotificationCenter
    private let token: NSObjectProtocol

    init(center: NotificationCenter, action: @escaping @MainActor () -> Void) {
        self.center = center
        token = center.addObserver(forName: .mochiDidWake, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { action() }
        }
    }

    deinit {
        center.removeObserver(token)
    }
}

private struct AnimationPausedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var allowsLoopingMotion: Bool { !isAnimationPaused && !accessibilityReduceMotion }

    /// True while looping animations should hold still because nobody can see them.
    var isAnimationPaused: Bool {
        get { self[AnimationPausedKey.self] }
        set { self[AnimationPausedKey.self] = newValue }
    }
}
