import SwiftUI

struct UsageDetailView: View {
    let claudeUsage: ClaudeUsageService
    private var antigravityUsage: AntigravityUsageService { .shared }
    let codexUsage: CodexUsageService
    let costStore: CostHistoryStore
    let codexCostStore: CostHistoryStore
    let geminiCostStore: CostHistoryStore
    let defaultTab: UsageTab
    /// Every Claude account running mochi, whose spend the All tab can list one by one.
    let claudeAccounts: [ClaudeAccountCost]
    let t3Usage: T3UsageStore

    struct ClaudeAccountCost: Identifiable {
        let id: String
        let name: String
        let color: Color
        /// Nil until the account's cost history has been set up.
        let cost: CostHistoryStore?
    }

    enum UsageTab: Hashable {
        case provider(AgentProvider)
        /// A provider only T3 Code knows about.
        case pool(driver: String)
        case all
    }

    @State private var selectedTab: UsageTab
    @State private var isClaudeAccountsExpanded = false
    @State private var isShowingPoolAccounts = false
    @AppStorage(AppSettings.showGrassIslandKey) private var showGrassIsland = true
    @Environment(\.panelScale) private var panelScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        claudeUsage: ClaudeUsageService,
        codexUsage: CodexUsageService,
        costStore: CostHistoryStore,
        codexCostStore: CostHistoryStore,
        geminiCostStore: CostHistoryStore,
        defaultTab: UsageTab,
        claudeAccounts: [ClaudeAccountCost] = [],
        t3Usage: T3UsageStore = .shared
    ) {
        self.claudeUsage = claudeUsage
        self.codexUsage = codexUsage
        self.costStore = costStore
        self.codexCostStore = codexCostStore
        self.geminiCostStore = geminiCostStore
        self.defaultTab = defaultTab
        self.claudeAccounts = claudeAccounts
        self.t3Usage = t3Usage
        _selectedTab = State(initialValue: defaultTab)
    }

    var claudeHasData: Bool {
        claudeUsage.hasUsageData || claudeCostStores.contains { !$0.buckets.isEmpty }
    }

    /// The Claude spend that counts: every account's running mochi, else the default one's.
    private var claudeCostStores: [CostHistoryStore] {
        claudeAccounts.isEmpty ? [costStore] : claudeAccounts.compactMap(\.cost)
    }

    private var costWindow: (start: Date, today: Date) {
        let calendar = costStore.calendar
        let today = Date()
        let startOfToday = calendar.startOfDay(for: today)
        let start = calendar.date(byAdding: .day, value: -(costStore.windowDays - 1), to: startOfToday) ?? startOfToday
        return (start, today)
    }

    /// The accounts the All tab lists under Claude when expanded, in account order.
    var claudeAccountsWithSpend: [ClaudeAccountCost] {
        claudeAccounts.filter { account in account.cost.map { !$0.buckets.isEmpty } ?? false }
    }

    /// A single account's row would only repeat the Claude total.
    var canExpandClaudeAccounts: Bool {
        claudeAccountsWithSpend.count > 1
    }

    /// Every account's Claude spend together.
    var claudeCostReport: DailyCostReport? {
        let stores = claudeCostStores
        guard stores.count > 1 else { return stores.first?.report }
        let window = costWindow
        return DailyCostReport.make(
            provider: .claude, buckets: claudeCostBuckets,
            windowStart: window.start, today: window.today, calendar: costStore.calendar)
    }

    private var claudeCostBuckets: DayModelBuckets {
        let stores = claudeCostStores
        return stores.count == 1 ? stores[0].buckets : DailyCostReport.merged(stores.map(\.buckets))
    }

    static func claudePeriods(_ usage: ClaudeUsageService) -> [UsagePeriodDisplay] {
        let stale = usage.isUsageStale
        let heldOver = usage.isWeeklyUsageHeldOver
        return [
            UsageMetrics.periodDisplay(id: UsagePeriodDisplay.sessionID, title: String(localized: "Session"), usage: usage.currentUsage, isStale: stale),
            UsageMetrics.periodDisplay(id: UsagePeriodDisplay.weeklyID, title: String(localized: "Weekly"), usage: usage.currentWeeklyUsage, isStale: heldOver),
            UsageMetrics.periodDisplay(
                id: "model",
                title: usage.currentModelUsageName ?? String(localized: "Model"),
                usage: usage.currentModelUsage,
                isStale: heldOver
            ),
        ].compactMap { $0 }
    }

    static func codexPeriods(_ usage: CodexUsageService) -> [UsagePeriodDisplay] {
        let stale = usage.isUsageStale
        return [
            UsageMetrics.periodDisplay(id: UsagePeriodDisplay.sessionID, title: String(localized: "Session"), usage: usage.currentUsage, isStale: stale),
            UsageMetrics.periodDisplay(id: UsagePeriodDisplay.weeklyID, title: String(localized: "Weekly"), usage: usage.currentWeeklyUsage, isStale: stale),
            UsageMetrics.periodDisplay(id: "reviews", title: String(localized: "Reviews"), usage: usage.currentReviewsUsage, isStale: stale),
        ].compactMap { $0 }
    }

    static func geminiPeriods(_ usage: AntigravityUsageService) -> [UsagePeriodDisplay] {
        let stale = usage.isStale
        let otherIds = usage.periods.keys.sorted().filter { $0 != usage.sessionId && $0 != usage.weeklyId }
        return ([
            UsageMetrics.periodDisplay(id: UsagePeriodDisplay.sessionID, title: String(localized: "Session"), usage: usage.sessionUsage, isStale: stale),
            UsageMetrics.periodDisplay(id: UsagePeriodDisplay.weeklyID, title: String(localized: "Weekly"), usage: usage.weeklyUsage, isStale: stale),
        ] + otherIds.map { id in
            UsageMetrics.periodDisplay(id: id, title: AntigravityUsageService.label(id), usage: usage.periods[id], isStale: stale)
        }).compactMap { $0 }
    }

    var codexHasData: Bool {
        codexUsage.hasUsageData || !codexCostStore.buckets.isEmpty
    }

    var showsGeminiCosts: Bool {
        geminiCostStore.report?.hasRequests ?? false
    }

    var geminiHasData: Bool {
        antigravityUsage.hasData || showsGeminiCosts
    }

    private var costsByProvider: [(provider: AgentProvider, report: DailyCostReport?)] {
        [
            (.claude, claudeCostReport),
            (.codex, codexCostStore.report),
            (.gemini, geminiCostStore.report),
        ]
    }

    private var providersWithData: [AgentProvider] {
        [(AgentProvider.claude, claudeHasData), (.codex, codexHasData), (.gemini, geminiHasData)]
            .filter { $0.1 || t3Usage.pool(for: $0.0) != nil }
            .map(\.0)
    }

    private var showsAllTab: Bool {
        costsByProvider.filter { $0.report?.hasRequests ?? false }.count > 1
    }

    /// The pools with a tab of their own, including one left out of Home while it's the page that was opened.
    private var tabPools: [UsagePool] {
        t3Usage.otherPools.filter {
            !t3Usage.hiddenDrivers.contains($0.driver) || defaultTab == .pool(driver: $0.driver)
        }
    }

    var tabs: [UsageTab] {
        providersWithData.map(UsageTab.provider)
            + tabPools.map { UsageTab.pool(driver: $0.driver) }
            + (showsAllTab ? [.all] : [])
    }

    /// The picked tab, or the closest one that still has something to show.
    var resolvedTab: UsageTab {
        let tabs = tabs
        if tabs.contains(selectedTab) { return selectedTab }
        if tabs.contains(defaultTab) { return defaultTab }
        return tabs.first ?? (selectedTab == .all ? defaultTab : selectedTab)
    }

    /// T3's limits for the tab, when they stand in for Mochi's own or are the only ones there are.
    var resolvedPool: UsagePool? {
        switch resolvedTab {
        case .provider(let provider): t3Usage.pool(for: provider)
        case .pool(let driver): t3Usage.otherPools.first { $0.driver == driver }
        case .all: nil
        }
    }

    private var resolvedProvider: AgentProvider? {
        if case .provider(let provider) = resolvedTab { provider } else { nil }
    }

    var periods: [UsagePeriodDisplay] {
        switch resolvedProvider {
        case .gemini: Self.geminiPeriods(antigravityUsage)
        case .claude: Self.claudePeriods(claudeUsage)
        case .codex: Self.codexPeriods(codexUsage)
        case nil: []
        }
    }

    /// Grid rows to keep room for: the most any tab with the shared grid needs, so the bars line up across tabs.
    var reservedQuotaRows: Int {
        providersWithData.filter { t3Usage.pool(for: $0) == nil }.map { provider in
            switch provider {
            case .claude:
                let extra = UsageMetrics.extraUsageDisplay(claudeUsage.currentExtraUsage) == nil ? 0 : 1
                return Self.quotaRowCount(periods: Self.claudePeriods(claudeUsage), extraCells: extra)
            case .codex:
                let hasExtra = codexUsage.hasUnlimitedCredits
                    || Self.visibleCredits(codexUsage.currentExtraCreditsUSD) != nil
                return Self.quotaRowCount(periods: Self.codexPeriods(codexUsage), extraCells: hasExtra ? 1 : 0)
            case .gemini:
                return Self.quotaRowCount(periods: Self.geminiPeriods(antigravityUsage), extraCells: 0)
            }
        }.max() ?? 0
    }

    /// A provider with costs but no limits gives the whole space to its chart.
    var showsQuotaSection: Bool {
        !periods.isEmpty || extraUsage != nil || codexCreditsUSD != nil || showsUnlimitedCredits
    }

    static func quotaRowCount(periods: [UsagePeriodDisplay], extraCells: Int) -> Int {
        (UsageMetrics.quotaCells(periods).count + extraCells + 1) / 2
    }

    private var codexCreditsUSD: Double? {
        resolvedProvider == .codex && !codexUsage.hasUnlimitedCredits
            ? Self.visibleCredits(codexUsage.currentExtraCreditsUSD) : nil
    }

    /// An empty balance isn't worth a row.
    static func visibleCredits(_ usd: Double?) -> Double? {
        usd.flatMap { $0 > 0 ? $0 : nil }
    }

    private var extraUsage: ExtraUsageDisplay? {
        resolvedProvider == .claude
            ? UsageMetrics.extraUsageDisplay(claudeUsage.currentExtraUsage)
            : nil
    }

    private var combinedReport: DailyCostReport? {
        showsAllTab ? allTabCostReport(splittingClaudeAccounts: false) : nil
    }

    private var isSplittingClaudeAccounts: Bool {
        isClaudeAccountsExpanded && canExpandClaudeAccounts
    }

    /// The All tab's chart: one stack per provider, with Claude's split by account when asked.
    func allTabCostReport(splittingClaudeAccounts: Bool) -> DailyCostReport? {
        let window = costWindow
        let otherProviders: [(key: String, buckets: DayModelBuckets)] = [
            (CostProvider.codex.rawValue, codexCostStore.buckets),
            (CostProvider.gemini.rawValue, geminiCostStore.buckets),
        ]
        let claude: [(key: String, buckets: DayModelBuckets)] = splittingClaudeAccounts
            ? claudeAccountsWithSpend.compactMap { account in account.cost.map { (account.id, $0.buckets) } }
            : [(CostProvider.claude.rawValue, claudeCostBuckets)]
        return DailyCostReport.combined(
            claude + otherProviders, provider: .claude,
            windowStart: window.start, today: window.today, calendar: costStore.calendar)
    }

    private var allTabSeries: [CostSeries] {
        guard isSplittingClaudeAccounts else { return CostSeries.providers }
        let accounts = claudeAccountsWithSpend.map { CostSeries(key: $0.id, name: $0.name, color: $0.color) }
        return accounts + CostSeries.providers.filter { $0.key != CostProvider.claude.rawValue }
    }

    static func chartHeight(showGrassIsland: Bool) -> CGFloat {
        showGrassIsland ? CostDashboardView.defaultChartHeight : 150
    }

    static func sectionSpacing(showGrassIsland: Bool) -> CGFloat {
        showGrassIsland ? 10 : 15
    }

    /// The account table and the chart only fit together while the island is off.
    private static let chartHeightBesideAccounts: CGFloat = 70

    private var isShowingAccountTable: Bool {
        isShowingPoolAccounts && (resolvedPool?.accounts.count ?? 0) > 1
    }

    private var showsCostDashboard: Bool {
        switch resolvedTab {
        case .all: true
        case .pool: false
        // Without costs this chart draws Mochi's own quota readings, which a pool replaces.
        case .provider(.gemini) where !showsGeminiCosts && resolvedPool != nil: false
        case .provider: !(isShowingAccountTable && showGrassIsland)
        }
    }

    @ViewBuilder private var costDashboard: some View {
        let chartHeight: CGFloat? = switch resolvedTab {
        case .all: Self.chartHeight(showGrassIsland: showGrassIsland)
        default: isShowingAccountTable ? Self.chartHeightBesideAccounts : nil
        }
        switch resolvedTab {
        case .provider(.gemini) where !showsGeminiCosts:
            GeminiUsageDashboard(service: antigravityUsage, chartHeight: chartHeight)
        case .provider(let provider):
            CostDashboardView(
                report: costsByProvider.first { $0.provider == provider }?.report,
                sizingPeerReports: (costsByProvider.filter { $0.provider != provider }.map(\.report)
                    + [combinedReport]).compactMap { $0 },
                chartHeight: chartHeight)
        case .all:
            CostDashboardView(
                report: showsAllTab ? allTabCostReport(splittingClaudeAccounts: isSplittingClaudeAccounts) : nil,
                sizingPeerReports: costsByProvider.compactMap(\.report),
                series: allTabSeries,
                chartHeight: chartHeight)
        case .pool:
            EmptyView()
        }
    }

    var showsUnlimitedCredits: Bool {
        resolvedProvider == .codex && codexUsage.hasUnlimitedCredits
    }

    var showsStaleUnlimitedCredits: Bool {
        showsUnlimitedCredits && codexUsage.isUsageStale
    }

    @ViewBuilder private var usageRows: some View {
        ForEach(UsageMetrics.quotaCells(periods)) { cell in
            switch cell {
            case .period(let period): UsagePeriodRowView(display: period)
            case .missing(_, let title): MissingUsagePeriodRowView(title: title)
            }
        }

        if let extraUsage {
            ExtraUsageRowView(display: extraUsage)
        }

        if showsUnlimitedCredits {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("No spending cap")
                    .panelFont(.title, weight: .semibold)
                    .foregroundColor(TerminalColors.primaryText)
                if showsStaleUnlimitedCredits {
                    Text("stale data")
                        .panelFont(.caption)
                        .foregroundColor(TerminalColors.secondaryText)
                }
            }
        }

        if let codexCreditsUSD {
            CodexCreditsRowView(remainingUSD: codexCreditsUSD)
        }

    }

    var body: some View {
        VStack(alignment: .leading, spacing: Self.sectionSpacing(showGrassIsland: showGrassIsland)) {
            header
                .padding(.bottom, -4)

            if showsCostDashboard {
                costDashboard
                    .padding(.bottom, showGrassIsland ? -4 : 2)
                    .transition(.opacity)
            }

            if resolvedTab == .all {
                providerBreakdown
            } else if let resolvedPool {
                PooledLimitsView(pool: resolvedPool, isShowingAccounts: $isShowingPoolAccounts)
                    .id(resolvedPool.id)
            } else if showsQuotaSection {
                quotaSection
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .animation(reduceMotion ? nil : MochiMotion.standard, value: isShowingPoolAccounts)
    }

    /// An invisible grid holds the reserved height, so a tab with fewer rows starts its bars at the same place.
    private var quotaSection: some View {
        ZStack(alignment: .topLeading) {
            usageGrid {
                ForEach(0..<(reservedQuotaRows * 2), id: \.self) { index in
                    if index < 2 {
                        MissingUsagePeriodRowView(title: " ")
                    } else {
                        // The tallest row that can follow the first two.
                        CodexCreditsRowView(remainingUSD: 0)
                    }
                }
            }
            .hidden()
            usageGrid { usageRows }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.bottom, 6)
    }

    private func usageGrid<Rows: View>(@ViewBuilder rows: () -> Rows) -> some View {
        LazyVGrid(
            columns: [
                GridItem(.flexible(), spacing: 14, alignment: .topLeading),
                GridItem(.flexible(), alignment: .topLeading),
            ],
            spacing: 12
        ) {
            rows()
        }
    }

    private var header: some View {
        HStack(spacing: 4) {
            let tabs = tabs
            if tabs.count > 1 {
                ForEach(tabs.filter { $0 != .all }, id: \.self, content: tabButton)
                    .offset(x: -6)
                Spacer(minLength: 0)
                if tabs.contains(.all) {
                    tabButton(.all)
                }
            } else {
                Text(tabTitle(resolvedTab))
                    .panelFont(.title, weight: .bold)
                    .foregroundColor(TerminalColors.primaryText)
                Spacer(minLength: 0)
            }
        }
    }

    private static let breakdownChevronSize: CGFloat = 9
    private static let accountRowIndent: CGFloat = 12

    /// Scrolls within the panel's fixed height once Claude's accounts are expanded.
    @ViewBuilder private var providerBreakdown: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(costsByProvider.filter { $0.report?.hasRequests ?? false }, id: \.provider) { entry in
                    if entry.provider == .claude, canExpandClaudeAccounts {
                        Button {
                            withAnimation(MochiMotion.standard) { isClaudeAccountsExpanded.toggle() }
                        } label: {
                            providerBreakdownRow(
                                name: entry.provider.displayName,
                                color: TerminalColors.claudeOrangeDeep,
                                report: entry.report,
                                isExpanded: isClaudeAccountsExpanded)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if isClaudeAccountsExpanded {
                            ForEach(claudeAccountsWithSpend) { account in
                                providerBreakdownRow(name: account.name, color: account.color, report: account.cost?.report)
                                    .padding(.leading, Self.accountRowIndent * panelScale)
                            }
                        }
                    } else {
                        providerBreakdownRow(
                            name: entry.provider.displayName,
                            color: entry.provider == .claude ? TerminalColors.claudeOrangeDeep : entry.provider.accentColor,
                            report: entry.report)
                    }
                }
            }
            .padding(.top, 5)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    @ViewBuilder private func providerBreakdownRow(
        name: String, color: Color, report: DailyCostReport?, isExpanded: Bool? = nil) -> some View
    {
        if let report {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 6, height: 6)
                Text(name)
                    .panelFont(.headline, weight: .semibold)
                    .foregroundColor(TerminalColors.primaryText)
                    .lineLimit(1)
                if let isExpanded {
                    Image(systemName: "chevron.down")
                        .panelIcon(size: Self.breakdownChevronSize, weight: .semibold)
                        .foregroundColor(TerminalColors.secondaryText)
                        .rotationEffect(.degrees(isExpanded ? 0 : -90))
                }
                Spacer(minLength: 8)
                Text(Self.breakdownDetail(report))
                    .panelFont(.footnote)
                    .foregroundColor(TerminalColors.secondaryText)
                    .lineLimit(1)
            }
        }
    }

    private static func breakdownDetail(_ report: DailyCostReport) -> String {
        var parts = [
            CostStatFormatter.usd(report.windowCostUSD),
            String(localized: "\(CostStatFormatter.tokens(report.windowTokens)) toks"),
        ]
        if let topModel = report.topModel {
            parts.append(CostStatFormatter.modelName(topModel))
        }
        return parts.joined(separator: " · ")
    }

    func tabTitle(_ tab: UsageTab) -> String {
        switch tab {
        case .provider(let provider): provider.displayName
        case .pool(let driver): tabPools.first { $0.driver == driver }?.name ?? UsagePool.providerName(driver)
        case .all: String(localized: "All")
        }
    }

    private func tabLogo(_ tab: UsageTab) -> (logo: UsageLogo, tint: Color)? {
        switch tab {
        case .provider(.claude): (.claude, AgentProvider.claude.accentColor)
        case .provider(.codex): (.codex, AgentProvider.codex.accentColor)
        case .provider(.gemini): (.gemini, AgentProvider.gemini.accentColor)
        case .pool(let driver): tabPools.first { $0.driver == driver }.map { ($0.logo, $0.tint) }
        case .all: nil
        }
    }

    /// A logo each, so any number of providers fits; only the open one spells out its name.
    private func tabButton(_ tab: UsageTab) -> some View {
        let isSelected = resolvedTab == tab
        let logo = tabLogo(tab)
        return Button(action: { selectedTab = tab }) {
            HStack(spacing: 6) {
                if let logo {
                    UsageLogoView(logo: logo.logo, color: isSelected ? logo.tint : TerminalColors.secondaryText)
                }
                if isSelected || logo == nil {
                    Text(tabTitle(tab))
                        .panelFont(.title, weight: .semibold)
                        .foregroundColor(isSelected ? TerminalColors.primaryText : TerminalColors.dimmedText)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 7)
            .frame(height: Self.tabHeight * panelScale)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isSelected ? TerminalColors.hoverBackground : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(tabTitle(tab))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tabTitle(tab))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private static let tabHeight: CGFloat = 26
}

private struct UsageProgressBar: View {
    let percentUsed: Int
    let color: Color

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(TerminalColors.subtleBackground)
                RoundedRectangle(cornerRadius: 3)
                    .fill(color)
                    .frame(width: geometry.size.width * Double(min(max(percentUsed, 0), 100)) / 100)
            }
        }
        .frame(height: 5)
    }
}

