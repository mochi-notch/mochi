import XCTest
@testable import Mochi

final class CodexPermissionModeReaderTests: XCTestCase {
    func testRewrittenRolloutCannotKeepPreviousHumanApprovalRouting() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let reader = CodexPermissionModeReader()
        for reviewer in ["auto_review", "user", "guardian_subagent", "unknown"] {
            let data = try JSONSerialization.data(withJSONObject: ["type": "turn_context", "payload": [
                "approvals_reviewer": reviewer, "approval_policy": "on-request"
            ]], options: .sortedKeys) + Data([10])
            try data.write(to: path)
            XCTAssertEqual(reader.requiresManualApproval(forTranscriptAt: path.path), reviewer == "user")
        }
    }
    private var directory: URL!
    private var rollout: URL!
    private var reader: CodexPermissionModeReader!

    private static let readOnlyTurn = #"{"type":"turn_context","payload":{"approval_policy":"on-request","sandbox_policy":{"type":"read-only"}}}"#
    private static let fullAccessTurn = #"{"type":"turn_context","payload":{"approval_policy":"never","sandbox_policy":{"type":"danger-full-access"}}}"#
    private static let planTurn = #"{"type":"turn_context","payload":{"approval_policy":"on-request","sandbox_policy":{"type":"workspace-write"},"collaboration_mode":{"mode":"plan","settings":{}}}}"#
    private static let sessionMeta = #"{"type":"session_meta","payload":{"id":"abc"}}"#
    private static let filler = #"{"type":"response_item","payload":{"type":"message","content":"\#(String(repeating: "x", count: 180))"}}"#

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CodexPermissionModeReaderTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        rollout = directory.appendingPathComponent("rollout.jsonl")
        reader = CodexPermissionModeReader()
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    // MARK: Mapping

    func testWorkspaceWriteSandboxIsDefault() {
        XCTAssertEqual(CodexPermissionMode.resolve(sandboxPolicy: ["type": "workspace-write"]), CodexPermissionMode.standard)
    }

    func testReadOnlySandboxIsReadOnly() {
        XCTAssertEqual(CodexPermissionMode.resolve(sandboxPolicy: ["type": "read-only"]), CodexPermissionMode.readOnly)
    }

    func testDangerFullAccessSandboxIsFullAccess() {
        XCTAssertEqual(CodexPermissionMode.resolve(sandboxPolicy: ["type": "danger-full-access"]), CodexPermissionMode.fullAccess)
    }

    func testApprovalNeverWithReadOnlySandboxIsStillReadOnly() throws {
        try write([#"{"type":"turn_context","payload":{"approval_policy":"never","sandbox_policy":{"type":"read-only"}}}"#])
        XCTAssertEqual(reader.mode(forTranscriptAt: rollout.path), CodexPermissionMode.readOnly)
    }

    func testApprovalNeverWithWorkspaceWriteIsStillDefault() throws {
        try write([#"{"type":"turn_context","payload":{"approval_policy":"never","sandbox_policy":{"type":"workspace-write"}}}"#])
        XCTAssertEqual(reader.mode(forTranscriptAt: rollout.path), CodexPermissionMode.standard)
    }

    func testManagedSandboxWithWriteEntryIsDefault() {
        let policy: [String: Any] = [
            "type": "managed",
            "file_system": ["entries": [
                ["path": ["type": "special"], "access": "read"],
                ["path": ["type": "path"], "access": "write"],
            ]],
        ]
        XCTAssertEqual(CodexPermissionMode.resolve(sandboxPolicy: policy), CodexPermissionMode.standard)
    }

    func testManagedSandboxWithOnlyReadEntriesIsReadOnly() {
        let policy: [String: Any] = [
            "type": "managed",
            "file_system": ["entries": [["path": ["type": "special"], "access": "read"]]],
        ]
        XCTAssertEqual(CodexPermissionMode.resolve(sandboxPolicy: policy), CodexPermissionMode.readOnly)
    }

    func testPlanCollaborationModeWinsOverSandbox() {
        XCTAssertEqual(
            CodexPermissionMode.resolve(collaborationMode: "plan", approvalsReviewer: "auto_review", sandboxPolicy: ["type": "danger-full-access"]),
            "plan"
        )
    }

    func testAutoReviewWinsOverSandbox() {
        XCTAssertEqual(
            CodexPermissionMode.resolve(collaborationMode: "default", approvalsReviewer: "auto_review", sandboxPolicy: ["type": "danger-full-access"]),
            "auto"
        )
    }

    func testUserReviewerFallsThroughToSandbox() {
        XCTAssertEqual(
            CodexPermissionMode.resolve(collaborationMode: "default", approvalsReviewer: "user", sandboxPolicy: ["type": "read-only"]),
            CodexPermissionMode.readOnly
        )
    }

    func testMissingSandboxFallsBackToDefault() {
        XCTAssertEqual(CodexPermissionMode.resolve(sandboxPolicy: nil), CodexPermissionMode.standard)
    }

    // MARK: Rollout scanning

    func testReadsLatestTurnContextFromRollout() throws {
        try write([Self.sessionMeta, Self.readOnlyTurn, Self.filler, Self.fullAccessTurn, Self.filler])
        XCTAssertEqual(reader.mode(forTranscriptAt: rollout.path), CodexPermissionMode.fullAccess)
    }

    func testReadsPlanCollaborationModeFromRollout() throws {
        try write([Self.planTurn])
        XCTAssertEqual(reader.mode(forTranscriptAt: rollout.path), "plan")
    }

    func testRolloutWithoutTurnContextReturnsNil() throws {
        try write([Self.sessionMeta])
        XCTAssertNil(reader.mode(forTranscriptAt: rollout.path))
    }

    func testMissingRolloutReturnsNil() {
        XCTAssertNil(reader.mode(forTranscriptAt: directory.appendingPathComponent("nope.jsonl").path))
        XCTAssertNil(reader.mode(forTranscriptAt: ""))
    }

    func testUnchangedRolloutIsNotReadAgain() throws {
        try write([Self.readOnlyTurn])
        XCTAssertEqual(reader.mode(forTranscriptAt: rollout.path), CodexPermissionMode.readOnly)
        let bytesAfterFirstRead = reader.bytesReadForTesting()

        XCTAssertEqual(reader.mode(forTranscriptAt: rollout.path), CodexPermissionMode.readOnly)
        XCTAssertEqual(reader.bytesReadForTesting(), bytesAfterFirstRead)
    }

    func testAppendedTurnContextReadsOnlyTheAppendedBytes() throws {
        try write([Self.sessionMeta, Self.readOnlyTurn])
        XCTAssertEqual(reader.mode(forTranscriptAt: rollout.path), CodexPermissionMode.readOnly)
        let bytesAfterFirstRead = reader.bytesReadForTesting()

        let appended = Self.filler + "\n" + Self.fullAccessTurn + "\n"
        try append(appended)

        XCTAssertEqual(reader.mode(forTranscriptAt: rollout.path), CodexPermissionMode.fullAccess)
        // Two bounded checkpoints protect against a rewritten/replaced rollout
        // being mistaken for append-only data.
        XCTAssertLessThanOrEqual(reader.bytesReadForTesting() - bytesAfterFirstRead, appended.utf8.count + 512)
    }

    func testAppendedLinesWithoutTurnContextKeepPreviousMode() throws {
        try write([Self.fullAccessTurn])
        XCTAssertEqual(reader.mode(forTranscriptAt: rollout.path), CodexPermissionMode.fullAccess)

        try append(Self.filler + "\n" + Self.filler + "\n")

        XCTAssertEqual(reader.mode(forTranscriptAt: rollout.path), CodexPermissionMode.fullAccess)
    }

    func testPartiallyWrittenTrailingLineIsIgnoredUntilCompleted() throws {
        try write([Self.readOnlyTurn])
        XCTAssertEqual(reader.mode(forTranscriptAt: rollout.path), CodexPermissionMode.readOnly)

        let half = Self.fullAccessTurn.index(Self.fullAccessTurn.startIndex, offsetBy: 40)
        try append(String(Self.fullAccessTurn[..<half]))
        XCTAssertEqual(reader.mode(forTranscriptAt: rollout.path), CodexPermissionMode.readOnly)

        try append(String(Self.fullAccessTurn[half...]) + "\n")
        XCTAssertEqual(reader.mode(forTranscriptAt: rollout.path), CodexPermissionMode.fullAccess)
    }

    func testColdScanKeepsLastNewlineBeforeLargeUnfinishedRecord() throws {
        try write([Self.readOnlyTurn] + Array(repeating: Self.filler, count: 6_000))
        let partial = #"{"type":"turn_context","payload":{"approvals_reviewer":"user","approval_policy":"on-request","padding":""#
            + String(repeating: "x", count: 600 * 1024)
        try append(partial)
        XCTAssertEqual(reader.mode(forTranscriptAt: rollout.path), CodexPermissionMode.readOnly)
        let bytes = reader.bytesReadForTesting()

        let ending = "\"}}\n"
        try append(ending)
        XCTAssertTrue(reader.requiresManualApproval(forTranscriptAt: rollout.path))
        XCTAssertLessThanOrEqual(reader.bytesReadForTesting() - bytes, partial.utf8.count + ending.utf8.count + 512)
        XCTAssertEqual(reader.mode(forTranscriptAt: rollout.path), CodexPermissionMode.standard)
    }

    func testColdScanJoinsAContextSpanningMultipleChunksAndSkipsMalformedNewerLines() throws {
        let context = #"{"type":"turn_context","payload":{"padding":"\#(String(repeating: "x", count: 800 * 1024))","approvals_reviewer":"user","approval_policy":"on-request"}}"#
        try write([Self.fullAccessTurn, context, "", #"{"type":"turn_context"}"#, Self.filler])
        XCTAssertTrue(reader.requiresManualApproval(forTranscriptAt: rollout.path))
        XCTAssertEqual(reader.mode(forTranscriptAt: rollout.path), CodexPermissionMode.standard)
    }

    func testTruncatedRolloutIsRescanned() throws {
        try write([Self.sessionMeta, Self.filler, Self.filler, Self.fullAccessTurn])
        XCTAssertEqual(reader.mode(forTranscriptAt: rollout.path), CodexPermissionMode.fullAccess)

        try write([Self.readOnlyTurn])

        XCTAssertEqual(reader.mode(forTranscriptAt: rollout.path), CodexPermissionMode.readOnly)
    }

    func testLargeRolloutOnlyReadsTailUntilLatestTurnContext() throws {
        let fillerLineCount = 20_000
        var lines = [Self.sessionMeta, Self.readOnlyTurn]
        lines.append(contentsOf: Array(repeating: Self.filler, count: fillerLineCount))
        lines.append(Self.fullAccessTurn)
        lines.append(contentsOf: Array(repeating: Self.filler, count: 50))
        try write(lines)
        let fileSize = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: rollout.path)[.size] as? Int)
        XCTAssertGreaterThan(fileSize, 3_000_000)

        XCTAssertEqual(reader.mode(forTranscriptAt: rollout.path), CodexPermissionMode.fullAccess)
        XCTAssertLessThan(reader.bytesReadForTesting(), 600 * 1024)
    }

    func testTurnContextOlderThanOneChunkIsStillFound() throws {
        var lines = [Self.planTurn]
        lines.append(contentsOf: Array(repeating: Self.filler, count: 3_000))
        try write(lines)

        XCTAssertEqual(reader.mode(forTranscriptAt: rollout.path), "plan")
    }

    func testApprovalRoutingTracksReviewerChangesIndependentlyOfPlanMode() throws {
        try write([])
        for reviewer in ["user", "auto_review", "guardian_subagent", "user"] {
            try append(#"{"type":"turn_context","payload":{"approvals_reviewer":"\#(reviewer)","approval_policy":"on-request","collaboration_mode":{"mode":"plan"}}}"# + "\n")
            XCTAssertEqual(reader.mode(forTranscriptAt: rollout.path), "plan")
            XCTAssertEqual(reader.requiresManualApproval(forTranscriptAt: rollout.path), reviewer == "user")
        }
        try append(#"{"type":"turn_context","payload":{"approval_policy":"on-request"}}"# + "\n")
        XCTAssertFalse(reader.requiresManualApproval(forTranscriptAt: rollout.path), "Missing reviewer must not retain the previous human route")
    }

    func testMissingReviewerAndNeverPolicyStayWithCodex() throws {
        XCTAssertFalse(reader.requiresManualApproval(forTranscriptAt: ""))
        try write([Self.readOnlyTurn])
        XCTAssertFalse(reader.requiresManualApproval(forTranscriptAt: rollout.path))
        try append(#"{"type":"turn_context","payload":{"approvals_reviewer":"user","approval_policy":"never"}}"# + "\n")
        XCTAssertFalse(reader.requiresManualApproval(forTranscriptAt: rollout.path))
    }

    func testRemembersOnlyTheMostRecentTranscripts() throws {
        for index in 0..<210 {
            let file = directory.appendingPathComponent("rollout-\(index).jsonl")
            try Data((Self.readOnlyTurn + "\n").utf8).write(to: file)
            XCTAssertEqual(reader.mode(forTranscriptAt: file.path), CodexPermissionMode.readOnly)
        }

        XCTAssertEqual(reader.cachedEntryCountForTesting, 200)
    }

    private func write(_ lines: [String]) throws {
        try (lines.joined(separator: "\n") + "\n").write(to: rollout, atomically: true, encoding: .utf8)
    }

    private func append(_ text: String) throws {
        let handle = try FileHandle(forWritingTo: rollout)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }
}
