import Carbon.HIToolbox
import Foundation

/// System-wide keys for answering agents without reaching for the notch.
///
/// Allow and Deny exist only while an approval card is on screen, so they never answer a
/// request you haven't seen and never take ⌃⌥↩ or ⌃⌥⌫ from other apps the rest of the time.
/// Allow always means "allow once": remembering a rule stays a deliberate click.
nonisolated enum AgentShortcutAction: UInt32, CaseIterable, Sendable {
    case allow = 10
    case deny = 11
    /// With an approval showing: the previous one waiting. Otherwise: the previous session.
    case previous = 12
    /// With an approval showing: the next one waiting. Otherwise: the next session.
    case next = 13

    static let hotKeySignature: OSType = 0x4E544348

    var hotKeyID: EventHotKeyID { EventHotKeyID(signature: Self.hotKeySignature, id: rawValue) }

    init?(hotKeyID: EventHotKeyID) {
        guard hotKeyID.signature == Self.hotKeySignature, let action = Self(rawValue: hotKeyID.id) else { return nil }
        self = action
    }

    var shortcut: GlobalShortcut {
        let modifiers = UInt32(controlKey | optionKey)
        switch self {
        case .allow: return GlobalShortcut(keyCode: UInt32(kVK_Return), modifiers: modifiers)
        case .deny: return GlobalShortcut(keyCode: UInt32(kVK_Delete), modifiers: modifiers)
        case .previous: return GlobalShortcut(keyCode: UInt32(kVK_LeftArrow), modifiers: modifiers)
        case .next: return GlobalShortcut(keyCode: UInt32(kVK_RightArrow), modifiers: modifiers)
        }
    }

    var needsApprovalCard: Bool { self == .allow || self == .deny }

    /// The keys to hold right now.
    static func registered(enabled: Bool, approvalCardShowing: Bool) -> [AgentShortcutAction] {
        guard enabled else { return [] }
        return allCases.filter { !$0.needsApprovalCard || approvalCardShowing }
    }

    /// The option this key answers with, or nil when the question has no such choice.
    func answerIndex(for question: PendingQuestion) -> Int? {
        let wanted: PermissionRequestDecision
        switch self {
        case .allow: wanted = .allowOnce
        case .deny: wanted = .deny
        case .previous, .next: return nil
        }
        return question.options.firstIndex { PermissionRequestDecision(optionLabel: $0.label) == wanted }
    }

    /// The session `offset` steps from `currentId`, wrapping. With nothing selected, forward
    /// starts at the first session and backward at the last.
    static func cycledSessionId(from currentId: String?, by offset: Int, in ids: [String]) -> String? {
        guard !ids.isEmpty else { return nil }
        guard let currentId, let index = ids.firstIndex(of: currentId) else {
            return offset >= 0 ? ids.first : ids.last
        }
        let count = ids.count
        return ids[((index + offset) % count + count) % count]
    }
}

extension Notification.Name {
    /// Posted with an `AgentShortcutAction` as the object when one of its keys is pressed.
    static let mochiAgentShortcut = Notification.Name("mochiAgentShortcut")
}
