import Foundation

nonisolated struct UsagePeriodDisplay: Equatable, Identifiable {
    static let sessionID = "session"
    static let weeklyID = "weekly"

    let id: String
    let title: String
    let percentUsed: Int
    let resetText: String?
    var isStale: Bool = false
}

/// One slot in the usage tab's quota grid.
nonisolated enum UsageQuotaCell: Equatable, Identifiable {
    case period(UsagePeriodDisplay)
    /// Holds the place of a session or weekly limit the provider didn't report.
    case missing(id: String, title: String)

    var id: String {
        switch self {
        case .period(let period): period.id
        case .missing(let id, _): id
        }
    }
}

nonisolated struct ExtraUsageDisplay: Equatable {
    let usedUSD: Double
    let monthlyLimitUSD: Double

    var percentUsed: Int {
        guard monthlyLimitUSD > 0 else { return 0 }
        return min(max(Int((usedUSD / monthlyLimitUSD * 100).rounded()), 0), 100)
    }
}

nonisolated enum UsageMetrics {
    /// Session first and weekly second, so both sit in the same place for every provider.
    static func quotaCells(_ periods: [UsagePeriodDisplay]) -> [UsageQuotaCell] {
        let session = periods.first { $0.id == UsagePeriodDisplay.sessionID }
        let weekly = periods.first { $0.id == UsagePeriodDisplay.weeklyID }
        let others = periods
            .filter { $0.id != UsagePeriodDisplay.sessionID && $0.id != UsagePeriodDisplay.weeklyID }
            .map(UsageQuotaCell.period)
        guard session != nil || weekly != nil else { return others }
        return [
            session.map(UsageQuotaCell.period)
                ?? .missing(id: UsagePeriodDisplay.sessionID, title: String(localized: "Session")),
            weekly.map(UsageQuotaCell.period)
                ?? .missing(id: UsagePeriodDisplay.weeklyID, title: String(localized: "Weekly")),
        ] + others
    }

    static func periodDisplay(id: String? = nil, title: String, usage: QuotaPeriod?, isStale: Bool = false) -> UsagePeriodDisplay? {
        guard let usage else { return nil }
        let resetText = usage.formattedResetTime.map { String(localized: "resets in \($0)") }
        return UsagePeriodDisplay(
            id: id ?? title,
            title: title,
            percentUsed: min(max(usage.usagePercentage, 0), 100),
            resetText: resetText,
            isStale: isStale
        )
    }

    static func claudeHasData(usage: QuotaPeriod?, weeklyUsage: QuotaPeriod?, modelUsage: QuotaPeriod?, extraUsage: ExtraUsage?) -> Bool {
        usage != nil || weeklyUsage != nil || modelUsage != nil || extraUsageDisplay(extraUsage) != nil
    }

    static func codexHasData(usage: QuotaPeriod?, weeklyUsage: QuotaPeriod?) -> Bool {
        usage != nil || weeklyUsage != nil
    }

    static func extraUsageDisplay(_ extraUsage: ExtraUsage?) -> ExtraUsageDisplay? {
        guard let extraUsage,
              extraUsage.isEnabled,
              let monthlyLimit = extraUsage.monthlyLimit, monthlyLimit > 0,
              let usedCredits = extraUsage.usedCredits else {
            return nil
        }
        return ExtraUsageDisplay(
            usedUSD: usedCredits / centsPerDollar,
            monthlyLimitUSD: monthlyLimit / centsPerDollar
        )
    }

    // The OAuth usage endpoint reports extra_usage credits in cents.
    private static let centsPerDollar = 100.0
}
