import XCTest
import os
@testable import Mochi

final class BudgetAlertTests: XCTestCase {
    private let reset = "2026-12-10T05:00:00Z"

    private func quota(_ percent: Double, resetsAt: String? = "2026-12-10T05:00:00Z") -> QuotaPeriod {
        QuotaPeriod(utilization: percent, resetsAt: resetsAt)
    }

    func testNothingBelowEightyPercent() {
        let result = BudgetAlert.usageAlert(provider: .claude, period: .fiveHour, quota: quota(79), alreadyFired: [])
        XCTAssertNil(result)
    }

    func testCrossingEightyWarnsOnce() {
        let first = BudgetAlert.usageAlert(provider: .claude, period: .fiveHour, quota: quota(81), alreadyFired: [])
        XCTAssertEqual(first?.alert.kind, .usage(provider: .claude, period: .fiveHour, threshold: 80))
        XCTAssertEqual(first?.alert.percent, 81)
        let again = BudgetAlert.usageAlert(provider: .claude, period: .fiveHour, quota: quota(84), alreadyFired: [first!.key])
        XCTAssertNil(again, "the same threshold in the same window warns only once")
    }

    func testNinetyFiveWarnsAfterEighty() {
        let eighty = BudgetAlert.usageKey(provider: .claude, period: .fiveHour, threshold: 80, resetsAt: reset)
        let result = BudgetAlert.usageAlert(provider: .claude, period: .fiveHour, quota: quota(96), alreadyFired: [eighty])
        XCTAssertEqual(result?.alert.kind, .usage(provider: .claude, period: .fiveHour, threshold: 95))
        XCTAssertTrue(result?.alert.isUrgent ?? false)
    }

    func testJumpingStraightPastBothThresholdsGivesOneUrgentWarning() {
        let result = BudgetAlert.usageAlert(provider: .codex, period: .weekly, quota: quota(97), alreadyFired: [])
        XCTAssertEqual(result?.alert.kind, .usage(provider: .codex, period: .weekly, threshold: 95))
        XCTAssertEqual(result?.alsoFired.count, 1, "the skipped 80% is marked too, so it doesn't follow")
    }

    func testANewWindowWarnsAgain() {
        let old = BudgetAlert.usageKey(provider: .claude, period: .fiveHour, threshold: 80, resetsAt: reset)
        let result = BudgetAlert.usageAlert(
            provider: .claude, period: .fiveHour,
            quota: quota(82, resetsAt: "2026-12-10T10:00:00Z"), alreadyFired: [old]
        )
        XCTAssertNotNil(result)
    }

    func testSpendBudgetOffByDefault() {
        XCTAssertNil(BudgetAlert.spendAlert(todayUSD: 500, budgetUSD: 0, day: "2026-12-09", alreadyFired: []))
    }

    func testSpendBudgetWarnsOncePerDay() {
        let first = BudgetAlert.spendAlert(todayUSD: 10.5, budgetUSD: 10, day: "2026-12-09", alreadyFired: [])
        XCTAssertEqual(first?.alert.kind, .spend(budgetUSD: 10))
        XCTAssertEqual(first?.alert.spentUSD, 10.5)
        XCTAssertNil(BudgetAlert.spendAlert(todayUSD: 14, budgetUSD: 10, day: "2026-12-09", alreadyFired: [first!.key]))
        XCTAssertNotNil(BudgetAlert.spendAlert(todayUSD: 11, budgetUSD: 10, day: "2026-12-10", alreadyFired: [first!.key]))
    }

    func testSpendUnderBudgetIsQuiet() {
        XCTAssertNil(BudgetAlert.spendAlert(todayUSD: 9.99, budgetUSD: 10, day: "2026-12-09", alreadyFired: []))
    }

    func testMoneyIsShownWithoutCentsWhenRound() {
        XCTAssertEqual(BudgetAlert.money(10), "$10")
        XCTAssertEqual(BudgetAlert.money(10.5), "$10.50")
    }

    func testFiredKeysForgetOldDaysAndWindows() {
        let keys: Set<String> = ["spend|2026-12-01", "spend|2026-12-09", "usage|claude|fiveHour|80|x"]
        let kept = BudgetAlert.pruned(keys, today: "2026-12-09", liveUsageKeys: [])
        XCTAssertEqual(kept, ["spend|2026-12-09"])
    }

    func testBudgetRanksBelowVolumeAndAboveTimer() {
        let ranked = LiveActivity.ranked(
            needsApproval: false, volumeShowing: true, budgetShowing: true,
            timerVisible: true, agentWorking: true, musicPlaying: false
        )
        XCTAssertEqual(ranked, [.volume, .budget, .timer, .agent])
    }

