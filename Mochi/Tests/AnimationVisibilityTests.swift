import AppKit
import SwiftUI
import XCTest
@testable import Mochi

@MainActor
final class AnimationVisibilityTests: XCTestCase {
    private let workspaceNotificationCenter = NotificationCenter()
    private let notificationCenter = NotificationCenter()
    // Never ordered on screen, so AppKit reports it as not visible.
    private let offscreenPanel = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
        styleMask: .borderless,
        backing: .buffered,
        defer: true
    )

    private func startedVisibility() -> AnimationVisibility {
        let visibility = AnimationVisibility()
        visibility.start(
            observing: offscreenPanel,
            workspaceNotificationCenter: workspaceNotificationCenter,
            notificationCenter: notificationCenter
        )
        return visibility
    }

    func testDisplayIsAwakeBeforeAnyScreenSleepNotification() {
        let visibility = startedVisibility()

        XCTAssertFalse(visibility.isDisplayAsleep)
    }

    func testScreensDidSleepMarksDisplayAsleep() {
        let visibility = startedVisibility()

        workspaceNotificationCenter.post(name: NSWorkspace.screensDidSleepNotification, object: nil)

        XCTAssertTrue(visibility.isDisplayAsleep)
    }

    func testScreensDidWakeMarksDisplayAwake() {
        let visibility = startedVisibility()
        workspaceNotificationCenter.post(name: NSWorkspace.screensDidSleepNotification, object: nil)

        workspaceNotificationCenter.post(name: NSWorkspace.screensDidWakeNotification, object: nil)

        XCTAssertFalse(visibility.isDisplayAsleep)
    }

    func testOffscreenPanelPausesAnimations() {
        let visibility = startedVisibility()

        XCTAssertTrue(visibility.isPaused)
    }

    // AppKit decides real occlusion, so these drive the panel's visibility through the injected check.
    private var isPanelVisible = false

    private func startedVisibilityWithControlledPanel() -> AnimationVisibility {
        let visibility = AnimationVisibility()
        visibility.start(
            observing: offscreenPanel,
            workspaceNotificationCenter: workspaceNotificationCenter,
            notificationCenter: notificationCenter,
            isWindowVisible: { [unowned self] _ in self.isPanelVisible }
        )
        return visibility
    }

    private func setPanelVisible(_ visible: Bool) {
        isPanelVisible = visible
        notificationCenter.post(name: NSWindow.didChangeOcclusionStateNotification, object: offscreenPanel)
    }

    func testFullScreenPausesOnlyVisualsAndRespectsOtherReasonsToStayPaused() {
        isPanelVisible = true
        let visibility = startedVisibilityWithControlledPanel()
        visibility.isHiddenForFullScreen = true
        XCTAssertTrue(visibility.isPaused)
        XCTAssertFalse(visibility.isIdleForBackgroundWork)
        setPanelVisible(false)
        setPanelVisible(true)
        XCTAssertTrue(visibility.isPaused)
        visibility.isHiddenForFullScreen = false
        XCTAssertFalse(visibility.isPaused)
        visibility.isHiddenForFullScreen = true
        workspaceNotificationCenter.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        visibility.isHiddenForFullScreen = false
        XCTAssertTrue(visibility.isPaused)
    }

    func testApprovalGlowAndShimmerResumeOnlyWhenVisible() {
        var values = EnvironmentValues()
        XCTAssertTrue(values.allowsLoopingMotion)
        values.isAnimationPaused = true
        XCTAssertFalse(values.allowsLoopingMotion)
        values.isAnimationPaused = false
        XCTAssertTrue(values.allowsLoopingMotion)
    }

    func testTimerWingsOnlyTickWhileVisibleAndCountingDown() {
        let timer = FocusTimer(playsSound: false)
        func ticks(paused: Bool = false) -> Bool {
            TimerWingClock<EmptyView>.ticks(timer: timer, animationsPaused: paused)
        }
        timer.start(minutes: 1)
        XCTAssertTrue(ticks())
        XCTAssertFalse(ticks(paused: true))
        XCTAssertTrue(timer.isRunning)
        timer.pause()
        XCTAssertFalse(ticks())
        timer.resume()
        XCTAssertTrue(ticks())
        timer.finish()
        XCTAssertFalse(ticks())
        timer.cancel()
    }

    func testPanelBecomingVisibleResumesAnimations() {
        let visibility = startedVisibilityWithControlledPanel()
        XCTAssertTrue(visibility.isPaused, "precondition: a hidden panel pauses animations")

        setPanelVisible(true)

        XCTAssertFalse(visibility.isPaused)
    }

    func testPanelBecomingHiddenPausesAnimations() {
        isPanelVisible = true
        let visibility = startedVisibilityWithControlledPanel()
        XCTAssertFalse(visibility.isPaused, "precondition: a visible panel animates")

        setPanelVisible(false)

        XCTAssertTrue(visibility.isPaused)
    }

    func testWakingWithThePanelVisibleResumesAnimations() {
        isPanelVisible = true
        let visibility = startedVisibilityWithControlledPanel()
        workspaceNotificationCenter.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        XCTAssertTrue(visibility.isPaused, "precondition: a sleeping display pauses animations")

        workspaceNotificationCenter.post(name: NSWorkspace.screensDidWakeNotification, object: nil)

        XCTAssertFalse(visibility.isPaused)
    }

    func testWakingWhileThePanelIsHiddenKeepsAnimationsPaused() {
        let visibility = startedVisibilityWithControlledPanel()
        workspaceNotificationCenter.post(name: NSWorkspace.screensDidSleepNotification, object: nil)

        workspaceNotificationCenter.post(name: NSWorkspace.screensDidWakeNotification, object: nil)

        XCTAssertTrue(visibility.isPaused)
    }

    func testSystemSleepSetsIdleForBackgroundWork() {
        isPanelVisible = true
        let visibility = startedVisibilityWithControlledPanel()
        XCTAssertFalse(visibility.isIdleForBackgroundWork, "precondition: an awake Mac does background work")

        workspaceNotificationCenter.post(name: NSWorkspace.willSleepNotification, object: nil)

        XCTAssertTrue(visibility.isSystemAsleep)
        XCTAssertTrue(visibility.isIdleForBackgroundWork)
        XCTAssertTrue(visibility.isPaused)
    }

    func testDisplaySleepSetsIdleForBackgroundWork() {
        let visibility = startedVisibility()

        workspaceNotificationCenter.post(name: NSWorkspace.screensDidSleepNotification, object: nil)

        XCTAssertTrue(visibility.isIdleForBackgroundWork)
    }

    func testOccludedPanelAloneIsNotIdleForBackgroundWork() {
        let visibility = startedVisibility()
        XCTAssertTrue(visibility.isPaused, "precondition: an offscreen panel pauses animations")

        XCTAssertFalse(visibility.isIdleForBackgroundWork)
    }

    func testSystemWakeClearsIdleAndPostsDidWake() {
        isPanelVisible = true
        let visibility = startedVisibilityWithControlledPanel()
        workspaceNotificationCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        var wakes = 0
        let observer = notificationCenter.addObserver(forName: .mochiDidWake, object: nil, queue: nil) { _ in
            wakes += 1
        }
        defer { notificationCenter.removeObserver(observer) }

        workspaceNotificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)

        XCTAssertFalse(visibility.isSystemAsleep)
        XCTAssertFalse(visibility.isIdleForBackgroundWork)
        XCTAssertFalse(visibility.isPaused)
        XCTAssertEqual(wakes, 1)
    }

    func testDisplayWakeAlsoClearsSystemSleep() {
        let visibility = startedVisibilityWithControlledPanel()
        workspaceNotificationCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        XCTAssertTrue(visibility.isSystemAsleep)

        workspaceNotificationCenter.post(name: NSWorkspace.screensDidWakeNotification, object: nil)

        XCTAssertFalse(visibility.isSystemAsleep)
    }

    func testDisplayWakePostsDidWake() {
        let visibility = startedVisibility()
        workspaceNotificationCenter.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        var wakes = 0
        let observer = notificationCenter.addObserver(forName: .mochiDidWake, object: nil, queue: nil) { _ in
            wakes += 1
        }
        defer { notificationCenter.removeObserver(observer) }

        workspaceNotificationCenter.post(name: NSWorkspace.screensDidWakeNotification, object: nil)

        XCTAssertFalse(visibility.isIdleForBackgroundWork)
        XCTAssertEqual(wakes, 1)
    }
}
