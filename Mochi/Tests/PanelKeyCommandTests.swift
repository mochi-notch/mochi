import AppKit
import Carbon.HIToolbox
import XCTest
@testable import Mochi

@MainActor
final class PanelKeyCommandTests: XCTestCase {
    func testCommandDigitsSelectTabs() {
        XCTAssertEqual(PanelKeyCommand.command(keyCode: UInt16(kVK_ANSI_1), modifiers: [.command]), .selectTab(.home))
        XCTAssertEqual(PanelKeyCommand.command(keyCode: UInt16(kVK_ANSI_2), modifiers: [.command]), .selectTab(.files))
        XCTAssertEqual(PanelKeyCommand.command(keyCode: UInt16(kVK_ANSI_3), modifiers: [.command]), .selectTab(.calendar))
        XCTAssertEqual(PanelKeyCommand.command(keyCode: UInt16(kVK_ANSI_5), modifiers: [.command]), .selectTab(.tasks))
    }

    func testOtherDigitsDoNotSelectTabs() {
        XCTAssertNil(PanelKeyCommand.command(keyCode: UInt16(kVK_ANSI_6), modifiers: [.command]))
        XCTAssertNil(PanelKeyCommand.command(keyCode: UInt16(kVK_ANSI_4), modifiers: [.command]))
        // A plain digit stays a question-option shortcut.
        XCTAssertNil(PanelKeyCommand.command(keyCode: UInt16(kVK_ANSI_1), modifiers: []))
    }

    func testPlainKeysMap() {
        XCTAssertEqual(PanelKeyCommand.command(keyCode: UInt16(kVK_UpArrow), modifiers: []), .move(.up))
        XCTAssertEqual(PanelKeyCommand.command(keyCode: UInt16(kVK_DownArrow), modifiers: []), .move(.down))
        XCTAssertEqual(PanelKeyCommand.command(keyCode: UInt16(kVK_LeftArrow), modifiers: []), .move(.left))
        XCTAssertEqual(PanelKeyCommand.command(keyCode: UInt16(kVK_RightArrow), modifiers: []), .move(.right))
        XCTAssertEqual(PanelKeyCommand.command(keyCode: UInt16(kVK_Return), modifiers: []), .activate)
        XCTAssertEqual(PanelKeyCommand.command(keyCode: UInt16(kVK_ANSI_KeypadEnter), modifiers: []), .activate)
        XCTAssertEqual(PanelKeyCommand.command(keyCode: UInt16(kVK_Space), modifiers: []), .quickLook)
        XCTAssertEqual(PanelKeyCommand.command(keyCode: UInt16(kVK_ANSI_L), modifiers: []), .toggleLyrics)
    }

    func testCommandASelectsAll() {
        XCTAssertEqual(PanelKeyCommand.command(keyCode: UInt16(kVK_ANSI_A), modifiers: [.command]), .selectAll)
        XCTAssertNil(PanelKeyCommand.command(keyCode: UInt16(kVK_ANSI_A), modifiers: []))
        XCTAssertNil(PanelKeyCommand.command(keyCode: UInt16(kVK_ANSI_A), modifiers: [.command, .shift]))
    }

    func testNotchPanelCommandARespectsTextFields() throws {
        let panel = NotchPanel(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        let commandA = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.command],
            timestamp: 0,
            windowNumber: panel.windowNumber,
            context: nil,
            characters: "a",
            charactersIgnoringModifiers: "a",
            isARepeat: false,
            keyCode: UInt16(kVK_ANSI_A)
        ))

        var received: [PanelKeyCommand] = []
        let token = NotificationCenter.default.addObserver(
            forName: .mochiPanelKeyCommand,
            object: nil,
            queue: nil
        ) { notification in
            if let command = notification.object as? PanelKeyCommand {
                received.append(command)
            }
        }
        defer { NotificationCenter.default.removeObserver(token) }

        XCTAssertTrue(panel.performKeyEquivalent(with: commandA))
        XCTAssertEqual(received, [.selectAll])

        // When a text view is first responder, Command-A falls through to super.
        let textView = NSTextView(frame: CGRect(x: 0, y: 0, width: 100, height: 30))
        panel.contentView?.addSubview(textView)
        panel.makeFirstResponder(textView)
        received.removeAll()
        _ = panel.performKeyEquivalent(with: commandA)
        XCTAssertTrue(received.isEmpty)
    }

    func testModifiersDisableNavigationKeys() {
        XCTAssertNil(PanelKeyCommand.command(keyCode: UInt16(kVK_UpArrow), modifiers: [.command]))
        XCTAssertNil(PanelKeyCommand.command(keyCode: UInt16(kVK_Return), modifiers: [.command]))
        XCTAssertNil(PanelKeyCommand.command(keyCode: UInt16(kVK_Space), modifiers: [.command]))
        XCTAssertNil(PanelKeyCommand.command(keyCode: UInt16(kVK_Space), modifiers: [.shift]))
        XCTAssertNil(PanelKeyCommand.command(keyCode: UInt16(kVK_ANSI_L), modifiers: [.command]))
    }
}
