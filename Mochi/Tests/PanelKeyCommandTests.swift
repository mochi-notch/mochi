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
        XCTAssertEqual(PanelKeyCommand.command(keyCode: UInt16(kVK_ANSI_4), modifiers: [.command]), .selectTab(.system))
        XCTAssertEqual(PanelKeyCommand.command(keyCode: UInt16(kVK_ANSI_5), modifiers: [.command]), .selectTab(.tasks))
    }

    func testOtherDigitsDoNotSelectTabs() {
        XCTAssertNil(PanelKeyCommand.command(keyCode: UInt16(kVK_ANSI_6), modifiers: [.command]))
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

    func testModifiersDisableNavigationKeys() {
        XCTAssertNil(PanelKeyCommand.command(keyCode: UInt16(kVK_UpArrow), modifiers: [.command]))
        XCTAssertNil(PanelKeyCommand.command(keyCode: UInt16(kVK_Return), modifiers: [.command]))
        XCTAssertNil(PanelKeyCommand.command(keyCode: UInt16(kVK_Space), modifiers: [.command]))
        XCTAssertNil(PanelKeyCommand.command(keyCode: UInt16(kVK_Space), modifiers: [.shift]))
        XCTAssertNil(PanelKeyCommand.command(keyCode: UInt16(kVK_ANSI_L), modifiers: [.command]))
    }
}
