import XCTest
@testable import Mochi

@MainActor
final class ApprovalCardPolicyTests: XCTestCase {
    private let store = SessionStore.shared
    private let broker = HookInteractionResponseBroker.shared
    private let shownAt = Date(timeIntervalSince1970: 0)

    override func setUp() async throws {
        try await super.setUp()
        // Keep session tests away from the real Claude config folders and last-used mascot preference.
        store.setClaudeAccountObserverForTesting { _, _ in }
        store.setLastUsedProviderRecorderForTesting { _ in }
    }

    override func tearDown() async throws {
        Array(store.sessions.keys).forEach { store.dismissSession($0) }
        store.resetTestingHooks()
        try await super.tearDown()
    }

    private func ask(_ sessionId: String, command: String, requestId: String) -> SessionData {
        broker.registerRequest(requestId)
        return store.process(HookEvent(
            rawSessionId: sessionId,
            transcriptPath: nil,
            cwd: "/tmp",
            event: .permissionRequest,
            status: "waiting_for_input",
            tool: "Bash",
            toolInput: ["command": AnyCodable(command)],
            interactive: true,
            interactionRequestId: requestId
        ))
    }

    func testAnswerForAReplacedRequestIsIgnored() {
        let sessionId = UUID().uuidString, first = UUID().uuidString, second = UUID().uuidString
        _ = ask(sessionId, command: "ls", requestId: first)
        let session = ask(sessionId, command: "rm -rf build", requestId: second)

        XCTAssertFalse(store.answerPendingQuestions(
            in: session.sessionKey, requestId: first, selectedOptionIndexesByQuestion: [0: 0]
        ))
        XCTAssertTrue(broker.isWaitingForResponse(requestId: second))
        XCTAssertFalse(session.pendingQuestions.isEmpty)

        XCTAssertTrue(store.answerPendingQuestions(
            in: session.sessionKey, requestId: second, selectedOptionIndexesByQuestion: [0: 0]
        ))
    }

    func testCancelForAReplacedRequestIsIgnored() {
        let sessionId = UUID().uuidString, first = UUID().uuidString, second = UUID().uuidString
        _ = ask(sessionId, command: "ls", requestId: first)
        let session = ask(sessionId, command: "make", requestId: second)

        XCTAssertFalse(store.cancelPendingQuestion(in: session.sessionKey, requestId: first))
        XCTAssertFalse(store.cancelPendingQuestion(in: session.sessionKey, requestId: nil))
        XCTAssertTrue(broker.isWaitingForResponse(requestId: second))
        XCTAssertFalse(session.pendingQuestions.isEmpty)
    }

    func testAnsweringOneSessionLeavesTheOtherWaiting() {
        let first = UUID().uuidString, second = UUID().uuidString
        let one = ask(UUID().uuidString, command: "ls", requestId: first)
        let two = ask(UUID().uuidString, command: "make", requestId: second)

        XCTAssertTrue(store.cancelPendingQuestion(in: one.sessionKey, requestId: first))
        XCTAssertTrue(broker.isWaitingForResponse(requestId: second))
        XCTAssertFalse(two.pendingQuestions.isEmpty)
    }

    private func tool(
        _ event: NormalizedAgentEvent, _ sessionId: String, tool: String?, id: String?, input: [String: AnyCodable]? = nil
    ) -> SessionData {
        store.process(HookEvent(
            rawSessionId: sessionId, transcriptPath: nil, cwd: "/tmp", event: event,
            status: event == .subagentStop ? "waiting_for_input" : "running_tool",
            tool: tool, toolInput: input, toolUseId: id, interactive: true
        ))
    }

    func testExpiredRequestClearsItsCardOnly() {
        let first = UUID().uuidString, second = UUID().uuidString
        let one = ask(UUID().uuidString, command: "ls", requestId: first)
        let two = ask(UUID().uuidString, command: "make", requestId: second)

        store.expireRequest(first)

        XCTAssertTrue(one.pendingQuestions.isEmpty)
        XCTAssertFalse(two.pendingQuestions.isEmpty)
        XCTAssertTrue(broker.isWaitingForResponse(requestId: second))
    }

