import CryptoKit
import XCTest
@testable import Mochi

@MainActor
final class T3RemoteTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        SessionStore.shared.setClaudeAccountObserverForTesting { _, _ in }
        SessionStore.shared.setLastUsedProviderRecorderForTesting { _ in }
    }

    override func tearDown() async throws {
        Array(SessionStore.shared.sessions.keys).forEach { SessionStore.shared.dismissSession($0) }
        SessionStore.shared.resetTestingHooks()
        try await super.tearDown()
    }

    // MARK: Pairing links

    func testPairingLinksGiveAddressAndCode() throws {
        let link = try XCTUnwrap(T3PairingLink(" http://127.0.0.1:3773/pair#token=ABC123 \n"))
        XCTAssertEqual(link.address?.absoluteString, "http://127.0.0.1:3773")
        XCTAssertEqual(link.code, "ABC123")
        XCTAssertNil(T3PairingLink("ABC123")?.address)
        XCTAssertEqual(T3PairingLink("ABC123")?.code, "ABC123")
        for invalid in ["", "two words", "https://host/pair", "ftp://host/pair#token=A", "file:///pair#token=A"] {
            XCTAssertNil(T3PairingLink(invalid), invalid)
        }
    }

    // MARK: Requests

    func testPairingAsksOnlyToReadAndProvesItsKey() async throws {
        let server = FakeServer()
        let paired = try await server.client.pair(address: Self.address, code: "CODE")

        XCTAssertEqual(paired.id, "env-1")
        XCTAssertEqual(paired.name, "Unicorn")
        let request = try XCTUnwrap(server.requests.last)
        let body = String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self)
        XCTAssertTrue(body.contains("scope=orchestration%3Aread&"))
        XCTAssertTrue(body.contains("subject_token=CODE&"))
        try assertProof(of: request, isSignedBy: paired.key, method: "POST", url: "http://127.0.0.1:3773/oauth/token", token: nil)
    }

    func testThreadsAreReadWithAProofForTheToken() async throws {
        let server = FakeServer()
        let paired = try await server.client.pair(address: Self.address, code: "CODE")
        _ = try await server.client.threads(on: paired)

        let request = try XCTUnwrap(server.requests.last)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-t3-orchestration-protocol"), "2")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "DPoP token-1")
        try assertProof(
            of: request, isSignedBy: paired.key, method: "GET",
            url: "http://127.0.0.1:3773/api/orchestration/shell", token: "token-1"
        )
    }

    // MARK: Threads

    func testOneUnreadableThreadDoesNotHideTheOthers() async throws {
        let server = FakeServer()
        server.threads = [["id": "broken"], Self.thread("chat")]
        let paired = try await server.client.pair(address: Self.address, code: "CODE")
        let list = try await server.client.threads(on: paired)
        XCTAssertEqual(list.threads.map(\.id), ["chat"])
        XCTAssertEqual(list.unreadableIDs, ["broken"])
        XCTAssertFalse(list.hasUnknownThreads)
    }

    func testAThreadThatBecomesUnreadableStaysUntilTheServerDropsIt() async throws {
        let server = FakeServer()
        server.threads = [Self.thread("chat"), Self.thread("other")]
        let clock = Clock()
        let remote = makeStore(server, now: { clock.now })
        try await remote.connect(linkText: "CODE", addressText: "http://127.0.0.1:3773")
        defer { remote.stop() }
        _ = await remote.refresh("env-1")
        let key = ProviderSessionKey(provider: .claude, rawSessionId: "t3:remote:env-1:chat")
        let chat = try XCTUnwrap(SessionStore.shared.session(for: key))

        server.threads = [["id": "chat", "title": 5], Self.thread("other")]
        for _ in 0..<2 {
            clock.now += T3RemoteStore.outageGrace
            _ = await remote.refresh("env-1")
            XCTAssertTrue(SessionStore.shared.session(for: key) === chat)
            XCTAssertTrue(chat.isProcessing)
        }

        server.threads = [Self.thread("other")]
        _ = await remote.refresh("env-1")
        XCTAssertNil(SessionStore.shared.session(for: key))
        XCTAssertEqual(SessionStore.shared.sessions.count, 1)
    }

    func testAnUnreadableThreadWithoutAnIDKeepsMissingOnesForAShortWhile() async throws {
        let server = FakeServer()
        server.threads = [Self.thread("chat")]
        let clock = Clock()
        let remote = makeStore(server, now: { clock.now })
        try await remote.connect(linkText: "CODE", addressText: "http://127.0.0.1:3773")
        defer { remote.stop() }
        _ = await remote.refresh("env-1")

        server.threads = [["title": "no ID"]]
        clock.now += T3RemoteStore.outageGrace / 2
        _ = await remote.refresh("env-1")
        XCTAssertEqual(SessionStore.shared.sessions.count, 1)
        clock.now += T3RemoteStore.outageGrace / 2
        _ = await remote.refresh("env-1")
        XCTAssertTrue(SessionStore.shared.sessions.isEmpty)
    }

    func testOnlyChatsAndWorkingSubagentsAreShown() throws {
        func isShown(_ changes: [String: Any]) throws -> Bool { try Self.decode(Self.thread("t", changes)).isShown }
        let subagent: [String: Any] = ["lineage": Self.lineage(parent: "chat", relationship: "subagent")]
        XCTAssertTrue(try isShown([:]))
        XCTAssertTrue(try isShown(["status": "completed"]))
        XCTAssertTrue(try isShown(subagent))
        XCTAssertTrue(try isShown(subagent.merging(["status": "pending"]) { $1 }))
        XCTAssertFalse(try isShown(subagent.merging(["status": "completed"]) { $1 }))
        XCTAssertFalse(try isShown(["settledOverride": "settled", "status": "completed"]))
        XCTAssertFalse(try isShown(["archivedAt": "2026-12-25T04:00:00.000Z"]))
        XCTAssertFalse(try isShown(["lineage": ["parentThreadId": "chat", "sideChat": true]]))
    }

    func testCustomInstancesAreRecognizedByNameOrModel() throws {
        func provider(_ instance: String, _ model: String) throws -> AgentProvider? {
            try Self.decode(Self.thread("t", ["providerInstanceId": instance, "modelSelection": ["model": model]])).provider
        }
        XCTAssertEqual(try provider("claudeAgent", "claude-opus-5-6"), .claude)
        XCTAssertEqual(try provider("codex_business", "gpt-6.3-astra"), .codex)
        XCTAssertEqual(try provider("antigravity", "gemini-helium"), .gemini)
        XCTAssertEqual(try provider("work", "gpt-6.3-astra"), .codex)
        XCTAssertEqual(try provider("opencode", "kimi-k3"), .t3(driver: "opencode"))
        XCTAssertNil(try provider("work", "kimi-k3"))
    }

    func testGrokBuildStaysItselfWhateverModelItRuns() throws {
        for (instance, model) in [("cursor", "claude-opus-5-6"), ("cursor_work", "gpt-6.3-astra"), ("grok", "grok-5")] {
            let thread = try Self.decode(
                Self.thread("t", ["providerInstanceId": instance, "modelSelection": ["model": model]])
            )
            XCTAssertEqual(thread.snapshot()?.provider, .grok, instance)
        }
    }

    // MARK: Sessions

    func testRemoteChatsShowTheirServerAndSubagentsAndLeaveWhenDone() async throws {
        let server = FakeServer()
        server.threads = [
            Self.thread("chat", ["title": "Power and electronics", "status": "waiting"]),
            Self.thread("sub", ["lineage": Self.lineage(parent: "chat", relationship: "subagent"), "providerInstanceId": "codex"]),
            Self.thread("nested", ["lineage": Self.lineage(parent: "sub", relationship: "subagent"), "providerInstanceId": "codex"]),
        ]
        let remote = makeStore(server)
        try await remote.connect(linkText: "http://127.0.0.1:3773/pair#token=CODE", addressText: "")
        defer { remote.stop() }
        _ = await remote.refresh("env-1")

        let store = SessionStore.shared
        let chat = try XCTUnwrap(store.session(for: ProviderSessionKey(provider: .claude, rawSessionId: "t3:remote:env-1:chat")))
        XCTAssertEqual(remote.statuses["env-1"], .connected)
        XCTAssertEqual(chat.remote?.serverName, "Unicorn")
        XCTAssertEqual(store.displayTitle(for: chat), "Power and electronics")
        XCTAssertTrue(chat.isProcessing)
        XCTAssertEqual(store.subagentCount(for: chat), 2)
        XCTAssertEqual(store.listedSessions.map(\.id), [chat.id])
        XCTAssertEqual(store.islandSessions.count, 3)

        server.threads = [Self.thread("chat", ["title": "Power and electronics", "status": "completed"])]
        _ = await remote.refresh("env-1")
        XCTAssertEqual(store.sessions.count, 1)
        XCTAssertFalse(chat.isProcessing)

        remote.remove("env-1")
        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertNil(server.saved)
    }

    func testAShortOutageKeepsSessionsAndRevokedAccessRemovesThem() async throws {
        let server = FakeServer()
        server.threads = [Self.thread("chat")]
        let clock = Clock()
        let remote = makeStore(server, now: { clock.now })
        try await remote.connect(linkText: "CODE", addressText: "http://127.0.0.1:3773")
        defer { remote.stop() }
        _ = await remote.refresh("env-1")

        server.status = 503
        _ = await remote.refresh("env-1")
        XCTAssertEqual(remote.statuses["env-1"], .unreachable)
        XCTAssertEqual(SessionStore.shared.sessions.count, 1)

        clock.now += T3RemoteStore.outageGrace
        _ = await remote.refresh("env-1")
        XCTAssertTrue(SessionStore.shared.sessions.isEmpty)

        server.status = 200
        _ = await remote.refresh("env-1")
        XCTAssertEqual(SessionStore.shared.sessions.count, 1)

        server.status = 401
        let next = await remote.refresh("env-1")
        XCTAssertNil(next)
        XCTAssertEqual(remote.statuses["env-1"], .needsPairing)
        XCTAssertTrue(SessionStore.shared.sessions.isEmpty)
    }

    func testAccessIsRenewedBeforeItRunsOut() async throws {
        let server = FakeServer()
        let clock = Clock()
        let remote = makeStore(server, now: { clock.now })
        try await remote.connect(linkText: "CODE", addressText: "http://127.0.0.1:3773")
        defer { remote.stop() }
        let key = try XCTUnwrap(remote.servers.first?.key)

        _ = await remote.refresh("env-1")
        XCTAssertEqual(remote.servers.first?.accessToken, "token-1")

        clock.now += 55 * 60
        _ = await remote.refresh("env-1")
        XCTAssertEqual(remote.servers.first?.accessToken, "token-2")
        XCTAssertEqual(remote.servers.first?.key, key)
        XCTAssertTrue(server.saved?.contains("token-2") == true)
    }

    func testARefusedReadRenewsAccessBeforeGivingUp() async throws {
        let server = FakeServer()
        server.threads = [Self.thread("chat")]
        let remote = makeStore(server)
        try await remote.connect(linkText: "CODE", addressText: "http://127.0.0.1:3773")

        server.refusedReads = 1
        _ = await remote.refresh("env-1")
        XCTAssertEqual(remote.statuses["env-1"], .connected)
        XCTAssertEqual(remote.servers.first?.accessToken, "token-2")

        server.refusedReads = 2
        _ = await remote.refresh("env-1")
        XCTAssertEqual(remote.statuses["env-1"], .needsPairing)
    }

    func testConnectingKeepsServersThatCouldNotBeReadAtLaunch() async throws {
        let server = FakeServer()
        var other = try await server.client.pair(address: Self.address, code: "CODE")
        other = T3RemoteServer(id: "env-2", name: other.name, address: other.address, accessToken: "saved",
                               expiresAt: other.expiresAt, key: other.key)
        let entry = String(decoding: try JSONEncoder().encode(other), as: UTF8.self)
        let saved = "[{\"id\":\"from another version\"},\(entry)]"

        // Reading without asking looks the same as having no servers.
        let remote = makeStore(server, load: { $0 ? saved : nil })
        remote.start()
        XCTAssertTrue(remote.servers.isEmpty)
        try await remote.connect(linkText: "CODE", addressText: "http://127.0.0.1:3773")
        XCTAssertEqual(remote.servers.map(\.id), ["env-2", "env-1"])
        XCTAssertTrue(try XCTUnwrap(server.saved).contains("env-2"))
    }

    func testNothingIsPairedOrSavedWhileSavedServersCannotBeRead() async throws {
        let server = FakeServer()
        let remote = makeStore(server, load: { _ in throw URLError(.unknown) })
        remote.start()
        do {
            try await remote.connect(linkText: "CODE", addressText: "http://127.0.0.1:3773")
            XCTFail("Connected without the saved servers")
        } catch {
            XCTAssertEqual(error as? T3RemoteError, .savedServersUnreadable)
        }
        XCTAssertNil(server.saved)
        XCTAssertTrue(server.requests.isEmpty, "the link is still unused")
    }

    func testASubagentKeepsItsChatWhenTheOneBetweenFinishes() async throws {
        let server = FakeServer()
        server.threads = [
            Self.thread("chat"),
            Self.thread("nested", ["lineage": [
                "parentThreadId": "finished", "relationshipToParent": "subagent", "rootThreadId": "chat",
            ]]),
        ]
        let remote = makeStore(server)
        try await remote.connect(linkText: "CODE", addressText: "http://127.0.0.1:3773")
        _ = await remote.refresh("env-1")
        XCTAssertEqual(SessionStore.shared.listedSessions.map(\.rawSessionId), ["t3:remote:env-1:chat"])
    }

    func testRemoteSessionsDoNotRenumberLocalOnes() {
        let store = SessionStore.shared
        func start(_ id: String, cwd: String) -> SessionData {
            store.process(HookEvent(
                rawSessionId: id, transcriptPath: nil, cwd: cwd, event: .userPromptSubmitted, status: "processing"
            ))
        }
        _ = start("t3:remote:env-1:chat", cwd: "mochi")
        let local = start("local", cwd: "/Users/test/mochi")
        XCTAssertEqual(store.displaySessionNumber(for: local), 1)
    }

    func testSubagentsDoNotTakeChatsPlacesOnTheIsland() {
        let chats = (0..<7).map { SessionData(sessionId: "chat-\($0)", cwd: "/tmp") }
        let subagents = (0..<20).map { index in
            let session = SessionData(sessionId: "sub-\(index)", cwd: "/tmp")
            session.updateTask(.working)
            session.updateProcessingState(isProcessing: true)
            session.updateLineage(isSubagent: true, parentKey: nil)
            return session
        }
        let island = SessionStore.islandSessions(from: subagents + chats)
        XCTAssertEqual(island.filter { !$0.isSubagent }.count, 7)
        XCTAssertEqual(island.filter(\.isSubagent).count, SessionStore.islandSubagentLimit)
    }

    // MARK: Helpers

    private static let address = URL(string: "http://127.0.0.1:3773")!

    private final class Clock {
        var now = Date()
        // Avoid Swift's main-actor deinit back-deploy crash on macOS 15.
        nonisolated deinit {}
    }

    /// Tests call `refresh` themselves.
    private func makeStore(
        _ server: FakeServer,
        load: @escaping @Sendable (Bool) throws -> String? = { _ in nil },
        now: @escaping @MainActor () -> Date = Date.init
    ) -> T3RemoteStore {
        T3RemoteStore(
            client: server.client,
            loadServers: load,
            saveServers: { server.saved = $0; return true },
            readLinkedEnvironments: { [] },
            now: now,
            pollsAutomatically: false
        )
    }

    private nonisolated static func lineage(parent: String, relationship: String) -> [String: Any] {
        ["parentThreadId": parent, "relationshipToParent": relationship, "rootThreadId": parent]
    }

    private nonisolated static func thread(_ id: String, _ changes: [String: Any] = [:]) -> [String: Any] {
        let stamp = Date().ISO8601Format(.iso8601.year().month().day().time(includingFractionalSeconds: true))
        return [
            "id": id, "title": id, "providerInstanceId": "claudeAgent", "status": "running",
            "lineage": ["parentThreadId": NSNull(), "relationshipToParent": NSNull(), "rootThreadId": id],
            "latestRunId": "run-\(id)", "latestRunStartedAt": stamp, "updatedAt": stamp,
        ].merging(changes) { $1 }
    }

    private static func decode(_ thread: [String: Any]) throws -> T3RemoteThread {
        try JSONDecoder().decode(T3RemoteThread.self, from: JSONSerialization.data(withJSONObject: thread))
    }

    private func assertProof(
        of request: URLRequest, isSignedBy key: Data, method: String, url: String, token: String?
    ) throws {
        let parts = try XCTUnwrap(request.value(forHTTPHeaderField: "DPoP")).split(separator: ".").map(String.init)
        XCTAssertEqual(parts.count, 3)
        let signature = try P256.Signing.ECDSASignature(rawRepresentation: Self.data(parts[2]))
        let publicKey = try P256.Signing.PrivateKey(rawRepresentation: key).publicKey
        XCTAssertTrue(publicKey.isValidSignature(signature, for: Data("\(parts[0]).\(parts[1])".utf8)))
        let claims = try XCTUnwrap(JSONSerialization.jsonObject(with: Self.data(parts[1])) as? [String: Any])
        XCTAssertEqual(claims["htm"] as? String, method)
        XCTAssertEqual(claims["htu"] as? String, url)
        XCTAssertEqual(
            (claims["ath"] as? String).map(Self.data),
            token.map { Data(SHA256.hash(data: Data($0.utf8))) }
        )
    }

    private static func data(_ base64URL: String) -> Data {
        let base64 = base64URL.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return Data(base64Encoded: base64.padding(toLength: (base64.count + 3) / 4 * 4, withPad: "=", startingAt: 0)) ?? Data()
    }

    private nonisolated final class FakeServer: @unchecked Sendable {
        var threads: [[String: Any]] = []
        /// Answers for thread reads only, before `status` is considered.
        var refusedReads = 0
        var status = 200
        var requests: [URLRequest] = []
        var saved: String?
        private var tokens = 0

        var client: T3RemoteClient {
            T3RemoteClient { [self] request in
                requests.append(request)
                let body: [String: Any]
                switch request.url!.path {
                case "/.well-known/t3/environment":
                    body = ["environmentId": "env-1", "label": "Unicorn"]
                case "/oauth/token":
                    tokens += 1
                    body = ["access_token": "token-\(tokens)", "expires_in": 60 * 60]
                default:
                    body = ["threads": threads]
                }
                var status = status
                if request.httpMethod == "GET", request.url!.path.hasSuffix("/shell"), refusedReads > 0 {
                    refusedReads -= 1
                    status = 401
                }
                let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
                return (try JSONSerialization.data(withJSONObject: body), response)
            }
        }
    }
}
