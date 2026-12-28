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

    @MainActor
    func testEachCodexAccountWarnsForItself() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "BudgetAlertTests-\(UUID().uuidString)"))
        let center = BudgetAlertCenter(defaults: defaults, displayDuration: .seconds(60))
        let future = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600))
        let full = QuotaPeriod(utilization: 85, resetsAt: future)
        // The default account already warned for a window that resets at the same moment.
        defaults.set(
            [BudgetAlert.usageKey(provider: .codex, period: .fiveHour, threshold: 80, resetsAt: future)],
            forKey: BudgetAlertCenter.firedKeysKey)
        center.check(BudgetAlertCenter.Snapshot(
            claudeFiveHour: nil, claudeWeekly: nil, codexFiveHour: full, codexWeekly: nil,
            todaySpendUSD: 0, day: "2026-12-09", codexAccountName: "Personal",
            otherCodexAccounts: [.init(id: "work", name: "Business", fiveHour: full, weekly: nil)]
        ))
        XCTAssertEqual(center.alert?.accountName, "Business")
        XCTAssertEqual(center.alert?.title, "Business 85%")
    }
}
