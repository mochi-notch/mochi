import SwiftUI
import XCTest
@testable import Mochi

final class UsageBarViewTests: XCTestCase {
    func testQuotaDatePreservesItsRawJSONAndHandlesInvalidDates() throws {
        let decoder = JSONDecoder()
        let timestamp = "2040-06-01T12:00:00+00:00"
        let input = Data(#"{"utilization":42,"resets_at":"\#(timestamp)"}"#.utf8)
        let quota = try decoder.decode(QuotaPeriod.self, from: input)
        XCTAssertEqual(quota.resetsAt, timestamp)
        XCTAssertEqual(quota.resetDate, ISO8601Timestamps.date(from: timestamp))
        XCTAssertFalse(quota.isExpired)
        XCTAssertNotNil(quota.formattedResetTime)
        let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(quota)) as? [String: Any])
        XCTAssertEqual(Set(encoded.keys), ["utilization", "resets_at"])
        XCTAssertEqual(encoded["resets_at"] as? String, timestamp)

        let invalid = QuotaPeriod(utilization: 42, resetsAt: "invalid")
        XCTAssertTrue(invalid.isExpired)
        XCTAssertNil(invalid.formattedResetTime)
        XCTAssertEqual(try decoder.decode(QuotaPeriod.self, from: JSONEncoder().encode(invalid)), invalid)
        XCTAssertNil(try decoder.decode(QuotaPeriod.self, from: Data(#"{"utilization":42}"#.utf8)).resetDate)
    }

    func testScopedQuotaRetainsItsResetDateAndExpires() throws {
        let input = Data(#"""
        {"limits":[{"kind":"weekly_scoped","percent":24,"resets_at":"2024-06-01T12:00:00.125Z",
                    "scope":{"model":{"display_name":"Example Model"}}}]}
        """#.utf8)
        let response = try JSONDecoder().decode(UsageResponse.self, from: input)
        let quota = try XCTUnwrap(response.modelWeekly)
        XCTAssertEqual(quota.name, "Example Model")
        XCTAssertEqual(quota.period.utilization, 24)
        XCTAssertNotNil(quota.period.resetDate)
        XCTAssertTrue(quota.period.isExpired)
        XCTAssertNil(quota.period.formattedResetTime)
    }

    func testUnlimitedLabelRequiresExplicitFlagAndNoQuota() {
        let quota = QuotaPeriod(utilization: 42, resetDate: Date(timeIntervalSinceNow: 3_600))
        for (usage, unlimited, expected) in [(nil, true, true), (quota, true, false), (quota, false, false), (nil, false, false)] as [(QuotaPeriod?, Bool, Bool)] {
            let view = UsageBarView(
                usage: usage, hasUnlimitedCredits: unlimited, isLoading: false,
                error: nil, statusMessage: nil, isStale: false, recoveryAction: .none
            )
            XCTAssertEqual(view.showsUnlimitedCredits, expected)
            if usage != nil { XCTAssertEqual(view.barFillPercentage, 42) }
        }
    }

    func testUnlimitedLabelDimsWhenUsageIsStale() {
        for (stale, expected) in [(false, TerminalColors.secondaryText), (true, TerminalColors.dimmedText)] {
            let view = UsageBarView(
                usage: nil, hasUnlimitedCredits: true, isLoading: false,
                error: nil, statusMessage: nil, isStale: stale, recoveryAction: .none
            )
            XCTAssertEqual(view.unlimitedCreditsColor, expected)
        }
    }

    func testPlaceholderShowsOnlyWhenTrulyDisconnected() {
        let view = UsageBarView(
            usage: nil,
            isLoading: false,
            error: nil,
            statusMessage: nil,
            isStale: false,
            recoveryAction: .none,
            isEnabled: false
        )

        XCTAssertTrue(view.shouldShowConnectPlaceholder)
    }

    func testPlaceholderDoesNotHideRealUsageState() {
        let view = UsageBarView(
            usage: QuotaPeriod(utilization: 42, resetDate: Date(timeIntervalSince1970: 4_102_444_800)),
            isLoading: false,
            error: nil,
            statusMessage: nil,
            isStale: false,
            recoveryAction: .none,
            isEnabled: false
        )

        XCTAssertFalse(view.shouldShowConnectPlaceholder)
    }

    func testPlaceholderDoesNotHideReconnectState() {
        let view = UsageBarView(
            usage: nil,
            isLoading: false,
            error: "Token expired",
            statusMessage: nil,
            isStale: false,
            recoveryAction: .reconnect,
            isEnabled: false
        )

        XCTAssertFalse(view.shouldShowConnectPlaceholder)
    }

    func testRecoveryButtonShowsForRetryStateWithUsagePresent() {
        let view = UsageBarView(
            usage: QuotaPeriod(utilization: 42, resetDate: Date(timeIntervalSince1970: 4_102_444_800)),
            isLoading: false,
            error: nil,
            statusMessage: "Updating soon",
            isStale: true,
            recoveryAction: .retry,
            isEnabled: true
        )

        XCTAssertTrue(view.shouldShowRecoveryButton)
    }

    func testRecoveryButtonShowsForReconnectStateWithUsagePresent() {
        let view = UsageBarView(
            usage: QuotaPeriod(utilization: 42, resetDate: Date(timeIntervalSince1970: 4_102_444_800)),
            isLoading: false,
            error: nil,
            statusMessage: "Reconnect Claude Code",
            isStale: true,
            recoveryAction: .reconnect,
            isEnabled: true
        )

        XCTAssertTrue(view.shouldShowRecoveryButton)
    }

    func testRecoveryButtonHiddenForWaitForClaudeCodeState() {
        let view = UsageBarView(
            usage: nil,
            isLoading: false,
            error: "Open Claude Code in a terminal to refresh usage",
            statusMessage: nil,
            isStale: false,
            recoveryAction: .waitForClaudeCode,
            isEnabled: true
        )

        XCTAssertFalse(view.shouldShowRecoveryButton)
    }

    func testRecoveryButtonShowsForRetryStateWithoutUsage() {
        let view = UsageBarView(
            usage: nil,
            isLoading: false,
            error: "Rate limited, retrying in 120s",
            statusMessage: nil,
            isStale: false,
            recoveryAction: .retry,
            isEnabled: true
        )

        XCTAssertTrue(view.shouldShowRecoveryButton)
    }

    func testRecoveryActionLabelMatchesRecoveryAction() {
        func label(for action: ClaudeUsageRecoveryAction) -> String {
            UsageBarView(
                usage: nil,
                isLoading: false,
                error: nil,
                statusMessage: nil,
                isStale: false,
                recoveryAction: action,
                isEnabled: true
            ).recoveryActionLabel
        }

        XCTAssertEqual(label(for: .retry), "Retry")
        XCTAssertEqual(label(for: .reconnect), "Reconnect")
        XCTAssertEqual(label(for: .waitForClaudeCode), "Open Claude Code")
    }

    func testRecoveryButtonHiddenWhenNoRecoveryAction() {
        let view = UsageBarView(
            usage: QuotaPeriod(utilization: 42, resetDate: Date(timeIntervalSince1970: 4_102_444_800)),
            isLoading: false,
            error: nil,
            statusMessage: nil,
            isStale: false,
            recoveryAction: .none,
            isEnabled: true
        )

        XCTAssertFalse(view.shouldShowRecoveryButton)
    }

    func testRetryRecoveryActionInvokesOnRetry() {
        var retried = false
        var connected = false
        let view = UsageBarView(
            usage: nil,
            isLoading: false,
            error: "Rate limited, retrying in 120s",
            statusMessage: nil,
            isStale: false,
            recoveryAction: .retry,
            isEnabled: true,
            onConnect: { connected = true },
            onRetry: { retried = true }
        )

        view.performRecoveryAction()

        XCTAssertTrue(retried)
        XCTAssertFalse(connected)
    }

    func testReconnectRecoveryActionInvokesOnConnect() {
        var retried = false
        var connected = false
        let view = UsageBarView(
            usage: nil,
            isLoading: false,
            error: "Token expired",
            statusMessage: nil,
            isStale: false,
            recoveryAction: .reconnect,
            isEnabled: true,
            onConnect: { connected = true },
            onRetry: { retried = true }
        )

        view.performRecoveryAction()

        XCTAssertTrue(connected)
        XCTAssertFalse(retried)
    }

    func testExtraUsageIndicatorOnlyShowsWhenActivelyUsingExtraUsage() {
        let view = UsageBarView(
            usage: QuotaPeriod(utilization: 100, resetDate: Date(timeIntervalSince1970: 4_102_444_800)),
            isUsingExtraUsage: true,
            isLoading: false,
            error: nil,
            statusMessage: nil,
            isStale: false,
            recoveryAction: .none,
            isEnabled: true
        )

        XCTAssertTrue(view.shouldShowExtraUsageIndicator)
    }

    func testExtraUsageIndicatorHidesWhenUsageIsStale() {
        let view = UsageBarView(
            usage: QuotaPeriod(utilization: 100, resetDate: Date(timeIntervalSince1970: 4_102_444_800)),
            isUsingExtraUsage: true,
            isLoading: false,
            error: nil,
            statusMessage: "Updating soon",
            isStale: true,
            recoveryAction: .none,
            isEnabled: true
        )

        XCTAssertFalse(view.shouldShowExtraUsageIndicator)
    }

    func testBarFillPercentageClampsAboveQuota() {
        let view = UsageBarView(
            usage: QuotaPeriod(utilization: 125, resetDate: Date(timeIntervalSince1970: 4_102_444_800)),
            isUsingExtraUsage: true,
            isLoading: false,
            error: nil,
            statusMessage: nil,
            isStale: false,
            recoveryAction: .none,
            isEnabled: true
        )

        XCTAssertEqual(view.barFillPercentage, 100)
    }

    func testResetLabelTextIncludesProviderPrefixWhenProvided() {
        let view = UsageBarView(
            usage: QuotaPeriod(utilization: 12, resetDate: Date(timeIntervalSince1970: 4_102_444_800)),
            isLoading: false,
            error: nil,
            statusMessage: nil,
            isStale: false,
            recoveryAction: .none,
            resetLabelPrefix: "Codex",
            isEnabled: true
        )

        XCTAssertEqual(view.resetLabelText(for: "4m"), "Codex resets in 4m")
    }

    func testResetLabelTextOmitsProviderPrefixByDefault() {
        let view = UsageBarView(
            usage: QuotaPeriod(utilization: 12, resetDate: Date(timeIntervalSince1970: 4_102_444_800)),
            isLoading: false,
            error: nil,
            statusMessage: nil,
            isStale: false,
            recoveryAction: .none,
            isEnabled: true
        )

        XCTAssertEqual(view.resetLabelText(for: "4m"), "Resets in 4m")
    }

    func testFastModeIndicatorShowsWithLiveUsage() {
        let view = UsageBarView(
            usage: QuotaPeriod(utilization: 0, resetDate: Date(timeIntervalSince1970: 4_102_444_800)),
            isFastMode: true,
            isLoading: false,
            error: nil,
            statusMessage: nil,
            isStale: false,
            recoveryAction: .none,
            isEnabled: true
        )

        XCTAssertTrue(view.shouldShowFastModeIndicator)
    }

    func testFastModeIndicatorHidesWhenUsageIsStale() {
        let view = UsageBarView(
            usage: QuotaPeriod(utilization: 0, resetDate: Date(timeIntervalSince1970: 4_102_444_800)),
            isFastMode: true,
            isLoading: false,
            error: nil,
            statusMessage: "Updating soon",
            isStale: true,
            recoveryAction: .none,
            isEnabled: true
        )

        XCTAssertFalse(view.shouldShowFastModeIndicator)
    }

    @MainActor
    func testAnEndedWindowSaysTheNextOneHasNotStarted() {
        func bar(_ usage: QuotaPeriod?, isStale: Bool = false) -> UsageBarView {
            UsageBarView(
                usage: usage, isLoading: false, error: nil, statusMessage: nil,
                isStale: isStale, recoveryAction: .none, logo: .claude)
        }
        let ended = QuotaPeriod(utilization: 0, resetDate: nil)
        XCTAssertTrue(bar(ended).showsWindowNotStarted)
        XCTAssertFalse(bar(ended, isStale: true).showsWindowNotStarted)
        XCTAssertFalse(bar(QuotaPeriod(utilization: 5, resetDate: Date().addingTimeInterval(3600))).showsWindowNotStarted)
        XCTAssertFalse(bar(nil).showsWindowNotStarted)
    }

    /// Four bars and three gaps in the panel's width, at both text sizes.
    func testAFullCrowdedBarFitsAQuarterOfTheRow() {
        let quota = QuotaPeriod(utilization: 100, resetDate: Date(timeIntervalSinceNow: 4 * 3_600 + 330))
        for scale in [1, 1.25] as [CGFloat] {
            let column = ((NotchConstants.expandedPanelContentWidth * scale) - 24 - 36) / 4
            let view = UsageBarView(
                usage: quota, isLoading: false, error: nil, statusMessage: nil, isStale: false,
                recoveryAction: .none, onOpenDetail: {}, logo: .codex, isCrowded: true
            )
            let width = NSHostingView(rootView: view.environment(\.panelScale, scale)).fittingSize.width
            XCTAssertGreaterThan(width, 0)
            XCTAssertLessThanOrEqual(width, column, "scale \(scale)")
        }
    }
}
