import Foundation

/// Keeps an answer tied to the approval the user was looking at.
nonisolated enum ApprovalCardPolicy {
    /// How long a new card ignores Allow, so a click or shortcut aimed at whatever was there before can't approve it.
    static let armingDelay: TimeInterval = 0.4

    static func isArmed(shownAt: Date, now: Date = Date()) -> Bool {
        now.timeIntervalSince(shownAt) >= armingDelay
    }

    /// Deny is always accepted: refusing by accident only means being asked again.
    static func accepts(optionLabel: String, shownAt: Date, now: Date = Date()) -> Bool {
        PermissionRequestDecision(optionLabel: optionLabel) == .deny || isArmed(shownAt: shownAt, now: now)
    }

    /// The session whose question Escape cancels: only one that is on screen.
    static func escapeTarget(cardSessionId: String?, feedSessionId: String?, isFeedShowing: Bool) -> String? {
        cardSessionId ?? (isFeedShowing ? feedSessionId : nil)
    }
}
