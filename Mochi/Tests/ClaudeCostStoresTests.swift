import Foundation
import XCTest
@testable import Mochi

@MainActor
final class ClaudeCostStoresTests: XCTestCase {
    private static let sharedFolder = URL(fileURLWithPath: "/Users/someone/.claude")
    private static let work = account(".claude", name: "Work", isDefault: true)
    private static let personal = account(".claude-personal", name: "Personal")
    private static let team = account(".claude-team", name: "Team")

    private static func account(_ folder: String, name: String, isDefault: Bool = false) -> ClaudeAccount {
        let directory = URL(fileURLWithPath: "/Users/someone/\(folder)")
        return ClaudeAccount(
            key: directory.path, directory: directory, isDefault: isDefault,
            name: name, color: .orange, isMochiEnabled: true
        )
    }

    private var sharedStore: CostHistoryStore!
    private var createdKeys: [String] = []

    private func makeStores() -> ClaudeCostStores {
        sharedStore = CostHistoryStore { _ in [:] }
        return ClaudeCostStores(sharedStore: sharedStore, sharedStoreDirectory: Self.sharedFolder) { [unowned self] account, _ in
            createdKeys.append(account.key)
            return CostHistoryStore { _ in [:] }
        }
    }

    func testAccountInTheSharedFolderUsesTheSharedStore() {
        let stores = makeStores()
        stores.sync(with: [Self.work])

        XCTAssertTrue(stores.store(for: Self.work) === sharedStore)
    }

    // CLAUDE_CONFIG_DIR can make another folder the default; it must read its own spend, not ~/.claude's.
    func testDefaultAccountInAnotherFolderReadsItsOwnFolder() {
        let stores = makeStores()
        let defaultElsewhere = Self.account(".claude-work", name: "Work", isDefault: true)

        stores.sync(with: [defaultElsewhere, Self.work])

        XCTAssertEqual(createdKeys, [defaultElsewhere.key])
    }

    func testSyncCreatesAStorePerAccountOutsideTheSharedFolder() {
        let stores = makeStores()

        stores.sync(with: [Self.work, Self.personal, Self.team])

        XCTAssertEqual(Set(createdKeys), [Self.personal.key, Self.team.key])
    }

    func testSyncStopsTrackingAccountsSwitchedOff() {
        let stores = makeStores()
        stores.sync(with: [Self.work, Self.personal, Self.team])

        stores.sync(with: [Self.work, Self.personal])

        XCTAssertEqual(stores.trackedAccountKeys, [Self.personal.key])
    }

    func testSwitchedOffAccountHasNoStore() {
        let stores = makeStores()
        stores.sync(with: [Self.work, Self.personal])

        stores.sync(with: [Self.work])

        XCTAssertNil(stores.store(for: Self.personal))
    }

    func testBudgetIncludesEnabledAccountsOnlyAndCountsSharedProjectsOnce() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        func makeAccount(_ name: String, enabled: Bool = true) throws -> ClaudeAccount {
            let directory = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            return ClaudeAccount(key: ClaudeAccountStore.key(for: directory), directory: directory, isDefault: name == "default",
                                 name: name, color: .orange, isMochiEnabled: enabled)
        }
        let primary = try makeAccount("default")
        let work = try makeAccount("work")
        let alias = try makeAccount("alias")
        let disabled = try makeAccount("disabled", enabled: false)
        let projects = primary.directory.appendingPathComponent("projects")
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: alias.directory.appendingPathComponent("projects"),
                                                   withDestinationURL: projects)

        func cost(_ dollars: Int) -> CostHistoryStore {
            CostHistoryStore { now in
                let day = DailyCostReport.dayKey(now, calendar: .current)
                return [day: ["claude-opus-4": ModelTokenTotals(costNanos: dollars * 1_000_000_000)]]
            }
        }
        let standard = cost(3)
        let workCost = cost(8)
        await standard.refresh()
        await workCost.refresh()
        let stores = ClaudeCostStores(sharedStore: standard, sharedStoreDirectory: primary.directory) { account, _ in
            XCTAssertEqual(account.key, work.key)
            return workCost
        }
        defer { workCost.stop() }
        stores.sync(with: [alias, primary, work, work, disabled])

        let spend = BudgetAlertCenter.Snapshot.todaySpend(now: Date(), claude: stores, other: [])
        XCTAssertEqual(spend, 11)
        XCTAssertTrue(stores.store(for: primary) === standard)
        XCTAssertNil(stores.store(for: alias))
        XCTAssertNil(stores.store(for: disabled))

        let defaults = try XCTUnwrap(UserDefaults(suiteName: "ClaudeDailyBudget-\(UUID().uuidString)"))
        defaults.set(10, forKey: MochiPreferences.dailyBudgetUSDKey)
        let center = BudgetAlertCenter(defaults: defaults)
        center.check(.init(todaySpendUSD: spend, day: BudgetAlertCenter.dayString(Date())))
        XCTAssertEqual(center.alert?.kind, .spend(budgetUSD: 10))

        stores.sync(with: [work])
        XCTAssertEqual(BudgetAlertCenter.Snapshot.todaySpend(now: Date(), claude: stores, other: []), 8)

        stores.sync(with: [])
        XCTAssertEqual(BudgetAlertCenter.Snapshot.todaySpend(now: Date(), claude: stores, other: []), 3)
    }

    func testSymlinkedAccountsKeepTheirCacheFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let real = root.appendingPathComponent("dotfiles/claude-work")
        try FileManager.default.createDirectory(at: real.appendingPathComponent("projects"), withIntermediateDirectories: true)
        let link = root.appendingPathComponent(".claude-work")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let account = ClaudeAccount(key: ClaudeAccountStore.key(for: link), directory: link, isDefault: false,
                                    name: "work", color: .orange, isMochiEnabled: true)

        let suffix = ClaudeAccountStore.storageSuffix(for: ClaudeAccountStore.key(for: real))
        XCTAssertEqual(ClaudeCostStores.cacheFile(for: account), "claude-\(suffix).json")
    }

    func testSwitchingAnAccountBackOnReusesItsStore() {
        let stores = makeStores()
        stores.sync(with: [Self.work, Self.personal])
        stores.sync(with: [Self.work])

        stores.sync(with: [Self.work, Self.personal])

        XCTAssertEqual(createdKeys, [Self.personal.key])
    }
}
