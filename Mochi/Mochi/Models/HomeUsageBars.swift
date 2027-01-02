import Foundation

/// Which providers get a usage bar on Home when they don't all fit in the row.
nonisolated enum HomeUsageBars {
    static let maxCount = 4

    /// Past the limit, the last place goes to a button for the rest. The provider in use always
    /// makes the cut, and the order never changes.
    static func split<Item: Equatable>(_ items: [Item], inUse: Item?) -> (shown: [Item], hidden: [Item]) {
        guard items.count > maxCount else { return (items, []) }
        var shown = Array(items.prefix(maxCount - 1))
        if let inUse, items.contains(inUse), !shown.contains(inUse) {
            shown = Array(shown.dropLast()) + [inUse]
        }
        return (shown, items.filter { !shown.contains($0) })
    }
}

extension T3UsageStore {
    /// `pool(for:)`, leaving out a provider that is switched off in Settings.
    func shownPool(for provider: AgentProvider) -> UsagePool? {
        if let driver = provider.t3Driver, hiddenDrivers.contains(driver) { return nil }
        return pool(for: provider)
    }
}
