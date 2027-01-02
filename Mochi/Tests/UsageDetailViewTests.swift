import SwiftUI
import XCTest
@testable import Mochi

@MainActor
final class UsageDetailViewTests: XCTestCase {


    private func usageView(
        claude: ClaudeUsageService = ClaudeUsageService(),
        codex: CodexUsageService = CodexUsageService(),
        codexCostStore: CostHistoryStore = CostHistoryStore(provider: .codex) { _ in [:] },
        geminiCostStore: CostHistoryStore = CostHistoryStore(provider: .gemini) { _ in [:] },
        defaultTab: UsageDetailView.UsageTab = .provider(.claude),
        accounts: [UsageDetailView.ClaudeAccountCost] = [],
        t3Usage: T3UsageStore? = nil
    ) -> UsageDetailView {
        UsageDetailView(
            claudeUsage: claude, codexUsage: codex,
            costStore: CostHistoryStore { _ in [:] },
            codexCostStore: codexCostStore,
            geminiCostStore: geminiCostStore,
            defaultTab: defaultTab,
            claudeAccounts: accounts,
            t3Usage: t3Usage ?? t3Store(json: "")
        )
    }

    private func withUsage(_ percent: Double) -> ClaudeUsageService {
        let usage = ClaudeUsageService()
        usage.currentUsage = QuotaPeriod(utilization: percent, resetDate: nil)
        return usage
    }

    // MARK: - Tabs

    func testOpensOnTheAskedForProviderWhenItHasData() {
        let codex = CodexUsageService()
        codex.currentUsage = QuotaPeriod(utilization: 5, resetDate: nil)
        let view = usageView(claude: withUsage(5), codex: codex, defaultTab: .provider(.codex))

        XCTAssertEqual(view.tabs, [.provider(.claude), .provider(.codex)])
        XCTAssertEqual(view.resolvedTab, .provider(.codex))
    }

    func testOpensOnAProviderWithDataWhenTheAskedForOneHasNone() {
        XCTAssertEqual(
            usageView(claude: withUsage(5), defaultTab: .provider(.codex)).resolvedTab, .provider(.claude))
        XCTAssertEqual(
            usageView(claude: withUsage(5), defaultTab: .pool(driver: "gone")).resolvedTab, .provider(.claude))
    }

    func testKeepsTheAskedForProviderWhenNothingHasData() {
        XCTAssertEqual(usageView(defaultTab: .provider(.codex)).resolvedTab, .provider(.codex))
    }

    // MARK: - T3 Code accounts

