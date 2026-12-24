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
        /// Today's combined Claude and Codex spend just passed the daily budget.
        case spend(budgetUSD: Double)
    }

    let kind: Kind
    /// Percent of the window used, for usage alerts.
    var percent: Int = 0
    var resetText: String?
    /// Whose limit it is, when the provider has more than one account.
    var accountName: String?
    /// Today's spend, for budget alerts.
    var spentUSD: Double = 0

    /// Warn at these percentages, once each per window.
    static let usageThresholds = [80, 95]

    var isUrgent: Bool {
        switch kind {
        case .usage(_, _, let threshold): threshold >= 95
        case .spend: true
        }
    }

    var provider: AgentProvider? {
        if case .usage(let provider, _, _) = kind { return provider }
        return nil
    }

    // MARK: Deciding

    struct Fired: Equatable {
        let alert: BudgetAlert
        /// Remember this so the same warning never repeats.
        let key: String
        /// Lower thresholds skipped on the way up, remembered so they don't follow.
        let alsoFired: [String]
    }

    /// What every key for one window starts with. The default account keeps the original form.
    static func usageKeyPrefix(provider: AgentProvider, period: Period, accountId: String? = nil) -> String {
        "usage|\(provider.rawValue)\(accountId.map { ":\($0)" } ?? "")|\(period.rawValue)|"
    }

    static func usageKey(
        provider: AgentProvider, period: Period, threshold: Int, resetsAt: String?, accountId: String? = nil
    ) -> String {
        usageKeyPrefix(provider: provider, period: period, accountId: accountId) + "\(threshold)|\(resetsAt ?? "-")"
    }

    static func spendKey(day: String) -> String { "spend|\(day)" }

    /// The highest threshold this window has newly crossed, if any.
    static func usageAlert(
        provider: AgentProvider, period: Period, quota: QuotaPeriod?,
        accountId: String? = nil, accountName: String? = nil, alreadyFired: Set<String>
    ) -> Fired? {
        guard let quota else { return nil }
        let percent = quota.usagePercentage
        let crossed = usageThresholds.filter { percent >= $0 }
        guard let highest = crossed.last else { return nil }
        let key = usageKey(provider: provider, period: period, threshold: highest, resetsAt: quota.resetsAt, accountId: accountId)
        guard !alreadyFired.contains(key) else { return nil }
        let skipped = crossed.dropLast()
            .map { usageKey(provider: provider, period: period, threshold: $0, resetsAt: quota.resetsAt, accountId: accountId) }
            .filter { !alreadyFired.contains($0) }
        let resetText = quota.formattedResetTime.map { String(localized: "resets in \($0)") }
        return Fired(
            alert: BudgetAlert(kind: .usage(provider: provider, period: period, threshold: highest), percent: percent, resetText: resetText, accountName: accountName),
            key: key,
            alsoFired: skipped
        )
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
        case .usage(let provider, _, _): String(localized: "\(accountName ?? provider.displayName) \(percent)%")
        case .spend: String(localized: "Over Budget")
        }
    }

    var detail: String {
        switch kind {
        case .usage(_, let period, _): resetText ?? period.title
        case .spend(let budget): String(localized: "\(Self.money(spentUSD)) of \(Self.money(budget)) today")
        }
    }
}
