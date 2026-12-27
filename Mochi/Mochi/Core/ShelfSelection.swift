import Foundation

/// Selection state for the file shelf: selected IDs, the cursor (also the range anchor),
/// and whether the format picker is open for that selection.
nonisolated struct ShelfSelection: Equatable {
    enum Click { case plain, toggle, range }

    private(set) var ids: Set<UUID> = []
    /// Most recently selected item; also the starting point for range clicks.
    private(set) var cursor: UUID?
    var isChoosingFormat = false

    mutating func click(_ id: UUID, _ click: Click, order: [UUID]) {
        isChoosingFormat = false
        switch click {
        case .plain:
            ids = [id]
            cursor = id
        case .toggle:
            if ids.remove(id) != nil {
                if cursor == id {
                    cursor = order.first { ids.contains($0) }
                }
            } else {
                ids.insert(id)
                cursor = id
            }
        case .range:
            if let cursor,
               let start = order.firstIndex(of: cursor),
               let end = order.firstIndex(of: id) {
                ids = Set(order[min(start, end)...max(start, end)])
            } else {
                ids = [id]
                cursor = id
            }
        }
    }

    mutating func select(_ ids: [UUID]) {
        isChoosingFormat = false
        self.ids = Set(ids)
        cursor = ids.first
    }

    mutating func move(by step: Int, order: [UUID]) {
        guard let first = order.first else { return }
        isChoosingFormat = false
        guard let cursor, let index = order.firstIndex(of: cursor) else {
            ids = [first]
            self.cursor = first
            return
        }
        let target = order[min(max(index + step, 0), order.count - 1)]
        ids = [target]
        self.cursor = target
    }

    mutating func clear() {
        ids.removeAll()
        cursor = nil
        isChoosingFormat = false
    }

    mutating func prune(to order: [UUID]) {
        ids.formIntersection(order)
        if let cursor, !ids.contains(cursor) {
            self.cursor = order.first { ids.contains($0) }
        }
        if ids.isEmpty {
            isChoosingFormat = false
        }
    }

    /// Leaves format choice first, then clears the selection.
    mutating func stepBack() -> Bool {
        if isChoosingFormat {
            isChoosingFormat = false
            return true
        }
        if !ids.isEmpty || cursor != nil {
            clear()
            return true
        }
        return false
    }

    func targets(for id: UUID) -> Set<UUID> {
        ids.contains(id) ? ids : [id]
    }
}
