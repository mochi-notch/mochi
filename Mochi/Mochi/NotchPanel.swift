import AppKit
import Carbon.HIToolbox
import Quartz

/// A borderless, transparent panel positioned at the MacBook notch area
final class NotchPanel: NSPanel {
    init(frame: CGRect) {
        super.init(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true

        level = .mainMenu + 3
        collectionBehavior = [
            .fullScreenAuxiliary,
            .stationary,
            .canJoinAllSpaces,
            .ignoresCycle
        ]

        isOpaque = false
        backgroundColor = .clear
        acceptsMouseMovedEvents = true
        hasShadow = false
        // The notch is always black, so its text, controls and menus always draw for dark mode.
        appearance = NSAppearance(named: .darkAqua)
        isMovable = false
        isExcludedFromWindowsMenu = true

        // Hit testing is handled by NotchHitTestView (the content view wrapper)
        // which selectively passes through events based on notch/panel rect
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func miniaturize(_ sender: Any?) {}

    override func performMiniaturize(_ sender: Any?) {}

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, !isKeyWindow {
            makeKey()
        }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if let command = PanelKeyCommand.command(keyCode: event.keyCode, modifiers: modifiers) {
            switch command {
            case .selectTab:
                NotificationCenter.default.post(name: .mochiPanelKeyCommand, object: command)
                return true
            case .selectAll where !(firstResponder is NSTextView):
                NotificationCenter.default.post(name: .mochiPanelKeyCommand, object: command)
                return true
            default:
                break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == UInt16(kVK_Escape) {
            NotificationCenter.default.post(name: .mochiShouldCollapse, object: nil)
            return
        }

        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        // Text fields keep their arrows, space and return.
        if firstResponder is NSTextView {
            super.keyDown(with: event)
            return
        }
        if let command = PanelKeyCommand.command(keyCode: event.keyCode, modifiers: modifiers) {
            switch command {
            case .move, .activate, .quickLook, .toggleLyrics:
                NotificationCenter.default.post(name: .mochiPanelKeyCommand, object: command)
                return
            case .selectTab, .selectAll:
                break
            }
        }
        if modifiers.isEmpty,
           let character = event.charactersIgnoringModifiers?.first,
           let optionNumber = Int(String(character)),
           optionNumber > 0 {
            NotificationCenter.default.post(
                name: .mochiQuestionOptionShortcut,
                object: optionNumber
            )
            return
        }

        super.keyDown(with: event)
    }

    // MARK: Quick Look (the Files shelf)

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = ShelfQuickLook.shared
        panel.delegate = ShelfQuickLook.shared
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }

    nonisolated static func isMiniaturizeShortcut(_ event: NSEvent) -> Bool {
        guard event.keyCode == UInt16(kVK_ANSI_M) else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        return modifiers == [.command] || modifiers == [.command, .option]
    }
}