struct UsagePeriodRowView: View {
    let display: UsagePeriodDisplay

    var body: some View {
        let color = display.isStale
            ? TerminalColors.dimmedText
            : TerminalColors.usageColor(forPercentUsed: display.percentUsed)
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(display.title)
                    .panelFont(.title, weight: .semibold)
                    .foregroundColor(TerminalColors.primaryText)
                    .lineLimit(1)
                    .layoutPriority(1)
                if display.isStale {
                    Text("stale data")
                        .panelFont(.caption)
                        .foregroundColor(TerminalColors.secondaryText)
                        .lineLimit(1)
                } else if let resetText = display.resetText {
                    Text(resetText)
                        .panelFont(.caption)
                        .foregroundColor(TerminalColors.secondaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Text("\(display.percentUsed)%")
                    .panelFont(.footnote, weight: .semibold) { $0.monospacedDigit() }
                    .foregroundColor(color)
                    .lineLimit(1)
                    .fixedSize()
            }
            UsageProgressBar(percentUsed: display.percentUsed, color: color)
        }
    }
}

private struct MissingUsagePeriodRowView: View {
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(title)
                    .panelFont(.title, weight: .semibold)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(verbatim: "—")
                    .panelFont(.footnote, weight: .semibold)
            }
            .foregroundColor(TerminalColors.dimmedText)
            UsageProgressBar(percentUsed: 0, color: .clear)
        }
    }
}

