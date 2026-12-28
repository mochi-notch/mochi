import XCTest
@testable import Mochi

final class SpinnerVerbsTests: XCTestCase {
    func testNextWorkingVerbDoesNotRepeatCurrentVerbWhenAlternativesExist() {
        let next = SpinnerVerbs.nextWorkingVerb(after: "Clanking")

        XCTAssertNotEqual(next, "Clanking")
        XCTAssertTrue(SpinnerVerbs.all.contains(next))
    }

    func testNextWorkingVerbFallsBackToSharedPoolAfterProviderWord() {
        let nextClaude = SpinnerVerbs.nextWorkingVerb(after: "Clauding")
        XCTAssertNotEqual(nextClaude, "Clauding")
        XCTAssertTrue(SpinnerVerbs.all.contains(nextClaude))

        let nextCodex = SpinnerVerbs.nextWorkingVerb(after: "Codexing")
        XCTAssertNotEqual(nextCodex, "Codexing")
        XCTAssertTrue(SpinnerVerbs.all.contains(nextCodex))
    }
}
