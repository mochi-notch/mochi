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
            machine.dismissSession(matchingStableId: prompt.sessionKey.stableId)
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

    func testScheduledPollSkippedWhileIdleAndWakeRefreshes() async {
        let state = AntigravityWakeTestState()
        let wakeCenter = NotificationCenter()
        var scheduledAction: (@MainActor () -> Void)?
        let service = AntigravityUsageService(
            fetchStatus: {
                state.fetches += 1
                return nil
            },
            now: { state.now },
            schedulePoll: { _, action in
                scheduledAction = action
                return AntigravityWakeTestPollTimer()
            },
            isIdleForBackgroundWork: { state.isIdle },
            notificationCenter: wakeCenter
        )
        await service.startPolling()
        XCTAssertEqual(state.fetches, 1)

        state.now = state.now.addingTimeInterval(60)
        state.isIdle = true
        scheduledAction?()
        for _ in 0..<6 { await Task.yield() }
        XCTAssertEqual(state.fetches, 1, "a scheduled poll is skipped while the Mac or its display sleeps")

        state.isIdle = false
        wakeCenter.post(name: .mochiDidWake, object: nil)
        for _ in 0..<6 { await Task.yield() }
        XCTAssertEqual(state.fetches, 2)

        wakeCenter.post(name: .mochiDidWake, object: nil)
        for _ in 0..<6 { await Task.yield() }
        XCTAssertEqual(state.fetches, 2, "a second wake inside the minimum interval does not poll again")
        service.stopPolling()
    }

    func testNextTickAfterIdleClearsPollsWithoutAWakeNotification() async {
        let state = AntigravityWakeTestState()
        var scheduledAction: (@MainActor () -> Void)?
        let service = AntigravityUsageService(
            fetchStatus: {
                state.fetches += 1
                return nil
            },
            now: { state.now },
            schedulePoll: { _, action in
                scheduledAction = action
                return AntigravityWakeTestPollTimer()
            },
            isIdleForBackgroundWork: { state.isIdle },
            notificationCenter: NotificationCenter()
        )
        await service.startPolling()
        state.now = state.now.addingTimeInterval(60)
        state.isIdle = true
        scheduledAction?()
        for _ in 0..<6 { await Task.yield() }
        XCTAssertEqual(state.fetches, 1)

        state.isIdle = false
        state.now = state.now.addingTimeInterval(60)
        scheduledAction?()
        for _ in 0..<6 { await Task.yield() }

        XCTAssertEqual(state.fetches, 2)
        service.stopPolling()
    }
}

private final class AntigravityWakeTestState: @unchecked Sendable {
    nonisolated deinit {}
    var now = Date(timeIntervalSince1970: 1_000)
    var fetches = 0
    var isIdle = false
}

private struct AntigravityWakeTestPollTimer: UsagePollTimer {
    func invalidate() {}
}
