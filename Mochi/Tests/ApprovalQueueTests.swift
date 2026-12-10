import XCTest
@testable import Mochi

@MainActor
final class ApprovalQueueTests: XCTestCase {
    private func question(_ text: String) -> PendingQuestion {
        PendingQuestion(question: text, header: nil, options: [
            (label: PermissionRequestDecision.allowOnceLabel, description: nil),
            (label: PermissionRequestDecision.denyLabel, description: nil),
        ])
    }

    private func waiting(_ id: String, since: Date) -> SessionData {
        let session = SessionData(sessionId: id, provider: .claude, cwd: "/tmp/\(id)")
        session.setPendingQuestions([question("Run \(id)")], now: since)
        return session
    }

    func testWaitingSinceIsSetWhenAQuestionArrivesAndClearedWhenAnswered() {
        let session = SessionData(sessionId: "a", provider: .claude, cwd: "/tmp")
        XCTAssertNil(session.pendingQuestionsSince)
        let arrival = Date(timeIntervalSince1970: 100)
        session.setPendingQuestions([question("Run ls")], now: arrival)
        XCTAssertEqual(session.pendingQuestionsSince, arrival)
        session.clearPendingQuestions()
        XCTAssertNil(session.pendingQuestionsSince)
    }

    func testRefreshingTheSameQuestionKeepsItsPlaceInLine() {
        let session = SessionData(sessionId: "a", provider: .claude, cwd: "/tmp")
        let arrival = Date(timeIntervalSince1970: 100)
        session.setPendingQuestions([question("Run ls")], now: arrival)
        session.setPendingQuestions([question("Run ls")], now: arrival.addingTimeInterval(30))
        XCTAssertEqual(session.pendingQuestionsSince, arrival)
    }

    func testOldestRequestIsFirstSoANewArrivalNeverReplacesTheCardYouAreReading() {
        let older = waiting("older", since: Date(timeIntervalSince1970: 100))
        let newer = waiting("newer", since: Date(timeIntervalSince1970: 200))
        let idle = SessionData(sessionId: "idle", provider: .codex, cwd: "/tmp")
        let queue = SessionStore.approvalQueue(from: [newer, idle, older])
        XCTAssertEqual(queue.map(\.id), [older.id, newer.id])
    }

    func testQueueStepsWrapAround() {
        let ids = ["a", "b", "c"]
        XCTAssertEqual(ApprovalQueuePosition.step(from: "a", by: 1, in: ids), "b")
        XCTAssertEqual(ApprovalQueuePosition.step(from: "c", by: 1, in: ids), "a")
        XCTAssertEqual(ApprovalQueuePosition.step(from: "a", by: -1, in: ids), "c")
        XCTAssertEqual(ApprovalQueuePosition.step(from: "gone", by: 1, in: ids), "a")
        XCTAssertNil(ApprovalQueuePosition.step(from: "a", by: 1, in: []))
    }

    func testPositionIsOnlyShownWithMoreThanOneWaiting() {
        XCTAssertNil(ApprovalQueuePosition(currentId: "a", queueIds: ["a"]))
        XCTAssertNil(ApprovalQueuePosition(currentId: "x", queueIds: ["a", "b"]))
        let position = ApprovalQueuePosition(currentId: "b", queueIds: ["a", "b", "c"])
        XCTAssertEqual(position?.index, 1)
        XCTAssertEqual(position?.count, 3)
    }
}
