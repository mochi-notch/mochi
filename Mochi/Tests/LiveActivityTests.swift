import Carbon.HIToolbox
import XCTest
@testable import Mochi

final class LiveActivityTests: XCTestCase {
    func testApprovalBeatsEverything() {
        let ranked = LiveActivity.ranked(needsApproval: true, volumeShowing: true, timerVisible: true, agentWorking: true, musicPlaying: true)
        XCTAssertEqual(ranked, [.approval, .volume, .timer, .agent, .music])
    }

    func testTimerBeatsAgentsAndMusic() {
        let ranked = LiveActivity.ranked(needsApproval: false, volumeShowing: false, timerVisible: true, agentWorking: true, musicPlaying: true)
        XCTAssertEqual(ranked.first, .timer)
    }

    func testWorkingAgentBeatsMusic() {
        let ranked = LiveActivity.ranked(needsApproval: false, volumeShowing: false, timerVisible: false, agentWorking: true, musicPlaying: true)
        XCTAssertEqual(ranked, [.agent, .music])
    }

    func testNothingActiveLeavesTheUsualNotch() {
        XCTAssertTrue(LiveActivity.ranked(needsApproval: false, volumeShowing: false, timerVisible: false, agentWorking: false, musicPlaying: false).isEmpty)
    }

    func testApprovalButtonsPutDenyLeftAndAllowRight() {
        let question = PendingQuestion(
            question: "Run npm test",
            header: nil,
            options: [
                (label: PermissionRequestDecision.allowOnceLabel, description: nil),
                (label: PermissionRequestDecision.allowAndRememberLabel, description: nil),
                (label: PermissionRequestDecision.denyLabel, description: nil),
            ]
        )
        let order = ApprovalPeekView.buttonOrder(for: question)
        XCTAssertEqual(order.map(\.index), [2, 1, 0])
        XCTAssertEqual(order.last?.style, .primary)
    }

    /// An approval that opens by itself leaves focus in the terminal, so the ↩ hint must wait.
    func testReturnHintShowsOnlyWhenPanelHasKeyFocus() {
        XCTAssertTrue(ApprovalPeekView.showsReturnHint(style: .primary, canAnswerHere: true, panelHasKeyFocus: true))
        XCTAssertFalse(ApprovalPeekView.showsReturnHint(style: .primary, canAnswerHere: true, panelHasKeyFocus: false))
        XCTAssertFalse(ApprovalPeekView.showsReturnHint(style: .primary, canAnswerHere: false, panelHasKeyFocus: true))
        XCTAssertFalse(ApprovalPeekView.showsReturnHint(style: .secondary, canAnswerHere: true, panelHasKeyFocus: true))
        XCTAssertFalse(ApprovalPeekView.showsReturnHint(style: .plain, canAnswerHere: true, panelHasKeyFocus: true))
    }

    /// Return answers Allow (never Deny or Always allow), and only when the panel has focus.
    func testReturnKeyAnswersAllowOnlyWithKeyFocus() {
        let question = PendingQuestion(
            question: "Run a command?",
            header: nil,
            options: [
                (label: PermissionRequestDecision.allowOnceLabel, description: nil),
                (label: PermissionRequestDecision.allowAndRememberLabel, description: nil),
                (label: PermissionRequestDecision.denyLabel, description: nil),
            ]
        )
        XCTAssertEqual(ApprovalPeekView.returnKeyAnswerIndex(for: question, canAnswerHere: true, panelHasKeyFocus: true), 0)
        XCTAssertNil(ApprovalPeekView.returnKeyAnswerIndex(for: question, canAnswerHere: true, panelHasKeyFocus: false))
        XCTAssertNil(ApprovalPeekView.returnKeyAnswerIndex(for: question, canAnswerHere: false, panelHasKeyFocus: true))
        XCTAssertNil(ApprovalPeekView.returnKeyAnswerIndex(for: nil, canAnswerHere: true, panelHasKeyFocus: true))
    }

    /// The panel must keep mapping Return and keypad Enter to .activate for the drop-down to hear it.
    func testReturnMapsToActivatePanelCommand() {
        XCTAssertEqual(PanelKeyCommand.command(keyCode: UInt16(kVK_Return), modifiers: []), .activate)
        XCTAssertEqual(PanelKeyCommand.command(keyCode: UInt16(kVK_ANSI_KeypadEnter), modifiers: []), .activate)
    }
}

@MainActor
final class FocusTimerTests: XCTestCase {
    func testCalendarLabelOnlyTicksForVisibleRunningTimers() {
        let timer = FocusTimer(playsSound: false)
        let label = CalendarTimerLabel(timer: timer)
        let start = Date()
        XCTAssertNil(label.tickStart(isAnimationPaused: false))
        timer.start(seconds: 60, now: start)
        XCTAssertEqual(label.tickStart(isAnimationPaused: false), start)
        XCTAssertNil(label.tickStart(isAnimationPaused: true))
        XCTAssertEqual(label.countdown(at: start), "1:00")
        XCTAssertEqual(label.countdown(at: start.addingTimeInterval(1)), "0:59")
        timer.pause(now: start.addingTimeInterval(10))
        XCTAssertNil(label.tickStart(isAnimationPaused: false))
        XCTAssertEqual(label.countdown(at: start.addingTimeInterval(20)), "0:50")
        timer.cancel()
    }

    func testCountsDownPausesAndResumes() {
        let timer = FocusTimer(playsSound: false)
        let start = Date(timeIntervalSince1970: 1_000)
        timer.start(minutes: 25, now: start)
        XCTAssertTrue(timer.isRunning)
        XCTAssertEqual(timer.remaining(at: start.addingTimeInterval(60)), 24 * 60, accuracy: 0.01)
        XCTAssertEqual(timer.fractionRemaining(at: start), 1, accuracy: 0.001)

        timer.pause(now: start.addingTimeInterval(300))
        XCTAssertTrue(timer.isPaused)
        XCTAssertEqual(timer.remaining(at: start.addingTimeInterval(9_999)), 20 * 60, accuracy: 0.01)

        let later = start.addingTimeInterval(1_000)
        timer.resume(now: later)
        XCTAssertEqual(timer.remaining(at: later.addingTimeInterval(60)), 19 * 60, accuracy: 0.01)
        timer.cancel()
        XCTAssertFalse(timer.isVisible)
    }

    func testFinishingShowsDoneUntilDismissed() {
        let timer = FocusTimer(playsSound: false)
        timer.start(seconds: 5)
        timer.finish()
        XCTAssertFalse(timer.isActive)
        XCTAssertTrue(timer.isShowingDone)
        XCTAssertTrue(timer.isVisible)
        timer.clearDone()
        XCTAssertFalse(timer.isVisible)
    }

    func testFormatting() {
        XCTAssertEqual(FocusTimer.format(24 * 60 + 13), "24:13")
        XCTAssertEqual(FocusTimer.format(59.2), "1:00")
        XCTAssertEqual(FocusTimer.format(3_661), "1:01:01")
    }
}
