import XCTest
@testable import Mochi

@MainActor
final class ExpandedPanelViewTests: XCTestCase {
    func testOnlyClaudesUsageBarFollowsTheUsageSwitch() {
        XCTAssertFalse(ExpandedPanelView.sharedUsageBarIsEnabled(provider: .claude, appUsageEnabled: false))
        XCTAssertTrue(ExpandedPanelView.sharedUsageBarIsEnabled(provider: .claude, appUsageEnabled: true))
        XCTAssertTrue(ExpandedPanelView.sharedUsageBarIsEnabled(provider: .codex, appUsageEnabled: false))
    }

    func testEffectivePeriodFallsBackToSessionWhenWeeklyQuotaMissing() {
        let session = QuotaPeriod(utilization: 10, resetDate: Date(timeIntervalSince1970: 1_000))

        XCTAssertEqual(
            ExpandedPanelView.effectiveMainUsagePeriod(for: .weekly, sessionUsage: session, weeklyUsage: nil),
            .session
        )
    }

    func testEffectivePeriodFallsBackToWeeklyWhenSessionQuotaMissing() {
        let weekly = QuotaPeriod(utilization: 20, resetDate: Date(timeIntervalSince1970: 2_000))

        XCTAssertEqual(
            ExpandedPanelView.effectiveMainUsagePeriod(for: .session, sessionUsage: nil, weeklyUsage: weekly),
            .weekly
        )
    }

    func testEffectivePeriodKeepsWeeklyWhenWeeklyQuotaPresent() {
        let session = QuotaPeriod(utilization: 10, resetDate: Date(timeIntervalSince1970: 1_000))
        let weekly = QuotaPeriod(utilization: 20, resetDate: Date(timeIntervalSince1970: 2_000))

        XCTAssertEqual(
            ExpandedPanelView.effectiveMainUsagePeriod(for: .weekly, sessionUsage: session, weeklyUsage: weekly),
            .weekly
        )
    }

    func testEffectivePeriodKeepsSelectionWhenNoQuotaAvailable() {
        XCTAssertEqual(
            ExpandedPanelView.effectiveMainUsagePeriod(for: .weekly, sessionUsage: nil, weeklyUsage: nil),
            .weekly
        )
        XCTAssertEqual(
            ExpandedPanelView.effectiveMainUsagePeriod(for: .session, sessionUsage: nil, weeklyUsage: nil),
            .session
        )
    }

    func testMainUsageBarPeriodDecodingFallsBackToSession() {
        XCTAssertEqual(AppSettings.mainUsageBarPeriod(fromRaw: nil), .session)
        XCTAssertEqual(AppSettings.mainUsageBarPeriod(fromRaw: "garbage"), .session)
        XCTAssertEqual(AppSettings.mainUsageBarPeriod(fromRaw: "weekly"), .weekly)
        XCTAssertEqual(AppSettings.mainUsageBarPeriod(fromRaw: "session"), .session)
    }

    func testMainUsageIsStaleUsesHeldOverStateOnlyForWeeklyPeriod() {
        XCTAssertFalse(ExpandedPanelView.mainUsageIsStale(for: .session, isUsageStale: false, isWeeklyUsageHeldOver: true))
        XCTAssertTrue(ExpandedPanelView.mainUsageIsStale(for: .weekly, isUsageStale: false, isWeeklyUsageHeldOver: true))
        XCTAssertTrue(ExpandedPanelView.mainUsageIsStale(for: .session, isUsageStale: true, isWeeklyUsageHeldOver: true))
        XCTAssertFalse(ExpandedPanelView.mainUsageIsStale(for: .weekly, isUsageStale: false, isWeeklyUsageHeldOver: false))
    }

    func testExtraUsageIndicatorOnlyAppliesToTheSessionPeriod() {
        XCTAssertTrue(ExpandedPanelView.mainUsageIsUsingExtraUsage(for: .session, isUsingExtraUsage: true))
        XCTAssertFalse(ExpandedPanelView.mainUsageIsUsingExtraUsage(for: .weekly, isUsingExtraUsage: true))
        XCTAssertFalse(ExpandedPanelView.mainUsageIsUsingExtraUsage(for: .session, isUsingExtraUsage: false))
        XCTAssertFalse(ExpandedPanelView.mainUsageIsUsingExtraUsage(for: .weekly, isUsingExtraUsage: false))
    }