    nonisolated private final class CountingDefaults: UserDefaults {
        private let writes = OSAllocatedUnfairLock(initialState: 0)
        var firedKeyWrites: Int { writes.withLock { $0 } }

        override func set(_ value: Any?, forKey defaultName: String) {
            if defaultName == BudgetAlertCenter.firedKeysKey { writes.withLock { $0 += 1 } }
            super.set(value, forKey: defaultName)
        }
    }

    @MainActor
    func testCenterWritesFiredKeysOnlyWhenTheyChange() throws {
        let suite = "BudgetAlertWrites-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(CountingDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(10, forKey: MochiPreferences.dailyBudgetUSDKey)
        let center = BudgetAlertCenter(defaults: defaults)
        center.check(.init(todaySpendUSD: 0, day: "2026-12-09"))
        XCTAssertEqual(defaults.firedKeyWrites, 0)

        center.check(.init(todaySpendUSD: 12, day: "2026-12-09"))
        center.check(.init(todaySpendUSD: 14, day: "2026-12-09"))
        XCTAssertEqual(defaults.firedKeyWrites, 1)

        center.check(.init(todaySpendUSD: 0, day: "2026-12-10"))
        center.check(.init(todaySpendUSD: 0, day: "2026-12-10"))
        XCTAssertEqual(defaults.firedKeyWrites, 2)
        XCTAssertEqual(defaults.stringArray(forKey: BudgetAlertCenter.firedKeysKey), [])
    }

