import SwiftUI

struct UsageDetailView: View {
    let claudeUsage: ClaudeUsageService
    private var antigravityUsage: AntigravityUsageService { .shared }
    let codexUsage: CodexUsageService
    let costStore: CostHistoryStore
    let codexCostStore: CostHistoryStore
    let geminiCostStore: CostHistoryStore
    let defaultProvider: AgentProvider
    /// Every Claude account running mochi; with two or more, the Claude tab can switch between them.
    let claudeAccounts: [ClaudeAccountUsage]
    /// Every Codex login; with two or more, the Codex tab shows their limits side by side.
    let codexAccounts: [CodexAccountUsage]

    struct ClaudeAccountUsage: Identifiable {
        let id: String
        let name: String
        let color: Color
        let usage: ClaudeUsageService
        /// Nil until the account's cost history has been set up.
        let cost: CostHistoryStore?

        init(id: String, name: String, color: Color, usage: ClaudeUsageService, cost: CostHistoryStore? = nil) {
            self.id = id
            self.name = name
            self.color = color
            self.usage = usage
            self.cost = cost
        }
    }

    struct CodexAccountUsage: Identifiable {
        let id: String
        let name: String
        let color: Color
        let usage: CodexUsageService
    }

    /// Picks every Claude account at once: one chart stacked by account, without usage rows.
    static let allClaudeAccountsId = "mochi.allClaudeAccounts"

    enum UsageTab: Hashable {
        case provider(AgentProvider)
        case all
    }

    @State private var selectedTab: UsageTab
    @State private var selectedClaudeAccountId: String?
    @State private var isClaudeAccountsExpanded = false
    @AppStorage(AppSettings.showGrassIslandKey) private var showGrassIsland = true
    @Environment(\.panelScale) private var panelScale

    init(
        claudeUsage: ClaudeUsageService,
        codexUsage: CodexUsageService,
        costStore: CostHistoryStore,
        codexCostStore: CostHistoryStore,
        geminiCostStore: CostHistoryStore,
        defaultProvider: AgentProvider,
        claudeAccounts: [ClaudeAccountUsage] = [],
        initialClaudeAccountId: String? = nil,
        codexAccounts: [CodexAccountUsage] = []
    ) {
        self.claudeUsage = claudeUsage
        self.codexUsage = codexUsage
        self.costStore = costStore
        self.codexCostStore = codexCostStore
        self.geminiCostStore = geminiCostStore
        self.defaultProvider = defaultProvider
        self.claudeAccounts = claudeAccounts
        _selectedClaudeAccountId = State(initialValue: initialClaudeAccountId)
        self.codexAccounts = codexAccounts
        _selectedTab = State(initialValue: .provider(defaultProvider))
    }

    var claudeHasData: Bool {
        claudeUsage.hasUsageData || claudeAccounts.contains { $0.usage.hasUsageData }
            || claudeCostStores.contains { !$0.buckets.isEmpty }
    }

    var showsClaudeAccountPicker: Bool {
        claudeAccounts.count > 1
    }

