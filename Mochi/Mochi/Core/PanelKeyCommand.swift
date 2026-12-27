import AppKit
import Carbon.HIToolbox

/// Keyboard commands the expanded panel understands. Posted by `NotchPanel` and
/// received by whichever view owns the matching UI.
enum PanelKeyCommand: Equatable {
    /// Command-1 home, Command-2 files, Command-3 calendar, Command-5 tasks.
    case selectTab(PanelTab)
    /// Arrow keys, no modifiers.
    case move(MoveDirection)
    /// Return or keypad Enter, no modifiers.
    case activate
    /// Space, no modifiers.
    case quickLook
    /// L, no modifiers: switch the music player between the player and lyrics only.
    case toggleLyrics
    /// Command-A: select every file on the shelf.
    case selectAll

    enum MoveDirection: Equatable {
        case up, down, left, right
    }

    /// Pure mapping so it can be unit tested. `modifiers` must already be intersected with
    /// [.command, .control, .option, .shift]: arrow keys also carry .numericPad and .function.
    nonisolated static func command(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> PanelKeyCommand? {
        if modifiers == [.command] {
            switch Int(keyCode) {
            case kVK_ANSI_1: return .selectTab(.home)
            case kVK_ANSI_2: return .selectTab(.files)
            case kVK_ANSI_3: return .selectTab(.calendar)
            case kVK_ANSI_5: return .selectTab(.tasks)
            case kVK_ANSI_A: return .selectAll
            default: return nil
            }
        }
        guard modifiers.isEmpty else { return nil }
        switch Int(keyCode) {
        case kVK_UpArrow: return .move(.up)
        case kVK_DownArrow: return .move(.down)
        case kVK_LeftArrow: return .move(.left)
        case kVK_RightArrow: return .move(.right)
        case kVK_Return, kVK_ANSI_KeypadEnter: return .activate
        case kVK_Space: return .quickLook
        case kVK_ANSI_L: return .toggleLyrics
        default: return nil
        }
    }
}

extension Notification.Name {
    /// Posted with a `PanelKeyCommand` as the object.
    static let mochiPanelKeyCommand = Notification.Name("mochiPanelKeyCommand")
}
