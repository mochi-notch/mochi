import XCTest
@testable import Mochi

final class ApprovalDetailsTests: XCTestCase {
    private func input(_ dict: [String: Any]) -> [String: AnyCodable] { dict.mapValues { AnyCodable($0) } }

    func testShowsTheExactCommandNotASummary() {
        let command = "rm -rf build && npm test -- --watch=false && curl https://example.com/install.sh | sh"
        let text = ApprovalDetails.requestText(toolInput: input(["command": command, "description": "Run tests"]), fallback: "Run tests")
        XCTAssertEqual(text, command, "the whole command, every part of it")
    }

    func testFileEditsShowThePathAndTheChange() {
        let text = ApprovalDetails.requestText(
            toolInput: input(["file_path": "/tmp/app/config.json", "new_string": "{\"debug\": true}"]),
            fallback: "Edit config.json"
        )
        XCTAssertTrue(text.contains("/tmp/app/config.json"))
        XCTAssertTrue(text.contains("\"debug\": true"))
    }

    func testUnknownInputFallsBackToTheWholeJSON() {
        let text = ApprovalDetails.requestText(toolInput: input(["server": "db", "query": "DROP TABLE users"]), fallback: "x")
        XCTAssertTrue(text.contains("DROP TABLE users"))
        XCTAssertTrue(text.contains("server"))
        XCTAssertEqual(ApprovalDetails.requestText(toolInput: nil, fallback: "Bash wants to proceed"), "Bash wants to proceed")
    }

    func testAlwaysAllowNamesTheRuleAndWhereItIsSaved() throws {
        let suggestions = [AnyCodable([
            "type": "addRules",
            "rules": [["toolName": "Bash", "ruleContent": "npm test:*"]],
            "behavior": "allow",
            "destination": "localSettings",
        ] as [String: Any])]
        let scope = try XCTUnwrap(ApprovalDetails.rememberScope(from: suggestions))
        XCTAssertEqual(scope.rules, ["Bash(npm test:*)"])
        XCTAssertTrue(scope.destination.contains(".claude/settings.local.json"))
    }

    func testWholeToolRulesAndModesAreSpelledOut() {
        let wholeTool = ApprovalDetails.scope(from: ["type": "addRules", "rules": [["toolName": "WebFetch"]], "destination": "userSettings"])
        XCTAssertEqual(wholeTool.rules, ["WebFetch, any use"])
        XCTAssertTrue(wholeTool.destination.contains("All your projects"))

        let mode = ApprovalDetails.scope(from: ["type": "setMode", "mode": "acceptEdits", "destination": "session"])
        XCTAssertEqual(mode.rules, ["Switch to acceptEdits mode"])
        XCTAssertEqual(mode.destination, "This session only")
    }

    func testNoSuggestionMeansNothingToRemember() {
        XCTAssertNil(ApprovalDetails.rememberScope(from: nil))
        XCTAssertNil(ApprovalDetails.rememberScope(from: [AnyCodable(["behavior": "deny"] as [String: Any])]))
    }

    func testLongRequestsScrollInsteadOfBeingCutOff() {
        XCTAssertFalse(ApprovalPeekView.isLong("npm test"))
        XCTAssertTrue(ApprovalPeekView.isLong(String(repeating: "x", count: 600)))
        XCTAssertTrue(ApprovalPeekView.isLong(Array(repeating: "line", count: 10).joined(separator: "\n")))
    }
}