    func testCodexQuestionPromptShowsDirectReplyHint() {
        let claude = SessionData(sessionId: "claude-question-session", provider: .claude, cwd: "/tmp/project")
        let codex = SessionData(sessionId: "codex-question-session", provider: .codex, cwd: "/tmp/project")

        XCTAssertNil(ExpandedPanelView.questionResponseHint(for: claude))
        XCTAssertEqual(
            ExpandedPanelView.questionResponseHint(for: codex),
            "Reply directly in the Codex app or CLI"
        )
    }

    func testMixedProviderSessionsUseSelectedProviderResetLabelPrefix() {
        let claudeSession = SessionData(sessionId: "claude-session", provider: .claude, cwd: "/tmp/project")
        let codexSession = SessionData(sessionId: "codex-session", provider: .codex, cwd: "/tmp/project")
        let codex = makeUsageState(provider: .codex, usage: 11)

        XCTAssertEqual(
            ExpandedPanelView.sharedUsageResetLabelPrefix(
                state: codex,
                activeSessions: [codexSession, claudeSession],
                requestedPeriod: .session
            ),
            "Codex"
        )
    }

    func testSingleProviderSessionsDoNotUseResetLabelPrefix() {
        let codexSession = SessionData(sessionId: "codex-session", provider: .codex, cwd: "/tmp/project")
        let codex = makeUsageState(provider: .codex, usage: 11)

        XCTAssertNil(
            ExpandedPanelView.sharedUsageResetLabelPrefix(
                state: codex,
                activeSessions: [codexSession],
                requestedPeriod: .session
            )
        )
    }

    func testWeeklyStateAddsPrefixEvenForSingleProviderSessions() {
        let codexSession = SessionData(sessionId: "codex-session", provider: .codex, cwd: "/tmp/project")
        let codex = makeUsageState(provider: .codex, usage: 11, period: .weekly)

        XCTAssertEqual(
            ExpandedPanelView.sharedUsageResetLabelPrefix(
                state: codex,
                activeSessions: [codexSession],
                requestedPeriod: .weekly
            ),
            "Weekly"
        )
    }

    func testWeeklyStateCombinesWithProviderPrefixForMixedSessions() {
        let claudeSession = SessionData(sessionId: "claude-session", provider: .claude, cwd: "/tmp/project")
        let codexSession = SessionData(sessionId: "codex-session", provider: .codex, cwd: "/tmp/project")
        let codex = makeUsageState(provider: .codex, usage: 11, period: .weekly)

        XCTAssertEqual(
            ExpandedPanelView.sharedUsageResetLabelPrefix(
                state: codex,
                activeSessions: [codexSession, claudeSession],
                requestedPeriod: .weekly
            ),
            "Codex weekly"
        )
    }

    func testWeeklySelectionFallingBackToSessionLabelsThePeriod() {
        let codexSession = SessionData(sessionId: "codex-session", provider: .codex, cwd: "/tmp/project")
        let codex = makeUsageState(provider: .codex, usage: 11, period: .session)

        XCTAssertEqual(
            ExpandedPanelView.sharedUsageResetLabelPrefix(
                state: codex,
                activeSessions: [codexSession],
                requestedPeriod: .weekly
            ),
            "Session"
        )
    }

    func testSessionSelectionFallingBackToWeeklyStillLabelsWeekly() {
        let codexSession = SessionData(sessionId: "codex-session", provider: .codex, cwd: "/tmp/project")
        let codex = makeUsageState(provider: .codex, usage: 11, period: .weekly)

        XCTAssertEqual(
            ExpandedPanelView.sharedUsageResetLabelPrefix(
                state: codex,
                activeSessions: [codexSession],
                requestedPeriod: .session
            ),
            "Weekly"
        )
    }

    func testMainUsageSelectsSessionQuotaForSessionPeriod() {
        let session = QuotaPeriod(utilization: 10, resetDate: Date(timeIntervalSince1970: 1_000))
        let weekly = QuotaPeriod(utilization: 20, resetDate: Date(timeIntervalSince1970: 2_000))

        let usage = ExpandedPanelView.mainUsage(for: .session, sessionUsage: session, weeklyUsage: weekly)

        XCTAssertEqual(usage?.usagePercentage, 10)
    }

