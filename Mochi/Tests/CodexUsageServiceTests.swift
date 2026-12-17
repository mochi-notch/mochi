import XCTest
@testable import Mochi

@MainActor
final class CodexUsageServiceTests: XCTestCase {
    func testUnlimitedCreditsKeepDashboardAvailableWithoutQuotasAndClearOnReset() async {
        let service = CodexUsageService(dependencies: CodexUsageServiceDependencies(
            loadAuth: { .authenticated(CodexAPIAuth(accessToken: "token", accountId: "account")) },
            fetchAPIUsage: { _ in CodexAPIUsage(hasUnlimitedCredits: true) },
            now: { Date(timeIntervalSince1970: 1_010) }
        ))

        await service.refreshFromAPI()

        XCTAssertTrue(service.hasUnlimitedCredits)
        XCTAssertTrue(service.hasUsageData)
        XCTAssertNil(service.displayUsage)

        service.clear()
        XCTAssertFalse(service.hasUnlimitedCredits)
        XCTAssertFalse(service.hasUsageData)
    }

    func testQuotaAccountDoesNotShowUnlimitedCredits() async {
        let service = CodexUsageService(dependencies: CodexUsageServiceDependencies(
            loadAuth: { .authenticated(CodexAPIAuth(accessToken: "token", accountId: "account")) },
            fetchAPIUsage: { _ in
                CodexAPIUsage(session: QuotaPeriod(utilization: 42, resetDate: nil))
            },
            now: { Date() }
        ))

        await service.refreshFromAPI()

        XCTAssertFalse(service.hasUnlimitedCredits)
        XCTAssertTrue(service.hasUsageData)
        XCTAssertEqual(service.displayUsage?.usagePercentage, 42)
    }

    func testRefreshPublishesWeeklyOnlySnapshot() async {
        let service = CodexUsageService(dependencies: CodexUsageServiceDependencies(
            loadAuth: { .authenticated(CodexAPIAuth(accessToken: "token", accountId: "account")) },
            fetchAPIUsage: { _ in
                CodexAPIUsage(
                    session: nil,
                    weekly: QuotaPeriod(utilization: 22, resetDate: Date(timeIntervalSince1970: 2_000))
                )
            },
            now: { Date(timeIntervalSince1970: 1_010) }
        ))

        await service.refreshFromAPI()

        XCTAssertNil(service.currentUsage)
        XCTAssertEqual(service.currentWeeklyUsage?.usagePercentage, 22)
        XCTAssertTrue(service.hasUsageData)
    }

    func testRefreshDropsExpiredSessionQuotaWhenWeeklyQuotaStillValid() async {
        let service = CodexUsageService(dependencies: CodexUsageServiceDependencies(
            loadAuth: { .authenticated(CodexAPIAuth(accessToken: "token", accountId: "account")) },
            fetchAPIUsage: { _ in
                CodexAPIUsage(
                    session: QuotaPeriod(utilization: 61, resetDate: Date(timeIntervalSince1970: 1_000)),
                    weekly: QuotaPeriod(utilization: 22, resetDate: Date(timeIntervalSince1970: 5_000))
                )
            },
            now: { Date(timeIntervalSince1970: 1_010) }
        ))

        await service.refreshFromAPI()

        XCTAssertNil(service.currentUsage)
        XCTAssertEqual(service.currentWeeklyUsage?.usagePercentage, 22)
        XCTAssertEqual(service.displayUsage?.usagePercentage, 22)
    }

    func testRefreshDropsExpiredWeeklyQuotaWhenSessionQuotaStillValid() async {
        let service = CodexUsageService(dependencies: CodexUsageServiceDependencies(
            loadAuth: { .authenticated(CodexAPIAuth(accessToken: "token", accountId: "account")) },
            fetchAPIUsage: { _ in
                CodexAPIUsage(
                    session: QuotaPeriod(utilization: 61, resetDate: Date(timeIntervalSince1970: 1_500)),
                    weekly: QuotaPeriod(utilization: 22, resetDate: Date(timeIntervalSince1970: 1_000))
                )
            },
            now: { Date(timeIntervalSince1970: 1_010) }
        ))

        await service.refreshFromAPI()

        XCTAssertEqual(service.currentUsage?.usagePercentage, 61)
        XCTAssertNil(service.currentWeeklyUsage)
    }

    func testDisplayUsageFallsBackToWeeklyWhenSessionQuotaMissing() async {
        let service = CodexUsageService(dependencies: CodexUsageServiceDependencies(
            loadAuth: { .authenticated(CodexAPIAuth(accessToken: "token", accountId: "account")) },
            fetchAPIUsage: { _ in
                CodexAPIUsage(
                    session: nil,
                    weekly: QuotaPeriod(utilization: 22, resetDate: Date(timeIntervalSince1970: 2_000))
                )
            },
            now: { Date(timeIntervalSince1970: 1_010) }
        ))

        await service.refreshFromAPI()

        XCTAssertEqual(service.displayUsage?.usagePercentage, 22)
    }

