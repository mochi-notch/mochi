import XCTest
@testable import Mochi

@MainActor
final class AntigravityUsageTests: XCTestCase {
    func testConvertsRemainingQuotaAndSkipsUnsupportedBuckets() throws {
        let service = AntigravityUsageService()
        let status = try JSONDecoder().decode(AntigravityStatus.self, from: Data(#"{"state":"idle","quota":{"gemini-weekly":{"remaining_fraction":0.75,"reset_time":"2099-12-09T00:00:00Z"},"amount-only":{"remaining_amount":42},"disabled":{"remaining_fraction":0.5,"disabled":true},"invalid":{"remaining_fraction":2}},"observedAt":1000}"#.utf8))
        service.apply(status)
        XCTAssertEqual(service.periods.count, 1)
        XCTAssertEqual(service.primaryUsage?.usagePercentage, 25)
        XCTAssertEqual(service.primaryUsage?.resetsAt, "2099-12-09T00:00:00Z")
        service.apply(AntigravityStatus(state: "idle", quota: [:], observedAt: 900))
        XCTAssertTrue(service.hasData, "An older snapshot must not clear the latest quota")
        service.apply(AntigravityStatus(state: "idle", quota: nil, observedAt: 1100))
        XCTAssertTrue(service.hasData, "Missing quota is not a zero or an empty quota")
        service.apply(AntigravityStatus(state: "idle", quota: [:], observedAt: 1200))
        XCTAssertFalse(service.hasData)
    }

    func testIdleSnapshotStopsWorkingAndRepeatedIdleDoesNotWakeSleepingMascot() throws {
        SessionStore.shared.setLastUsedProviderRecorderForTesting { _ in }
        let id = "agy:idle-check-\(UUID().uuidString)"
        let prompt = HookEvent(provider: .gemini, rawSessionId: id, transcriptPath: nil, cwd: "/tmp", event: .userPromptSubmitted, status: "processing", userPrompt: "Test")
        let machine = MochiStateMachine.shared
        defer {
            machine.dismissSession(matchingStableId: prompt.sessionId)
            machine.resetTestingHooks()
            SessionStore.shared.resetTestingHooks()
        }
        machine.handleEvent(prompt)
        let session = try XCTUnwrap(SessionStore.shared.session(for: prompt.sessionKey))
        XCTAssertTrue(session.isProcessing)
        func snapshot(_ state: String, time: Double) -> HookEvent {
            HookEvent(provider: .gemini, rawSessionId: id, transcriptPath: nil, cwd: "/tmp", event: .postToolUse, status: "processing", antigravityStatus: AntigravityStatus(state: state, quota: nil, observedAt: time))
        }
        machine.handleEvent(snapshot("idle", time: 2000))
        XCTAssertEqual(session.task, .idle)
        XCTAssertFalse(session.isProcessing)
        machine.handleEvent(snapshot("working", time: 1000))
        XCTAssertEqual(session.task, .idle, "Old snapshots cannot revive a completed turn")
        session.updateTask(.sleeping)
        machine.handleEvent(snapshot("idle", time: 3000))
        XCTAssertEqual(session.task, .sleeping)
    }

    func testParsesAgyUsageCLIOutputAndSeparatesSessionAndWeekly() throws {
        let json = Data(#"""
        {
          "status": "SUCCESS",
          "command": {
            "name": "usage",
            "data": {
              "groups": [
                {
                  "name": "Gemini Models",
                  "buckets": [
                    {"id": "gemini-weekly", "remaining_fraction": 0.9, "reset_time": "2099-12-13T21:37:24Z"},
                    {"id": "gemini-5h", "remaining_fraction": 0.72, "reset_time": "2099-12-07T19:30:21Z"}
                  ]
                }
              ]
            }
          }
        }
        """#.utf8)
        let status = try XCTUnwrap(AntigravityUsageCLI.parseStatus(from: json, observedAt: 5000))
        let service = AntigravityUsageService(now: { Date(timeIntervalSince1970: 5010) })
        service.apply(status)
        XCTAssertEqual(service.sessionUsage?.usagePercentage, 28)
        XCTAssertEqual(service.weeklyUsage?.usagePercentage, 10)
        XCTAssertFalse(service.isStale)
    }
}
