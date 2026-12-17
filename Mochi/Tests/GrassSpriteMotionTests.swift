import XCTest
@testable import Mochi

@MainActor
final class GrassSpriteMotionTests: XCTestCase {
    func testReduceMotionZeroesAllMotionAndPausesTheClock() {
        for task in [MochiTask.idle, .working, .waiting] {
            let motion = GrassSpriteMotion(state: MochiState(task: task), reduceMotion: true)

            XCTAssertEqual(motion.bobAmplitude, 0, task.rawValue)
            XCTAssertEqual(motion.swayAmplitude, 0, task.rawValue)
            XCTAssertEqual(motion.trembleAmplitude, 0, task.rawValue)
            XCTAssertFalse(motion.isAnimating, task.rawValue)
        }
    }

    func testMotionClockRunsAtFullCadenceOnlyForFastMotion() {
        let working = GrassSpriteMotion(state: MochiState(task: .working), reduceMotion: false)
        var sobState = MochiState(task: .idle)
        sobState.emotion = .sob
        let sob = GrassSpriteMotion(state: sobState, reduceMotion: false)
        XCTAssertEqual(working.frameInterval, 1.0 / 30.0, accuracy: 0.0001)
        XCTAssertEqual(sob.frameInterval, 1.0 / 30.0, accuracy: 0.0001)

        for task in [MochiTask.idle, .waiting, .sleeping] {
            let motion = GrassSpriteMotion(state: MochiState(task: task), reduceMotion: false)

            XCTAssertEqual(motion.frameInterval, 1.0 / 10.0, accuracy: 0.0001, task.rawValue)
        }
    }

    func testAmplitudesMatchLegacyGrassValuesWithoutReduceMotion() {
        let idle = GrassSpriteMotion(state: MochiState(task: .idle), reduceMotion: false)
        let working = GrassSpriteMotion(state: MochiState(task: .working), reduceMotion: false)
        let sleeping = GrassSpriteMotion(state: MochiState(task: .sleeping), reduceMotion: false)

        XCTAssertEqual(idle.bobAmplitude, 1)
        XCTAssertEqual(working.bobAmplitude, 1.5)
        XCTAssertEqual(working.bobDuration, 1.0)
        XCTAssertEqual(idle.bobDuration, 1.5)
        XCTAssertEqual(sleeping.bobAmplitude, 0)
        XCTAssertEqual(sleeping.swayAmplitude, 0)
        XCTAssertFalse(sleeping.isAnimating)
        XCTAssertTrue(idle.isAnimating)
    }

    func testSobTremblesAtFullCadenceUnlessReduceMotion() {
        var sobState = MochiState(task: .working)
        sobState.emotion = .sob
        let sob = GrassSpriteMotion(state: sobState, reduceMotion: false)
        let calmedSob = GrassSpriteMotion(state: sobState, reduceMotion: true)

        XCTAssertEqual(sob.trembleAmplitude, 0.3)
        XCTAssertTrue(sob.isAnimating)
        XCTAssertEqual(calmedSob.trembleAmplitude, 0)
        XCTAssertFalse(calmedSob.isAnimating)
    }

    func testIdleMotionSettlesAfterOneMinute() {
        let start = Date(timeIntervalSince1970: 0)
        let fresh = GrassSpriteMotion(state: MochiState(task: .idle), reduceMotion: false, idleSince: start, now: start.addingTimeInterval(30))
        let settled = GrassSpriteMotion(state: MochiState(task: .idle), reduceMotion: false, idleSince: start, now: start.addingTimeInterval(61))

        XCTAssertTrue(fresh.isAnimating)
        XCTAssertEqual(fresh.settlesAt, start.addingTimeInterval(GrassSpriteMotion.idleBobSettleAfter))
        XCTAssertFalse(settled.isAnimating)
        XCTAssertEqual(settled.bobAmplitude, 0)
        XCTAssertEqual(settled.swayAmplitude, 0)
        XCTAssertNil(settled.settlesAt)
    }

    func testIdleMotionWithoutIdleSinceNeverSettles() {
        let motion = GrassSpriteMotion(state: MochiState(task: .idle), reduceMotion: false, idleSince: nil, now: .distantFuture)

        XCTAssertTrue(motion.isAnimating)
        XCTAssertNil(motion.settlesAt)
    }

    func testWorkingMotionNeverSettles() {
        let now = Date(timeIntervalSince1970: 10_000)
        let motion = GrassSpriteMotion(state: MochiState(task: .working), reduceMotion: false, idleSince: now.addingTimeInterval(-3600), now: now)

        XCTAssertTrue(motion.isAnimating)
        XCTAssertNil(motion.settlesAt)
        XCTAssertEqual(motion.frameInterval, 1.0 / 30, accuracy: 0.0001)
    }

    func testReduceMotionIdleStaysStaticAndSchedulesNothing() {
        let start = Date(timeIntervalSince1970: 0)
        let motion = GrassSpriteMotion(state: MochiState(task: .idle), reduceMotion: true, idleSince: start, now: start.addingTimeInterval(5))

        XCTAssertFalse(motion.isAnimating)
        XCTAssertNil(motion.settlesAt)
    }

    func testCollapsedSpriteBobSettlesWithTheSameRule() {
        let start = Date(timeIntervalSince1970: 0)
        let idle = MochiState(task: .idle)

        XCTAssertFalse(GrassSpriteMotion.isIdleSettled(state: idle, idleSince: start, now: start.addingTimeInterval(30)))
        XCTAssertTrue(GrassSpriteMotion.isIdleSettled(state: idle, idleSince: start, now: start.addingTimeInterval(61)))
        XCTAssertFalse(GrassSpriteMotion.isIdleSettled(state: idle, idleSince: nil, now: start.addingTimeInterval(61)))
        XCTAssertFalse(GrassSpriteMotion.isIdleSettled(state: MochiState(task: .waiting), idleSince: start, now: start.addingTimeInterval(3600)))
    }

    func testIdleMotionCountsAsSettledExactlyAtTheSettleMoment() {
        let start = Date(timeIntervalSince1970: 0)
        let boundary = start.addingTimeInterval(GrassSpriteMotion.idleBobSettleAfter)
        let motion = GrassSpriteMotion(state: MochiState(task: .idle), reduceMotion: false, idleSince: start, now: boundary)

        XCTAssertTrue(GrassSpriteMotion.isIdleSettled(state: MochiState(task: .idle), idleSince: start, now: boundary))
        XCTAssertFalse(motion.isAnimating)
        XCTAssertNil(motion.settlesAt)
    }
}
