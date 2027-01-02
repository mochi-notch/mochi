import AppKit
import SwiftUI

/// A provider's limits as T3 Code reports them: averaged across its accounts, or one row per account.
struct PooledLimitsView: View {
    let pool: UsagePool
    @Binding var isShowingAccounts: Bool
    @Environment(\.panelScale) private var panelScale

    private static let accountColumnWidth: CGFloat = 116
    private static let columnSpacing: CGFloat = 14
    private static let visibleColumns = 3
    private static let staleOpacity = 0.45
    private static let chevronSize: CGFloat = 8

    private var hasSeveralAccounts: Bool { pool.accounts.count > 1 }

    var body: some View {
        let limits = pool.limits()
        VStack(alignment: .leading, spacing: 8) {
            header
            Group {
                if hasSeveralAccounts, isShowingAccounts {
                    accountTable(limits)
                } else {
                    grid(limits)
                }
            }
            .opacity(pool.isStale ? Self.staleOpacity : 1)
            .saturation(pool.isStale ? 0 : 1)
            .transition(.opacity)
            if pool.isStale { staleFooter }
        }
        .padding(.bottom, 6)
    }

    private var header: some View {
        HStack {
            Text("Limits")
                .panelFont(.footnote, weight: .semibold)
                .foregroundColor(TerminalColors.secondaryText)
            Spacer()
            if hasSeveralAccounts {
                Button { isShowingAccounts.toggle() } label: {
                    HStack(spacing: 5) {
                        Text(isShowingAccounts
                            ? String(localized: "Hide accounts")
                            : String(localized: "\(pool.accounts.count) accounts"))
                            .panelFont(.footnote, weight: .medium)
                        Image(systemName: "chevron.down")
                            .panelIcon(size: Self.chevronSize, weight: .semibold)
                            .rotationEffect(.degrees(isShowingAccounts ? 180 : 0))
                    }
                    .pillStyle()
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: Together

    private func grid(_ limits: [UsagePool.Limit]) -> some View {
        LazyVGrid(
            columns: [
                GridItem(.flexible(), spacing: 14, alignment: .topLeading),
                GridItem(.flexible(), alignment: .topLeading),
            ],
            spacing: 12
        ) {
            ForEach(limits, content: limitCell)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func limitCell(_ limit: UsagePool.Limit) -> some View {
        let color = TerminalColors.usageColor(forPercentUsed: limit.percentUsed)
        let reset = limit.quota.formattedResetTime
        let detail = Self.detail(for: limit, in: pool)
        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(limit.title)
                    .panelFont(.title, weight: .semibold)
                    .foregroundColor(TerminalColors.primaryText)
                    .lineLimit(1)
                    .layoutPriority(1)
                // The fullest wording that fits beside the title.
                ViewThatFits(in: .horizontal) {
                    if let detail { caption(detail) }
                    if let reset { caption(reset) }
                    Color.clear.frame(width: 0, height: 0)
                }
                Spacer(minLength: 0)
                Text("\(limit.percentUsed)%")
                    .panelFont(.footnote, weight: .semibold) { $0.monospacedDigit() }
                    .foregroundColor(color)
                    .lineLimit(1)
                    .fixedSize()
                    .layoutPriority(2)
            }
            SegmentedUsageBar(percents: limit.members.map(\.percentUsed), color: color)
        }
        .help([limit.title, detail ?? reset].compactMap { $0 }.joined(separator: ": "))
        .accessibilityElement(children: .combine)
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .panelFont(.caption)
            .foregroundColor(TerminalColors.secondaryText)
            .lineLimit(1)
            .fixedSize()
    }

    /// What the average alone can't say: whose limit it is, or how much the next reset gives back.
    static func detail(for limit: UsagePool.Limit, in pool: UsagePool) -> String? {
        let reset = limit.quota.formattedResetTime
        guard pool.accounts.count > 1 else {
            return reset.map { String(localized: "resets in \($0)") }
        }
        if limit.members.count == 1, let account = pool.accounts.first(where: { $0.id == limit.members[0].id }) {
            return String(localized: "\(account.name) only")
        }
        guard let reset, limit.percentBack > 0 else { return reset }
        return String(localized: "\(limit.percentBack)% back in \(reset)")
    }

    // MARK: By account

    private func accountTable(_ limits: [UsagePool.Limit]) -> some View {
        ViewThatFits(in: .vertical) {
            tableRows(limits)
            ScrollView(.vertical, showsIndicators: false) { tableRows(limits) }
        }
    }

    /// Names stay put while further limits scroll sideways.
    private func tableRows(_ limits: [UsagePool.Limit]) -> some View {
        HStack(alignment: .top, spacing: Self.columnSpacing) {
            VStack(alignment: .leading, spacing: 0) {
                columnTitle(" ")
                row { nameCell(String(localized: "Together"), detail: String(localized: "Average"), isTotal: true) }
                ForEach(pool.accounts) { account in
                    row { nameCell(account.name, detail: account.plan, isTotal: false) }
                }
            }
            .frame(width: Self.accountColumnWidth * panelScale)

            if limits.count > Self.visibleColumns {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: Self.columnSpacing) {
                        ForEach(limits) { limit in
                            limitColumn(limit)
                                .containerRelativeFrame(
                                    .horizontal, count: Self.visibleColumns, spacing: Self.columnSpacing)
                        }
                    }
                }
            } else {
                ForEach(limits) { limit in
                    limitColumn(limit).frame(maxWidth: .infinity)
                }
            }
        }
    }

    private func limitColumn(_ limit: UsagePool.Limit) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            columnTitle(limit.title)
            row { valueCell(percent: limit.percentUsed, reset: limit.quota.formattedResetTime, isTotal: true) }
            ForEach(pool.accounts) { account in
                row {
                    if let member = limit.members.first(where: { $0.id == account.id }) {
                        valueCell(
                            percent: member.percentUsed,
                            reset: QuotaPeriod(utilization: 0, resetDate: member.resetDate).formattedResetTime,
                            isTotal: false)
                    } else {
                        Text(verbatim: "–")
                            .panelFont(.body)
                            .foregroundColor(TerminalColors.dimmedText)
                            .accessibilityLabel(Text("Doesn’t have this limit"))
                    }
                }
            }
        }
    }