    func testMainUsageSelectsWeeklyQuotaForWeeklyPeriod() {
        let session = QuotaPeriod(utilization: 10, resetDate: Date(timeIntervalSince1970: 1_000))
        let weekly = QuotaPeriod(utilization: 20, resetDate: Date(timeIntervalSince1970: 2_000))

        let usage = ExpandedPanelView.mainUsage(for: .weekly, sessionUsage: session, weeklyUsage: weekly)

        XCTAssertEqual(usage?.usagePercentage, 20)
    }

    func testMainUsageReturnsNilWhenSelectedPeriodHasNoData() {
        let weekly = QuotaPeriod(utilization: 20, resetDate: Date(timeIntervalSince1970: 2_000))

        XCTAssertNil(ExpandedPanelView.mainUsage(for: .session, sessionUsage: nil, weeklyUsage: weekly))
        XCTAssertNil(ExpandedPanelView.mainUsage(for: .weekly, sessionUsage: weekly, weeklyUsage: nil))
    }

    func testUsageDetailOpensOnContextSessionProviderRegardlessOfLastUsed() {
        let codexSession = SessionData(sessionId: "codex-session", provider: .codex, cwd: "/tmp/project")

        let tab = ExpandedPanelView.usageDetailDefaultTab(
            requestedTab: nil,
            contextSession: codexSession,
            lastUsedProvider: .claude
        )

        XCTAssertEqual(tab, .provider(.codex))
    }

    func testUsageDetailOpensOnRequestedTabOverContextSession() {
        let codexSession = SessionData(sessionId: "codex-session", provider: .codex, cwd: "/tmp/project")

        let tab = ExpandedPanelView.usageDetailDefaultTab(
            requestedTab: .pool(driver: "cursor"),
            contextSession: codexSession,
            lastUsedProvider: .codex
        )

        XCTAssertEqual(tab, .pool(driver: "cursor"))
    }

    func testUsageDetailOpensOnT3LimitsForASessionOnlyT3Knows() {
        let grokSession = SessionData(sessionId: "grok-session", provider: .grok, cwd: "/tmp/project")
        func tab(lastUsed: AgentProvider, hasPool: Bool) -> UsageDetailView.UsageTab {
            ExpandedPanelView.usageDetailDefaultTab(
                requestedTab: nil, contextSession: grokSession, lastUsedProvider: lastUsed, hasPool: { _ in hasPool })
        }

        XCTAssertEqual(tab(lastUsed: .codex, hasPool: true), .pool(driver: "cursor"))
        XCTAssertEqual(tab(lastUsed: .codex, hasPool: false), .provider(.codex))
        XCTAssertEqual(tab(lastUsed: .grok, hasPool: false), .provider(.claude))
    }

    func testUsageDetailOpensOnLastUsedProviderWhenIdle() {
        let tab = ExpandedPanelView.usageDetailDefaultTab(
            requestedTab: nil,
            contextSession: nil,
            lastUsedProvider: .codex
        )

        XCTAssertEqual(tab, .provider(.codex))
    }


    private func makeUsageState(
        provider: AgentProvider,
        usage: Double?,
        isLoading: Bool = false,
        error: String? = nil,
        statusMessage: String? = nil,
        recoveryAction: ClaudeUsageRecoveryAction = .none,
        period: MainUsageBarPeriod = .session
    ) -> SharedUsageBarState {
        SharedUsageBarState(
            provider: provider,
            usage: usage.map { QuotaPeriod(utilization: $0, resetDate: Date(timeIntervalSince1970: 1_000)) },
            isUsingExtraUsage: false,
            isLoading: isLoading,
            error: error,
            statusMessage: statusMessage,
            isStale: false,
            recoveryAction: recoveryAction,
            period: period
        )
    }

    func testClaudeFastModeReflectsAnyActiveClaudeSessionInFastMode() {
        let standard = SessionData(sessionId: "claude-standard", provider: .claude, cwd: "/tmp/project")
        let fast = SessionData(sessionId: "claude-fast", provider: .claude, cwd: "/tmp/project")
        fast.updateFastMode(true)

        XCTAssertFalse(ExpandedPanelView.claudeIsFastMode(activeSessions: [standard]))
        XCTAssertTrue(ExpandedPanelView.claudeIsFastMode(activeSessions: [standard, fast]))
    }
}
