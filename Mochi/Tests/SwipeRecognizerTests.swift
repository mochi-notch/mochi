import AppKit
import XCTest
@testable import Mochi

@MainActor
final class SwipeRecognizerTests: XCTestCase {
    private func feed(
        _ recognizer: inout SwipeRecognizer,
        _ phase: NSEvent.Phase,
        dx: CGFloat = 0,
        dy: CGFloat = 0,
        momentum: NSEvent.Phase = [],
        inverted: Bool = true
    ) -> SwipeRecognizer.Swipe? {
        recognizer.feed(phase: phase, momentumPhase: momentum, deltaX: dx, deltaY: dy, isDirectionInverted: inverted)
    }

    func testNaturalScrollingFingerDownFiresDown() {
        var r = SwipeRecognizer(axis: .vertical)
        XCTAssertNil(feed(&r, .began))
        XCTAssertNil(feed(&r, .changed, dy: 10))
        XCTAssertEqual(feed(&r, .changed, dy: 20), .down)
    }

    func testNonNaturalScrollingFingerDownFiresDown() {
        var r = SwipeRecognizer(axis: .vertical)
        XCTAssertNil(feed(&r, .began, inverted: false))
        XCTAssertEqual(feed(&r, .changed, dy: -40, inverted: false), .down)
    }

    func testFingerUpFiresUp() {
        var r = SwipeRecognizer(axis: .vertical)
        XCTAssertNil(feed(&r, .began))
        XCTAssertEqual(feed(&r, .changed, dy: -40), .up)
    }

    func testFiresOncePerGesture() {
        var r = SwipeRecognizer(axis: .vertical)
        XCTAssertNil(feed(&r, .began))
        XCTAssertEqual(feed(&r, .changed, dy: 40), .down)
        XCTAssertNil(feed(&r, .changed, dy: 40))
    }

    func testBelowThresholdDoesNotFire() {
        var r = SwipeRecognizer(axis: .vertical)
        XCTAssertNil(feed(&r, .began))
        XCTAssertNil(feed(&r, .changed, dy: 10))
        XCTAssertNil(feed(&r, .changed, dy: 10))
    }

    func testMomentumIsIgnored() {
        var r = SwipeRecognizer(axis: .vertical)
        XCTAssertNil(feed(&r, [], dy: 100, momentum: .changed))
    }

    func testHorizontalLeftAndRight() {
        var r = SwipeRecognizer(axis: .horizontal)
        XCTAssertNil(feed(&r, .began))
        XCTAssertEqual(feed(&r, .changed, dx: 40), .right)
        XCTAssertNil(feed(&r, .ended))
        XCTAssertNil(feed(&r, .began))
        XCTAssertEqual(feed(&r, .changed, dx: -40), .left)
    }

    func testOtherAxisDominatingDoesNotFire() {
        var r = SwipeRecognizer(axis: .vertical)
        XCTAssertNil(feed(&r, .began))
        XCTAssertNil(feed(&r, .changed, dx: 60, dy: 30))
    }

    func testResetsAfterEnded() {
        var r = SwipeRecognizer(axis: .vertical)
        XCTAssertNil(feed(&r, .began))
        XCTAssertEqual(feed(&r, .changed, dy: 40), .down)
        XCTAssertNil(feed(&r, .ended))
        XCTAssertNil(feed(&r, .began))
        XCTAssertEqual(feed(&r, .changed, dy: 40), .down)
    }

    func testEventsWithoutPhaseAreIgnored() {
        var r = SwipeRecognizer(axis: .vertical)
        XCTAssertNil(feed(&r, [], dy: 100))
    }
}