struct ExtraUsageRowView: View {
    let display: ExtraUsageDisplay

    var body: some View {
        let color = TerminalColors.usageColor(forPercentUsed: display.percentUsed)
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Extra usage")
                    .panelFont(.title, weight: .semibold)
                    .foregroundColor(TerminalColors.primaryText)
                    .lineLimit(1)
                    .layoutPriority(1)
                Text(verbatim: "\(Self.currency(display.usedUSD)) / \(Self.currency(display.monthlyLimitUSD))")
                    .panelFont(.caption)
                    .foregroundColor(TerminalColors.secondaryText)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("\(display.percentUsed)%")
                    .panelFont(.footnote, weight: .semibold) { $0.monospacedDigit() }
                    .foregroundColor(color)
                    .lineLimit(1)
                    .fixedSize()
            }
            UsageProgressBar(percentUsed: display.percentUsed, color: color)
        }
    }

    static func currency(_ value: Double) -> String {
        let fractionDigits = value == value.rounded() ? 0 : 2
        return value.formatted(
            .currency(code: "USD")
                .locale(Locale(identifier: "en_US"))
                .precision(.fractionLength(fractionDigits))
        )
    }
}

struct CodexCreditsRowView: View {
    let remainingUSD: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Extra usage")
                .panelFont(.title, weight: .semibold)
                .foregroundColor(TerminalColors.primaryText)
            HStack {
                Text(String(localized: "\(String(format: "$%.2f", remainingUSD)) remaining"))
                    .foregroundColor(TerminalColors.secondaryText)
                Spacer()
            }
            .panelFont(.caption)
        }
    }
}