    var isShowingAllClaudeAccounts: Bool {
        showsClaudeAccountPicker && selectedClaudeAccountId == Self.allClaudeAccountsId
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

    /// Every Claude account's spend, one stack per account; nil while no account has a cost history.
    var claudeAccountsCostReport: DailyCostReport? {
        let series = claudeAccounts.compactMap { account in account.cost.map { (key: account.id, buckets: $0.buckets) } }
        guard !series.isEmpty else { return nil }
        let window = costWindow
        return DailyCostReport.combined(
            series, provider: .claude, windowStart: window.start, today: window.today, calendar: costStore.calendar)
    }

    /// The accounts the All tab lists under Claude when expanded, in account order.
    var claudeAccountsWithSpend: [ClaudeAccountUsage] {
        claudeAccounts.filter { account in account.cost.map { !$0.buckets.isEmpty } ?? false }
    }

    /// A single account's row would only repeat the Claude total.
    var canExpandClaudeAccounts: Bool {
        claudeAccountsWithSpend.count > 1
    }

    private var claudeAccountSeries: [CostSeries] {
        claudeAccounts.map { CostSeries(key: $0.id, name: $0.name, color: $0.color) }
    }

    /// The Claude tab's chart: the picked account's spend, or every account's under All.
    var claudeCostReport: DailyCostReport? {
        if isShowingAllClaudeAccounts { return claudeAccountsCostReport }
        guard let selectedClaudeAccount else { return costStore.report }
        return selectedClaudeAccount.cost?.report
    }

    /// All Claude spend, for the tab comparing providers.
    private var claudeTotalCostReport: DailyCostReport? {
        claudeAccountsCostReport ?? claudeCostStores.first?.report
    }

    private var claudeCostBuckets: DayModelBuckets {
        let stores = claudeCostStores
        return stores.count == 1 ? stores[0].buckets : DailyCostReport.merged(stores.map(\.buckets))
    }

    /// The picked account, else the first one listed, which the picker then shows as picked.
    private var selectedClaudeAccount: ClaudeAccountUsage? {
        claudeAccounts.first { $0.id == selectedClaudeAccountId } ?? claudeAccounts.first
    }

    /// The Claude usage the tab shows: the picked account's, else the one this view was given.
    private var selectedClaudeUsage: ClaudeUsageService {
        selectedClaudeAccount?.usage ?? claudeUsage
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

    var showsCodexAccountColumns: Bool {
        codexAccounts.count > 1
    }

    /// The usage shown for a single account, which may not be the default home's.
    private var singleCodexUsage: CodexUsageService {
        codexAccounts.first?.usage ?? codexUsage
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
        codexUsage.hasUsageData || codexAccounts.contains { $0.usage.hasUsageData } || !codexCostStore.buckets.isEmpty
    }

    var showsGeminiCosts: Bool {
        geminiCostStore.report?.entries.contains { $0.requestCount > 0 } ?? false
    }

    var geminiHasData: Bool {
        antigravityUsage.hasData || showsGeminiCosts
    }

    private var costsByProvider: [(provider: AgentProvider, buckets: DayModelBuckets, report: DailyCostReport?)] {
        [
            (.claude, claudeCostBuckets, claudeTotalCostReport),
            (.codex, codexCostStore.buckets, codexCostStore.report),
            (.gemini, geminiCostStore.buckets, geminiCostStore.report),
        ]
    }

    private var providersWithData: [AgentProvider] {
        Self.providersWithData(claudeHasData: claudeHasData, codexHasData: codexHasData, geminiHasData: geminiHasData)
    }

    var showsToggle: Bool {
        providersWithData.count > 1
    }

    private var showsAllTab: Bool {
        costsByProvider.filter { !$0.buckets.isEmpty }.count > 1
    }

    var tabs: [UsageTab] {
        providersWithData.map(UsageTab.provider) + (showsAllTab ? [.all] : [])
    }

    private var resolvedTab: UsageTab {
        switch selectedTab {
        case .all where showsAllTab:
            return .all
        case .all:
            return .provider(Self.resolvedProvider(
                selected: defaultProvider,
                claudeHasData: claudeHasData,
                codexHasData: codexHasData,
                geminiHasData: geminiHasData
            ))
        case .provider(let provider):
            return .provider(Self.resolvedProvider(
                selected: provider,
                claudeHasData: claudeHasData,
                codexHasData: codexHasData,
                geminiHasData: geminiHasData
            ))
        }
    }

    private var resolvedProvider: AgentProvider {
        switch resolvedTab {
        case .provider(let provider): provider
        case .all: defaultProvider
        }
    }

    static func resolvedProvider(
        selected: AgentProvider,
        claudeHasData: Bool,
        codexHasData: Bool,
        geminiHasData: Bool = false
    ) -> AgentProvider {
        let withData = providersWithData(claudeHasData: claudeHasData, codexHasData: codexHasData, geminiHasData: geminiHasData)
        guard let firstWithData = withData.first, !withData.contains(selected) else {
            return selected
        }
        return firstWithData
    }

    private static func providersWithData(claudeHasData: Bool, codexHasData: Bool, geminiHasData: Bool = false) -> [AgentProvider] {
        [(AgentProvider.claude, claudeHasData), (.codex, codexHasData), (.gemini, geminiHasData)]
            .filter(\.1)
            .map(\.0)
    }

    var periods: [UsagePeriodDisplay] {
        switch resolvedProvider {
        case .gemini:
            return Self.geminiPeriods(antigravityUsage)
        case .claude:
            return Self.claudePeriods(selectedClaudeUsage)
        case .codex:
            return Self.codexPeriods(singleCodexUsage)
        }
    }

    /// Grid rows to keep room for: the most any tab with the shared grid needs, so the bars line up across tabs.
    var reservedQuotaRows: Int {
        providersWithData.map { provider in
            switch provider {
            case .claude:
                guard !isShowingAllClaudeAccounts else { return 0 }
                let extra = UsageMetrics.extraUsageDisplay(selectedClaudeUsage.currentExtraUsage) == nil ? 0 : 1
                return Self.quotaRowCount(periods: Self.claudePeriods(selectedClaudeUsage), extraCells: extra)
            case .codex:
                guard !showsCodexAccountColumns else { return 0 }
                let hasExtra = singleCodexUsage.hasUnlimitedCredits
                    || Self.visibleCredits(singleCodexUsage.currentExtraCreditsUSD) != nil
                return Self.quotaRowCount(periods: Self.codexPeriods(singleCodexUsage), extraCells: hasExtra ? 1 : 0)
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

    /// Tabs with the shared grid; the others scroll a list under a chart of fixed height.
    private var usesSharedQuotaGrid: Bool {
        switch resolvedTab {
        case .all: false
        case .provider(.claude): !isShowingAllClaudeAccounts
        case .provider(.codex): !showsCodexAccountColumns
        case .provider(.gemini): true
        }
    }

    private var codexCreditsUSD: Double? {
        resolvedProvider == .codex && !singleCodexUsage.hasUnlimitedCredits
            ? Self.visibleCredits(singleCodexUsage.currentExtraCreditsUSD) : nil
    }

    /// An empty balance isn't worth a row.
    static func visibleCredits(_ usd: Double?) -> Double? {
        usd.flatMap { $0 > 0 ? $0 : nil }
    }

    private var extraUsage: ExtraUsageDisplay? {
        resolvedProvider == .claude
            ? UsageMetrics.extraUsageDisplay(selectedClaudeUsage.currentExtraUsage)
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

    @ViewBuilder private var costDashboard: some View {
        // Account names add a line under the chart; the chart gives up the room for it.
        let isShowingCodexColumns = resolvedTab == .provider(.codex) && showsCodexAccountColumns
        let chartHeight = usesSharedQuotaGrid ? nil : Self.chartHeight(showGrassIsland: showGrassIsland)
            - (isShowingCodexColumns ? Self.codexAccountHeaderAllowance : 0)
        switch resolvedTab {
        case .provider(.gemini) where !showsGeminiCosts:
            GeminiUsageDashboard(service: antigravityUsage, chartHeight: chartHeight)
        case .provider(let provider):
            CostDashboardView(
                report: costReport(for: provider),
                sizingPeerReports: (costsByProvider.filter { $0.provider != provider }.map(\.report)
                    + [combinedReport]).compactMap { $0 },
                series: provider == .claude && isShowingAllClaudeAccounts ? claudeAccountSeries : [],
                chartHeight: chartHeight)
        case .all:
            CostDashboardView(
                report: showsAllTab ? allTabCostReport(splittingClaudeAccounts: isSplittingClaudeAccounts) : nil,
                sizingPeerReports: costsByProvider.compactMap(\.report),
                series: allTabSeries,
                chartHeight: chartHeight)
        }
    }

    var showsUnlimitedCredits: Bool {
        resolvedProvider == .codex && singleCodexUsage.hasUnlimitedCredits
    }

    var showsStaleUnlimitedCredits: Bool {
        showsUnlimitedCredits && singleCodexUsage.isUsageStale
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

            costDashboard
                .padding(.bottom, showGrassIsland ? -4 : 2)

            switch resolvedTab {
            case .provider(.claude) where isShowingAllClaudeAccounts:
                claudeAccountBreakdown
            case .provider(.codex) where showsCodexAccountColumns:
                codexAccountColumns
            case .provider:
                if showsQuotaSection { quotaSection }
            case .all:
                providerBreakdown
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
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

    private static let accountDotSize: CGFloat = 8
    private static let accountDotHitSize: CGFloat = 16
    private static let selectedAccountRingWidth: CGFloat = 1.5
    private static let selectedAccountRingInset: CGFloat = -2.5

    /// Sits on the header line, so switching accounts never changes the page's height.
    private var claudeAccountPicker: some View {
        HStack(spacing: 6) {
            // The highlighted All chip already says it, so no label then.
            if !isShowingAllClaudeAccounts, let selected = selectedClaudeAccount {
                Text(selected.name)
                    .panelFont(.footnote, weight: .semibold)
                    .foregroundColor(TerminalColors.secondaryText)
                    .lineLimit(1)
            }
            HStack(spacing: 2) {
                Button(action: { selectedClaudeAccountId = Self.allClaudeAccountsId }) {
                    Text("All")
                        .panelFont(.caption, weight: .semibold)
                        .foregroundColor(isShowingAllClaudeAccounts ? TerminalColors.primaryText : TerminalColors.dimmedText)
                        .padding(.horizontal, 4)
                        .frame(height: Self.accountDotHitSize * panelScale)
                        .background(
                            RoundedRectangle(cornerRadius: 4)
                                .fill(isShowingAllClaudeAccounts ? TerminalColors.hoverBackground : .clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(String(localized: "All accounts"))
                .accessibilityLabel(String(localized: "All accounts"))
                .accessibilityAddTraits(isShowingAllClaudeAccounts ? .isSelected : [])
                ForEach(claudeAccounts) { account in
                    let isSelected = !isShowingAllClaudeAccounts && account.id == selectedClaudeAccount?.id
                    Button(action: { selectedClaudeAccountId = account.id }) {
                        Circle()
                            .fill(account.color)
                            .frame(width: Self.accountDotSize * panelScale, height: Self.accountDotSize * panelScale)
                            .overlay {
                                if isSelected {
                                    Circle()
                                        .stroke(TerminalColors.primaryText, lineWidth: Self.selectedAccountRingWidth)
                                        .padding(Self.selectedAccountRingInset)
                                }
                            }
                            .frame(width: Self.accountDotHitSize * panelScale, height: Self.accountDotHitSize * panelScale)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(account.name)
                    .accessibilityLabel(account.name)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            if showsToggle {
                providerToggle
            } else {
                Text(resolvedProvider.displayName)
                    .panelFont(.title, weight: .bold)
                    .foregroundColor(TerminalColors.primaryText)
            }

            Spacer()

            if resolvedTab == .provider(.claude), showsClaudeAccountPicker {
                claudeAccountPicker
            }
        }
    }

    private static let codexAccountHeaderAllowance: CGFloat = 32
    private static let breakdownChevronSize: CGFloat = 9
    private static let accountRowIndent: CGFloat = 12

    /// Scrolls within the panel's fixed height once Claude's accounts are expanded.
    @ViewBuilder private var providerBreakdown: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(costsByProvider.filter { !$0.buckets.isEmpty }, id: \.provider) { entry in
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

    /// Scrolls within the panel's fixed height, which only fits a handful of accounts.
    @ViewBuilder private var claudeAccountBreakdown: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(claudeAccounts) { account in
                    providerBreakdownRow(name: account.name, color: account.color, report: account.cost?.report)
                }
            }
            .padding(.top, 5)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    /// Every account at once, since the point is seeing which one has room left.
    private var codexAccountColumns: some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 18, alignment: .topLeading), count: 2),
                spacing: 14
            ) {
                ForEach(codexAccounts) { account in
                    codexAccountColumn(account)
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func codexAccountColumn(_ account: CodexAccountUsage) -> some View {
        let periods = Self.codexPeriods(account.usage)
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Circle().fill(account.color).frame(width: 6, height: 6)
                Text(account.name)
                    .panelFont(.footnote, weight: .semibold)
                    .foregroundColor(TerminalColors.secondaryText)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if account.usage.hasUnlimitedCredits {
                    Text("No spending cap")
                        .panelFont(.caption)
                        .foregroundColor(TerminalColors.secondaryText)
                        .lineLimit(1)
                } else if let credits = Self.visibleCredits(account.usage.currentExtraCreditsUSD) {
                    Text(String(localized: "\(String(format: "$%.2f", credits)) remaining"))
                        .panelFont(.caption)
                        .foregroundColor(TerminalColors.secondaryText)
                        .lineLimit(1)
                }
            }
            ForEach(periods) { period in
                UsagePeriodRowView(display: period)
            }
            if periods.isEmpty, !account.usage.hasUnlimitedCredits {
                Text("No usage data yet")
                    .panelFont(.caption)
                    .foregroundColor(TerminalColors.secondaryText)
            }
        }
    }

    private func costReport(for provider: AgentProvider) -> DailyCostReport? {
        switch provider {
        case .claude: claudeCostReport
        case .codex: codexCostStore.report
        case .gemini: geminiCostStore.report
        }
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

    private static func tabTitle(_ tab: UsageTab) -> String {
        switch tab {
        case .provider(let provider): provider.displayName
        case .all: String(localized: "All")
        }
    }

    private var providerToggle: some View {
        HStack(spacing: 4) {
            ForEach(tabs, id: \.self) { tab in
                Button(action: { selectedTab = tab }) {
                    Text(Self.tabTitle(tab))
                        .panelFont(.title, weight: .semibold)
                        .foregroundColor(
                            resolvedTab == tab
                                ? TerminalColors.primaryText
                                : TerminalColors.dimmedText
                        )
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(resolvedTab == tab ? TerminalColors.hoverBackground : .clear)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.leading, -6)
    }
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
