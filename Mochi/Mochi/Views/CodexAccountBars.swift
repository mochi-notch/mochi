import Foundation

/// Which Codex accounts get a usage bar on Home when there's more than one.
enum CodexAccountBars {
    static let maxCount = 2

    /// At most two fit; the account in use always makes the cut, and the order never changes.
    static func visible<Item: Identifiable>(_ items: [Item], activeId: Item.ID?) -> [Item] {
        guard items.count > maxCount else { return items }
        let first = Array(items.prefix(maxCount))
        guard let active = items.first(where: { $0.id == activeId }), !first.contains(where: { $0.id == activeId }) else {
            return first
        }
        return Array(first.dropLast()) + [active]
    }
}
