import Foundation
import XCTest
@testable import Mochi

@MainActor
final class ClaudeUsageServicesTests: XCTestCase {
    private static let workAccount = ClaudeUsageAccount(
        credentialsService: "Claude Code-credentials-18cc900a",
        storageSuffix: "18cc900a"
    )
    private static let personalAccount = ClaudeUsageAccount(
        credentialsService: "Claude Code-credentials-b1b2c3d4",
        storageSuffix: "b1b2c3d4"
    )

    private var defaultService: ClaudeUsageService!
    private var createdAccounts: [ClaudeUsageAccount] = []
    private var credentialReads: [ClaudeUsageAccount] = []
    private var defaultCredentialReads = 0

    private func makeRegistry(
        isUsageEnabled: Bool = false,
        wakeCenter: NotificationCenter = NotificationCenter()
    ) -> ClaudeUsageServices {
        defaultService = ClaudeUsageService(dependencies: Self.inertDependencies { [unowned self] in
            defaultCredentialReads += 1
        })
        return ClaudeUsageServices(
            defaultService: defaultService,
            isUsageEnabled: { isUsageEnabled },
            makeService: { [unowned self] account in
                createdAccounts.append(account)
                return ClaudeUsageService(dependencies: Self.inertDependencies { [unowned self] in credentialReads.append(account) })
            },
            notificationCenter: wakeCenter
        )
    }

    /// Lets the polling tasks the registry started read credentials.
    private func settle() async {
        for _ in 0..<Self.settleYields { await Task.yield() }
    }

    private static let settleYields = 20

    private static func inertDependencies(onCredentialRead: @escaping () -> Void = {}) -> ClaudeUsageServiceDependencies {
        ClaudeUsageServiceDependencies(
            fetchUsage: { _ in throw URLError(.notConnectedToInternet) },
            getOAuthTokenFromEnvironment: { nil },
            getCachedOAuthToken: { nil },
            getOAuthCredentials: { _ in onCredentialRead(); return nil },
            cacheOAuthToken: { _ in },
            refreshAccessTokenSilently: { nil },
            clearCachedOAuthToken: {},
            loadRecoverySnapshot: { nil },
            saveRecoverySnapshot: { _ in },
            clearRecoverySnapshot: {},
            resolveUserAgent: { nil },
            pollJitter: { 0 },
            now: { Date() },
            schedulePoll: { _, _ in InertPollTimer() },
            isUsageEnabled: { false },
            setUsageEnabled: { _ in },
            loadExtraUsageObservation: { nil },
            saveExtraUsageObservation: { _ in },
            isIdleForBackgroundWork: { false }
        )
    }

    func testTheDefaultAccountIsReadAlone() {
        let registry = makeRegistry()

        registry.sync(with: [Self.workAccount, .default, Self.personalAccount])

        XCTAssertTrue(registry.current === defaultService)
        XCTAssertEqual(createdAccounts, [])
    }

    func testTheFirstAccountStandsInWhenTheDefaultDoesNotRunMochi() {
        let registry = makeRegistry()

        registry.sync(with: [Self.workAccount, Self.personalAccount])
        let standIn = registry.current
        registry.sync(with: [Self.workAccount, Self.personalAccount])

        XCTAssertFalse(standIn === defaultService)
        XCTAssertTrue(registry.current === standIn, "syncing the same accounts again keeps the service")
        XCTAssertEqual(createdAccounts, [Self.workAccount])
    }

    func testTheDefaultTakesOverAgain() {
        let registry = makeRegistry()
        registry.sync(with: [Self.workAccount])

        registry.sync(with: [.default, Self.workAccount])
        XCTAssertTrue(registry.current === defaultService)

        registry.sync(with: [Self.workAccount])
        registry.sync(with: [])
        XCTAssertTrue(registry.current === defaultService)
    }

    func testTheStandInIsPolledOnlyWhileUsageIsOn() async {
        let off = makeRegistry(isUsageEnabled: false)
        off.sync(with: [Self.workAccount])
        await settle()
        XCTAssertEqual(credentialReads, [])

        let on = makeRegistry(isUsageEnabled: true)
        on.sync(with: [Self.workAccount])
        await settle()
        XCTAssertEqual(credentialReads, [Self.workAccount])
    }

    func testConnectingReadsTheStandInsLoginAgain() async {
        let registry = makeRegistry()
        registry.sync(with: [Self.workAccount])

        registry.connectAndStartPolling()
        await settle()

        XCTAssertEqual(Set(credentialReads), [Self.workAccount])
    }

    func testUsageIsConnectedWhenEitherServiceIs() {
        let registry = makeRegistry()
        registry.sync(with: [Self.workAccount])
        XCTAssertFalse(registry.isAnyAccountConnected)

        registry.current.isConnected = true
        XCTAssertTrue(registry.isAnyAccountConnected)

        registry.current.isConnected = false
        defaultService.isConnected = true
        XCTAssertTrue(registry.isAnyAccountConnected)
    }

    func testWakeRetriesHaltedAccounts() async {
        // With no login to read, both services halt waiting to reconnect.
        let wakeCenter = NotificationCenter()
        let registry = makeRegistry(isUsageEnabled: true, wakeCenter: wakeCenter)
        registry.sync(with: [Self.workAccount])
        defaultService.startPolling()
        await settle()
        XCTAssertFalse(defaultService.isConnected)
        credentialReads.removeAll()
        defaultCredentialReads = 0

        wakeCenter.post(name: .mochiDidWake, object: nil)
        await settle()

        XCTAssertEqual(defaultCredentialReads, 1)
        XCTAssertEqual(credentialReads, [Self.workAccount])
    }

    func testWakeSkipsTheStandInWhileUsageIsOff() async {
        let wakeCenter = NotificationCenter()
        let registry = makeRegistry(isUsageEnabled: false, wakeCenter: wakeCenter)
        registry.sync(with: [Self.workAccount])

        wakeCenter.post(name: .mochiDidWake, object: nil)
        await settle()

        XCTAssertEqual(credentialReads, [])
    }
}

private struct InertPollTimer: UsagePollTimer {
    func invalidate() {}
}