    private func columnTitle(_ title: String) -> some View {
        Text(title)
            .panelFont(.caption, weight: .medium)
            .foregroundColor(TerminalColors.secondaryText)
            .lineLimit(1)
            .help(title)
            .padding(.bottom, 4)
    }

    /// Every cell is this tall, so the separately laid out columns line up.
    private func row(@ViewBuilder content: () -> some View) -> some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 38 * panelScale)
            .overlay(alignment: .top) {
                Rectangle().fill(MochiFill.separator).frame(height: 1)
            }
    }

    private func nameCell(_ name: String, detail: String?, isTotal: Bool) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(name)
                .panelFont(.body, weight: isTotal ? .semibold : .medium)
                .foregroundColor(TerminalColors.primaryText)
            if let detail {
                Text(detail)
                    .panelFont(.caption)
                    .foregroundColor(TerminalColors.secondaryText)
            }
        }
        .lineLimit(1)
        .help([name, detail].compactMap { $0 }.joined(separator: ", "))
        .accessibilityElement(children: .combine)
    }

    private func valueCell(percent: Int, reset: String?, isTotal: Bool) -> some View {
        let color = TerminalColors.usageColor(forPercentUsed: percent)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("\(percent)%")
                    .panelFont(.body, weight: isTotal ? .semibold : .medium) { $0.monospacedDigit() }
                    .foregroundColor(TerminalColors.primaryText)
                    .fixedSize()
                Spacer(minLength: 0)
                if let reset {
                    Text(reset)
                        .panelFont(.caption)
                        .foregroundColor(TerminalColors.secondaryText)
                        .minimumScaleFactor(0.8)
                }
            }
            .lineLimit(1)
            SegmentedUsageBar(percents: [percent], color: color, height: 4)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: T3 closed

    private var staleFooter: some View {
        HStack {
            if let checkedAt = pool.checkedAt {
                Text("From T3 Code, \(checkedAt.formatted(.relative(presentation: .numeric)))")
                    .panelFont(.footnote)
                    .foregroundColor(TerminalColors.secondaryText)
                    .lineLimit(1)
            }
            Spacer()
            Button(action: Self.openT3Code) {
                Text("Open T3 Code")
                    .panelFont(.footnote, weight: .medium)
                    .pillStyle()
            }
            .buttonStyle(.plain)
        }
    }

    private static func openT3Code() {
        guard let app = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: T3CodeSessionMonitor.bundleIdentifier) else { return }
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
    }
}

private extension View {
    func pillStyle() -> some View {
        foregroundColor(TerminalColors.primaryText)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(Capsule().fill(TerminalColors.hoverBackground))
            .contentShape(Capsule())
    }
}
