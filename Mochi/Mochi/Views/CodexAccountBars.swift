import SwiftUI

/// Home's Codex usage with more than one account: a labelled bar for each, in the room one bar takes.
struct CodexAccountBars: View {
    struct Row: Identifiable {
        let id: String
        let name: String
        let color: Color
        let usage: QuotaPeriod?
        let isUnlimited: Bool
        let isStale: Bool

        var percent: Int? {
            guard let usage, !usage.isExpired else { return nil }
            return usage.usagePercentage
        }
    }

    static let maxRows = 2

    let rows: [Row]
    var onOpenDetail: (() -> Void)?

    /// At most two fit; the account in use always makes the cut, and the order never changes.
    static func visible<Item: Identifiable>(_ items: [Item], activeId: Item.ID?) -> [Item] {
        guard items.count > maxRows else { return items }
        let first = Array(items.prefix(maxRows))
        guard let active = items.first(where: { $0.id == activeId }), !first.contains(where: { $0.id == activeId }) else {
            return first
        }
        return Array(first.dropLast()) + [active]
    }

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            UsageLogoView(logo: .codex, color: AgentProvider.codex.accentColor)
            // Whole names when there's room for them, shortened ones otherwise.
            ViewThatFits(in: .horizontal) {
                grid(wholeNames: true)
                grid(wholeNames: false)
            }
        }
        .padding(.top, 5)
        .contentShape(Rectangle())
        .onTapGesture { onOpenDetail?() }
    }

    private func grid(wholeNames: Bool) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 6, verticalSpacing: 5) {
            ForEach(rows) { row in
                GridRow {
                    Text(row.name)
                        .panelFont(.caption, weight: .medium)
                        .foregroundColor(TerminalColors.secondaryText)
                        .lineLimit(1)
                        .fixedSize(horizontal: wholeNames, vertical: false)
                    bar(row)
                    Text(verbatim: row.percent.map { "\($0)%" } ?? (row.isUnlimited ? "∞" : "–"))
                        .panelFont(.caption, weight: .semibold) { $0.monospacedDigit() }
                        .foregroundColor(tint(row))
                        .fixedSize()
                        .gridColumnAlignment(.trailing)
                }
                .help(helpText(row))
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func tint(_ row: Row) -> Color {
        row.isStale || (row.percent == nil && !row.isUnlimited) ? TerminalColors.dimmedText : row.color
    }

    private func helpText(_ row: Row) -> String {
        guard let reset = row.usage?.formattedResetTime else { return row.name }
        return String(localized: "\(row.name) resets in \(reset)")
    }

    private func bar(_ row: Row) -> some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2).fill(TerminalColors.subtleBackground)
                RoundedRectangle(cornerRadius: 2)
                    .fill(tint(row))
                    .frame(width: geometry.size.width * Double(min(max(row.percent ?? 0, 0), 100)) / 100)
            }
        }
        .frame(minWidth: 20, idealWidth: 20, maxWidth: .infinity)
        .frame(height: 4)
    }
}