    private func t3Store(json: String, mochiReads: Bool = true) -> T3UsageStore {
        let suite = "UsageDetailViewTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return T3UsageStore(
            defaults: defaults,
            hasLauncher: { true },
            read: { Data(json.utf8) },
            hasOwnReading: { _ in mochiReads })
    }

    private func t3Store(accounts: [(id: String, driver: String, name: String)], mochiReads: Bool = true) async -> T3UsageStore {
        let entries = accounts.map {
            #"{"id":"\#($0.id)","driver":"\#($0.driver)","displayName":"\#($0.name)","limits":{"windows":"#
                + #"[{"id":"primary","kind":"session","label":"Session","usedPercent":20}]}}"#
        }
        let store = t3Store(json: #"{"accounts":[\#(entries.joined(separator: ","))]}"#, mochiReads: mochiReads)
        await store.refreshNow()
        return store
    }

    func testSeveralAccountsShowT3sLimitsInsteadOfMochis() async {
        let store = await t3Store(accounts: [("1", "codex", "Codex"), ("2", "codex", "Codex Business")])
        let view = usageView(defaultTab: .provider(.codex), t3Usage: store)

        XCTAssertEqual(view.tabs, [.provider(.codex)])
        XCTAssertEqual(view.resolvedPool?.accounts.map(\.name), ["Codex", "Codex Business"])
    }

    func testOneAccountKeepsMochisOwnLimitsWhenThereAreSome() async {
        let accounts = [(id: "1", driver: "claudeAgent", name: "Claude")]
        let own = usageView(claude: withUsage(12), t3Usage: await t3Store(accounts: accounts))
        XCTAssertNil(own.resolvedPool)
        XCTAssertEqual(own.periods.first?.percentUsed, 12)

        let borrowed = usageView(t3Usage: await t3Store(accounts: accounts, mochiReads: false))
        XCTAssertEqual(borrowed.resolvedPool?.driver, "claudeAgent")
    }

    func testProvidersOnlyT3KnowsGetTheirOwnTabs() async {
        let store = await t3Store(accounts: [("1", "cursor", "Grok Build"), ("2", "opencode", "OpenCode")])
        let view = usageView(claude: withUsage(5), defaultTab: .pool(driver: "cursor"), t3Usage: store)

        XCTAssertEqual(view.tabs, [.provider(.claude), .pool(driver: "cursor"), .pool(driver: "opencode")])
        XCTAssertEqual(view.resolvedPool?.driver, "cursor")
        XCTAssertEqual(view.tabTitle(.pool(driver: "cursor")), "Grok Build")
    }

    func testAProviderSwitchedOffInSettingsHasNoTab() async {
        let store = await t3Store(accounts: [("1", "cursor", "Grok Build")])
        store.setHidden(true, driver: "cursor")

        XCTAssertEqual(usageView(claude: withUsage(5), t3Usage: store).tabs, [.provider(.claude)])
        let opened = usageView(claude: withUsage(5), defaultTab: .pool(driver: "cursor"), t3Usage: store)
        XCTAssertEqual(opened.tabs, [.provider(.claude)])
        XCTAssertEqual(opened.resolvedTab, .provider(.claude))
    }

    func testLimitDetailNamesTheOnlyAccountThatHasIt() {
        func account(_ name: String, _ kinds: [String]) -> T3UsageAccount {
            T3UsageAccount(
                id: name, driver: "codex", name: name, plan: nil, checkedAt: nil,
                windows: kinds.map { .init(id: $0, kind: $0, label: $0, quota: QuotaPeriod(utilization: 50, resetDate: nil)) })
        }
        let pool = UsagePool(driver: "codex", accounts: [account("Codex", ["session"]), account("Codex Business", ["session", "monthly"])])
        let limits = pool.limits()

        XCTAssertNil(PooledLimitsView.detail(for: limits[0], in: pool))
        XCTAssertEqual(PooledLimitsView.detail(for: limits[1], in: pool), String(localized: "\("Codex Business") only"))
    }

    // MARK: - Claude accounts

    private func account(_ name: String, cost: CostHistoryStore? = nil) -> UsageDetailView.ClaudeAccountCost {
        UsageDetailView.ClaudeAccountCost(id: name, name: name, color: .orange, cost: cost)
    }

    private static let workSpendNanos = 2_000_000_000
    private static let personalSpendNanos = 5_000_000_000
    private static let bothAccountsSpendUSD = 7.0

    /// A cost history that spent `nanos` today.
    private func costStore(spendingTodayNanos nanos: Int) async -> CostHistoryStore {
        let today = DailyCostReport.dayKey(Date(), calendar: .autoupdatingCurrent)
        let store = CostHistoryStore { _ in
            [today: ["claude-opus-4": ModelTokenTotals(input: 10, costNanos: nanos, requestCount: 1, pricedCount: 1)]]
        }
        await store.refresh()
        return store
    }

    private func workAndPersonalWithSpend() async -> UsageDetailView {
        usageView(
            claude: ClaudeUsageService(),
            accounts: [
                account("Work", cost: await costStore(spendingTodayNanos: Self.workSpendNanos)),
                account("Personal", cost: await costStore(spendingTodayNanos: Self.personalSpendNanos)),
            ]
        )
    }

    func testClaudeChartAddsUpEveryAccountsSpendByModel() async throws {
        let view = await workAndPersonalWithSpend()

        XCTAssertEqual(try XCTUnwrap(view.claudeCostReport?.entries.last).segments.map(\.models), [["claude-opus-4"]])
        XCTAssertEqual(try XCTUnwrap(view.claudeCostReport).windowCostUSD, Self.bothAccountsSpendUSD, accuracy: 1e-9)
    }

    func testAllTabCanExpandClaudeWithTwoAccountsWithSpend() async {
        let view = await workAndPersonalWithSpend()

        XCTAssertTrue(view.canExpandClaudeAccounts)
    }

    func testAllTabCannotExpandClaudeWhenOnlyOneAccountHasSpend() async {
        let view = usageView(
            claude: ClaudeUsageService(),
            accounts: [
                account("Work", cost: CostHistoryStore { _ in [:] }),
                account("Personal", cost: await costStore(spendingTodayNanos: Self.personalSpendNanos)),
            ]
        )

        XCTAssertFalse(view.canExpandClaudeAccounts)
    }

    func testAllTabExpandedClaudeListsEveryAccountWithSpendInOrder() async {
        let view = await workAndPersonalWithSpend()

        XCTAssertEqual(view.claudeAccountsWithSpend.map(\.name), ["Work", "Personal"])
    }

    func testAllTabChartStacksOneClaudeSegmentWhileCollapsed() async throws {
        let view = await workAndPersonalWithSpend()

        let today = try XCTUnwrap(view.allTabCostReport(splittingClaudeAccounts: false)?.entries.last)
        XCTAssertEqual(today.segments.map(\.models), [[CostProvider.claude.rawValue]])
    }

    func testAllTabChartStacksOneSegmentPerClaudeAccountWhileExpanded() async throws {
        let view = await workAndPersonalWithSpend()

        let today = try XCTUnwrap(view.allTabCostReport(splittingClaudeAccounts: true)?.entries.last)
        XCTAssertEqual(today.segments.map(\.models), [["Work"], ["Personal"]])
    }

    func testAllTabChartKeepsTheSameTotalWhileExpanded() async throws {
        let view = await workAndPersonalWithSpend()

        let report = try XCTUnwrap(view.allTabCostReport(splittingClaudeAccounts: true))
        XCTAssertEqual(report.windowCostUSD, Self.bothAccountsSpendUSD, accuracy: 1e-9)
    }

    func testAllTabExpandedClaudeLeavesOutAccountsWithoutSpend() async {
        let view = usageView(
            claude: ClaudeUsageService(),
            accounts: [
                account("Work", cost: CostHistoryStore { _ in [:] }),
                account("Personal", cost: await costStore(spendingTodayNanos: Self.personalSpendNanos)),
                account("Side", cost: nil),
            ]
        )

        XCTAssertEqual(view.claudeAccountsWithSpend.map(\.name), ["Personal"])
    }

    func testClaudeHasDataWhenOnlyAnotherAccountHasSpend() async {
        let view = usageView(
            claude: ClaudeUsageService(),
            accounts: [
                account("Work", cost: CostHistoryStore { _ in [:] }),
                account("Personal", cost: await costStore(spendingTodayNanos: Self.personalSpendNanos)),
            ]
        )

        XCTAssertTrue(view.claudeHasData)
    }

    func testClaudeTabWithoutAccountsShowsTheGivenService() {
        let claude = ClaudeUsageService()
        claude.currentUsage = QuotaPeriod(utilization: 12, resetDate: nil)
        let view = usageView(claude: claude)

        XCTAssertEqual(view.periods.first?.percentUsed, 12)
    }

    // MARK: - Quota rows

    private func geminiUsage(_ ids: [String]) throws -> AntigravityUsageService {
        let quota = ids.map { #""\#($0)":{"remaining_fraction":0.9}"# }.joined(separator: ",")
        let json = #"{"state":"idle","quota":{\#(quota)},"observedAt":1000}"#
        let service = AntigravityUsageService(now: { Date(timeIntervalSince1970: 1010) })
        service.apply(try JSONDecoder().decode(AntigravityStatus.self, from: Data(json.utf8)))
        return service
    }

    func testGeminiRowsStartWithSessionAndWeeklyWhateverElseIsReported() throws {
        let rows = UsageDetailView.geminiPeriods(try geminiUsage(["alpha-quota", "gemini-weekly", "gemini-5h"]))
        XCTAssertEqual(rows.map(\.id), ["session", "weekly", "alpha-quota"])
        XCTAssertEqual(rows.map(\.title), [String(localized: "Session"), String(localized: "Weekly"), "Alpha Quota"])
    }

    func testGeminiRowsAreEmptyWithoutQuota() throws {
        XCTAssertTrue(UsageDetailView.geminiPeriods(try geminiUsage([])).isEmpty)
    }

    func testCodexCreditsAreHiddenAtZero() {
        XCTAssertNil(UsageDetailView.visibleCredits(0))
        XCTAssertNil(UsageDetailView.visibleCredits(nil))
        XCTAssertEqual(UsageDetailView.visibleCredits(12.4), 12.4)
    }

    func testEveryDashboardIsTheSameHeight() async throws {
        let today = DailyCostReport.dayKey(Date(), calendar: .autoupdatingCurrent)
        let unpriced = CostHistoryStore { _ in
            [today: ["mystery": ModelTokenTotals(input: 10, output: 5, requestCount: 1, pricedCount: 0)]]
        }
        await unpriced.refresh()
        let report = try XCTUnwrap(unpriced.report)
        let gemini = try geminiUsage(["gemini-5h", "gemini-weekly"])

        func height(_ view: some View, scale: CGFloat) -> CGFloat {
            NSHostingView(rootView: view.environment(\.panelScale, scale).frame(width: 418 * scale)).fittingSize.height
        }
        for (scale, chart) in [(1.0, 105.0), (1.25, 105.0), (1.0, 150.0), (1.25, 150.0)] as [(CGFloat, CGFloat)] {
            let expected = CostDashboardView.contentHeight(chartHeight: chart, panelScale: scale)
            XCTAssertEqual(height(CostDashboardView(report: nil, chartHeight: chart), scale: scale), expected, accuracy: 0.5)
            XCTAssertEqual(height(CostDashboardView(report: report, chartHeight: chart), scale: scale), expected, accuracy: 0.5)
            XCTAssertEqual(height(GeminiUsageDashboard(service: gemini, chartHeight: chart), scale: scale), expected, accuracy: 0.5)
        }
        XCTAssertEqual(CostDashboardView.contentHeight(chartHeight: 105, panelScale: 1), 147)
    }

    func testQuotaRowsCountPairsOfCells() {
        func period(_ id: String) -> UsagePeriodDisplay { UsagePeriodDisplay(id: id, title: id, percentUsed: 1, resetText: nil) }
        XCTAssertEqual(UsageDetailView.quotaRowCount(periods: [], extraCells: 0), 0)
        XCTAssertEqual(UsageDetailView.quotaRowCount(periods: [period("weekly")], extraCells: 0), 1)
        XCTAssertEqual(UsageDetailView.quotaRowCount(periods: [period("session"), period("weekly")], extraCells: 1), 2)
        XCTAssertEqual(UsageDetailView.quotaRowCount(periods: [period("session"), period("weekly"), period("model")], extraCells: 1), 2)
    }

    func testBarsKeepRoomForAnotherTabsSecondRow() {
        let claude = ClaudeUsageService()
        claude.currentUsage = QuotaPeriod(utilization: 5, resetDate: nil)
        let codex = CodexUsageService()
        codex.currentUsage = QuotaPeriod(utilization: 5, resetDate: nil)
        let view = UsageDetailView(
            claudeUsage: claude, codexUsage: codex,
            costStore: CostHistoryStore { _ in [:] },
            codexCostStore: CostHistoryStore(provider: .codex) { _ in [:] },
            geminiCostStore: CostHistoryStore(provider: .gemini) { _ in [:] },
            defaultTab: .provider(.claude), t3Usage: t3Store(json: ""))
        XCTAssertEqual(view.reservedQuotaRows, 1)
        codex.currentExtraCreditsUSD = 12
        XCTAssertEqual(view.reservedQuotaRows, 2)
    }

    // MARK: - Gemini costs

    private func costStore(provider: CostProvider, spendingTodayNanos nanos: Int, model: String) async -> CostHistoryStore {
        let today = DailyCostReport.dayKey(Date(), calendar: .autoupdatingCurrent)
        let store = CostHistoryStore(provider: provider) { _ in
            [today: [model: ModelTokenTotals(input: 10, costNanos: nanos, requestCount: 1, pricedCount: 1)]]
        }
        await store.refresh()
        return store
    }

    func testGeminiTabShowsCostsOnceThereAreSome() async {
        let gemini = await costStore(provider: .gemini, spendingTodayNanos: 3_000_000_000, model: "gemini-4-helium")
        let view = usageView(claude: ClaudeUsageService(), geminiCostStore: gemini, defaultTab: .provider(.gemini))

        XCTAssertTrue(view.showsGeminiCosts)
        XCTAssertTrue(view.geminiHasData)
    }

    func testGeminiTabKeepsTheQuotaChartWithoutCosts() {
        let view = usageView(claude: ClaudeUsageService(), defaultTab: .provider(.gemini))

        XCTAssertFalse(view.showsGeminiCosts)
    }

    /// A clock running ahead can date replies tomorrow, which the chart doesn't cover yet.
    func testGeminiTabKeepsTheQuotaChartWhenCostsAreOutsideTheChart() async {
        let tomorrow = DailyCostReport.dayKey(Date().addingTimeInterval(2 * 86_400), calendar: .autoupdatingCurrent)
        let gemini = CostHistoryStore(provider: .gemini) { _ in
            [tomorrow: ["gemini-helium": ModelTokenTotals(input: 10, requestCount: 1)]]
        }
        await gemini.refresh()
        let view = usageView(claude: ClaudeUsageService(), geminiCostStore: gemini, defaultTab: .provider(.gemini))

        XCTAssertFalse(view.showsGeminiCosts)

        let claude = await costStore(provider: .claude, spendingTodayNanos: 2_000_000_000, model: "claude-opus-4")
        let codex = CostHistoryStore(provider: .codex) { _ in [:] }
        let both = UsageDetailView(
            claudeUsage: ClaudeUsageService(), codexUsage: CodexUsageService(), costStore: claude,
            codexCostStore: codex, geminiCostStore: gemini, defaultTab: .provider(.claude), t3Usage: t3Store(json: ""))
        XCTAssertFalse(both.tabs.contains(.all))
    }

    func testGeminiHasATabWithCostsButNoQuota() async {
        XCTAssertFalse(AntigravityUsageService.shared.hasData)
        let gemini = await costStore(provider: .gemini, spendingTodayNanos: 3_000_000_000, model: "gemini-4-helium")
        let view = usageView(claude: ClaudeUsageService(), geminiCostStore: gemini, defaultTab: .provider(.claude))

        XCTAssertTrue(view.geminiHasData)
        XCTAssertEqual(view.tabs, [.provider(.gemini)])
    }

    func testAllTabIncludesGemini() async throws {
        let claude = await costStore(provider: .claude, spendingTodayNanos: 2_000_000_000, model: "claude-opus-4")
        let codex = await costStore(provider: .codex, spendingTodayNanos: 4_000_000_000, model: "gpt-5.5")
        let gemini = await costStore(provider: .gemini, spendingTodayNanos: 3_000_000_000, model: "gemini-4-helium")
        let view = UsageDetailView(
            claudeUsage: ClaudeUsageService(),
            codexUsage: CodexUsageService(),
            costStore: claude,
            codexCostStore: codex,
            geminiCostStore: gemini,
            defaultTab: .provider(.claude), t3Usage: t3Store(json: "")
        )

        XCTAssertEqual(view.tabs, [.provider(.claude), .provider(.codex), .provider(.gemini), .all])
        XCTAssertEqual(CostSeries.providers.map(\.key), [CostProvider.claude.rawValue, CostProvider.codex.rawValue, CostProvider.gemini.rawValue])
        XCTAssertEqual(CostSeries.providers.last?.color, TerminalColors.geminiAccent)

        let report = try XCTUnwrap(view.allTabCostReport(splittingClaudeAccounts: false))
        XCTAssertEqual(report.windowCostUSD, 9.0, accuracy: 1e-9)
        let today = try XCTUnwrap(report.entries.last)
        XCTAssertEqual(
            today.segments.map(\.models),
            [[CostProvider.claude.rawValue], [CostProvider.codex.rawValue], [CostProvider.gemini.rawValue]]
        )
    }

    func testTabWithoutLimitsLeavesNoRoomForThem() {
        func view(_ codex: CodexUsageService) -> UsageDetailView {
            UsageDetailView(
                claudeUsage: ClaudeUsageService(), codexUsage: codex,
                costStore: CostHistoryStore { _ in [:] },
                codexCostStore: CostHistoryStore(provider: .codex) { _ in [:] },
                geminiCostStore: CostHistoryStore(provider: .gemini) { _ in [:] },
                defaultTab: .provider(.codex), t3Usage: t3Store(json: ""))
        }
        let codex = CodexUsageService()
        XCTAssertFalse(view(codex).showsQuotaSection)
        codex.currentUsage = QuotaPeriod(utilization: 5, resetDate: nil)
        XCTAssertTrue(view(codex).showsQuotaSection)
    }
}
