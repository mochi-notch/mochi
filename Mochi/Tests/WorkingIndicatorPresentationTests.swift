import XCTest
@testable import Mochi

final class WorkingIndicatorPresentationTests: XCTestCase {
    func testWaitingStateUsesStaticSymbolAndAnimatedDots() {
        XCTAssertEqual(
            WorkingIndicatorPresentation.symbol(for: .waiting, phase: 4),
            WorkingIndicatorPresentation.waitingSymbol
        )
        XCTAssertEqual(
            WorkingIndicatorPresentation.text(for: .waiting, workingVerb: "Clanking", dots: ".."),
            "Waiting.."
        )
    }

    func testWorkingStateStillUsesAnimatedSymbolAndDots() {
        XCTAssertEqual(
            WorkingIndicatorPresentation.symbol(for: .working, phase: 2),
            WorkingIndicatorPresentation.animatedSymbols[2]
        )
        XCTAssertEqual(
            WorkingIndicatorPresentation.text(for: .working, workingVerb: "Clanking", dots: ".."),
            "Clanking.."
        )
    }

    func testWorkingTextAppendsElapsedTimeBeforeDots() {
        let text = WorkingIndicatorPresentation.text(for: .working, workingVerb: "Clanking", dots: "..", elapsed: "34s")
        XCTAssertEqual(text, "Clanking for 34s..")
    }

    func testReducedMotionFreezesSymbolAndDotsButElapsedUsesGivenDate() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        for offset in [0.0, 0.2, 5.37, 83.0] {
            let date = start.addingTimeInterval(offset)
            let frozen = WorkingIndicatorPresentation.phases(at: date, frozen: true)
            XCTAssertEqual(frozen.symbolPhase, 0)
            XCTAssertEqual(frozen.dotCount, 1)
        }
        let live = WorkingIndicatorPresentation.phases(at: start.addingTimeInterval(0.5), frozen: false)
        XCTAssertEqual(live.symbolPhase, 3)
        XCTAssertEqual(live.dotCount, 2)
        let elapsed = WorkingIndicatorPresentation.elapsedDisplay(since: start, now: start.addingTimeInterval(83), locale: Locale(identifier: "en_US"))
        XCTAssertEqual(elapsed, "1m 23s")
    }

    func testWaitingTextIgnoresElapsedTime() {
        let text = WorkingIndicatorPresentation.text(for: .waiting, workingVerb: "Clanking", dots: ".", elapsed: "34s")
        XCTAssertEqual(text, "Waiting.")
    }

    func testElapsedDisplayFormatsSecondsMinutesAndHours() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        func display(after seconds: TimeInterval) -> String? {
            WorkingIndicatorPresentation.elapsedDisplay(
                since: start,
                now: start.addingTimeInterval(seconds),
                locale: Locale(identifier: "en_US")
            )
        }
        XCTAssertNil(display(after: 0.4))
        XCTAssertEqual(display(after: 34), "34s")
        XCTAssertEqual(display(after: 59), "59s")
        XCTAssertEqual(display(after: 94), "1m 34s")
        XCTAssertEqual(display(after: 3720), "1h 2m")
        XCTAssertEqual(display(after: 7170), "1h 59m", "dropped seconds must not round the counter into the future")
    }

    func testElapsedDisplayLocalizesUnitsForJapanese() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        let display = WorkingIndicatorPresentation.elapsedDisplay(
            since: start,
            now: start.addingTimeInterval(94),
            locale: Locale(identifier: "ja_JP")
        )
        XCTAssertEqual(display, "1分34秒")
    }
}
