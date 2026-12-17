import XCTest
@testable import Mochi

@MainActor
final class MochiStateTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MochiState.resetSpriteSheetMetadataCacheForTesting()
    }

    override func tearDown() {
        MochiState.resetSpriteSheetMetadataCacheForTesting()
        super.tearDown()
    }

    func testRepeatedMetadataAccessDoesNotReprobeSpriteSheets() {
        let state = MochiState(task: .working)
        _ = state.spriteSheetName
        _ = state.frameCount
        _ = state.columns
        _ = state.animationFPS
        let probesAfterFirstResolution = MochiState.spriteSheetProbeCountForTesting
        XCTAssertGreaterThan(probesAfterFirstResolution, 0)

        _ = state.spriteSheetName
        _ = state.frameCount
        _ = state.columns
        _ = state.animationFPS

        XCTAssertEqual(MochiState.spriteSheetProbeCountForTesting, probesAfterFirstResolution)
    }

    func testCachedSheetNamesAreKeyedByFamilyTaskAndEmotion() {
        var claudeIdle = MochiState(task: .idle)
        claudeIdle.spriteFamily = .claude
        var codexIdle = MochiState(task: .idle)
        codexIdle.spriteFamily = .codex
        var claudeIdleHappy = MochiState(task: .idle)
        claudeIdleHappy.emotion = .happy

        XCTAssertEqual(claudeIdle.spriteSheetName, "claude_idle_neutral")
        XCTAssertEqual(codexIdle.spriteSheetName, "codex_idle_neutral")
        XCTAssertEqual(claudeIdleHappy.spriteSheetName, "claude_idle_happy")
        XCTAssertEqual(claudeIdle.spriteSheetName, "claude_idle_neutral")
    }

    func testEmotionFallbackResolutionSurvivesCaching() {
        var workingElated = MochiState(task: .working)
        workingElated.emotion = .elated

        XCTAssertEqual(workingElated.spriteSheetName, "claude_working_happy")
        XCTAssertEqual(workingElated.spriteSheetName, "claude_working_happy")

        var workingNeutral = MochiState(task: .working)
        workingNeutral.emotion = .neutral
        XCTAssertEqual(workingNeutral.spriteSheetName, "claude_working_neutral")
    }

    func testFrameCountIsStableAcrossRepeatedAccess() {
        let waving = MochiState(task: .waving)
        let idle = MochiState(task: .idle)

        XCTAssertEqual(waving.frameCount, 25)
        XCTAssertEqual(idle.frameCount, 6)
        XCTAssertEqual(waving.frameCount, 25)
        XCTAssertEqual(idle.columns, 6)
    }

    func testIdleFrameIntervalIsTenFPS() {
        XCTAssertEqual(MochiState(task: .idle).motionFrameInterval, 1.0 / 10, accuracy: 0.0001)
    }
}
