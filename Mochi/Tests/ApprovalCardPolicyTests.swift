import XCTest
@testable import Mochi

@MainActor
final class ApprovalCardPolicyTests: XCTestCase {
    private let store = SessionStore.shared
    private let broker = HookInteractionResponseBroker.shared
    private let shownAt = Date(timeIntervalSince1970: 0)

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

        // A real hook process: sends its event, half-closes and waits, until it is killed.
        let sessionId = UUID().uuidString
        let hook = Process()
        hook.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        hook.arguments = ["-I", "-c", """
        import json, socket, sys
        s = socket.socket(socket.AF_UNIX); s.connect(sys.argv[1])
        s.sendall(json.dumps(dict(session_id=sys.argv[2], cwd="/tmp", event="PermissionRequest", interactive=True,
            status="waiting_for_input", tool="Bash", tool_input=dict(command="make"))).encode())
        s.shutdown(socket.SHUT_WR); s.recv(1)
        """, path, sessionId]
        try hook.run()
        let key = ProviderSessionKey(provider: .claude, rawSessionId: sessionId)
        try await wait { self.store.session(for: key)?.pendingQuestions.isEmpty == false }
        try await Task.sleep(for: .milliseconds(200))
        let session = try XCTUnwrap(store.session(for: key))
        XCTAssertFalse(session.pendingQuestions.isEmpty)

        hook.terminate()

        try await wait { session.pendingQuestions.isEmpty }
    }

    private func wait(for condition: () -> Bool, line: UInt = #line) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), line: line)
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
