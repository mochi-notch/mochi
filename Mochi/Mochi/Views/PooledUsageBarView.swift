import SwiftUI

/// A Home usage bar for limits read from T3 Code: the average across the provider's accounts,
/// with a piece of the bar for each. Same size and layout as `UsageBarView`.
struct PooledUsageBarView: View {
    let pool: UsagePool
    let period: MainUsageBarPeriod
    var compact = false
    /// Four bars share the row, so there's no room for the chart icon.
    var isCrowded = false
    let onOpenDetail: () -> Void

    var body: some View {
        if let limit = pool.mainLimit(preferring: period) {
            content(limit)
        }
    }

    private func content(_ limit: UsagePool.Limit) -> some View {
        let color = pool.isStale ? TerminalColors.dimmedText : pool.tint
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: isCrowded ? 4 : 6) {
                UsageLogoView(logo: pool.logo, color: pool.tint)
                // A scale factor alone shrinks the text even with room to spare.
                ViewThatFits(in: .horizontal) {
                    resetLabel(limit)
                    resetLabel(limit).minimumScaleFactor(0.6)
                }
                .layoutPriority(isCrowded ? 1 : 0)
                Spacer(minLength: isCrowded ? 0 : 4)
                HStack(alignment: .center, spacing: isCrowded ? 4 : 6) {
                    if !isCrowded {
                        Image(systemName: "chart.bar.xaxis")
                            .panelFont(.caption, weight: .medium)
                            .foregroundColor(TerminalColors.secondaryText)
                    }
                    Text("\(limit.percentUsed)%")
                        .panelFont(.footnote, weight: .semibold) { $0.monospacedDigit() }
                        .foregroundColor(color)
                        .lineLimit(1)
                        .fixedSize()
                }
                .padding(.bottom, 1)
                .layoutPriority(2)
            }
            SegmentedUsageBar(percents: limit.members.map(\.percentUsed), color: color, height: 4)
        }
        .padding(.top, compact ? 0 : 5)
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpenDetail)
        .help(Self.helpText(pool: pool, limit: limit))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: Self.helpText(pool: pool, limit: limit)))
        .accessibilityValue(Text(verbatim: "\(limit.percentUsed)%"))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, onOpenDetail)
    }

    private func resetLabel(_ limit: UsagePool.Limit) -> some View {
        Text(Self.resetText(limit))
            .panelFont(.footnote, weight: .medium)
            .foregroundColor(limit.resetDate == nil ? TerminalColors.dimmedText : TerminalColors.secondaryText)
            .lineLimit(1)
    }

    /// Time until the next reset. An unused window without one hasn't started yet.
    static func resetText(_ limit: UsagePool.Limit) -> String {
        limit.quota.formattedResetTime ?? (limit.percentUsed == 0 ? String(localized: "Not started") : "–")
    }

    /// "Codex · Session", then the accounts it averages when there are several.
    static func helpText(pool: UsagePool, limit: UsagePool.Limit) -> String {
        var parts = [pool.name, limit.title]
        if limit.members.count > 1 {
            let names = pool.accounts.filter { account in limit.members.contains { $0.id == account.id } }.map(\.name)
            parts.append(names.joined(separator: ", "))
        }
        return parts.joined(separator: " · ")
    }
}
