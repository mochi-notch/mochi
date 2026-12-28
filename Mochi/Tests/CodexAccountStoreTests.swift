import XCTest
@testable import Mochi

@MainActor
final class CodexAccountStoreTests: XCTestCase {
    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("CodexAccountStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: home)
    }

    @discardableResult
    private func signIn(_ folder: String, account: String) throws -> URL {
        let directory = home.appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(#"{"tokens":{"access_token":"token-\#(account)","account_id":"\#(account)"}}"#.utf8)
            .write(to: directory.appendingPathComponent("auth.json"))
        return directory
    }

    private func makeStore() -> CodexAccountStore {
        func signedOutService() -> CodexUsageService {
            CodexUsageService(dependencies: CodexUsageServiceDependencies(
                loadAuth: { .signedOut }, fetchAPIUsage: { _ in nil }, now: { Date() }
            ))
        }
        return CodexAccountStore(
            home: home,
            defaultHome: home.appendingPathComponent(".codex", isDirectory: true),
            defaultService: signedOutService(),
            makeService: { _ in signedOutService() }
        )
    }

    private func writeT3Settings(_ json: String) throws {
        let directory = home.appendingPathComponent(".t3/userdata", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: directory.appendingPathComponent("settings.json"))
    }

    func testFindsEachLoginOnceAndNamesItAsT3Does() throws {
        try signIn(".codex", account: "personal")
        try signIn(".codex_business", account: "business")
        try signIn(".codex-copy", account: "personal")
        try writeT3Settings(#"""
        {"providerInstances":{"codex_business":{"driver":"codex","displayName":"Codex Work Team",
        "config":{"homePath":"~/.codex","shadowHomePath":"~/.codex_business"}}}}
        """#)
        let store = makeStore()

        store.refreshAccounts()

        XCTAssertEqual(store.accounts.map(\.id), ["personal", "business"])
        XCTAssertEqual(store.accounts.map(\.name), ["Default", "Work Team"])
        XCTAssertEqual(store.accounts.map(\.isDefault), [true, false])
        XCTAssertNotEqual(store.accounts[0].color, store.accounts[1].color)
    }

    func testSessionHomePicksTheAccountAndBecomesTheFallback() throws {
        let personal = try signIn(".codex", account: "personal")
        let business = try signIn(".codex_business", account: "business")
        let store = makeStore()
        store.refreshAccounts()
        XCTAssertEqual(store.account(forSession: nil)?.id, "personal")

        store.noteSession(home: business.path)
        XCTAssertEqual(store.account(forSession: nil)?.name, "Business")

        let session = SessionData(sessionId: "s", provider: .codex, cwd: "/tmp")
        session.updateCodexAccount(home: personal.path)
        XCTAssertEqual(store.account(forSession: session)?.id, "personal")
    }

    func testAHomeFoundThroughASessionIsAdded() throws {
        try signIn(".codex", account: "personal")
        let store = makeStore()
        store.refreshAccounts()
        XCTAssertFalse(store.showsAccountNames)

        let elsewhere = try signIn("work-codex", account: "work")
        store.noteSession(home: elsewhere.path)

        XCTAssertEqual(store.accounts.map(\.id), ["personal", "work"])
        XCTAssertEqual(store.account(forSession: nil)?.id, "work")
    }

    func testCostStorePicksUpIndependentHomesAndCountsSharedFoldersOnce() async throws {
        let primary = try signIn(".codex", account: "personal")
        let shadow = try signIn(".codex_shadow", account: "shadow")
        let work = try signIn("work-codex", account: "work")
        let timestamp = ISO8601DateFormatter().string(from: Date())
        func writeLog(home: URL, folder: String, tokens: Int) throws -> URL {
            let directory = home.appendingPathComponent(folder, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let line = """
            {"type":"event_msg","timestamp":"\(timestamp)","payload":{"type":"token_count",
            "info":{"last_token_usage":{"input_tokens":\(tokens)}}}}
            """
            try Data((line.replacingOccurrences(of: "\n", with: "") + "\n").utf8)
                .write(to: directory.appendingPathComponent("rollout.jsonl"))
            return directory
        }
        let sessions = try writeLog(home: primary, folder: "sessions", tokens: 10)
        let archives = try writeLog(home: primary, folder: "archived_sessions", tokens: 5)
        for folder in [sessions, archives] {
            try FileManager.default.createSymbolicLink(at: shadow.appendingPathComponent(folder.lastPathComponent),
                                                       withDestinationURL: folder)
        }
        _ = try writeLog(home: work, folder: "sessions", tokens: 23)
        _ = try writeLog(home: work, folder: "archived_sessions", tokens: 44)

        let accounts = makeStore()
        accounts.refreshAccounts()
        let store = CostHistoryStore(provider: .codex,
                                     pricing: PricingCatalog(config: .codex, fallbackBundle: .main, fetchCatalog: { nil }),
                                     roots: { await CodexCostScanner.logRoots(homes: accounts.costLogHomes) },
                                     cacheURL: home.appendingPathComponent("codex-cost.json"))
        await store.refresh()
        XCTAssertEqual(store.report?.todayTokens, 15)

        accounts.noteSession(home: work.path)
        await store.refresh()
        XCTAssertEqual(store.report?.todayTokens, 82)
        await store.refresh()
        XCTAssertEqual(store.report?.todayTokens, 82)
    }

    func testT3InstancesResolveToTheirOwnHomes() throws {
        try signIn(".codex", account: "personal")
        let business = try signIn(".codex_business", account: "business")
        try writeT3Settings(#"""
        {"providerInstances":{"codex":{"driver":"codex"},"codex_business":{"driver":"codex",
        "displayName":"Codex Business","config":{"shadowHomePath":"~/.codex_business"}}}}
        """#)
        let store = makeStore()

        XCTAssertEqual(store.home(forT3Instance: "codex_business"), business.path)
        XCTAssertEqual(store.home(forT3Instance: "codex"), home.appendingPathComponent(".codex").path)
        XCTAssertNil(store.home(forT3Instance: "something-else"))
    }

    func testTheMainAccountIsNamedAfterItsPlan() {
        XCTAssertEqual(CodexAccountStore.planName("plus"), "Personal")
        XCTAssertEqual(CodexAccountStore.planName("team"), "Business")
        XCTAssertEqual(CodexAccountStore.planName(nil), "Default")
    }

    func testHomeAlwaysShowsTheAccountInUse() {
        struct Item: Identifiable { let id: String }
        let items = ["a", "b", "c"].map(Item.init)
        XCTAssertEqual(CodexAccountBars.visible(items, activeId: "c").map(\.id), ["a", "c"])
        XCTAssertEqual(CodexAccountBars.visible(items, activeId: "a").map(\.id), ["a", "b"])
    }
}