    func testSubagentStopKeepsApprovalAndProcessing() {
        let sessionId = UUID().uuidString, request = UUID().uuidString
        _ = tool(.preToolUse, sessionId, tool: "Bash", id: "bash", input: ["command": AnyCodable("make")])
        let working = tool(.subagentStop, sessionId, tool: nil, id: nil)
        XCTAssertTrue(working.isProcessing)
        XCTAssertEqual(working.task, .working)

        _ = ask(sessionId, command: "make", requestId: request)
        let session = tool(.subagentStop, sessionId, tool: nil, id: nil)
        XCTAssertFalse(session.pendingQuestions.isEmpty)
        XCTAssertEqual(session.task, .waiting)
        XCTAssertTrue(broker.isWaitingForResponse(requestId: request))
    }

    func testOnlyTheApprovedToolClearsItsCard() {
        let sessionId = UUID().uuidString, request = UUID().uuidString
        _ = tool(.preToolUse, sessionId, tool: "Read", id: "other", input: ["file_path": AnyCodable("/a")])
        _ = tool(.preToolUse, sessionId, tool: "Bash", id: "bash", input: ["command": AnyCodable("make")])
        _ = ask(sessionId, command: "make", requestId: request)

        _ = tool(.postToolUse, sessionId, tool: "Read", id: "other")
        let session = tool(.preToolUse, sessionId, tool: "Read", id: "third", input: ["file_path": AnyCodable("/b")])
        XCTAssertFalse(session.pendingQuestions.isEmpty)
        XCTAssertEqual(session.task, .waiting)
        XCTAssertTrue(broker.isWaitingForResponse(requestId: request))

        _ = tool(.postToolUse, sessionId, tool: "Bash", id: "bash")
        XCTAssertTrue(session.pendingQuestions.isEmpty)
        XCTAssertFalse(broker.isWaitingForResponse(requestId: request))
    }

    func testAQuestionStaysWhileAnotherToolFinishes() {
        let sessionId = UUID().uuidString, request = UUID().uuidString
        let input = ["questions": AnyCodable([["question": "Which path?", "options": [["label": "Fast"], ["label": "Careful"]]]])]
        _ = tool(.preToolUse, sessionId, tool: "Read", id: "other", input: ["file_path": AnyCodable("/a")])
        _ = tool(.preToolUse, sessionId, tool: "AskUserQuestion", id: "question", input: input)
        broker.registerRequest(request)
        // Claude's request doesn't say which call it's for.
        let session = store.process(HookEvent(
            rawSessionId: sessionId, transcriptPath: nil, cwd: "/tmp", event: .permissionRequest, status: "waiting_for_input",
            tool: "AskUserQuestion", toolInput: input, interactive: true, interactionRequestId: request
        ))

        _ = tool(.postToolUse, sessionId, tool: "Read", id: "other")
        XCTAssertFalse(session.pendingQuestions.isEmpty)
        XCTAssertEqual(session.task, .waiting)
        XCTAssertTrue(broker.isWaitingForResponse(requestId: request))

        _ = tool(.postToolUse, sessionId, tool: "AskUserQuestion", id: "question")
        XCTAssertTrue(session.pendingQuestions.isEmpty)
        XCTAssertFalse(broker.isWaitingForResponse(requestId: request))
    }

    func testARequestThatMatchesNoToolCallIsClearedByAnyTool() {
        let sessionId = UUID().uuidString, request = UUID().uuidString
        _ = ask(sessionId, command: "make", requestId: request)
        let session = tool(.postToolUse, sessionId, tool: "Read", id: "other")
        XCTAssertTrue(session.pendingQuestions.isEmpty)
    }

