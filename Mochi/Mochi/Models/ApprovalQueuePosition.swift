import Foundation

/// Where the approval on screen sits among everything waiting, for the "1 of 3" stepper.
nonisolated struct ApprovalQueuePosition: Equatable, Sendable {
    let index: Int
    let count: Int

    /// Nil when only one approval is waiting, or the shown one is no longer in line.
    init?(currentId: String, queueIds: [String]) {
        guard queueIds.count > 1, let index = queueIds.firstIndex(of: currentId) else { return nil }
        self.index = index
        self.count = queueIds.count
    }

    /// The id `offset` steps from `currentId`, wrapping at either end. An id that has left the
    /// queue starts again from the oldest.
    static func step(from currentId: String, by offset: Int, in queueIds: [String]) -> String? {
        guard !queueIds.isEmpty else { return nil }
        guard let index = queueIds.firstIndex(of: currentId) else { return queueIds.first }
        let count = queueIds.count
        return queueIds[((index + offset) % count + count) % count]
    }
}