    func testDisplayUsagePrefersSessionQuotaWhenPresent() async {
        let service = CodexUsageService(dependencies: CodexUsageServiceDependencies(
            loadAuth: { .authenticated(CodexAPIAuth(accessToken: "token", accountId: "account")) },
            fetchAPIUsage: { _ in
                CodexAPIUsage(
                    session: QuotaPeriod(utilization: 61, resetDate: Date(timeIntervalSince1970: 1_500)),
                    weekly: QuotaPeriod(utilization: 22, resetDate: Date(timeIntervalSince1970: 2_000))
                )
            },
            now: { Date(timeIntervalSince1970: 1_010) }
        ))

        await service.refreshFromAPI()

        XCTAssertEqual(service.displayUsage?.usagePercentage, 61)
    }

    func testRefreshClearsExpiredUsage() async {
        let service = CodexUsageService(dependencies: CodexUsageServiceDependencies(
            loadAuth: { .authenticated(CodexAPIAuth(accessToken: "token", accountId: "account")) },
            fetchAPIUsage: { _ in
                CodexAPIUsage(
                    session: QuotaPeriod(utilization: 11, resetDate: Date(timeIntervalSince1970: 900)),
                    weekly: nil
                )
            },
            now: { Date(timeIntervalSince1970: 1_000) }
        ))

        await service.refreshFromAPI()

        XCTAssertNil(service.currentUsage)
        XCTAssertFalse(service.isUsageStale)
    }

    func testScheduledPollSkippedWhileIdleAndWakeRefreshes() async {
        let state = WakeTestState()
        let wakeCenter = NotificationCenter()
        var scheduledAction: (@MainActor () -> Void)?
        var dependencies = CodexUsageServiceDependencies(
            loadAuth: { .authenticated(CodexAPIAuth(accessToken: "token", accountId: "account")) },
            fetchAPIUsage: { _ in
                state.fetches += 1
                return CodexAPIUsage()
            },
            now: { state.now },
            schedulePoll: { _, action in
                scheduledAction = action
                return WakeTestPollTimer()
            }
        )
        dependencies.isIdleForBackgroundWork = { state.isIdle }
        dependencies.notificationCenter = wakeCenter
        let service = CodexUsageService(dependencies: dependencies)
        service.startPolling()
        await settle()
        XCTAssertEqual(state.fetches, 1)

        state.now = state.now.addingTimeInterval(60)
        state.isIdle = true
        scheduledAction?()
        await settle()
        XCTAssertEqual(state.fetches, 1, "a scheduled poll is skipped while the Mac or its display sleeps")

        state.isIdle = false
        wakeCenter.post(name: .mochiDidWake, object: nil)
        await settle()
        XCTAssertEqual(state.fetches, 2)

        wakeCenter.post(name: .mochiDidWake, object: nil)
        await settle()
        XCTAssertEqual(state.fetches, 2, "a second wake inside the minimum interval does not poll again")
        service.stopPolling()
    }

    func testNextTickAfterIdleClearsPollsWithoutAWakeNotification() async {
        let state = WakeTestState()
        var scheduledAction: (@MainActor () -> Void)?
        var dependencies = CodexUsageServiceDependencies(
            loadAuth: { .authenticated(CodexAPIAuth(accessToken: "token", accountId: "account")) },
            fetchAPIUsage: { _ in
                state.fetches += 1
                return CodexAPIUsage()
            },
            now: { state.now },
            schedulePoll: { _, action in
                scheduledAction = action
                return WakeTestPollTimer()
            }
        )
        dependencies.isIdleForBackgroundWork = { state.isIdle }
        dependencies.notificationCenter = NotificationCenter()
        let service = CodexUsageService(dependencies: dependencies)
        service.startPolling()
        await settle()
        state.now = state.now.addingTimeInterval(60)
        state.isIdle = true
        scheduledAction?()
        await settle()
        XCTAssertEqual(state.fetches, 1)

        state.isIdle = false
        state.now = state.now.addingTimeInterval(60)
        scheduledAction?()
        await settle()

        XCTAssertEqual(state.fetches, 2)
        service.stopPolling()
    }

    func testWakeDoesNotPollWhenPollingIsStopped() async {
        let state = WakeTestState()
        let wakeCenter = NotificationCenter()
        var dependencies = CodexUsageServiceDependencies(
            loadAuth: { .authenticated(CodexAPIAuth(accessToken: "token", accountId: "account")) },
            fetchAPIUsage: { _ in
                state.fetches += 1
                return CodexAPIUsage()
            },
            now: { state.now },
            schedulePoll: { _, _ in WakeTestPollTimer() }
        )
        dependencies.notificationCenter = wakeCenter
        let service = CodexUsageService(dependencies: dependencies)

        withExtendedLifetime(service) {
            wakeCenter.post(name: .mochiDidWake, object: nil)
        }
        await settle()

        // The service must still be alive here for the assertion to mean anything.
        withExtendedLifetime(service) {
            XCTAssertEqual(state.fetches, 0)
        }
    }

    private func settle() async {
        for _ in 0..<6 { await Task.yield() }
    }
}

private final class WakeTestState: @unchecked Sendable {
    nonisolated deinit {}
    var now = Date(timeIntervalSince1970: 1_000)
    var fetches = 0
    var isIdle = false
}

private struct WakeTestPollTimer: UsagePollTimer {
    func invalidate() {}
}
