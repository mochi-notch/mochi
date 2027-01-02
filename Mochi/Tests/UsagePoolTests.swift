import XCTest
@testable import Mochi

final class UsagePoolTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func window(
        _ id: String, _ kind: String, _ label: String, _ used: Double, resetsIn: TimeInterval? = 3600
    ) -> T3UsageAccount.Window {
        .init(id: id, kind: kind, label: label,
              quota: QuotaPeriod(utilization: used, resetDate: resetsIn.map { now.addingTimeInterval($0) }))
    }

    private func account(_ name: String, driver: String = "codex", _ windows: [T3UsageAccount.Window]) -> T3UsageAccount {
        T3UsageAccount(id: "env:\(name)", driver: driver, name: name, plan: nil, checkedAt: nil, windows: windows)
    }

    private var codexPool: UsagePool {
        UsagePool(driver: "codex", accounts: [
            account("Codex", [
                window("primary", "session", "Session", 0, resetsIn: 17_880),
                window("secondary", "weekly", "Weekly", 5, resetsIn: 522_000),
            ]),
            account("Codex Work", [
                window("primary", "session", "Session", 23, resetsIn: 720),
                window("secondary", "weekly", "Weekly", 4, resetsIn: 586_800),
                window("individual", "monthly", "Monthly credit limit", 100, resetsIn: 2_500_000),
            ]),
        ])
    }

    func testAveragesMatchWhatT3ShowsAsLeft() throws {
        let limits = codexPool.limits(now: now)

        XCTAssertEqual(limits.map(\.title), ["Session", "Weekly", "Monthly credit"])
        XCTAssertEqual(limits.map(\.percentUsed), [11, 4, 100], "T3 shows 89%, 96% and 0% left")
        XCTAssertEqual(limits[0].members.map(\.percentUsed), [0, 23])
        XCTAssertEqual(limits[0].resetDate, now.addingTimeInterval(720))
        XCTAssertEqual(limits[0].percentBack, 12)
        XCTAssertEqual(limits[1].percentBack, 3)
    }

    func testAnAccountWithoutALimitIsLeftOutOfItsAverage() {
        XCTAssertEqual(codexPool.limits(now: now)[2].members.map(\.id), ["env:Codex Work"])
    }

    func testALimitPastItsResetCountsAsUnused() {
        let pool = UsagePool(driver: "codex", accounts: [
            account("Codex", [window("primary", "session", "Session", 100, resetsIn: -60)]),
            account("Codex Work", [window("primary", "session", "Session", 50)]),
        ])
        XCTAssertEqual(pool.limits(now: now)[0].percentUsed, 25)
        XCTAssertFalse(pool.accounts[0].isOut(now: now))
    }

    func testMainLimitsPoolByKindWhenPlansNumberThemDifferently() {
        let pool = UsagePool(driver: "codex", accounts: [
            account("Codex", [window("primary", "weekly", "Weekly", 40)]),
            account("Codex Work", [window("primary", "session", "Session", 10), window("secondary", "weekly", "Weekly", 20)]),
        ])
        let limits = pool.limits(now: now)
        XCTAssertEqual(limits.map(\.id), ["session", "weekly"])
        XCTAssertEqual(limits.map(\.percentUsed), [10, 30])
    }

    func testMainLimitFollowsThePreferenceThenTheOtherThenTheFullest() {
        XCTAssertEqual(codexPool.mainLimit(preferring: .session, now: now)?.id, "session")
        XCTAssertEqual(codexPool.mainLimit(preferring: .weekly, now: now)?.id, "weekly")

        let weeklyOnly = UsagePool(driver: "codex", accounts: [account("Codex", [window("primary", "weekly", "Weekly", 40)])])
        XCTAssertEqual(weeklyOnly.mainLimit(preferring: .session, now: now)?.id, "weekly")

        let cursor = UsagePool(driver: "cursor", accounts: [account("My Cursor", driver: "cursor", [
            window("auto", "monthly", "Cursor Models", 3),
            window("total", "monthly", "Overall", 8),
        ])])
        XCTAssertEqual(cursor.mainLimit(preferring: .session, now: now)?.title, "Overall")
        XCTAssertEqual(cursor.limits(now: now).count, 2)
    }

    func testALoneAccountKeepsItsNameAndSeveralShareTheProviders() {
        XCTAssertEqual(codexPool.name, "Codex")
        XCTAssertEqual(UsagePool(driver: "cursor", accounts: [account("My Cursor", driver: "cursor", [])]).name, "My Cursor")
        XCTAssertEqual(UsagePool.providerName("kiro"), "Kiro")
    }

    func testOnlySessionAndWeeklyLimitsMakeAnAccountRunOut() {
        XCTAssertEqual(codexPool.accounts.map { $0.isOut(now: now) }, [false, false], "monthly credits are extra")
        XCTAssertTrue(account("Codex", [window("secondary", "weekly", "Weekly", 100)]).isOut(now: now))
    }

    func testReportSkipsEntriesItCannotRead() throws {
        let json = #"""
        {"readAt":"2027-01-02T05:49:00.000Z","cached":true,"accounts":[
          {"id":"env:codex","driver":"codex","displayName":"Codex","email":"sam@example.com","plan":"ChatGPT Plus",
           "limits":{"checkedAt":"2027-01-02T05:48:50.000Z","windows":[
             {"id":"primary","kind":"session","label":"Session","usedPercent":12.5,"resetsAt":"2027-01-02T10:48:50.000Z"},
             {"id":"odd","kind":"session"}]}},
          {"id":7,"driver":["new shape"]},
          {"id":"env:kiro","driver":"kiro","displayName":"","limits":{"unavailable":{"reason":"unsupported"},"windows":[]}}
        ],"quotaSources":[],"notices":[]}
        """#
        let accounts = try JSONDecoder().decode(T3UsageReport.self, from: Data(json.utf8)).accounts

        XCTAssertEqual(accounts.map(\.id), ["env:codex", "env:kiro"])
        XCTAssertEqual(accounts[0].windows.map(\.id), ["primary"])
        XCTAssertEqual(accounts[0].windows[0].quota.utilization, 12.5)
        XCTAssertNotNil(accounts[0].checkedAt)
        XCTAssertEqual(accounts[1].name, "Kiro")
    }
}