    func testToolInputsMatchAcrossTheHooksTrimming() {
        let long = String(repeating: "é", count: 2500)
        let whole = ["content": AnyCodable(long), "command": AnyCodable(long), "edits": AnyCodable([["new_string": long]])]
        let short = String(long.prefix(2000))
        let cut = ["content": AnyCodable(short), "command": AnyCodable(long), "edits": AnyCodable([["new_string": short]])]
        XCTAssertEqual(ToolInputMatch.comparable(whole), ToolInputMatch.comparable(cut))
        XCTAssertNotEqual(ToolInputMatch.comparable(whole), ToolInputMatch.comparable(["content": AnyCodable(short)]))
    }

    func testAHookThatHangsUpTakesItsCardDown() async throws {
        let path = "/tmp/mochi-tests-\(UUID().uuidString.prefix(8))/mochi.sock"
        let coordinator = IntegrationCoordinator(eventSource: SocketServer(socketPath: path), adapters: [ClaudeProviderAdapter()])
        defer {
            coordinator.stop()
            try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent)
        }
        coordinator.start { [store] in _ = store.process($0) }
        try await wait { FileManager.default.fileExists(atPath: path) }

        // What a waiting hook does: send its event, half-close and wait. Done here rather than in a script,
        // because a first Python launch can take longer than the test waits.
        let sessionId = UUID().uuidString
        var hook: Int32 = -1
        defer { if hook >= 0 { close(hook) } }
        // The path exists a moment before the server listens on it.
        try await wait { hook = Self.connect(to: path); return hook >= 0 }
        let payload = try JSONSerialization.data(withJSONObject: [
            "session_id": sessionId, "cwd": "/tmp", "event": "PermissionRequest", "interactive": true,
            "status": "waiting_for_input", "tool": "Bash", "tool_input": ["command": "make"],
        ])
        XCTAssertEqual(payload.withUnsafeBytes { write(hook, $0.baseAddress, $0.count) }, payload.count)
        shutdown(hook, SHUT_WR)
        let key = ProviderSessionKey(provider: .claude, rawSessionId: sessionId)
        try await wait { self.store.session(for: key)?.pendingQuestions.isEmpty == false }
        try await Task.sleep(for: .milliseconds(200))
        let session = try XCTUnwrap(store.session(for: key))
        XCTAssertFalse(session.pendingQuestions.isEmpty)

        close(hook)
        hook = -1

        try await wait { session.pendingQuestions.isEmpty }
    }

    private func wait(for condition: () -> Bool, line: UInt = #line) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting", line: line)
    }

    /// A connected socket, or -1.
    private static func connect(to path: String) -> Int32 {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return -1 }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            close(descriptor)
            return -1
        }
        return descriptor
    }

    func testANewCardIgnoresAllowUntilArmed() {
        for label in [PermissionRequestDecision.allowOnceLabel, PermissionRequestDecision.allowAndRememberLabel] {
            XCTAssertFalse(ApprovalCardPolicy.accepts(optionLabel: label, shownAt: shownAt, now: shownAt.addingTimeInterval(0.39)))
            XCTAssertTrue(ApprovalCardPolicy.accepts(optionLabel: label, shownAt: shownAt, now: shownAt.addingTimeInterval(0.41)))
        }
        XCTAssertTrue(ApprovalCardPolicy.accepts(optionLabel: PermissionRequestDecision.denyLabel, shownAt: shownAt, now: shownAt))
    }

    func testEscapeCancelsOnlyWhatIsOnScreen() {
        XCTAssertEqual(ApprovalCardPolicy.escapeTarget(cardSessionId: "card", feedSessionId: "feed", isFeedShowing: false), "card")
        XCTAssertEqual(ApprovalCardPolicy.escapeTarget(cardSessionId: "card", feedSessionId: "feed", isFeedShowing: true), "card")
        XCTAssertEqual(ApprovalCardPolicy.escapeTarget(cardSessionId: nil, feedSessionId: "feed", isFeedShowing: true), "feed")
        XCTAssertNil(ApprovalCardPolicy.escapeTarget(cardSessionId: nil, feedSessionId: "feed", isFeedShowing: false))
    }
}
