import Foundation

/// A usage-limit or spending warning worth a moment in the closed notch.
nonisolated struct BudgetAlert: Equatable, Sendable {
    enum Period: String, Sendable {
        case fiveHour
        case weekly

        var title: String {
            switch self {
            case .fiveHour: String(localized: "5-hour limit")
            case .weekly: String(localized: "weekly limit")
            }
        }
    }

    enum Kind: Equatable, Sendable {
        /// A provider's usage window just crossed `threshold` percent.
        case usage(provider: AgentProvider, period: Period, threshold: Int)
        /// The average across a provider's T3 accounts just crossed `threshold` percent.
        case pooled(source: Source, limit: String, threshold: Int)
        /// One of several T3 accounts is used up.
        case accountOut(source: Source, account: String)
        /// Today's combined Claude and Codex spend just passed the daily budget.
        case spend(budgetUSD: Double)
    }

    /// A provider as T3 Code knows it, which may be one Mochi has no sessions for.
    struct Source: Equatable, Sendable {
        let driver: String
        let name: String
        let provider: AgentProvider?

        init(_ pool: UsagePool) {
            driver = pool.driver
            name = pool.name
            provider = pool.agentProvider
        }
    }

    /// The account with the most room while another is out.
    struct Spare: Equatable, Sendable {
        let name: String
        let percentLeft: Int
    }

    let kind: Kind
    /// Percent of the window used, for usage alerts.
    var percent: Int = 0
    var resetText: String?
    var spare: Spare?
    /// Today's spend, for budget alerts.
    var spentUSD: Double = 0

    /// Warn at these percentages, once each per window.
    static let usageThresholds = [80, 95]

    var isUrgent: Bool {
        switch kind {
        case .usage(_, _, let threshold), .pooled(_, _, let threshold): threshold >= 95
        case .accountOut, .spend: true
        }
    }

    var provider: AgentProvider? {
        switch kind {
        case .usage(let provider, _, _): provider
        case .pooled(let source, _, _), .accountOut(let source, _): source.provider
        case .spend: nil
        }
    }

    /// Spending is everyone's; a limit only worries its own provider's buddies.
    func concerns(_ sessionProvider: AgentProvider) -> Bool {
        if case .spend = kind { return true }
        return provider == sessionProvider
    }

    // MARK: Deciding

    struct Fired: Equatable {
        let alert: BudgetAlert
        /// Remember this so the same warning never repeats.
        let key: String
        /// Lower thresholds skipped on the way up, remembered so they don't follow.
        let alsoFired: [String]
    }

    /// What every key for one window starts with.
    static func usageKeyPrefix(provider: AgentProvider, period: Period) -> String {
        "usage|\(provider.rawValue)|\(period.rawValue)|"
    }

    static func usageKey(provider: AgentProvider, period: Period, threshold: Int, resetsAt: String?) -> String {
        usageKeyPrefix(provider: provider, period: period) + "\(threshold)|\(resetsAt ?? "-")"
    }

    static func spendKey(day: String) -> String { "spend|\(day)" }

    /// The highest threshold this window has newly crossed, if any.
    static func usageAlert(
        provider: AgentProvider, period: Period, quota: QuotaPeriod?, alreadyFired: Set<String>
    ) -> Fired? {
        guard let quota else { return nil }
        let percent = quota.usagePercentage
        let crossed = usageThresholds.filter { percent >= $0 }
        guard let highest = crossed.last else { return nil }
        let key = usageKey(provider: provider, period: period, threshold: highest, resetsAt: quota.resetsAt)
        guard !alreadyFired.contains(key) else { return nil }
        let skipped = crossed.dropLast()
            .map { usageKey(provider: provider, period: period, threshold: $0, resetsAt: quota.resetsAt) }
            .filter { !alreadyFired.contains($0) }
        return Fired(
            alert: BudgetAlert(kind: .usage(provider: provider, period: period, threshold: highest), percent: percent, resetText: resetText(quota)),
            key: key,
            alsoFired: skipped
        )
    }

    private static let poolKeysPrefix = "usage|t3:"
    private static let accountOutKeyPrefix = "usage|t3out|"
    /// How far under a threshold the average has to fall before crossing it again is news.
    private static let poolRearmMargin = 10

    private static func poolKeyPrefix(driver: String) -> String { "\(poolKeysPrefix)\(driver)|" }

    static func poolKey(driver: String, limitId: String, threshold: Int) -> String {
        "\(poolKeyPrefix(driver: driver))\(limitId)|\(threshold)"
    }

    static func accountOutKey(accountId: String) -> String { accountOutKeyPrefix + accountId }

    /// What's new in a T3 pool, and the keys that still hold for it. These keys leave out the reset time:
    /// accounts reset one after another, so a pool's next reset keeps moving while its average stays high.
    static func poolAlerts(
        _ pool: UsagePool, alreadyFired: Set<String>, now: Date = Date()
    ) -> (fired: [Fired], keep: Set<String>) {
        let source = Source(pool)
        var fired: [Fired] = []
        var keep = Set<String>()

        let mainLimits = pool.limits(now: now).filter { UsagePool.mainKinds.contains($0.id) }
        let limits = mainLimits.isEmpty ? [pool.mainLimit(preferring: .session, now: now)].compactMap { $0 } : mainLimits
        for limit in limits {
            func key(_ threshold: Int) -> String { poolKey(driver: pool.driver, limitId: limit.id, threshold: threshold) }
            keep.formUnion(usageThresholds.filter { limit.percentUsed >= $0 - poolRearmMargin }.map(key))
            let crossed = usageThresholds.filter { limit.percentUsed >= $0 }
            guard let highest = crossed.last, !alreadyFired.contains(key(highest)) else { continue }
            fired.append(Fired(
                alert: BudgetAlert(
                    kind: .pooled(source: source, limit: limit.title, threshold: highest),
                    percent: limit.percentUsed,
                    resetText: resetText(limit.quota)
                ),
                key: key(highest),
                alsoFired: crossed.dropLast().map(key).filter { !alreadyFired.contains($0) }
            ))
        }

        guard pool.accounts.count > 1 else { return (fired, keep) }
        for account in pool.accounts where account.isOut(now: now) {
            let key = accountOutKey(accountId: account.id)
            keep.insert(key)
            guard !alreadyFired.contains(key) else { continue }
            // Every limit that's used up has to reset before the account works again.
            let reset = account.windows
                .filter { UsagePool.mainKinds.contains($0.kind) && $0.percentUsed(now: now) >= 100 }
                .max { ($0.quota.resetDate ?? .distantPast) < ($1.quota.resetDate ?? .distantPast) }
            fired.append(Fired(
                alert: BudgetAlert(
                    kind: .accountOut(source: source, account: account.name),
                    percent: 100,
                    resetText: reset.flatMap { resetText($0.quota) },
                    spare: spare(in: pool, now: now)
                ),
                key: key,
                alsoFired: []
            ))
        }
        return (fired, keep)
    }

    /// The account with the most left in its session, or in its week when it has no session limit.
    private static func spare(in pool: UsagePool, now: Date) -> Spare? {
        pool.accounts
            .filter { !$0.isOut(now: now) }
            .compactMap { account in
                UsagePool.mainKinds.lazy
                    .compactMap { kind in account.windows.first { $0.kind == kind } }.first
                    .map { Spare(name: account.name, percentLeft: Int((100 - $0.percentUsed(now: now)).rounded())) }
            }
            .max { $0.percentLeft < $1.percentLeft }
    }

    /// Keys of pools and accounts that can't be read right now, which mustn't warn again when they're back.
    static func unreadPoolKeys(_ keys: Set<String>, pools: [UsagePool]) -> Set<String> {
        let read = pools.map { poolKeyPrefix(driver: $0.driver) }
        let readAccounts = Set(pools.flatMap(\.accounts).map { accountOutKey(accountId: $0.id) })
        return keys.filter { key in
            if key.hasPrefix(accountOutKeyPrefix) { return !readAccounts.contains(key) }
            return key.hasPrefix(poolKeysPrefix) && !read.contains { key.hasPrefix($0) }
        }
    }

    private static func resetText(_ quota: QuotaPeriod) -> String? {
        quota.formattedResetTime.map { String(localized: "resets in \($0)") }
    }

    /// Fires once a day when today's spend reaches a budget above zero.
    static func spendAlert(todayUSD: Double, budgetUSD: Double, day: String, alreadyFired: Set<String>) -> Fired? {
        guard budgetUSD > 0, todayUSD >= budgetUSD else { return nil }
        let key = spendKey(day: day)
        guard !alreadyFired.contains(key) else { return nil }
        return Fired(alert: BudgetAlert(kind: .spend(budgetUSD: budgetUSD), spentUSD: todayUSD), key: key, alsoFired: [])
    }

    /// Keeps today's spend key and the usage keys of windows that are still open.
    static func pruned(_ keys: Set<String>, today: String, liveUsageKeys: Set<String>) -> Set<String> {
        keys.filter { $0 == spendKey(day: today) || liveUsageKeys.contains($0) }
    }

    static func money(_ amount: Double) -> String {
        let style = FloatingPointFormatStyle<Double>.Currency(code: "USD", locale: Locale(identifier: "en_US"))
        return amount.rounded() == amount
            ? amount.formatted(style.precision(.fractionLength(0)))
            : amount.formatted(style.precision(.fractionLength(2)))
    }

    // MARK: Text

    var title: String {
        switch kind {
        case .usage(let provider, _, _): String(localized: "\(provider.displayName) \(percent)%")
        case .pooled(let source, _, _): String(localized: "\(source.name) \(percent)%")
        case .accountOut(_, let account): String(localized: "\(account) is out")
        case .spend: String(localized: "Over Budget")
        }
    }

    var detail: String {
        switch kind {
        case .usage(_, let period, _): resetText ?? period.title
        case .pooled(_, let limit, _): resetText ?? limit
        case .accountOut:
            spare.map { String(localized: "\($0.name) has \($0.percentLeft)% left") } ?? resetText ?? ""
        case .spend(let budget): String(localized: "\(Self.money(spentUSD)) of \(Self.money(budget)) today")
        }
    }
}