    @MainActor
    func testCenterWarnsOnceAndRemembersAcrossChecks() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "BudgetAlertTests-\(UUID().uuidString)"))
        let center = BudgetAlertCenter(defaults: defaults, displayDuration: .seconds(60))
        let future = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600))
        let snapshot = BudgetAlertCenter.Snapshot(
            claudeFiveHour: QuotaPeriod(utilization: 85, resetsAt: future),
            claudeWeekly: QuotaPeriod(utilization: 40, resetsAt: future),
            codexFiveHour: nil, codexWeekly: nil,
            todaySpendUSD: 3, day: "2026-12-09"
        )
        center.check(snapshot)
        XCTAssertTrue(center.isShowing)
        XCTAssertEqual(center.alert?.kind, .usage(provider: .claude, period: .fiveHour, threshold: 80))

        let fresh = BudgetAlertCenter(defaults: defaults, displayDuration: .seconds(60))
        fresh.check(snapshot)
        XCTAssertFalse(fresh.isShowing, "a relaunch doesn't repeat a warning already given")
    }

    @MainActor
    func testCenterRespectsTheDailyBudgetAndTheUsageSwitch() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "BudgetAlertTests-\(UUID().uuidString)"))
        defaults.set(false, forKey: MochiPreferences.usageAlertsEnabledKey)
        defaults.set(10.0, forKey: MochiPreferences.dailyBudgetUSDKey)
        let center = BudgetAlertCenter(defaults: defaults, displayDuration: .seconds(60))
        let future = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600))
        center.check(BudgetAlertCenter.Snapshot(
            claudeFiveHour: QuotaPeriod(utilization: 99, resetsAt: future), claudeWeekly: nil,
            codexFiveHour: nil, codexWeekly: nil, todaySpendUSD: 12, day: "2026-12-09"
        ))
        XCTAssertEqual(center.alert?.kind, .spend(budgetUSD: 10), "usage warnings are off; the budget still counts")
    }

    // MARK: T3 pools

    private func pool(
        _ used: [(name: String, session: Double, weekly: Double)], driver: String = "codex", resetsIn: TimeInterval = 3600
    ) -> UsagePool {
        let reset = Date().addingTimeInterval(resetsIn)
        return UsagePool(driver: driver, accounts: used.map { account in
            T3UsageAccount(
                id: "env:\(account.name)", driver: driver, name: account.name, plan: nil, checkedAt: nil,
                windows: [
                    .init(id: "primary", kind: "session", label: "Session", quota: QuotaPeriod(utilization: account.session, resetDate: reset)),
                    .init(id: "secondary", kind: "weekly", label: "Weekly", quota: QuotaPeriod(utilization: account.weekly, resetDate: reset)),
                ])
        })
    }

    func testAPoolWarnsOnItsAverageOnceEvenWhenItsNextResetMoves() {
        let first = BudgetAlert.poolAlerts(pool([("Codex", 75, 0), ("Codex Work", 90, 0)]), alreadyFired: [])
        XCTAssertEqual(first.fired.map(\.alert.title), ["Codex 82%"])

        let later = BudgetAlert.poolAlerts(
            pool([("Codex", 76, 0), ("Codex Work", 90, 0)], resetsIn: 9000), alreadyFired: Set(first.fired.map(\.key)))
        XCTAssertEqual(later.fired.count, 0)
    }

    func testAPoolCanWarnAgainOnlyAfterItsAverageFellWell() {
        let key = BudgetAlert.poolKey(driver: "codex", limitId: "session", threshold: 80)
        XCTAssertTrue(BudgetAlert.poolAlerts(pool([("Codex", 72, 0)]), alreadyFired: [key]).keep.contains(key))
        XCTAssertFalse(BudgetAlert.poolAlerts(pool([("Codex", 69, 0)]), alreadyFired: [key]).keep.contains(key))
    }

    func testAnAccountRunningOutNamesTheOneWithRoom() {
        let result = BudgetAlert.poolAlerts(pool([("Codex", 40, 10), ("Codex Work", 20, 100), ("Codex Old", 70, 0)]), alreadyFired: [])
        XCTAssertEqual(result.fired.count, 1)
        XCTAssertEqual(result.fired.first?.alert.title, "Codex Work is out")
        XCTAssertEqual(result.fired.first?.alert.detail, "Codex has 60% left")
        XCTAssertTrue(result.fired.first?.alert.isUrgent ?? false)
        XCTAssertTrue(result.keep.contains(BudgetAlert.accountOutKey(accountId: "env:Codex Work")))
    }

    func testALoneAccountRunningOutIsOnlyTheUsualWarning() {
        let result = BudgetAlert.poolAlerts(pool([("Codex", 100, 0)]), alreadyFired: [])
        XCTAssertEqual(result.fired.map(\.alert.title), ["Codex 100%"])
    }

    func testAPoolOnlyWorriesItsOwnBuddies() throws {
        let codex = try XCTUnwrap(BudgetAlert.poolAlerts(pool([("Codex", 85, 0)]), alreadyFired: []).fired.first?.alert)
        XCTAssertTrue(codex.concerns(.codex))
        XCTAssertFalse(codex.concerns(.claude))

        let other = try XCTUnwrap(BudgetAlert.poolAlerts(pool([("Cursor", 85, 0)], driver: "cursor"), alreadyFired: []).fired.first?.alert)
        XCTAssertTrue(other.concerns(.grok))
        XCTAssertFalse(other.concerns(.t3(driver: "opencode")))
        XCTAssertFalse(AgentProvider.allCases.contains(where: other.concerns))
    }

    func testPoolsThatCannotBeReadKeepTheirKeys() {
        let codexKey = BudgetAlert.poolKey(driver: "codex", limitId: "session", threshold: 80)
        let outKey = BudgetAlert.accountOutKey(accountId: "env:Codex")
        let keys: Set<String> = [codexKey, outKey, "spend|2026-12-09"]
        XCTAssertEqual(BudgetAlert.unreadPoolKeys(keys, pools: []), [codexKey, outKey])
        XCTAssertEqual(BudgetAlert.unreadPoolKeys(keys, pools: [pool([("Codex", 5, 0)])]), [])
    }

    @MainActor
    func testCenterRemembersPoolWarningsWhileT3IsClosed() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "BudgetAlertTests-\(UUID().uuidString)"))
        let full = pool([("Codex", 85, 0), ("Codex Work", 85, 0)])
        let center = BudgetAlertCenter(defaults: defaults, displayDuration: .seconds(60))
        center.check(.init(todaySpendUSD: 0, day: "2026-12-09", pools: [full]))
        XCTAssertEqual(center.alert?.title, "Codex 85%")
        center.check(.init(todaySpendUSD: 0, day: "2026-12-09"))

        let fresh = BudgetAlertCenter(defaults: defaults, displayDuration: .seconds(60))
        fresh.check(.init(todaySpendUSD: 0, day: "2026-12-09", pools: [full]))
        XCTAssertFalse(fresh.isShowing)
    }

    @MainActor
    func testPoolsRespectTheUsageSwitch() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "BudgetAlertTests-\(UUID().uuidString)"))
        defaults.set(false, forKey: MochiPreferences.usageAlertsEnabledKey)
        let center = BudgetAlertCenter(defaults: defaults, displayDuration: .seconds(60))
        center.check(.init(todaySpendUSD: 0, day: "2026-12-09", pools: [pool([("Codex", 100, 0), ("Codex Work", 99, 0)])]))
        XCTAssertFalse(center.isShowing)
    }
}
