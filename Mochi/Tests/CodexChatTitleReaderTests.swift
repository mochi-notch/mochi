import XCTest
@testable import Mochi

final class CodexChatTitleReaderTests: XCTestCase {
    func testLatestValidRenameWinsWithoutMixingThreads() {
        let data = Data("""
        {"id":"first","thread_name":"Initial name"}
        {"id":"other","thread_name":"Other chat"}
        {"id":"first","thread_name":"Mochi 🎵"}
        {"id":"first","thread_name":"  "}
        {"id":"first","thread_name":
        """.utf8)
        XCTAssertEqual(CodexChatTitleReader.titles(in: data, matching: ["first"]), ["first": "Mochi 🎵"])
    }

    func testMissingIndexFallsBackWithoutFailingMetadata() {
        XCTAssertEqual(CodexChatTitleReader.titles(at: URL(fileURLWithPath: "/nonexistent/session_index.jsonl"), matching: ["first"]), [:])
        XCTAssertEqual(CodexChatTitleReader.titles(in: Data(), matching: ["first"]), [:])
    }
}
