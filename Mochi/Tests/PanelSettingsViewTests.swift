import XCTest
@testable import Mochi

final class PanelSettingsViewTests: XCTestCase {
    func testUsageBadgeUsesAvailableUsageInsteadOfActiveSessionsOrHooks() {
        XCTAssertEqual(PanelUsageBadgeState.resolve(isClaudeUsageConnected: true, hasCodexUsageData: false), .connected)
        XCTAssertEqual(PanelUsageBadgeState.resolve(isClaudeUsageConnected: false, hasCodexUsageData: true), .connected)
        XCTAssertEqual(PanelUsageBadgeState.resolve(isClaudeUsageConnected: true, hasCodexUsageData: true), .connected)
        XCTAssertEqual(PanelUsageBadgeState.resolve(isClaudeUsageConnected: false, hasCodexUsageData: false), .setup)
    }
}
