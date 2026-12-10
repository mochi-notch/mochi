import Carbon.HIToolbox
import XCTest
@testable import Mochi

@MainActor
final class AgentShortcutTests: XCTestCase {
    private let permissionQuestion = PendingQuestion(question: "Run npm test", header: nil, options: [
        (label: PermissionRequestDecision.allowOnceLabel, description: nil),
        (label: PermissionRequestDecision.allowAndRememberLabel, description: nil),
        (label: PermissionRequestDecision.denyLabel, description: nil),
    ])

    func testAllowAnswersAllowOnceNeverAlwaysAllow() {
        XCTAssertEqual(AgentShortcutAction.allow.answerIndex(for: permissionQuestion), 0)
    }

    func testDenyAnswersDeny() {
        XCTAssertEqual(AgentShortcutAction.deny.answerIndex(for: permissionQuestion), 2)
    }

    func testSteppingKeysNeverAnswer() {
        XCTAssertNil(AgentShortcutAction.previous.answerIndex(for: permissionQuestion))
        XCTAssertNil(AgentShortcutAction.next.answerIndex(for: permissionQuestion))
    }

    func testQuestionsWithoutAllowOrDenyAreLeftAlone() {
        let freeForm = PendingQuestion(question: "Which branch?", header: nil, options: [
            (label: "main", description: nil), (label: "dev", description: nil),
        ])
        XCTAssertNil(AgentShortcutAction.allow.answerIndex(for: freeForm))
        XCTAssertNil(AgentShortcutAction.deny.answerIndex(for: freeForm))
    }

    func testOnlyApprovalKeysNeedTheCardOnScreen() {
        XCTAssertTrue(AgentShortcutAction.allow.needsApprovalCard)
        XCTAssertTrue(AgentShortcutAction.deny.needsApprovalCard)
        XCTAssertFalse(AgentShortcutAction.previous.needsApprovalCard)
        XCTAssertFalse(AgentShortcutAction.next.needsApprovalCard)
    }

    func testDefaultKeysUseControlOptionAndDoNotClashWithTheToggleShortcut() {
        let shortcuts = AgentShortcutAction.allCases.map(\.shortcut)
        XCTAssertEqual(Set(shortcuts.map(\.rawValue)).count, shortcuts.count)
        for shortcut in shortcuts {
            XCTAssertEqual(shortcut.modifiers, UInt32(controlKey | optionKey))
            XCTAssertNotEqual(shortcut, GlobalShortcut.defaultTogglePanel)
        }
        XCTAssertEqual(AgentShortcutAction.allow.shortcut.displayName, "⌃⌥↩")
        XCTAssertEqual(AgentShortcutAction.deny.shortcut.displayName, "⌃⌥⌫")
        XCTAssertEqual(AgentShortcutAction.next.shortcut.displayName, "⌃⌥→")
    }

    func testHotKeyIdsRoundTripAndStayApartFromTheToggle() {
        for action in AgentShortcutAction.allCases {
            XCTAssertEqual(AgentShortcutAction(hotKeyID: action.hotKeyID), action)
            XCTAssertFalse(GlobalShortcutService.isTogglePanelHotKey(signature: action.hotKeyID.signature, id: action.hotKeyID.id))
        }
        XCTAssertNil(AgentShortcutAction(hotKeyID: GlobalShortcutService.togglePanelHotKeyID))
    }

    func testSessionCyclingWrapsAndStartsFromTheTopWithNothingSelected() {
        let ids = ["a", "b", "c"]
        XCTAssertEqual(AgentShortcutAction.cycledSessionId(from: nil, by: 1, in: ids), "a")
        XCTAssertEqual(AgentShortcutAction.cycledSessionId(from: nil, by: -1, in: ids), "c")
        XCTAssertEqual(AgentShortcutAction.cycledSessionId(from: "c", by: 1, in: ids), "a")
        XCTAssertEqual(AgentShortcutAction.cycledSessionId(from: "a", by: -1, in: ids), "c")
        XCTAssertNil(AgentShortcutAction.cycledSessionId(from: nil, by: 1, in: []))
    }

    func testApprovalKeysAreRegisteredOnlyWhileTheCardShows() {
        XCTAssertEqual(
            Set(AgentShortcutAction.registered(enabled: true, approvalCardShowing: false)),
            [.previous, .next]
        )
        XCTAssertEqual(
            Set(AgentShortcutAction.registered(enabled: true, approvalCardShowing: true)),
            Set(AgentShortcutAction.allCases)
        )
        XCTAssertTrue(AgentShortcutAction.registered(enabled: false, approvalCardShowing: true).isEmpty)
    }
}
