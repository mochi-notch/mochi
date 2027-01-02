import os
import XCTest
@testable import Mochi

@MainActor
final class T3UsageStoreTests: XCTestCase {
    nonisolated private final class Answer: Sendable {
        private let state = OSAllocatedUnfairLock<String?>(initialState: nil)
        var json: String? {
            get { state.withLock { $0 } }
            set { state.withLock { $0 = newValue } }
        }
    }

    private var defaults: UserDefaults!
    private var suite: String!
    private let answer = Answer()
    private var hasLauncher = true
    private var ownReadings: Set<AgentProvider> = []

    override func setUp() async throws {
        suite = "T3UsageStoreTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    private func makeStore() -> T3UsageStore {
        T3UsageStore(
            defaults: defaults,
            hasLauncher: { [unowned self] in hasLauncher },
            read: { [answer] in answer.json.map { Data($0.utf8) } },
            hasOwnReading: { [unowned self] in ownReadings.contains($0) }
        )
    }

    private func report(_ accounts: (id: String, driver: String, name: String, used: Double?)..., checkedAt: Date = Date()) -> String {
        let checked = ISO8601Timestamps.fractional.string(from: checkedAt)
        let entries = accounts.map { account in
            let windows = account.used.map {
                #"{"id":"primary","kind":"session","label":"Session","usedPercent":\#($0),"resetsAt":"2099-01-01T00:00:00.000Z"}"#
            } ?? ""
            return #"{"id":"\#(account.id)","driver":"\#(account.driver)","displayName":"\#(account.name)","email":"sam@example.com","limits":{"checkedAt":"\#(checked)","windows":[\#(windows)]}}"#
        }
        return #"{"accounts":[\#(entries.joined(separator: ","))]}"#
    }

    func testT3TakesOverOnlyForSeveralAccountsOrWhenMochiHasNoReading() async {
        ownReadings = [.claude, .codex]
        answer.json = report(
            ("a", "claudeAgent", "Claude", 10), ("b", "codex", "Codex", 20), ("c", "codex", "Codex Work", 40),
            ("d", "antigravity", "Antigravity", 5), ("e", "cursor", "My Cursor", 8))
        let store = makeStore()
        await store.refreshNow()

        XCTAssertNil(store.pool(for: .claude), "one account Mochi reads itself")
        XCTAssertEqual(store.pool(for: .codex)?.accounts.count, 2)
        XCTAssertEqual(store.pool(for: .gemini)?.name, "Antigravity")
        XCTAssertEqual(store.otherPools.map(\.name), ["My Cursor"])
        XCTAssertEqual(store.pools.map(\.driver), ["claudeAgent", "codex", "antigravity", "cursor"])

        ownReadings = []
        XCTAssertNotNil(store.pool(for: .claude))
    }

    func testReadingsSurviveARelaunchWithoutTheEmail() async throws {
        answer.json = report(("b", "codex", "Codex", 20))
        await makeStore().refreshNow()

        let saved = try XCTUnwrap(defaults.data(forKey: T3UsageStore.cacheKey))
        XCTAssertFalse(String(decoding: saved, as: UTF8.self).contains("example.com"))
        XCTAssertEqual(makeStore().accounts.map(\.name), ["Codex"])
    }

    func testNumbersTurnStaleOnceT3StopsAnswering() async {
        answer.json = report(("b", "codex", "Codex", 20))
        let store = makeStore()
        let start = Date()
        await store.refreshNow(now: start)

        answer.json = nil
        await store.refreshNow(now: start.addingTimeInterval(300))
        XCTAssertFalse(store.isStale, "one missed answer isn't a closed app")

        await store.refreshNow(now: start.addingTimeInterval(T3UsageStore.staleAfter + 1))
        XCTAssertTrue(store.isStale)
        XCTAssertEqual(store.pools.first?.isStale, true)
        XCTAssertEqual(store.accounts.count, 1)

        answer.json = report(("b", "codex", "Codex", 21))
        await store.refreshNow()
        XCTAssertFalse(store.isStale)
    }

    func testRemovingT3ForgetsItsAccounts() async {
        answer.json = report(("b", "codex", "Codex", 20))
        let store = makeStore()
        await store.refreshNow()

        hasLauncher = false
        await store.refreshNow()

        XCTAssertEqual(store.accounts, [])
        XCTAssertNil(defaults.data(forKey: T3UsageStore.cacheKey))
    }

    func testLimitsAreHeldWhileT3StartsUp() async {
        let start = Date()
        answer.json = report(("b", "codex", "Codex", 20), checkedAt: start)
        let store = makeStore()
        await store.refreshNow(now: start)

        answer.json = report(("b", "codex", "Codex", nil), checkedAt: start)
        await store.refreshNow(now: start.addingTimeInterval(60))
        XCTAssertEqual(store.pools.first?.limits().first?.percentUsed, 20)

        await store.refreshNow(now: start.addingTimeInterval(T3UsageStore.staleAfter + 1))
        XCTAssertEqual(store.pools, [], "T3 really has no limits for it")
    }

    func testHiddenProvidersStayHidden() async {
        answer.json = report(("e", "cursor", "My Cursor", 8))
        let store = makeStore()
        await store.refreshNow()
        store.setHidden(true, driver: "cursor")

        XCTAssertEqual(store.visibleOtherPools, [])
        XCTAssertEqual(store.otherPools.count, 1)
        XCTAssertEqual(makeStore().hiddenDrivers, ["cursor"])

        store.setHidden(false, driver: "cursor")
        XCTAssertEqual(store.visibleOtherPools.count, 1)
    }
}
