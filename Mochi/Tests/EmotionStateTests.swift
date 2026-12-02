import XCTest
@testable import Mochi

@MainActor
final class EmotionStateTests: XCTestCase {
    func testStrongPraiseThenFrustrationChangesTheFaceOnEachPrompt() {
        let state = EmotionState()
        state.recordEmotion("happy", intensity: 1, prompt: "Thanks!")
        XCTAssertEqual(state.currentEmotion, .happy)
        state.recordEmotion("sad", intensity: 0.9, prompt: "I’m frustrated.")
        XCTAssertEqual(state.currentEmotion, .sad)
    }

    func testMildSentimentStillAccumulatesGradually() {
        let state = EmotionState()
        state.recordEmotion("happy", intensity: 0.3, prompt: "Nice.")
        XCTAssertEqual(state.currentEmotion, .neutral)
        state.recordEmotion("happy", intensity: 0.3, prompt: "Thanks.")
        state.recordEmotion("happy", intensity: 0.3, prompt: "Well done.")
        XCTAssertEqual(state.currentEmotion, .happy)
    }

    func testModerateHappyScoreUsesHappyEmotion() {
        let emotion = EmotionState.resolvedEmotion(for: [
            .happy: 0.7,
            .sad: 0.0
        ])

        XCTAssertEqual(emotion, .happy)
    }

    func testHighHappyScoreEscalatesToElated() {
        let emotion = EmotionState.resolvedEmotion(for: [
            .happy: 0.9,
            .sad: 0.0
        ])

        XCTAssertEqual(emotion, .elated)
    }

    func testHighSadScoreStillEscalatesToSob() {
        let emotion = EmotionState.resolvedEmotion(for: [
            .happy: 0.0,
            .sad: 0.9
        ])

        XCTAssertEqual(emotion, .sob)
    }
}
